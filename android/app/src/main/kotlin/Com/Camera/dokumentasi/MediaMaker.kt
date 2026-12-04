package Com.Camera.dokumentasi

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.media.ExifInterface
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlin.concurrent.thread

/**
 * Pembuat slideshow (MP4) dan GIF animasi dari foto, lengkap dengan efek transisi dan zoom (Ken Burns).
 * Semua frame digambar langsung dengan Canvas sehingga tidak perlu mengirim gambar bolak-balik ke Flutter.
 */
class MediaMaker {
    private val main = Handler(Looper.getMainLooper())

    @Volatile
    var progress: Int = -1

    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)

    private fun ok(result: MethodChannel.Result, v: Any?) = main.post { result.success(v) }
    private fun fail(result: MethodChannel.Result, msg: String?) = main.post { result.error("MAKE_FAILED", msg ?: "Gagal membuat file", null) }

    private val allTransitions = listOf("fade", "slideLeft", "slideRight", "slideUp", "slideDown", "zoomIn", "zoomOut", "wipe", "circle", "blinds", "flip", "spin")

    fun makeSlideshow(args: Map<*, *>, result: MethodChannel.Result) {
        progress = 0
        thread {
            val tmpBitmaps = ArrayList<Bitmap>()
            try {
                val images = (args["images"] as List<*>).map { it as String }
                val dest = args["dest"] as String
                val format = args["format"] as? String ?: "mp4"
                val w = (args["width"] as Number).toInt()
                val h = (args["height"] as Number).toInt()
                val fps = (args["fps"] as? Number)?.toInt() ?: 30
                val slideSec = (args["slideSec"] as? Number)?.toDouble() ?: 3.0
                val transSec = ((args["transSec"] as? Number)?.toDouble() ?: 0.8).coerceAtMost(slideSec * 0.8)
                val transition = args["transition"] as? String ?: "fade"
                val kenBurns = args["kenBurns"] as? Boolean ?: true
                val cover = (args["fit"] as? String ?: "cover") == "cover"
                val bg = (args["bg"] as? Number)?.toInt() ?: 0xFF000000.toInt()
                if (images.isEmpty()) throw IllegalArgumentException("Belum ada foto")

                val slides = images.map { prepare(it, w, h, cover, bg).also { b -> tmpBitmaps.add(b) } }
                val n = slides.size
                val rnd = java.util.Random(7)
                val trans = List(n) { if (transition == "random") allTransitions[rnd.nextInt(allTransitions.size)] else transition }
                val total = n * slideSec
                val frames = Math.max(1, Math.round(total * fps).toInt())

                val render: (Canvas, Int) -> Unit = { canvas, f ->
                    renderFrame(canvas, slides, f.toDouble() / fps, slideSec, transSec, trans, kenBurns, w, h)
                }
                if (format == "gif") {
                    val gif = GifWriter(w, h, Math.round(100.0 / fps).toInt())
                    val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    val cv = Canvas(bmp)
                    for (f in 0 until frames) {
                        render(cv, f)
                        val px = IntArray(w * h)
                        bmp.getPixels(px, 0, w, 0, 0, w, h)
                        gif.addFrame(px)
                        progress = f * 90 / frames
                    }
                    bmp.recycle()
                    FileOutputStream(File(dest)).use { it.write(gif.finish()) }
                } else {
                    encodeMp4(frames, w, h, fps, dest, render)
                }
                progress = 100
                ok(result, dest)
            } catch (e: Throwable) {
                fail(result, e.message)
            } finally {
                for (b in tmpBitmaps) b.recycle()
                progress = -1
            }
        }
    }

    /** GIF dari potongan video: ambil frame pada interval tetap lalu susun menjadi GIF. */
    fun videoToGif(args: Map<*, *>, result: MethodChannel.Result) {
        progress = 0
        thread {
            val mmr = MediaMetadataRetriever()
            try {
                val path = args["path"] as String
                val dest = args["dest"] as String
                val startMs = (args["startMs"] as Number).toLong()
                val durMs = (args["durationMs"] as Number).toLong().coerceIn(500, 15000)
                val fps = ((args["fps"] as? Number)?.toInt() ?: 10).coerceIn(4, 15)
                val outW = ((args["width"] as? Number)?.toInt() ?: 360).coerceIn(120, 640)
                mmr.setDataSource(path)
                var vw = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toInt() ?: outW
                var vh = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toInt() ?: outW
                val rot = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toInt() ?: 0
                if (rot == 90 || rot == 270) {
                    val t = vw
                    vw = vh
                    vh = t
                }
                val w = outW / 2 * 2
                val h = Math.max(2, Math.round(w.toDouble() * vh / vw).toInt() / 2 * 2)
                val frames = Math.max(2, (durMs * fps / 1000).toInt())
                val gif = GifWriter(w, h, Math.round(100.0 / fps).toInt())
                for (i in 0 until frames) {
                    val tUs = (startMs + i * 1000L / fps) * 1000L
                    val frame = mmr.getFrameAtTime(tUs, MediaMetadataRetriever.OPTION_CLOSEST)
                    if (frame != null) {
                        val sc = Bitmap.createScaledBitmap(frame, w, h, true)
                        val px = IntArray(w * h)
                        sc.getPixels(px, 0, w, 0, 0, w, h)
                        gif.addFrame(px)
                        if (sc !== frame) sc.recycle()
                        frame.recycle()
                    }
                    progress = i * 90 / frames
                }
                FileOutputStream(File(dest)).use { it.write(gif.finish()) }
                progress = 100
                ok(result, dest)
            } catch (e: Throwable) {
                fail(result, e.message)
            } finally {
                mmr.release()
                progress = -1
            }
        }
    }

    // ───────────── Persiapan gambar ─────────────

    private fun prepare(path: String, w: Int, h: Int, cover: Boolean, bg: Int): Bitmap {
        val src = decodeOriented(path, Math.max(w, h) * 2) ?: throw IllegalStateException("Foto tidak dapat dibaca: ${File(path).name}")
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        c.drawColor(bg)
        val s = if (cover) Math.max(w.toFloat() / src.width, h.toFloat() / src.height) else Math.min(w.toFloat() / src.width, h.toFloat() / src.height)
        val dw = src.width * s
        val dh = src.height * s
        val l = (w - dw) / 2f
        val t = (h - dh) / 2f
        c.drawBitmap(src, null, RectF(l, t, l + dw, t + dh), paint)
        src.recycle()
        return out
    }

    private fun decodeOriented(path: String, maxSide: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0) return null
        var sample = 1
        while (Math.max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bmp = BitmapFactory.decodeFile(path, opts) ?: return null
        val rotation = try {
            when (ExifInterface(path).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Throwable) {
            0f
        }
        if (rotation != 0f) {
            val m = Matrix().apply { postRotate(rotation) }
            val r = Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, m, true)
            if (r !== bmp) bmp.recycle()
            bmp = r
        }
        return bmp
    }

    // ───────────── Menggambar frame ─────────────

    private fun drawKb(c: Canvas, bmp: Bitmap, p: Float, alpha: Int, idx: Int, kb: Boolean, w: Int, h: Int) {
        val z = if (!kb) 1f else if (idx % 2 == 0) 1f + 0.12f * p else 1.12f - 0.12f * p
        c.save()
        c.scale(z, z, w / 2f, h / 2f)
        paint.alpha = alpha.coerceIn(0, 255)
        c.drawBitmap(bmp, 0f, 0f, paint)
        c.restore()
        paint.alpha = 255
    }

    private fun renderFrame(c: Canvas, slides: List<Bitmap>, t: Double, step: Double, trans: Double, ids: List<String>, kb: Boolean, w: Int, h: Int) {
        val n = slides.size
        val i = Math.min(n - 1, Math.floor(t / step).toInt())
        val local = t - i * step
        c.drawColor(0xFF000000.toInt())
        val pa = (local / step).toFloat().coerceIn(0f, 1f)
        if (i < n - 1 && trans > 0.0 && local > step - trans) {
            val p = ((local - (step - trans)) / trans).toFloat().coerceIn(0f, 1f)
            drawTransition(c, ids[i], slides[i], pa, i, slides[i + 1], 0f, i + 1, p, kb, w, h)
        } else {
            drawKb(c, slides[i], pa, 255, i, kb, w, h)
        }
    }

    private fun drawTransition(c: Canvas, id: String, a: Bitmap, pa: Float, ia: Int, b: Bitmap, pb: Float, ib: Int, p: Float, kb: Boolean, w: Int, h: Int) {
        val wf = w.toFloat()
        val hf = h.toFloat()
        fun da(alpha: Int = 255) = drawKb(c, a, pa, alpha, ia, kb, w, h)
        fun db(alpha: Int = 255) = drawKb(c, b, pb, alpha, ib, kb, w, h)
        when (id) {
            "slideLeft", "slideRight", "slideUp", "slideDown" -> {
                val horiz = id == "slideLeft" || id == "slideRight"
                val sign = if (id == "slideLeft" || id == "slideUp") 1f else -1f
                c.save()
                if (horiz) c.translate(-sign * p * wf, 0f) else c.translate(0f, -sign * p * hf)
                da()
                c.restore()
                c.save()
                if (horiz) c.translate(sign * (1f - p) * wf, 0f) else c.translate(0f, sign * (1f - p) * hf)
                db()
                c.restore()
            }
            "zoomIn" -> {
                c.save(); c.scale(1f + 0.35f * p, 1f + 0.35f * p, wf / 2, hf / 2); da(((1f - p) * 255).toInt()); c.restore()
                c.save(); c.scale(0.65f + 0.35f * p, 0.65f + 0.35f * p, wf / 2, hf / 2); db((p * 255).toInt()); c.restore()
            }
            "zoomOut" -> {
                c.save(); c.scale(1f - 0.3f * p, 1f - 0.3f * p, wf / 2, hf / 2); da(((1f - p) * 255).toInt()); c.restore()
                c.save(); c.scale(1.3f - 0.3f * p, 1.3f - 0.3f * p, wf / 2, hf / 2); db((p * 255).toInt()); c.restore()
            }
            "wipe" -> {
                da()
                c.save(); c.clipRect(0f, 0f, p * wf, hf); db(); c.restore()
            }
            "circle" -> {
                da()
                val path = Path().apply { addCircle(wf / 2, hf / 2, p * Math.hypot(wf.toDouble(), hf.toDouble()).toFloat() / 2f, Path.Direction.CW) }
                c.save(); c.clipPath(path); db(); c.restore()
            }
            "blinds" -> {
                da()
                val stripes = 8
                val sw = wf / stripes
                for (k in 0 until stripes) {
                    c.save(); c.clipRect(k * sw, 0f, k * sw + sw * p, hf); db(); c.restore()
                }
            }
            "flip" -> {
                if (p < 0.5f) {
                    c.save(); c.scale(Math.max(0.02f, 1f - 2f * p), 1f, wf / 2, hf / 2); da(); c.restore()
                } else {
                    c.save(); c.scale(Math.max(0.02f, 2f * p - 1f), 1f, wf / 2, hf / 2); db(); c.restore()
                }
            }
            "spin" -> {
                da(((1f - p) * 255).toInt())
                c.save(); c.rotate((1f - p) * -90f, wf / 2, hf / 2); c.scale(0.4f + 0.6f * p, 0.4f + 0.6f * p, wf / 2, hf / 2); db((p * 255).toInt()); c.restore()
            }
            else -> { // fade
                da()
                db((p * 255).toInt())
            }
        }
    }

    // ───────────── MP4 ─────────────

    private class MuxState(val fps: Int) {
        var track = -1
        var started = false
        var frameIndex = 0L
    }

    private fun encodeMp4(frames: Int, w: Int, h: Int, fps: Int, dest: String, render: (Canvas, Int) -> Unit) {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, Math.max(1_000_000, (w.toLong() * h * fps * 0.14).toInt()))
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        codec.start()
        val muxer = MediaMuxer(dest, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val state = MuxState(fps)
        try {
            for (f in 0 until frames) {
                val canvas = surface.lockCanvas(null)
                try {
                    render(canvas, f)
                } finally {
                    surface.unlockCanvasAndPost(canvas)
                }
                drain(codec, muxer, state, false)
                progress = f * 98 / frames
            }
            drain(codec, muxer, state, true)
        } finally {
            try {
                codec.stop()
            } catch (_: Throwable) {
            }
            codec.release()
            surface.release()
            try {
                if (state.started) muxer.stop()
            } catch (_: Throwable) {
            }
            muxer.release()
        }
    }

    private fun drain(codec: MediaCodec, muxer: MediaMuxer, st: MuxState, eos: Boolean) {
        if (eos) codec.signalEndOfInputStream()
        val info = MediaCodec.BufferInfo()
        var waits = 0
        while (true) {
            val idx = codec.dequeueOutputBuffer(info, 10_000)
            if (idx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                if (!eos) return
                if (++waits > 600) return
            } else if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                st.track = muxer.addTrack(codec.outputFormat)
                muxer.start()
                st.started = true
            } else if (idx >= 0) {
                val buf = codec.getOutputBuffer(idx)
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                if (buf != null && info.size > 0 && st.started) {
                    // Frame digambar lewat Canvas: beri stempel waktu sesuai nomor frame agar durasi tepat.
                    info.presentationTimeUs = st.frameIndex * 1_000_000L / st.fps
                    st.frameIndex++
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    muxer.writeSampleData(st.track, buf, info)
                }
                codec.releaseOutputBuffer(idx, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            }
        }
    }
}
