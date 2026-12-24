package ua.chaff.notebook

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread

/** Playing a recording back — the seventh channel, and the last one. */
object AudioPlaybackBridge {
    private const val METHODS = "ua.chaff.notebook/playback"
    private const val EVENTS = "ua.chaff.notebook/playback/position"

    /** Access units waiting for the decoder. */
    /**
     * ≈ 12 s of audio at 43 frames/s, and the size is a measurement rather than
     * a round number.
     */
    private const val QUEUE_FRAMES = 512

    /** Posts channel replies back to the thread they must be delivered on. */
    private val main = Handler(Looper.getMainLooper())

    /** The identity of the next [Session], handed out at construction. */
    private val nextSessionId = AtomicLong(0)

    /**
     * Rises on every `start` call, taken on the main thread before the build
     * thread exists.
     */
    private val startEpoch = AtomicLong(0)

    private var session: Session? = null

    fun register(messenger: BinaryMessenger) {
        val events = EventChannel(messenger, EVENTS)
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
                // Off the main thread, and that is the whole point.
                "start" -> {
                    val csd = call.argument<ByteArray>("csd")
                    // A second start replaces the first rather than erroring:
                    // tapping another recording while one plays must not leave
                    // two decoders running into one track. Taken here, on the
                    // main thread, so two rapid taps cannot interleave.
                    val previous = session
                    session = null
                    // The reply is the session id, or `-1`. Dart filters every
                    // event by it — see [nextSessionId] for why the events must
                    // be attributable to one playback.
                    val epoch = startEpoch.incrementAndGet()
                    thread(name = "chaff-playback-start") {
                        previous?.stop()
                        val started = if (csd == null) {
                            null
                        } else {
                            runCatching {
                                Session(sink, nextSessionId.incrementAndGet())
                                    .also { it.start(csd) }
                            }.getOrNull()
                        }
                        main.post {
                            // Another start may have overtaken this one while
                            // it was building. The later session wins and this
                            // one is torn down rather than leaked.
                            if (epoch == startEpoch.get()) {
                                session = started
                                result.success(started?.id ?: -1L)
                            } else {
                                started?.stop()
                                result.success(-1L)
                            }
                        }
                    }
                }

                // Returns how many units were accepted.
                "feed" -> {
                    val units = call.argument<List<ByteArray>>("units")
                    result.success(session?.feed(units ?: emptyList()) ?: -1)
                }

                "endOfStream" -> {
                    session?.endOfStream()
                    result.success(null)
                }

                "stop" -> {
                    val running = session
                    session = null
                    running?.stop()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    /** Stops whatever is playing, from outside Dart. */
    fun stopNow() {
        val running = session
        session = null
        running?.stop()
    }

    /**
     * One playback. Owns its thread and releases both objects on every exit.
     */
    private class Session(
        private val sink: EventChannel.EventSink?,
        val id: Long,
    ) {
        private val main = Handler(Looper.getMainLooper())
        private val queue = ArrayBlockingQueue<ByteArray>(QUEUE_FRAMES)

        @Volatile private var running = false
        @Volatile private var draining = false

        /// Frames the output had played when [stop] paused it, or `-1` when
        /// playback ended by itself.
        @Volatile private var headAtStop = -1L
        private var worker: Thread? = null
        private var track: AudioTrack? = null

        fun start(csd: ByteArray) {
            require(csd.size >= 2) { "no AudioSpecificConfig" }

            val a0 = csd[0].toInt() and 0xFF
            val a1 = csd[1].toInt() and 0xFF
            val frequencyIndex = ((a0 and 0x07) shl 1) or (a1 ushr 7)
            val channels = (a1 ushr 3) and 0x0F
            require(frequencyIndex < SAMPLE_RATES.size) { "reserved rate index" }
            val sampleRate = SAMPLE_RATES[frequencyIndex]
            require(sampleRate > 0) { "reserved rate index" }
            require(channels in 1..2) { "unsupported channel configuration" }

            val format = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC,
                sampleRate,
                channels,
            ).apply {
                setByteBuffer("csd-0", ByteBuffer.wrap(csd))
            }
            // Everything from here to `codec.start()` is one transaction.
            // `configure`, the buffer-size `require`, the `AudioTrack` build
            // and `start` can each throw with a codec — and sometimes a track —
            // already constructed.
            var partialCodec: MediaCodec? = null
            var partialTrack: AudioTrack? = null
            try {
            val codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            partialCodec = codec
            codec.configure(format, null, null, 0)

            val channelMask = if (channels == 1) {
                AudioFormat.CHANNEL_OUT_MONO
            } else {
                AudioFormat.CHANNEL_OUT_STEREO
            }
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate,
                channelMask,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            require(minBuffer > 0) { "no usable track buffer" }

            // `USAGE_MEDIA`, which is the loudspeaker and the media volume
            // stream.
            val output = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(channelMask)
                        .build(),
                )
                // Eight times the minimum, not twice. The minimum is what the
                // platform needs to avoid an underrun when it is fed by
                // something with hard real-time behaviour.
                .setBufferSizeInBytes(minBuffer * 8)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()

            partialTrack = output
            track = output
            running = true
            codec.start()
            // `play()` is NOT called here — the track is started on the first
            // write, below, which is the documented order for `MODE_STREAM`.

            worker = thread(name = "chaff-playback") {
                try {
                    pump(codec, output, sampleRate, channels)
                } catch (_: Throwable) {
                    // Playback ends. Nothing is reported beyond the completion
                    // the screen already handles: an error message here would
                    // be a distinguishable outcome.
                } finally {
                    // Terminal before the end is announced.
                    running = false
                    // On a teardown this is how much audio the track actually
                    // played.
                    val endedMs = if (headAtStop >= 0) {
                        headAtStop * 1000L / sampleRate
                    } else {
                        -1L
                    }
                    runCatching { output.stop() }
                    runCatching { output.release() }
                    runCatching { codec.stop() }
                    runCatching { codec.release() }
                    main.post {
                        sink?.success(
                            mapOf(
                                "kind" to "ended",
                                "ms" to endedMs,
                                "session" to id,
                            ),
                        )
                    }
                }
            }
            // The worker now owns both objects and releases them on every exit,
            // so the transaction hands ownership over and stops guarding them.
            partialCodec = null
            partialTrack = null
            } catch (t: Throwable) {
                // Reached only when the worker was never started, so nothing
                // else will ever release these.
                runCatching { partialTrack?.release() }
                runCatching { partialCodec?.release() }
                track = null
                running = false
                throw t
            }
        }

        /**
         * Queues as many of [units] as fit. Returns how many were accepted —
         * never how much room is left, and never a silent drop.
         */
        fun feed(units: List<ByteArray>): Int {
            var accepted = 0
            for (unit in units) {
                if (!running) return -1
                // Non-blocking, because this runs on Android's main thread. A
                // `MethodChannel` handler is dispatched there, and the previous
                // `offer(unit, 200, MILLISECONDS)` blocked it for up to a fifth
                // of a second per unit whenever the queue was full.
                if (!queue.offer(unit)) break
                accepted++
            }
            return accepted
        }

        /** No more units are coming; play out what is queued, then end. */
        fun endOfStream() {
            draining = true
        }

        fun stop() {
            // The head is read immediately after it, because that is what makes
            // the number mean "how much was played" — and it must be before
            // `flush()`, which resets the counter to zero.
            runCatching { track?.pause() }
            headAtStop = runCatching {
                (track?.playbackHeadPosition?.toLong() ?: 0L) and 0xFFFFFFFFL
            }.getOrDefault(0L)
            running = false
            draining = true
            queue.clear()

            // Silence first, synchronously, before anything is waited on.
            // `running = false` only asks the pump to notice.
            runCatching { track?.flush() }

            worker?.join(1_000)
            worker = null
        }

        private fun pump(
            codec: MediaCodec,
            output: AudioTrack,
            sampleRate: Int,
            channels: Int,
        ) {
            val info = MediaCodec.BufferInfo()
            var queuedEndOfStream = false
            var framesPlayed = 0L
            var lastPostedMs = -1000L
            var started = false
            // The one access unit that has been taken off the queue and not yet
            // handed to the codec. Holding it here keeps the stream in order;
            // see the comment at its only assignment.
            var pending: ByteArray? = null

            while (running) {
                if (!queuedEndOfStream) {
                    // `pending` and not `queue.offer(unit)`. An access unit
                    // that finds no free input buffer has to wait — and putting
                    // it back on the queue would put it at the tail, behind
                    // units that come after it in the recording.
                    val unit = pending ?: queue.poll(20, TimeUnit.MILLISECONDS)
                    pending = null
                    if (unit != null) {
                        val index = codec.dequeueInputBuffer(10_000)
                        if (index >= 0) {
                            val buffer = codec.getInputBuffer(index)
                            if (buffer != null) {
                                buffer.clear()
                                buffer.put(unit)
                                codec.queueInputBuffer(
                                    index,
                                    0,
                                    unit.size,
                                    framesPlayed * 1_000_000L / sampleRate,
                                    0,
                                )
                            }
                        } else {
                            pending = unit
                        }
                    } else if (draining) {
                        val index = codec.dequeueInputBuffer(10_000)
                        if (index >= 0) {
                            codec.queueInputBuffer(
                                index,
                                0,
                                0,
                                0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            queuedEndOfStream = true
                        }
                    }
                }

                val index = codec.dequeueOutputBuffer(info, 10_000)
                if (index >= 0) {
                    val buffer = codec.getOutputBuffer(index)
                    if (buffer != null && info.size > 0) {
                        val pcm = ByteArray(info.size)
                        buffer.position(info.offset)
                        buffer.get(pcm, 0, info.size)
                        output.write(pcm, 0, pcm.size)
                        // The buffer has something in it now, so the track can
                        // begin without underrunning. `play()` is idempotent
                        // enough to guard with a flag rather than a state
                        // query, which would cost a call per buffer.
                        if (!started) {
                            started = true
                            runCatching { output.play() }
                        }
                        framesPlayed += pcm.size / (2 * channels)

                        // The position comes from the frames the track has
                        // actually played out, not from the frames written to
                        // it.
                        val head = output.playbackHeadPosition.toLong() and
                            0xFFFFFFFFL

                        // Throttled to ~10 Hz. The decoder emits ≈ 43 buffers a
                        // second and every post is a main-thread hop plus a
                        // Flutter rebuild; a slider cannot show more than the
                        // display refreshes anyway, and the cost lands on the
                        // same thread that draws it.
                        val ms = head * 1000L / sampleRate
                        if (ms - lastPostedMs >= 100L) {
                            lastPostedMs = ms
                            main.post {
                                sink?.success(
                                    mapOf(
                                        "kind" to "position",
                                        "ms" to ms,
                                        "session" to id,
                                    ),
                                )
                            }
                        }
                    }
                    val ended =
                        info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    codec.releaseOutputBuffer(index, false)
                    if (ended) {
                        // Wait for the track to finish what it holds.
                        val target = framesPlayed
                        var guard = 0
                        while (running &&
                            guard++ < 200 &&
                            (output.playbackHeadPosition.toLong() and
                                0xFFFFFFFFL) < target
                        ) {
                            Thread.sleep(10)
                        }

                        // One last position, after the drain. Positions are
                        // posted only from the buffer loop above, and the drain
                        // is the one stretch where audio is still being heard
                        // while no buffer is being processed.
                        val finalMs = (
                            output.playbackHeadPosition.toLong() and 0xFFFFFFFFL
                            ) * 1000L / sampleRate
                        main.post {
                            sink?.success(
                                mapOf(
                                    "kind" to "position",
                                    "ms" to finalMs,
                                    "session" to id,
                                ),
                            )
                        }
                        return
                    }
                }
            }
        }
    }

    /** ISO/IEC 14496-3 Table 1.16; 0 marks the reserved indices. */
    private val SAMPLE_RATES = intArrayOf(
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
        16000, 12000, 11025, 8000, 7350, 0, 0, 0,
    )
}
