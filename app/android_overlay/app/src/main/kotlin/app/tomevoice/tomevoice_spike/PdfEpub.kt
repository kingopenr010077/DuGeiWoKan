package app.tomevoice.tomevoice_spike

import android.content.Context
import android.graphics.Bitmap
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImage
import com.tom_roush.pdfbox.pdmodel.graphics.image.PDImageXObject
import com.tom_roush.pdfbox.text.PDFTextStripper
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * A PDF with a text layer, turned into an EPUB: the text reflowed, and the
 * pictures its pages carry put among it, so the reader shows a page of
 * words and pictures rather than one flat page after another, and the voice
 * can read it while the page keeps its place.
 *
 * A scanned PDF (no text to read) is not this: the library sends that to
 * OCR, as before. A page with no text in a book that has some (a picture
 * plate) is drawn whole, so nothing is lost.
 *
 * The EPUB is written whole or not at all, with fixed timestamps: the same
 * PDF makes the same bytes, and so keeps its place in the library when it
 * is imported again.
 */
object PdfEpub {
    /** Pages to one XHTML file: chapters of a few pages, not one each. */
    private const val PAGES_PER_FILE = 8

    /** An image kept no larger than this on its longer side. */
    private const val IMAGE_EDGE = 1600

    private const val FIXED_TIME = 315532800000L // 1980-01-01, ZIP's epoch

    /** How long pictures are looked for; the words take the rest. */
    private const val IMAGE_BUDGET_MS = 120_000L

    fun convert(ctx: Context, path: String, out: String, fallbackTitle: String?): Map<String, Any?> {
        PDFBoxResourceLoader.init(ctx.applicationContext)
        val file = File(path)
        val doc = PDDocument.load(file)
        doc.use { d ->
            val pages = d.numberOfPages
            val title = d.documentInformation?.title?.trim().takeUnless { it.isNullOrEmpty() }
                ?: fallbackTitle?.trim().takeUnless { it.isNullOrEmpty() }
                ?: "PDF"
            val author = d.documentInformation?.author?.trim().orEmpty()

            // One pass of the text, a page ended by a form feed.
            val stripper = PDFTextStripper()
            stripper.lineSeparator = "\n"
            stripper.pageStart = ""
            stripper.pageEnd = "\u000C"
            val pageTexts = stripper.getText(d).split('\u000C')

            val files = LinkedHashMap<String, ByteArray>()
            val manifest = StringBuilder()
            val spine = StringBuilder()
            val toc = StringBuilder()

            var images = 0
            var fileNo = 0
            // A picture seen on a page already (a header's mark, repeated):
            // kept once, so a book of 300 pages does not carry it 300 times.
            val seen = HashSet<Int>()
            // Pictures give way to the words after a while: a long, picture
            // heavy book still becomes an EPUB, rather than keeping the
            // reader waiting on a page of photographs no one may see.
            val started = System.currentTimeMillis()
            val html = StringBuilder()
            var inFile = 0

            fun finishFile() {
                if (inFile == 0) return
                fileNo++
                val name = "text/p%04d.xhtml".format(fileNo)
                files["OEBPS/$name"] = xhtml(title, html.toString()).toByteArray(Charsets.UTF_8)
                manifest.append(
                    """    <item id="t$fileNo" href="$name" media-type="application/xhtml+xml"/>""" + "\n"
                )
                spine.append("""    <itemref idref="t$fileNo"/>""" + "\n")
                val first = (fileNo - 1) * PAGES_PER_FILE + 1
                toc.append("""      <li><a href="$name">第 $first–${first + inFile - 1} 页</a></li>""" + "\n")
                html.setLength(0)
                inFile = 0
            }

            for (p in 0 until pages) {
                val page = d.getPage(p)
                val text = pageTexts.getOrNull(p)?.trim().orEmpty()
                val pictures = if (System.currentTimeMillis() - started < IMAGE_BUDGET_MS) {
                    pageImages(page, seen)
                } else {
                    emptyList()
                }
                html.append("""<section class="page" id="p${p + 1}">""" + "\n")
                if (text.isNotEmpty()) html.append(paragraphs(text))
                for ((suffix, bytes) in pictures) {
                    images++
                    val name = "images/i%04d.%s".format(images, suffix)
                    files["OEBPS/$name"] = bytes
                    manifest.append(
                        """    <item id="i$images" href="$name" media-type="image/${if (suffix == "jpg") "jpeg" else "png"}"/>""" + "\n"
                    )
                    html.append("""<figure><img src="../$name" alt=""/></figure>""").append('\n')
                }
                if (text.isEmpty() && pictures.isEmpty()) {
                    // A page with nothing extracted (a plate, a scan in a
                    // typed book): drawn whole, so what it shows is not lost.
                    val drawn = try {
                        PdfPages.render(path, p, 1000, ctx.cacheDir)
                    } catch (e: Throwable) {
                        null
                    }
                    if (drawn != null) {
                        val bytes = try {
                            File(drawn).readBytes()
                        } catch (e: Throwable) {
                            ByteArray(0)
                        }
                        if (bytes.isNotEmpty()) {
                            images++
                            val name = "images/i%04d.jpg".format(images)
                            files["OEBPS/$name"] = bytes
                            manifest.append(
                                """    <item id="i$images" href="$name" media-type="image/jpeg"/>""" + "\n"
                            )
                            html.append("""<figure><img src="../$name" alt=""/></figure>""").append('\n')
                        }
                    }
                }
                html.append("</section>\n")
                inFile++
                if (inFile >= PAGES_PER_FILE) finishFile()
            }
            finishFile()

            val id = "urn:uuid:00000000-0000-4000-8000-%012x"
                .format(file.length() xor (pages.toLong() shl 20) xor title.hashCode().toLong())
            files["META-INF/container.xml"] = CONTAINER.toByteArray(Charsets.UTF_8)
            files["OEBPS/style.css"] = STYLE.toByteArray(Charsets.UTF_8)
            files["OEBPS/nav.xhtml"] = nav(title, toc.toString()).toByteArray(Charsets.UTF_8)
            files["OEBPS/content.opf"] = opf(title, author, id, manifest.toString(), spine.toString()).toByteArray(Charsets.UTF_8)

            writeEpub(File(out), files)
            return mapOf("path" to out, "pages" to pages, "title" to title)
        }
    }

    /** The page's own pictures, as (suffix, bytes): its resources' and
     *  those of the forms they hold (where most writers put them). */
    private fun pageImages(page: PDPage, seen: MutableSet<Int>): List<Pair<String, ByteArray>> {
        val out = ArrayList<Pair<String, ByteArray>>()
        val resources = try {
            page.resources
        } catch (e: Throwable) {
            null
        } ?: return out
        val found = ArrayList<PDImage>()
        collectImages(resources, 0, found)
        for (image in found) {
            if (out.size >= 8) break
            val bitmap = try {
                image.image
            } catch (e: Throwable) {
                null
            } ?: continue
            if (bitmap.width < 64 || bitmap.height < 64) {
                bitmap.recycle()
                continue
            }
            val scaled = shrink(bitmap)
            val suffix = image.suffix?.lowercase().let { if (it == "jpg" || it == "jpeg") "jpg" else "png" }
            val bytes = try {
                ByteArrayOutputStream().use { bout ->
                    scaled.compress(
                        if (suffix == "jpg") Bitmap.CompressFormat.JPEG else Bitmap.CompressFormat.PNG,
                        85,
                        bout,
                    )
                    bout.toByteArray()
                }
            } catch (e: Throwable) {
                ByteArray(0)
            } finally {
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
            }
            if (bytes.isEmpty()) continue
            if (!seen.add(bytes.contentHashCode())) continue
            out.add(suffix to bytes)
        }
        return out
    }

    /** Pictures named in [resources] and in the forms within it. */
    private fun collectImages(resources: PDResources, depth: Int, out: MutableList<PDImage>) {
        if (depth > 4) return
        val names = try {
            resources.xObjectNames.toList()
        } catch (e: Throwable) {
            emptyList()
        }
        for (name in names) {
            val x = try {
                resources.getXObject(name)
            } catch (e: Throwable) {
                null
            } ?: continue
            when (x) {
                is PDImageXObject -> if (!x.isStencil) out.add(x)
                is PDFormXObject -> x.resources?.let { collectImages(it, depth + 1, out) }
            }
        }
    }

    private fun shrink(bitmap: Bitmap): Bitmap {
        val long = maxOf(bitmap.width, bitmap.height)
        if (long <= IMAGE_EDGE) return bitmap
        val scale = IMAGE_EDGE.toFloat() / long
        val w = (bitmap.width * scale).toInt().coerceAtLeast(1)
        val h = (bitmap.height * scale).toInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, w, h, true)
    }

    /** The page's lines as paragraphs: a line break inside a sentence is
     *  joined (no space between two Chinese characters), a blank line ends
     *  the paragraph. */
    private fun paragraphs(text: String): String {
        val out = StringBuilder()
        val para = StringBuilder()
        fun flush() {
            val t = para.toString().trim()
            if (t.isNotEmpty()) out.append("<p>").append(escape(t)).append("</p>\n")
            para.setLength(0)
        }
        for (raw in text.split('\n')) {
            val line = raw.trim()
            if (line.isEmpty()) {
                flush()
                continue
            }
            if (para.isNotEmpty()) {
                val a = para.last()
                val b = line.first()
                if (!(isCjk(a) && isCjk(b))) para.append(' ')
            }
            para.append(line)
        }
        flush()
        return out.toString()
    }

    private fun isCjk(c: Char): Boolean {
        val v = c.code
        return (v in 0x2E80..0x9FFF) || (v in 0xF900..0xFAFF) || (v in 0xFF00..0xFFEF) ||
            (v in 0x3000..0x303F) || (v in 0x20000..0x2FA1F)
    }

    private fun escape(s: String): String {
        val out = StringBuilder(s.length + 16)
        for (c in s) {
            when (c) {
                '&' -> out.append("&amp;")
                '<' -> out.append("&lt;")
                '>' -> out.append("&gt;")
                '"' -> out.append("&quot;")
                else -> out.append(c)
            }
        }
        return out.toString()
    }

    private fun writeEpub(out: File, files: Map<String, ByteArray>) {
        out.parentFile?.mkdirs()
        val tmp = File(out.path + ".part")
        ZipOutputStream(BufferedOutputStream(FileOutputStream(tmp))).use { zip ->
            val mime = "application/epub+zip".toByteArray(Charsets.US_ASCII)
            val first = ZipEntry("mimetype").apply {
                method = ZipEntry.STORED
                size = mime.size.toLong()
                crc = CRC32().apply { update(mime) }.value
                time = FIXED_TIME
            }
            zip.putNextEntry(first)
            zip.write(mime)
            zip.closeEntry()
            for ((name, bytes) in files) {
                val entry = ZipEntry(name).apply { time = FIXED_TIME }
                zip.putNextEntry(entry)
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        if (!tmp.renameTo(out)) {
            out.writeBytes(tmp.readBytes())
            tmp.delete()
        }
    }

    private fun xhtml(title: String, body: String) = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh">
<head>
  <meta charset="utf-8"/>
  <title>${escape(title)}</title>
  <link rel="stylesheet" type="text/css" href="../style.css"/>
</head>
<body>
$body
</body>
</html>
"""

    private fun nav(title: String, toc: String) = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh">
<head>
  <meta charset="utf-8"/>
  <title>${escape(title)}</title>
</head>
<body>
  <nav epub:type="toc" id="toc">
    <h1>${escape(title)}</h1>
    <ol>
$toc    </ol>
  </nav>
</body>
</html>
"""

    private fun opf(title: String, author: String, id: String, manifest: String, spine: String) = """<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">$id</dc:identifier>
    <dc:title>${escape(title)}</dc:title>
    <dc:language>zh</dc:language>
    ${if (author.isNotEmpty()) "<dc:creator>${escape(author)}</dc:creator>" else ""}
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="style.css" media-type="text/css"/>
$manifest  </manifest>
  <spine>
$spine  </spine>
</package>
"""

    private const val CONTAINER = """<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

    private const val STYLE = """body { margin: 0 4%; line-height: 1.65; }
section.page { margin: 0 0 1.6em; }
p { margin: 0 0 0.9em; text-indent: 1.6em; }
figure { margin: 1em 0; text-align: center; }
img { max-width: 100%; height: auto; }
"""
}
