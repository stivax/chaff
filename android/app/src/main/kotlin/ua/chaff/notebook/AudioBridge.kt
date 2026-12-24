package ua.chaff.notebook

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import kotlin.concurrent.thread

/** Recording, and nothing that touches a file. */
object AudioBridge {
    private const val METHODS = "ua.chaff.notebook/audio"
    private const val FRAMES = "ua.chaff.notebook/audio/frames"

    private const val SAMPLE_RATE = 44_100
    private const val BIT_RATE = 64_000

    /** `protection_absent = 1`, so no CRC and the header is 7 bytes. */
    private const val ADTS_HEADER_BYTES = 7

    /** `aac_frame_length` is 13 bits and counts the header with the payload. */
    private const val ADTS_MAX_FRAME = 0x1FFF

    /** The 7-byte ADTS header for one access unit of [payloadBytes]. */
    fun adtsHeader(asc: ByteArray, payloadBytes: Int): ByteArray? {
        if (asc.size < 2) return null
        val a0 = asc[0].toInt() and 0xFF
        val a1 = asc[1].toInt() and 0xFF
        val objectType = a0 ushr 3
        val frequencyIndex = ((a0 and 0x07) shl 1) or (a1 ushr 7)
        val channelConfig = (a1 ushr 3) and 0x0F

        // `profile` is two bits, so only object types 1–4 are expressible;
        // `frequencyIndex` 15 means an explicit rate follows and there is no
        // room for one here. Both are refusals rather than approximations.
        if (objectType < 1 || objectType > 4) return null
        if (frequencyIndex > 14) return null
        if (channelConfig < 1 || channelConfig > 7) return null

        val frameLength = ADTS_HEADER_BYTES + payloadBytes
        if (payloadBytes <= 0 || frameLength > ADTS_MAX_FRAME) return null

        val profile = objectType - 1
        return byteArrayOf(
            0xFF.toByte(),
            // syncword tail, MPEG-4, layer 00, protection_absent = 1
            0xF1.toByte(),
            (
                (profile shl 6) or
                    (frequencyIndex shl 2) or
                    ((channelConfig shr 2) and 0x01)
                ).toByte(),
            (
                ((channelConfig and 0x03) shl 6) or
                    ((frameLength shr 11) and 0x03)
                ).toByte(),
            ((frameLength shr 3) and 0xFF).toByte(),
            // frame length tail, then the top 5 bits of buffer fullness
            (((frameLength and 0x07) shl 5) or 0x1F).toByte(),
            // buffer fullness tail (0x7FF = variable) and one raw data block
            0xFC.toByte(),
        )
    }

    private var session: Session? = null

    fun register(messenger: BinaryMessenger) {
        val events = EventChannel(messenger, FRAMES)
        var sink: EventChannel.EventSink? = null
        events.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, s: EventChannel.EventSink?) {
                    sink = s
                }

                override fun onCancel(arguments: Any?) {
                    sink = null
                }
            },
        )

        MethodChannel(messenger, METHODS).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    if (session != null) {
                        // Already recording. Not an error the interface may
                        // distinguish; simply not a second session.
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val started = runCatching { Session(sink).also { it.start() } }
                        .getOrNull()
                    session = started
                    result.success(started != null)
                }

                "stop" -> {
                    val running = session
                    session = null
                    result.success(running?.stop() ?: 0L)
                }

                else -> result.notImplemented()
            }
        }
    }

    /**
     * One recording. Owns its thread and releases both objects on every exit.
     */
    private class Session(private val sink: EventChannel.EventSink?) {
        private val main = Handler(Looper.getMainLooper())

        @Volatile private var running = false
        private var worker: Thread? = null
        private var samples = 0L

        /** The encoder's `AudioSpecificConfig`, captured when it is emitted. */
        private var asc: ByteArray? = null

        fun start() {
            val minBuffer = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            require(minBuffer > 0) { "no usable buffer size" }

            @Suppress("MissingPermission")
            val recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuffer * 2,
            )
            require(recorder.state == AudioRecord.STATE_INITIALIZED) {
                "recorder did not initialise"
            }

            val format = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC,
                SAMPLE_RATE,
                1,
            ).apply {
                setInteger(
                    MediaFormat.KEY_AAC_PROFILE,
                    MediaCodecInfo.CodecProfileLevel.AACObjectLC,
                )
                setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, minBuffer * 2)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)

            running = true
            codec.start()
            recorder.startRecording()

            worker = thread(name = "chaff-audio") {
                try {
                    pump(recorder, codec, minBuffer)
                } catch (_: Throwable) {
                    // The recording ends. Nothing is reported and nothing is
                    // written; a partial recording with no record naming it is
                    // the safe outcome.
                } finally {
                    runCatching { recorder.stop() }
                    runCatching { recorder.release() }
                    runCatching { codec.stop() }
                    runCatching { codec.release() }
                }
            }
        }

        /**
         * Milliseconds captured, from the sample count rather than the clock.
         */
        fun stop(): Long {
            running = false
            worker?.join(2_000)
            worker = null
            // Sample count, not wall time: the clock includes the moment the
            // user spent finding the button, and a duration that does not match
            // the audio is a duration that misleads on playback.
            return samples * 1000L / SAMPLE_RATE
        }

        private fun pump(recorder: AudioRecord, codec: MediaCodec, bufferSize: Int) {
            val pcm = ByteArray(bufferSize)
            val info = MediaCodec.BufferInfo()

            while (running) {
                val read = recorder.read(pcm, 0, pcm.size)
                if (read > 0) {
                    samples += read / 2 // 16-bit mono
                    feed(codec, pcm, read, endOfStream = false)
                }
                drain(codec, info)
            }

            // Flush the encoder so the tail of the recording is not lost.
            feed(codec, pcm, 0, endOfStream = true)
            drain(codec, info, untilEndOfStream = true)
            main.post { sink?.endOfStream() }
        }

        private fun feed(
            codec: MediaCodec,
            pcm: ByteArray,
            length: Int,
            endOfStream: Boolean,
        ) {
            val index = codec.dequeueInputBuffer(10_000)
            if (index < 0) return
            val buffer: ByteBuffer = codec.getInputBuffer(index) ?: return
            buffer.clear()
            if (length > 0) buffer.put(pcm, 0, length)
            codec.queueInputBuffer(
                index,
                0,
                length,
                samples * 1_000_000L / SAMPLE_RATE,
                if (endOfStream) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0,
            )
        }

        private fun drain(
            codec: MediaCodec,
            info: MediaCodec.BufferInfo,
            untilEndOfStream: Boolean = false,
        ) {
            while (true) {
                val index = codec.dequeueOutputBuffer(info, 10_000)
                if (index < 0) {
                    if (!untilEndOfStream) return
                    if (index == MediaCodec.INFO_TRY_AGAIN_LATER) return
                    continue
                }
                val buffer = codec.getOutputBuffer(index)
                if (buffer != null && info.size > 0) {
                    val isConfig =
                        info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                    val bytes: ByteArray
                    if (isConfig) {
                        bytes = ByteArray(info.size)
                        buffer.position(info.offset)
                        buffer.get(bytes, 0, info.size)
                        // Kept for the `AUDIO` record, and kept here because
                        // every frame's header is derived from it.
                        asc = bytes
                    } else {
                        // A frame that cannot be framed ends the recording.
                        val config = asc
                            ?: throw IllegalStateException("no csd before frame")
                        val header = adtsHeader(config, info.size)
                            ?: throw IllegalStateException("frame is not ADTS-expressible")
                        bytes = ByteArray(header.size + info.size)
                        header.copyInto(bytes)
                        buffer.position(info.offset)
                        buffer.get(bytes, header.size, info.size)
                    }
                    main.post {
                        sink?.success(
                            mapOf(
                                // `csd` and `frame` are separate events on
                                // purpose: `csd-0` is not part of the frame
                                // stream, and a recording that swallowed it
                                // into the audio would be undecodable with the
                                // failure appearing only at playback.
                                "kind" to if (isConfig) "csd" else "frame",
                                "bytes" to bytes,
                            ),
                        )
                    }
                }
                val ended =
                    info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                codec.releaseOutputBuffer(index, false)
                if (ended) return
            }
        }
    }
}
