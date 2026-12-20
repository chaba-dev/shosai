package dev.shosai.shosai

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [31])
class AnnotatedPdfProviderTest {
    @Suppress("DEPRECATION")
    @Test
    fun `each chooser offers only its PDF with a temporary read grant`() {
        val app = RuntimeEnvironment.getApplication()
        val provider = app.packageManager.resolveContentProvider("${app.packageName}.annotated-pdf", 0)!!
        assertFalse(provider.exported)
        assertTrue(provider.grantUriPermissions)
        val root = File(app.cacheDir, "annotated-pdf-share")
        val grantFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION

        fun offer(session: String, payload: String): Uri {
            val stage = File(root, "$session/shosai-annotated.pdf")
            stage.parentFile!!.mkdirs()
            stage.writeText(payload)
            val chooser = AnnotatedPdfProvider.chooser(app, stage)
            assertEquals(Intent.ACTION_CHOOSER, chooser.action)
            assertEquals(Intent.FLAG_GRANT_READ_URI_PERMISSION, chooser.flags and grantFlags)
            val send = chooser.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)!!
            assertEquals(Intent.ACTION_SEND, send.action)
            assertEquals("application/pdf", send.type)
            assertEquals(Intent.FLAG_GRANT_READ_URI_PERMISSION, send.flags and grantFlags)
            val uri = send.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)!!
            assertEquals("content", uri.scheme)
            assertEquals(uri, send.clipData!!.getItemAt(0).uri)
            assertEquals(uri, chooser.clipData!!.getItemAt(0).uri)
            app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)!!.use {
                assertTrue(it.moveToFirst())
                assertEquals("shosai-annotated.pdf", it.getString(0))
            }
            assertEquals(payload, app.contentResolver.openInputStream(uri)!!.bufferedReader().use { it.readText() })
            return uri
        }

        assertNotEquals(offer("first", "%PDF-1.7\nfirst"), offer("second", "%PDF-1.7\nsecond"))
        val unrelated = File(app.cacheDir, "private.pdf").apply { writeText("unrelated") }
        assertThrows(IllegalArgumentException::class.java) { AnnotatedPdfProvider.chooser(app, unrelated) }
    }
}
