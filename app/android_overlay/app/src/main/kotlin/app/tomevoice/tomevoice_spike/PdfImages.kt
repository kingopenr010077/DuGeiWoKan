package app.tomevoice.tomevoice_spike

import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.PointF
import com.tom_roush.pdfbox.contentstream.PDFGraphicsStreamEngine
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImage
import java.io.File
import java.io.FileOutputStream

/**
 * The pictures a PDF's pages carry, and where each sits on its page.
 *
 * A page's words are put among its pictures by the Dart side, which needs the
 * picture's place on the page in the same top-down points as its lines
 * (PdfText.kt). PdfBox's content stream engine walks the drawing instructions
 * and says, for every picture drawn, the unit square it was drawn into: the
 * page's own transform (rotation, crop) is already in the matrix, so the box
 * only has to be turned the right way up.
 *
 * Decoration is left out: a logo repeated on page after page at the same
 * place, a hairline rule, a background wash, a stencil mask. What is kept is
 * written as JPEG (PNG when it has transparency), no wider than [MAX_SIDE].
 */
object PdfImages {
    /** The widest a kept picture is stored, in pixels. */
    private const val MAX_SIDE = 2000

    /** The most pictures one book keeps, so a photo album cannot fill the phone. */
    private const val MAX_IMAGES = 400

    /** JPEG quality: legible photographs at a size a phone can keep. */
    private const val QUALITY = 82

    private class Hit(
        val page: Int,
        val x: Float,
        val y: Float,
        val w: Float,
        val h: Float,
        val image: PDImage,
    )

    /**
     * Writes the pictures of [doc] into [dir] and returns them as maps of
     * page, x, y, w, h (top-down points), file (the name written), px, py (the
     * stored picture's size in pixels). [progress] is told each page done.
     */
    fun extract(doc: PDDocument, dir: File, progress: (Int, Int) -> Unit): List<Map<String, Any?>> {
        dir.mkdirs()
        val total = doc.numberOfPages
        val pages = ArrayList<List<Hit>>(total)
        for (i in 0 until total) {
            val page = doc.getPage(i)
            val walker = Walker(i, page)
            try {
                walker.processPage(page)
            } catch (_: Throwable) {
                // A broken content stream loses its pictures, not the book.
            }
            pages.add(walker.hits)
            progress(i + 1, total)
        }

        // A picture that fills the first page is the book's cover: a scanned
        // jacket, or the cover drawn whole. The near-whole-page rule below
        // would take it for a background and drop it, which left the book
        // without a face in the library.
        val cover = pages.firstOrNull()?.let { hits ->
            val page = doc.getPage(0)
            val box = page.cropBox
            val rotated = ((page.rotation % 360) + 360) % 360 == 90 ||
                ((page.rotation % 360) + 360) % 360 == 270
            val pw = if (rotated) box.height else box.width
            val ph = if (rotated) box.width else box.height
            if (pw <= 0 || ph <= 0) null
            else hits
                .filter { it.w >= 24 && it.h >= 24 && it.w * it.h >= pw * ph * 0.5f }
                .maxByOrNull { it.w * it.h }
        }
        fun isCover(h: Hit): Boolean =
            cover != null && h.page == cover.page && h.x == cover.x &&
                h.y == cover.y && h.w == cover.w && h.h == cover.h

        // A box that repeats on page after page, at the same place, is a
        // header's logo or a frame, not a picture to keep.
        val places = HashMap<String, MutableSet<Int>>()
        for (hits in pages) {
            for (h in hits) places.getOrPut(key(h)) { HashSet() }.add(h.page)
        }
        val repeatsOn = maxOf(3, (total * 35) / 100)

        val kept = ArrayList<Hit>()
        for (hits in pages) {
            val used = HashSet<String>()
            for (h in hits) {
                val page = doc.getPage(h.page)
                val box = page.cropBox
                val rotated = ((page.rotation % 360) + 360) % 360 == 90 ||
                    ((page.rotation % 360) + 360) % 360 == 270
                val pw = if (rotated) box.height else box.width
                val ph = if (rotated) box.width else box.height
                if (pw <= 0 || ph <= 0) continue
                val area = h.w * h.h
                val pageArea = pw * ph
                if (h.w < 24 || h.h < 24) continue
                if (area < pageArea * 0.008f) continue
                if (!isCover(h) && area > pageArea * 0.9f) continue
                if (area < pageArea * 0.2f && (h.y < ph * 0.045f || h.y + h.h > ph * 0.955f)) continue
                val k = key(h)
                if (!used.add(k)) continue
                if ((places[k]?.size ?: 0) >= repeatsOn) continue
                if (h.image.isStencil) continue
                kept.add(h)
                if (kept.size >= MAX_IMAGES) break
            }
            if (kept.size >= MAX_IMAGES) break
        }

        kept.sortWith(compareBy({ it.page }, { it.y }, { it.x }))
        val out = ArrayList<Map<String, Any?>>(kept.size)
        var n = 0
        for (h in kept) {
            val bitmap = try {
                h.image.image
            } catch (_: Throwable) {
                null
            } ?: continue
            val scaled = shrink(bitmap)
            if (scaled !== bitmap) bitmap.recycle()
            val alpha = scaled.hasAlpha()
            n++
            val name = if (alpha) "$n.png" else "$n.jpg"
            val file = File(dir, name)
            val ok = try {
                FileOutputStream(file).use { stream ->
                    scaled.compress(
                        if (alpha) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG,
                        if (alpha) 100 else QUALITY,
                        stream
                    )
                }
            } catch (_: Throwable) {
                false
            }
            if (!ok || file.length() < 512) {
                file.delete()
                scaled.recycle()
                n--
                continue
            }
            val px = scaled.width
            val py = scaled.height
            scaled.recycle()
            out.add(
                mapOf(
                    "page" to h.page,
                    "x" to Math.round(h.x),
                    "y" to Math.round(h.y),
                    "w" to Math.round(h.w),
                    "h" to Math.round(h.h),
                    "file" to name,
                    "px" to px,
                    "py" to py,
                    "cover" to isCover(h)
                )
            )
        }
        return out
    }

    /** [h]'s place, rounded: the same logo on many pages shares it. */
    private fun key(h: Hit): String {
        val step = 4f
        fun r(v: Float) = Math.round(v / step)
        return "${r(h.x)}:${r(h.y)}:${r(h.w)}:${r(h.h)}"
    }

    /** [bitmap] no wider or taller than [MAX_SIDE]. */
    private fun shrink(bitmap: Bitmap): Bitmap {
        val long = maxOf(bitmap.width, bitmap.height)
        if (long <= MAX_SIDE) return bitmap
        val scale = MAX_SIDE.toFloat() / long
        val w = (bitmap.width * scale).toInt().coerceAtLeast(1)
        val h = (bitmap.height * scale).toInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, w, h, true)
    }

    /**
     * Walks one page's content stream, noting where each picture was drawn.
     * The matrix is the page's, rotation and crop included, so a box only
     * needs turning the right way up ([toTop]).
     */
    private class Walker(private val pageNo: Int, private val page: PDPage) : PDFGraphicsStreamEngine(page) {
        val hits = ArrayList<Hit>()

        override fun drawImage(image: PDImage) {
            if (image.width <= 0 || image.height <= 0) return
            val m = graphicsState.currentTransformationMatrix
            val corners = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f)
            var minX = Float.MAX_VALUE
            var minY = Float.MAX_VALUE
            var maxX = -Float.MAX_VALUE
            var maxY = -Float.MAX_VALUE
            var i = 0
            while (i < corners.size) {
                val p = m.transformPoint(corners[i], corners[i + 1])
                val top = toTop(p.x, p.y)
                minX = minOf(minX, top.x)
                minY = minOf(minY, top.y)
                maxX = maxOf(maxX, top.x)
                maxY = maxOf(maxY, top.y)
                i += 2
            }
            val w = maxX - minX
            val h = maxY - minY
            if (w <= 0 || h <= 0) return
            hits.add(Hit(pageNo, minX, minY, w, h, image))
        }

        override fun appendRectangle(p0: PointF, p1: PointF, p2: PointF, p3: PointF) {}
        override fun clip(windingRule: Path.FillType) {}
        override fun moveTo(x: Float, y: Float) {}
        override fun lineTo(x: Float, y: Float) {}
        override fun curveTo(x1: Float, y1: Float, x2: Float, y2: Float, x3: Float, y3: Float) {}
        override fun getCurrentPoint(): PointF = PointF(0f, 0f)
        override fun closePath() {}
        override fun endPath() {}
        override fun strokePath() {}
        override fun fillPath(windingRule: Path.FillType) {}
        override fun fillAndStrokePath(windingRule: Path.FillType) {}
        override fun shadingFill(shadingName: COSName) {}

        /** [x], [y] in the page's space (origin bottom-left) as top-down points. */
        private fun toTop(x: Float, y: Float): PointF {
            val box = page.cropBox
            return when (((page.rotation % 360) + 360) % 360) {
                90 -> PointF(y - box.lowerLeftY, x - box.lowerLeftX)
                180 -> PointF(box.upperRightX - x, y - box.lowerLeftY)
                270 -> PointF(box.upperRightY - y, box.upperRightX - x)
                else -> PointF(x - box.lowerLeftX, box.upperRightY - y)
            }
        }
    }
}
