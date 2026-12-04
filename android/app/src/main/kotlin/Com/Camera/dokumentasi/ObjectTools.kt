package Com.Camera.dokumentasi

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.Segmentation
import com.google.mlkit.vision.segmentation.selfie.SelfieSegmenterOptions
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentation
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenterOptions
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlin.concurrent.thread

/**
 * Alat hapus objek & hapus latar:
 *  - segment : pindai objek (ML Kit Subject Segmentation, cadangan Selfie Segmentation)
 *  - wand    : seleksi berdasarkan warna (tongkat ajaib)
 *  - inpaint : hapus objek dan isi dengan tekstur latar asli (PatchMatch, tanpa blur)
 */
class ObjectTools {
    private val main = Handler(Looper.getMainLooper())

    @Volatile
    var progress: Int = -1

    private var wandKey: String? = null
    private var wandPix: IntArray? = null
    private var wandW = 0
    private var wandH = 0

    private fun ok(result: MethodChannel.Result, value: Any?) = main.post { result.success(value) }
    private fun fail(result: MethodChannel.Result, code: String, msg: String?) = main.post { result.error(code, msg ?: code, null) }

    private fun loadScaled(path: String, maxSide: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bmp = BitmapFactory.decodeFile(path, opts) ?: return null
        val long = maxOf(bmp.width, bmp.height)
        if (long > maxSide) {
            val k = maxSide.toFloat() / long
            bmp = Bitmap.createScaledBitmap(bmp, maxOf(1, (bmp.width * k).toInt()), maxOf(1, (bmp.height * k).toInt()), true)
        }
        return bmp
    }

    // ───────────── Pindai objek ─────────────

    fun segment(path: String, maxSide: Int, result: MethodChannel.Result) {
        val bmp = loadScaled(path, maxSide)
        if (bmp == null) {
            fail(result, "DECODE", "Foto tidak dapat dibaca")
            return
        }
        val w = bmp.width
        val h = bmp.height
        val image = InputImage.fromBitmap(bmp, 0)
        try {
            val options = SubjectSegmenterOptions.Builder()
                .enableForegroundConfidenceMask()
                .enableMultipleSubjects(SubjectSegmenterOptions.SubjectResultOptions.Builder().enableConfidenceMask().build())
                .build()
            val segmenter = SubjectSegmentation.getClient(options)
            segmenter.process(image)
                .addOnSuccessListener { res ->
                    thread {
                        try {
                            val fg = ByteArray(w * h)
                            val fgBuf = res.foregroundConfidenceMask
                            if (fgBuf != null) {
                                fgBuf.rewind()
                                val n = minOf(w * h, fgBuf.remaining())
                                for (i in 0 until n) fg[i] = (fgBuf.get().coerceIn(0f, 1f) * 255f).toInt().toByte()
                            }
                            val labels = ByteArray(w * h)
                            val best = FloatArray(w * h)
                            res.subjects.forEachIndexed { idx, s ->
                                val mb = s.confidenceMask
                                if (mb != null) {
                                    mb.rewind()
                                    for (yy in 0 until s.height) {
                                        for (xx in 0 until s.width) {
                                            if (!mb.hasRemaining()) break
                                            val c = mb.get()
                                            val gx = s.startX + xx
                                            val gy = s.startY + yy
                                            if (gx in 0 until w && gy in 0 until h && c > 0.5f && c > best[gy * w + gx]) {
                                                best[gy * w + gx] = c
                                                labels[gy * w + gx] = (idx + 1).coerceAtMost(255).toByte()
                                            }
                                        }
                                    }
                                }
                            }
                            ok(result, mapOf("w" to w, "h" to h, "labels" to labels, "fg" to fg, "count" to res.subjects.size, "source" to "subject"))
                        } catch (e: Throwable) {
                            fail(result, "SEGMENT", e.message)
                        }
                    }
                }
                .addOnFailureListener { selfieFallback(image, w, h, result) }
        } catch (e: Throwable) {
            selfieFallback(image, w, h, result)
        }
    }

    /** Cadangan: siluet orang (model ikut terpasang, tidak perlu unduhan). */
    private fun selfieFallback(image: InputImage, w: Int, h: Int, result: MethodChannel.Result) {
        try {
            val options = SelfieSegmenterOptions.Builder()
                .setDetectorMode(SelfieSegmenterOptions.SINGLE_IMAGE_MODE)
                .build()
            val segmenter = Segmentation.getClient(options)
            segmenter.process(image)
                .addOnSuccessListener { mask ->
                    thread {
                        try {
                            val mw = mask.width
                            val mh = mask.height
                            val buf = mask.buffer
                            buf.rewind()
                            val tmp = ByteArray(mw * mh)
                            for (i in 0 until mw * mh) tmp[i] = (buf.float.coerceIn(0f, 1f) * 255f).toInt().toByte()
                            val fg = if (mw == w && mh == h) tmp else ByteArray(w * h).also { o ->
                                for (y in 0 until h) {
                                    val sy = minOf(mh - 1, y * mh / h)
                                    for (x in 0 until w) o[y * w + x] = tmp[sy * mw + minOf(mw - 1, x * mw / w)]
                                }
                            }
                            val labels = Masks.labelComponents(fg, w, h, maxOf(50, w * h / 400))
                            var count = 0
                            for (b in labels) if (b.toInt() > count) count = b.toInt()
                            ok(result, mapOf("w" to w, "h" to h, "labels" to labels, "fg" to fg, "count" to count, "source" to "selfie"))
                        } catch (e: Throwable) {
                            fail(result, "SEGMENT", e.message)
                        }
                    }
                }
                .addOnFailureListener { e -> fail(result, "NO_SEGMENTER", e.message) }
        } catch (e: Throwable) {
            fail(result, "NO_SEGMENTER", e.message)
        }
    }

    // ───────────── Tongkat ajaib ─────────────

    fun wand(path: String, nx: Double, ny: Double, tol: Int, fill: Boolean, maxSide: Int, result: MethodChannel.Result) {
        thread {
            try {
                val key = "$path|$maxSide|${File(path).lastModified()}"
                if (key != wandKey || wandPix == null) {
                    val bmp = loadScaled(path, maxSide) ?: throw IllegalStateException("Foto tidak dapat dibaca")
                    val px = IntArray(bmp.width * bmp.height)
                    bmp.getPixels(px, 0, bmp.width, 0, 0, bmp.width, bmp.height)
                    wandPix = px
                    wandW = bmp.width
                    wandH = bmp.height
                    wandKey = key
                }
                val w = wandW
                val h = wandH
                val mask = Wand.grow(wandPix!!, w, h, (nx * w).toInt().coerceIn(0, w - 1), (ny * h).toInt().coerceIn(0, h - 1), tol, fill)
                ok(result, mapOf("w" to w, "h" to h, "mask" to mask))
            } catch (e: Throwable) {
                fail(result, "WAND", e.message)
            }
        }
    }

    // ───────────── Cocokkan bentuk objek di dalam lingkaran/lasso ─────────────

    fun refine(path: String, mask: ByteArray, mw: Int, mh: Int, sens: Int, maxSide: Int, result: MethodChannel.Result) {
        thread {
            try {
                val bmp = loadScaled(path, maxSide) ?: throw IllegalStateException("Foto tidak dapat dibaca")
                val w = bmp.width
                val h = bmp.height
                val px = IntArray(w * h)
                bmp.getPixels(px, 0, w, 0, 0, w, h)
                val lassoBool = Masks.resizeToBool(mask, mw, mh, w, h)
                val lasso = ByteArray(w * h)
                for (i in 0 until w * h) if (lassoBool[i]) lasso[i] = 0xFF.toByte()
                val obj = Refine.objectInLasso(px, w, h, lasso, sens)
                ok(result, mapOf("w" to w, "h" to h, "mask" to obj))
            } catch (e: Throwable) {
                fail(result, "REFINE", e.message)
            }
        }
    }

    // ───────────── Hapus latar (pemotong) ─────────────

    fun cutout(path: String, ai: ByteArray?, aw: Int, ah: Int, bg: ByteArray?, bw: Int, bh: Int, tol: Int, maxSide: Int, result: MethodChannel.Result) {
        thread {
            try {
                val bmp = loadScaled(path, maxSide) ?: throw IllegalStateException("Foto tidak dapat dibaca")
                val w = bmp.width
                val h = bmp.height
                val px = IntArray(w * h)
                bmp.getPixels(px, 0, w, 0, 0, w, h)
                val aiRes = if (ai != null) Masks.resizeBytes(ai, aw, ah, w, h) else null
                var bgRes: ByteArray? = null
                if (bg != null) {
                    val b = Masks.resizeToBool(bg, bw, bh, w, h)
                    bgRes = ByteArray(w * h)
                    for (i in 0 until w * h) if (b[i]) bgRes[i] = 0xFF.toByte()
                }
                val alpha = Matting.cutout(px, w, h, aiRes, bgRes, tol)
                ok(result, mapOf("w" to w, "h" to h, "mask" to alpha))
            } catch (e: Throwable) {
                fail(result, "CUTOUT", e.message)
            }
        }
    }

    // ───────────── Hapus objek ─────────────

    fun inpaint(path: String, mask: ByteArray, mw: Int, mh: Int, out: String, maxSide: Int, grow: Double, result: MethodChannel.Result) {
        progress = 0
        thread {
            try {
                val bmp = loadScaled(path, maxSide) ?: throw IllegalStateException("Foto tidak dapat dibaca")
                val w = bmp.width
                val h = bmp.height
                val px = IntArray(w * h)
                bmp.getPixels(px, 0, w, 0, 0, w, h)
                val sel = Masks.resizeToBool(mask, mw, mh, w, h)
                val selBytes = ByteArray(w * h)
                for (i in 0 until w * h) if (sel[i]) selBytes[i] = 0xFF.toByte()
                // perluas sedikit agar bayangan/tepi objek ikut terhapus
                val radius = maxOf(2, Math.round(minOf(w, h) * grow.toFloat()))
                val grown = Masks.dilate(selBytes, w, h, radius)
                val hole = Masks.toBool(grown)
                val filled = Inpainter.inpaint(px, w, h, hole) { p -> progress = p }
                    ?: throw IllegalStateException("Area terlalu besar atau tidak ada latar untuk dijadikan acuan")
                val outBmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                outBmp.setPixels(filled, 0, w, 0, 0, w, h)
                FileOutputStream(File(out)).use { outBmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                progress = -1
                ok(result, mapOf("path" to out, "w" to w, "h" to h))
            } catch (e: Throwable) {
                progress = -1
                fail(result, "INPAINT", e.message)
            }
        }
    }
}
