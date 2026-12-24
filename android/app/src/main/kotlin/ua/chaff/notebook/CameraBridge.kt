package ua.chaff.notebook

import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceRequest
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/** One frame into memory, encoded here, and no file at any point. */
object CameraBridge {
    private const val CHANNEL = "ua.chaff.notebook/camera"

    /** How long a stop or a close waits for a capture already under way. */
    private const val CAPTURE_HOLD_MS = 10_000L

    private var provider: ProcessCameraProvider? = null
    private var capture: ImageCapture? = null
    private var texture: TextureRegistry.SurfaceTextureEntry? = null
    private var front = false

    /**
     * How many closes the screen has asked for — the epoch an `open` is valid
     * in.
     */
    private var closes = 0

    /**
     * CameraX's lifecycle is the activity's, except that a stop waits for a
     * capture already under way.
     */
    private class CaptureLifecycle(private val activity: LifecycleOwner) :
        LifecycleOwner {
        private val registry = LifecycleRegistry(this)
        private val main = Handler(Looper.getMainLooper())
        private var pending = 0
        private var held = false
        private val giveUp = Runnable { release() }

        /** What to run once nothing is pending — the deferred `close`. */
        var afterLast: (() -> Unit)? = null

        override val lifecycle: Lifecycle
            get() = registry

        init {
            registry.currentState = activity.lifecycle.currentState
            activity.lifecycle.addObserver(
                LifecycleEventObserver { _, _ -> follow() },
            )
        }

        private fun follow() {
            val target = activity.lifecycle.currentState
            if (pending > 0 && !target.isAtLeast(Lifecycle.State.STARTED) &&
                target != Lifecycle.State.DESTROYED
            ) {
                // Stay started; the camera stays open for the frame.
                if (!held) {
                    held = true
                    if (registry.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                        registry.currentState = Lifecycle.State.STARTED
                    }
                    main.postDelayed(giveUp, CAPTURE_HOLD_MS)
                }
                return
            }
            if (held) {
                held = false
                main.removeCallbacks(giveUp)
            }
            registry.currentState = target
        }

        val holding: Boolean
            get() = pending > 0

        fun begin() {
            pending++
        }

        fun end() {
            if (pending > 0) pending--
            if (pending == 0) release()
        }

        private fun release() {
            pending = 0
            held = false
            main.removeCallbacks(giveUp)
            afterLast?.also { afterLast = null }?.invoke()
            registry.currentState = activity.lifecycle.currentState
        }
    }

    fun register(engine: FlutterEngine, owner: LifecycleOwner) {
        val messenger = engine.dartExecutor.binaryMessenger
        val textures = engine.renderer
        val context = (owner as android.content.Context).applicationContext
        val lifecycle = CaptureLifecycle(owner)

        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> open(context, owner, lifecycle, textures, result)
                "flip" -> {
                    front = !front
                    open(context, owner, lifecycle, textures, result)
                }
                "capture" -> capture(context, lifecycle, result)
                "displayRotation" ->
                    result.success(displayRotationDegrees(owner))
                "close" -> {
                    // Every pending open is void from here, deferred close or
                    // not: the screen asking is gone.
                    closes++
                    // A close with a frame under way is deferred, not refused:
                    // the screen is gone either way, and the camera is released
                    // the moment the frame is in — or at [CAPTURE_HOLD_MS],
                    // whichever is first.
                    if (lifecycle.holding) {
                        lifecycle.afterLast = { close() }
                    } else {
                        close()
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Binds preview and capture, and hands Flutter a texture to draw and the
     * shape to draw it in.
     */
    private fun open(
        context: android.content.Context,
        owner: LifecycleOwner,
        lifecycle: CaptureLifecycle,
        textures: TextureRegistry,
        result: MethodChannel.Result,
    ) {
        val epoch = closes
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener(
            {
                if (epoch != closes) {
                    // Closed while the provider was coming: bind nothing,
                    // create nothing, and answer as every failure answers.
                    result.success(null)
                    return@addListener
                }
                try {
                    // A new binding supersedes a deferred close.
                    lifecycle.afterLast = null
                    close()
                    val cameras = future.get()
                    provider = cameras

                    val entry = textures.createSurfaceTexture()
                    texture = entry

                    val preview = Preview.Builder().build()
                    preview.setSurfaceProvider { request: SurfaceRequest ->
                        val size = request.resolution
                        val surfaceTexture = entry.surfaceTexture()
                        surfaceTexture.setDefaultBufferSize(size.width, size.height)
                        request.provideSurface(
                            android.view.Surface(surfaceTexture),
                            ContextCompat.getMainExecutor(context),
                        ) { }
                    }

                    // The buffer format is the decision. Without this line the
                    // callback returns a JFIF container and the metadata
                    // argument above collapses.
                    val shot = ImageCapture.Builder()
                        .setBufferFormat(ImageFormat.YUV_420_888)
                        .setCaptureMode(ImageCapture.CAPTURE_MODE_MAXIMIZE_QUALITY)
                        .build()
                    capture = shot

                    cameras.unbindAll()
                    cameras.bindToLifecycle(
                        lifecycle,
                        if (front) CameraSelector.DEFAULT_FRONT_CAMERA
                        else CameraSelector.DEFAULT_BACK_CAMERA,
                        preview,
                        shot,
                    )
                    val info = preview.resolutionInfo
                    result.success(
                        mapOf(
                            "texture" to entry.id(),
                            "width" to info?.resolution?.width,
                            "height" to info?.resolution?.height,
                            "rotation" to info?.rotationDegrees,
                            "displayRotation" to displayRotationDegrees(owner),
                        ),
                    )
                } catch (_: Throwable) {
                    close()
                    result.success(null)
                }
            },
            ContextCompat.getMainExecutor(context),
        )
    }

    private fun capture(
        context: android.content.Context,
        lifecycle: CaptureLifecycle,
        result: MethodChannel.Result,
    ) {
        val shot = capture
        if (shot == null) {
            result.success(null)
            return
        }
        // Counted before the request, so a stop arriving in the same looper
        // turn already sees it.
        lifecycle.begin()
        shot.takePicture(
            ContextCompat.getMainExecutor(context),
            object : ImageCapture.OnImageCapturedCallback() {
                override fun onCaptureSuccess(image: ImageProxy) {
                    try {
                        val rotation = image.imageInfo.rotationDegrees
                        val nv21 = toNv21(image)
                        val rotated = rotateNv21(
                            nv21,
                            image.width,
                            image.height,
                            rotation,
                        )
                        val width =
                            if (rotation % 180 == 0) image.width else image.height
                        val height =
                            if (rotation % 180 == 0) image.height else image.width

                        val out = ByteArrayOutputStream()
                        YuvImage(rotated, ImageFormat.NV21, width, height, null)
                            .compressToJpeg(Rect(0, 0, width, height), 92, out)
                        val jpeg = out.toByteArray()
                        // The intermediates are large; drop them promptly. This
                        // narrows the window and does not close it — the JVM
                        // heap is no more scrubbable than the Dart one.
                        java.util.Arrays.fill(nv21, 0)
                        java.util.Arrays.fill(rotated, 0)
                        out.reset()

                        result.success(
                            mapOf(
                                "jpeg" to jpeg,
                                "width" to width,
                                "height" to height,
                            ),
                        )
                    } catch (_: Throwable) {
                        result.success(null)
                    } finally {
                        image.close()
                        lifecycle.end()
                    }
                }

                override fun onError(exception: ImageCaptureException) {
                    // No cause travels.
                    result.success(null)
                    lifecycle.end()
                }
            },
        )
    }

    private fun close() {
        runCatching { provider?.unbindAll() }
        runCatching { texture?.release() }
        provider = null
        capture = null
        texture = null
    }

    /**
     * The display's current rotation in degrees — the turn the picture still
     * owes after the camera's own compensation.
     */
    private fun displayRotationDegrees(owner: LifecycleOwner): Int {
        val rotation = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
            (owner as android.app.Activity).display?.rotation
        } else {
            @Suppress("DEPRECATION")
            (owner as android.app.Activity).windowManager.defaultDisplay?.rotation
        } ?: android.view.Surface.ROTATION_0
        return rotation * 90
    }

    /** `YUV_420_888` planes to a single NV21 buffer. */
    private fun toNv21(image: ImageProxy): ByteArray {
        val width = image.width
        val height = image.height
        val out = ByteArray(width * height * 3 / 2)

        val y = image.planes[0]
        copyPlane(y.buffer, y.rowStride, y.pixelStride, width, height, out, 0)

        // NV21 is V then U, interleaved, at half resolution in both axes.
        val u = image.planes[1]
        val v = image.planes[2]
        val uBuffer = u.buffer
        val vBuffer = v.buffer
        val uRowStride = u.rowStride
        val vRowStride = v.rowStride
        val uPixelStride = u.pixelStride
        val vPixelStride = v.pixelStride
        var offset = width * height
        val chromaHeight = height / 2
        val chromaWidth = width / 2
        if (chromaWidth == 0) return out
        val uSpan = (chromaWidth - 1) * uPixelStride + 1
        val vSpan = (chromaWidth - 1) * vPixelStride + 1
        val uRow = ByteArray(uSpan)
        val vRow = ByteArray(vSpan)
        for (row in 0 until chromaHeight) {
            readRow(uBuffer, row * uRowStride, uRow, uSpan)
            readRow(vBuffer, row * vRowStride, vRow, vSpan)
            var ui = 0
            var vi = 0
            for (col in 0 until chromaWidth) {
                out[offset++] = vRow[vi]
                out[offset++] = uRow[ui]
                vi += vPixelStride
                ui += uPixelStride
            }
        }
        return out
    }

    /**
     * [length] bytes of [buffer] from absolute [at] into [into], in one bulk
     * read, leaving the buffer's own position where it was.
     */
    private fun readRow(buffer: ByteBuffer, at: Int, into: ByteArray, length: Int) {
        val view = buffer.duplicate()
        view.position(at)
        view.get(into, 0, length)
    }

    private fun copyPlane(
        buffer: ByteBuffer,
        rowStride: Int,
        pixelStride: Int,
        width: Int,
        height: Int,
        out: ByteArray,
        start: Int,
    ) {
        var offset = start
        if (pixelStride == 1) {
            // The common case: each row is contiguous, so it is one bulk read.
            for (row in 0 until height) {
                val view = buffer.duplicate()
                view.position(row * rowStride)
                view.get(out, offset, width)
                offset += width
            }
            return
        }
        val span = (width - 1) * pixelStride + 1
        val scratch = ByteArray(span)
        for (row in 0 until height) {
            readRow(buffer, row * rowStride, scratch, span)
            var i = 0
            for (col in 0 until width) {
                out[offset++] = scratch[i]
                i += pixelStride
            }
        }
    }

    /** Rotates NV21 by 0/90/180/270 degrees clockwise. */
    private fun rotateNv21(
        input: ByteArray,
        width: Int,
        height: Int,
        degrees: Int,
    ): ByteArray {
        if (degrees % 360 == 0) return input
        val out = ByteArray(input.size)
        val frameSize = width * height

        for (row in 0 until height) {
            for (col in 0 until width) {
                val target = when (degrees % 360) {
                    90 -> col * height + (height - 1 - row)
                    180 -> (height - 1 - row) * width + (width - 1 - col)
                    else -> (width - 1 - col) * height + row
                }
                out[target] = input[row * width + col]
            }
        }

        val chromaWidth = width / 2
        val chromaHeight = height / 2
        for (row in 0 until chromaHeight) {
            for (col in 0 until chromaWidth) {
                val source = frameSize + row * width + col * 2
                val target = when (degrees % 360) {
                    90 -> frameSize + col * height + (chromaHeight - 1 - row) * 2
                    180 ->
                        frameSize +
                            (chromaHeight - 1 - row) * width +
                            (chromaWidth - 1 - col) * 2
                    else ->
                        frameSize + (chromaWidth - 1 - col) * height + row * 2
                }
                out[target] = input[source]
                out[target + 1] = input[source + 1]
            }
        }
        return out
    }
}
