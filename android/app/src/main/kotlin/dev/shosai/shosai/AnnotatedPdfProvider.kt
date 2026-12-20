package dev.shosai.shosai

import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File

class AnnotatedPdfProvider : FileProvider() {
    companion object {
        internal fun chooser(context: Context, stage: File): Intent {
            require(stage.isFile)
            val uri = getUriForFile(context, "${context.packageName}.annotated-pdf", stage)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "application/pdf"
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(stage.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            return Intent.createChooser(send, null).apply {
                putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(ComponentName(context, MainActivity::class.java)))
            }
        }
    }
}
