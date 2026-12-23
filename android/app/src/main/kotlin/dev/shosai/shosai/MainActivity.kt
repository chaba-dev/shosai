package dev.shosai.shosai

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.BadParcelableException
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

private const val CHANNEL = "dev.shosai/document_import"
private const val PICK_DOCUMENTS = 4104
private const val SAVE_USER_DATA = 4106
private const val MAX_BYTES = 512L * 1024L * 1024L
private const val MAX_ACQUISITIONS = 2
private const val MAX_SELECTIONS = 256
private const val SESSION_PREFIX = "provider-"
/** Each staging session holds one file, so its fixed name never carries a provider's dots. */
private const val STAGED_FILE_NAME = "document"
/** No file system keeps a longer name; a longer provider label is not a file name. */
private const val MAX_NAME_BYTES = 1024

/** The export picker, like the engine, survives activity recreation. */
private object UserDataSave {
    private var activity = WeakReference<MainActivity>(null)
    private val picker = HostOperation<Pair<File, MethodChannel.Result>>()
    private var channel: MethodChannel? = null
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun attach(host: MainActivity, engine: FlutterEngine) {
        picker.attach(host.importHostId)?.second?.error("save_unavailable", null, null)
        activity = WeakReference(host)
        if (channel == null) {
            channel = MethodChannel(engine.dartExecutor.binaryMessenger, "dev.shosai/user_data_save").also {
                it.setMethodCallHandler(::chooseDestination)
            }
        }
    }

    fun detach(host: MainActivity, recreating: Boolean) {
        picker.detach(host.importHostId, recreating)?.second?.error("save_unavailable", null, null)
        if (activity.get() === host) activity.clear()
    }

    private fun chooseDestination(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "sharePdf") {
            val host = activity.get()
            val path = call.arguments as? String
            if (host == null || path == null) {
                result.error("share_unavailable", null, null)
                return
            }
            try {
                host.startActivity(AnnotatedPdfProvider.chooser(host, File(path)))
                result.success(null)
            } catch (_: Exception) {
                result.error("share_unavailable", null, null)
            }
            return
        }
        if (call.method != "save") {
            result.notImplemented()
            return
        }
        val path = call.arguments as? String
        val host = activity.get()
        if (host == null || path == null || !picker.start(host.importHostId, File(path) to result)) {
            result.error("save_unavailable", null, null)
            return
        }
        try {
            host.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/json"
                putExtra(Intent.EXTRA_TITLE, "shosai-user-data.json")
            }, SAVE_USER_DATA)
        } catch (_: Exception) {
            picker.take(host.importHostId)?.second?.error("save_unavailable", null, null)
        }
    }

    fun complete(host: MainActivity, resultCode: Int, uri: Uri?) {
        val (file, result) = picker.take(host.importHostId) ?: return
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        val resolver = host.applicationContext.contentResolver
        executor.execute {
            try {
                val output = resolver.openOutputStream(uri, "wt") ?: throw IOException()
                output.use { destination -> file.inputStream().use { it.copyTo(destination) } }
                main.post { result.success(true) }
            } catch (_: Exception) {
                main.post { result.error("save_failed", null, null) }
            }
        }
    }
}

private data class Owner(
    val id: String = UUID.randomUUID().toString(),
    val active: AtomicBoolean = AtomicBoolean(true),
)
private data class Selection(val ownerId: String, val uri: Uri, val displayName: String)
private data class Acquisition(
    val owner: Owner,
    val result: MethodChannel.Result,
    val cancelled: AtomicBoolean = AtomicBoolean(false),
    val signal: CancellationSignal = CancellationSignal(),
    val input: AtomicReference<FileInputStream?> = AtomicReference(null),
)
private sealed interface AcquisitionOutcome {
    data class Success(val path: String, val releaseToken: String) : AcquisitionOutcome
    data class Failure(val code: String) : AcquisitionOutcome
}

/** Keeps the Dart import continuation alive while Android recreates its Activity. */
private object ShosaiFlutterEngine {
    private var engine: FlutterEngine? = null

    @Synchronized
    fun get(context: Context): FlutterEngine = engine ?: FlutterEngine(
        context.applicationContext,
    ).also { created ->
        created.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        engine = created
    }
}

/** Process-owned storage and workers survive activity recreation without losing cleanup ownership. */
private object DocumentImportManager {
    val owner = Owner()
    private val selections = ConcurrentHashMap<String, Selection>()
    private val ownership = ResourceOwnership()
    private val acquisitions = ConcurrentHashMap<String, Acquisition>()
    private val slots = Semaphore(MAX_ACQUISITIONS)
    private val executor = Executors.newFixedThreadPool(MAX_ACQUISITIONS)
    private val cleanupExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cleanupRunner = CompletionRunner(cleanupExecutor) { command ->
        mainHandler.post(command)
    }
    private val resourceReleaser = ResourceReleaser(ownership, cleanupRunner) { resource ->
        deleteOwnedSession(resource.file)
    }
    private lateinit var resolver: ContentResolver
    private lateinit var cacheDir: File
    private var initialized = false
    private var cleanupDiscoveryFailed = false
    private var cleanupRunning = false
    private val cleanupResults = mutableListOf<(Int) -> Unit>()

    @Synchronized
    fun initialize(context: Context) {
        if (!initialized) {
            val application = context.applicationContext
            resolver = application.contentResolver
            cacheDir = application.cacheDir.absoluteFile
            initialized = true
        }
    }

    fun addSelections(owner: Owner, uris: List<Uri>): List<Map<String, String>> =
        uris.mapIndexed { index, uri ->
            val token = UUID.randomUUID().toString()
            val name = selectionName(uri, index)
            selections[token] = Selection(owner.id, uri, name)
            mapOf("token" to token, "name" to name)
        }

    fun discardSelection(token: String) {
        selections.remove(token)
    }

    fun acquire(owner: Owner, token: String?, operationId: String?, result: MethodChannel.Result) {
        val selection = token?.let(selections::get)
        if (operationId == null || selection == null || selection.ownerId != owner.id) {
            result.error("invalid_request", null, null)
            return
        }
        if (!slots.tryAcquire()) {
            result.error("busy", null, null)
            return
        }
        val acquisition = Acquisition(owner, result)
        if (acquisitions.putIfAbsent(operationId, acquisition) != null) {
            slots.release()
            result.error("invalid_request", null, null)
            return
        }
        selections.remove(token, selection)
        executor.execute { copySelection(operationId, selection, acquisition) }
    }

    fun cancel(operationId: String) {
        acquisitions[operationId]?.let(::cancelAcquisition)
    }

    fun beginUse(owner: Owner, token: String): Boolean {
        return ownership.beginUse(owner.id, token)
    }

    fun release(token: String): Boolean {
        val resource = ownership.requestRelease(token) ?: return true
        return removeResource(token, resource)
    }

    private fun removeResource(token: String, resource: ProviderResource): Boolean {
        if (!deleteOwnedSession(resource.file)) return false
        ownership.removed(token, resource)
        return true
    }

    fun releaseAsync(token: String, result: (Boolean) -> Unit) {
        resourceReleaser.release(token, result)
    }

    fun destroyOwner(owner: Owner) {
        owner.active.set(false)
        selections.entries.removeIf { it.value.ownerId == owner.id }
        acquisitions.values.filter { it.owner.id == owner.id }.forEach(::cancelAcquisition)
        ownership.abandonOwner(owner.id).forEach { (token, _) -> release(token) }
    }

    @Synchronized
    fun retryPendingCleanups(result: (Int) -> Unit) {
        cleanupResults.add(result)
        if (cleanupRunning) return
        cleanupRunning = true
        cleanupExecutor.execute {
            discoverOwnedSessions()
            ownership.retryable(64).forEach { (token, _) -> release(token) }
            mainHandler.post {
                val (results, pending) = synchronized(this) {
                    cleanupRunning = false
                    val waiting = cleanupResults.toList()
                    cleanupResults.clear()
                    waiting to (ownership.pendingCount() + if (cleanupDiscoveryFailed) 1 else 0)
                }
                results.forEach { it(pending) }
            }
        }
    }

    private fun discoverOwnedSessions() {
        val entries = cacheDir.listFiles()
        if (entries == null) {
            cleanupDiscoveryFailed = true
            return
        }
        cleanupDiscoveryFailed = false
        entries.filter { isOwnedName(it.name) }.forEach { resource ->
            ownership.restore(resource.name.removePrefix(SESSION_PREFIX), resource)
        }
    }

    private fun copySelection(operationId: String, selection: Selection, acquisition: Acquisition) {
        var outcome: AcquisitionOutcome
        var releaseToken: String? = null
        try {
            checkCancelled(acquisition)
            releaseToken = UUID.randomUUID().toString()
            val session = File(cacheDir, "$SESSION_PREFIX$releaseToken")
            ownership.register(releaseToken, session, acquisition.owner.id)
            if (!session.mkdir()) throw IOException()
            // Provider names are display hints, not format authority. The Dart core performs
            // bounded content detection on this deliberately extensionless staging path, and
            // gets the display name beside it; the session directory makes the path unique.
            val stagedFile = File(session, STAGED_FILE_NAME)
            resolver.openAssetFileDescriptor(selection.uri, "r", acquisition.signal).use { descriptor ->
                if (descriptor == null) throw IOException()
                descriptor.createInputStream().use { input ->
                    acquisition.input.set(input)
                    FileOutputStream(stagedFile).use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var copied = 0L
                        while (true) {
                            checkCancelled(acquisition)
                            val count = input.read(buffer)
                            if (count < 0) break
                            copied += count
                            if (copied > MAX_BYTES) throw AcquisitionTooLarge()
                            output.write(buffer, 0, count)
                        }
                        output.fd.sync()
                    }
                    acquisition.input.set(null)
                }
            }
            checkCancelled(acquisition)
            outcome = AcquisitionOutcome.Success(stagedFile.absolutePath, releaseToken)
        } catch (_: AcquisitionTooLarge) {
            outcome = AcquisitionOutcome.Failure("too_large")
        } catch (_: SecurityException) {
            outcome = AcquisitionOutcome.Failure("permission_denied")
        } catch (_: Exception) {
            outcome = AcquisitionOutcome.Failure(
                if (acquisition.cancelled.get() || !acquisition.owner.active.get()) "cancelled"
                else "read_failed",
            )
        } finally {
            acquisition.input.set(null)
            slots.release()
        }
        mainHandler.post { finalizeAcquisition(operationId, acquisition, outcome, releaseToken) }
    }

    private fun finalizeAcquisition(
        operationId: String,
        acquisition: Acquisition,
        workerOutcome: AcquisitionOutcome,
        releaseToken: String?,
    ) {
        acquisitions.remove(operationId, acquisition)
        val cancelled = acquisition.cancelled.get() || !acquisition.owner.active.get()
        val outcome = if (cancelled) AcquisitionOutcome.Failure("cancelled") else workerOutcome
        if (outcome is AcquisitionOutcome.Success) {
            if (acquisition.owner.active.get()) {
                acquisition.result.success(
                    mapOf("path" to outcome.path, "releaseToken" to outcome.releaseToken),
                )
                return
            }
        }
        val completeFailure = {
            if (acquisition.owner.active.get()) {
                acquisition.result.error((outcome as AcquisitionOutcome.Failure).code, null, null)
            }
        }
        if (releaseToken == null) {
            completeFailure()
        } else {
            releaseAsync(releaseToken) { completeFailure() }
        }
    }

    private fun checkCancelled(acquisition: Acquisition) {
        if (acquisition.cancelled.get() || !acquisition.owner.active.get()) {
            throw AcquisitionCancelled()
        }
    }

    private fun cancelAcquisition(acquisition: Acquisition) {
        acquisition.cancelled.set(true)
        acquisition.signal.cancel()
        try {
            acquisition.input.getAndSet(null)?.close()
        } catch (_: IOException) {
            // Closing is only a cancellation signal; the worker owns terminal cleanup.
        }
    }

    private fun deleteOwnedSession(resource: File): Boolean {
        val owned = resource.absoluteFile
        if (owned.parentFile != cacheDir || !isOwnedName(owned.name)) return false
        try {
            if (OsConstants.S_ISLNK(Os.lstat(owned.path).st_mode)) {
                return owned.delete()
            }
        } catch (error: ErrnoException) {
            return error.errno == OsConstants.ENOENT
        }
        val children = owned.listFiles() ?: return false
        // Sessions contain one flat staged file. Delete direct children only: never follow links.
        if (children.any { !it.delete() }) return false
        return owned.delete()
    }

    private fun isOwnedName(name: String): Boolean =
        name.startsWith(SESSION_PREFIX) &&
            try {
                UUID.fromString(name.removePrefix(SESSION_PREFIX))
                true
            } catch (_: IllegalArgumentException) {
                false
            }

    private fun selectionName(uri: Uri, index: Int): String =
        selectionName(resolver, uri, index)

    private class AcquisitionCancelled : Exception()
    private class AcquisitionTooLarge : Exception()
}

private object DocumentImportChannel {
    private var activity = WeakReference<MainActivity>(null)
    private var channel: MethodChannel? = null
    private val picker = HostOperation<MethodChannel.Result>()

    @Synchronized
    fun attach(host: MainActivity, flutterEngine: FlutterEngine) {
        picker.attach(host.importHostId)?.error("unavailable", null, null)
        activity = WeakReference(host)
        if (channel == null) {
            channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also {
                it.setMethodCallHandler(::onMethodCall)
            }
        }
    }

    @Synchronized
    fun detach(host: MainActivity, recreating: Boolean) {
        picker.detach(host.importHostId, recreating)?.error("unavailable", null, null)
        if (activity.get() === host) activity.clear()
    }

    private val owner: Owner
        get() = DocumentImportManager.owner

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" -> result.success(
                mapOf(
                    "files" to true,
                    "multipleFiles" to true,
                    "folders" to false,
                    "referencedImports" to false,
                    "managedImports" to true,
                    "maximumAcquisitions" to MAX_ACQUISITIONS,
                    "maximumBytesPerFile" to MAX_BYTES,
                ),
            )
            "selectFiles" -> selectFiles(result)
            "discardSelection" -> {
                val token = call.argument<String>("token")
                if (token == null) result.error("invalid_request", null, null)
                else {
                    DocumentImportManager.discardSelection(token)
                    result.success(null)
                }
            }
            "acquire" -> DocumentImportManager.acquire(
                owner,
                call.argument("token"),
                call.argument("operationId"),
                result,
            )
            "beginUse" -> {
                val token = call.argument<String>("releaseToken")
                if (token == null) result.error("invalid_request", null, null)
                else if (DocumentImportManager.beginUse(owner, token)) result.success(null)
                else result.error("invalid_request", null, null)
            }
            "cancel" -> {
                val operationId = call.argument<String>("operationId")
                if (operationId == null) result.error("invalid_request", null, null)
                else {
                    DocumentImportManager.cancel(operationId)
                    result.success(null)
                }
            }
            "release" -> {
                val token = call.argument<String>("releaseToken")
                if (token == null) result.error("invalid_request", null, null)
                else DocumentImportManager.releaseAsync(token) { removed ->
                    if (removed) result.success(null)
                    else result.error("read_failed", null, null)
                }
            }
            "retryCleanup" -> DocumentImportManager.retryPendingCleanups { pending ->
                result.success(mapOf("pending" to pending))
            }
            else -> result.notImplemented()
        }
    }

    @Synchronized
    private fun selectFiles(result: MethodChannel.Result) {
        val host = activity.get()
        if (host == null) {
            result.error("unavailable", null, null)
            return
        }
        if (!picker.start(host.importHostId, result)) {
            result.error("busy", null, null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf(
                    "application/pdf",
                    "application/epub+zip",
                    "application/vnd.comicbook+zip",
                    "application/x-cbz",
                    "application/vnd.comicbook-rar",
                    "application/x-cbr",
                    "application/vnd.rar",
                    "application/x-rar-compressed",
                    "application/zip",
                    "application/octet-stream",
                ),
            )
        }
        try {
            host.startActivityForResult(intent, PICK_DOCUMENTS)
        } catch (_: RuntimeException) {
            picker.take(host.importHostId)?.error("unavailable", null, null)
        }
    }

    @Synchronized
    fun onActivityResult(host: MainActivity, resultCode: Int, data: Intent?) {
        val result = picker.take(host.importHostId) ?: return
        if (resultCode != Activity.RESULT_OK || data == null) {
            result.success(mapOf("cancelled" to true))
            return
        }
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri)
        } ?: data.data?.let(uris::add)
        val distinctUris = uris.distinct()
        if (distinctUris.size > MAX_SELECTIONS) {
            result.error("too_large", null, null)
            return
        }
        result.success(
            mapOf(
                "cancelled" to false,
                "documents" to DocumentImportManager.addSelections(owner, distinctUris),
            ),
        )
    }
}

/** The same disposable-path intake as iOS, backed by the provider copier above. */
private object OpenedDocumentsChannel {
    private var channel: MethodChannel? = null
    private val pending = mutableListOf<Map<String, String>>()
    private val names = mutableMapOf<String, String>()
    private val owned = mutableMapOf<String, String>()
    private val waiting = ArrayDeque<String>()
    private var copying = false
    private var receivedLaunch = false
    private val handler = Handler(Looper.getMainLooper())

    fun receiveLaunch(intent: Intent?, restoring: Boolean) {
        if (!restoring || !receivedLaunch) receive(intent)
        receivedLaunch = true
    }

    fun attach(flutterEngine: FlutterEngine) {
        if (channel != null) return
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "dev.shosai/opened_documents",
        ).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> {
                        result.success(pending.toList())
                        pending.clear()
                    }
                    "discard" -> {
                        val paths = call.arguments as? List<*> ?: emptyList<Any>()
                        val tokens = paths.mapNotNull { path -> owned.remove(path) }
                        if (tokens.isEmpty()) result.success(null)
                        else {
                            var remaining = tokens.size
                            tokens.forEach { token ->
                                // Failed deletions remain native cleanup debt; the ordinary
                                // provider cleanup retry also owns these staging sessions.
                                DocumentImportManager.releaseAsync(token) {
                                    remaining--
                                    if (remaining == 0) result.success(null)
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun receive(intent: Intent?) {
        val uri = openedDocumentUri(intent) ?: return
        if (waiting.size + owned.size >= MAX_SELECTIONS) return
        val selection = DocumentImportManager.addSelections(DocumentImportManager.owner, listOf(uri)).single()
        val token = selection.getValue("token")
        names[token] = selection.getValue("name")
        waiting.addLast(token)
        copyNext()
    }

    private fun copyNext() {
        if (copying || waiting.isEmpty()) return
        copying = true
        val token = waiting.first()
        val owner = DocumentImportManager.owner
        DocumentImportManager.acquire(owner, token, UUID.randomUUID().toString(),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val copy = result as Map<*, *>
                    val path = copy["path"] as String
                    val release = copy["releaseToken"] as String
                    if (DocumentImportManager.beginUse(owner, release)) {
                        owned[path] = release
                        // The staged path has no name of its own; Dart saves under this one.
                        pending.add(mapOf("path" to path, "name" to names.getValue(token)))
                        channel?.invokeMethod("opened", null)
                    } else DocumentImportManager.releaseAsync(release) {}
                    finish()
                }
                override fun error(code: String, message: String?, details: Any?) {
                    if (code == "busy") {
                        copying = false
                        handler.postDelayed(::copyNext, 100)
                    } else finish()
                }
                override fun notImplemented() = finish()
                private fun finish() {
                    names.remove(token)
                    DocumentImportManager.discardSelection(token)
                    waiting.removeFirst()
                    copying = false
                    copyNext()
                }
            },
        )
    }
}

/**
 * The name a picked document is imported under: the provider's display name, else the name in the
 * URI path, else a numbered placeholder. Downloads and cloud providers expose opaque document IDs
 * in their URIs, so only the display name query shows the real file name.
 */
internal fun selectionName(resolver: ContentResolver?, uri: Uri, index: Int): String {
    val fallback = "Document ${index + 1}"
    val candidates = listOfNotNull(
        displayName(resolver, uri),
        uri.lastPathSegment?.substringAfterLast(':')?.substringAfterLast('/'),
    )
    return candidates.firstNotNullOfOrNull(::documentFileName) ?: fallback
}

private fun displayName(resolver: ContentResolver?, uri: Uri): String? {
    if (resolver == null || uri.scheme != ContentResolver.SCHEME_CONTENT) return null
    return try {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (column >= 0 && cursor.moveToFirst() && !cursor.isNull(column)) {
                cursor.getString(column)
            } else {
                null
            }
        }
    } catch (_: RuntimeException) {
        // Providers may be gone or refuse the query. The URI path then names the document.
        null
    }
}

/**
 * A candidate names a document when it has a supported extension and something before it. The
 * name is otherwise kept as the provider gave it: the Dart core cleans every name it writes
 * (RFD 12 naming rules), so `Notes: Draft?.pdf` is saved as `Notes Draft.pdf`, not rewritten here.
 */
private fun documentFileName(candidate: String): String? {
    // Up to 256 names are kept and sent to Dart together: an oversized provider label falls back
    // to the next candidate rather than being held, and an accepted one is never rewritten.
    if (candidate.length > MAX_NAME_BYTES ||
        candidate.toByteArray(Charsets.UTF_8).size > MAX_NAME_BYTES
    ) return null
    val extension = candidate.substringAfterLast('.', "").lowercase()
    if (extension !in setOf("pdf", "epub", "cbz", "cbr")) return null
    return if (candidate.dropLast(extension.length + 1).isBlank()) null else candidate
}

/** The types the manifest's VIEW and SEND filters advertise. */
internal val openedDocumentTypes = setOf(
    "application/epub+zip",
    "application/pdf",
    "application/vnd.comicbook+zip",
    "application/x-cbz",
    "application/vnd.comicbook-rar",
    "application/x-cbr",
)

/** Explicit intents must meet the same contract as the advertised filters. */
internal fun openedDocumentUri(intent: Intent?): Uri? {
    if (intent?.type !in openedDocumentTypes) return null
    @Suppress("DEPRECATION")
    val uri = try {
        when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> (intent.getParcelableExtra<android.os.Parcelable>(
                Intent.EXTRA_STREAM,
            ) as? Uri) ?: intent.clipData?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri
            else -> null
        }
    } catch (_: BadParcelableException) {
        null
    }
    return uri?.takeIf { it.scheme in setOf("content", "file") }
}

class MainActivity : FlutterActivity() {
    internal val importHostId = UUID.randomUUID().toString()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The process-owned engine and queue survive Activity recreation.
        // After process death, however, a restored Activity must re-acquire.
        OpenedDocumentsChannel.receiveLaunch(intent, savedInstanceState != null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        OpenedDocumentsChannel.receive(intent)
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine =
        ShosaiFlutterEngine.get(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DocumentImportManager.initialize(this)
        DocumentImportChannel.attach(this, flutterEngine)
        OpenedDocumentsChannel.attach(flutterEngine)
        UserDataSave.attach(this, flutterEngine)
        FolderLocations.attach(this, flutterEngine)
        ReaderSystemBars.attach(this, flutterEngine)
    }

    override fun onPostResume() {
        super.onPostResume()
        ReaderSystemBars.restore(this)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) ReaderSystemBars.restore(this)
    }

    @Deprecated("Deprecated by Android, retained for FlutterActivity result forwarding")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SAVE_USER_DATA) {
            UserDataSave.complete(this, resultCode, data?.data)
            return
        }
        if (requestCode == FolderLocations.PICK_FOLDER) {
            FolderLocations.onActivityResult(resultCode, data)
            return
        }
        if (requestCode != PICK_DOCUMENTS) return
        DocumentImportChannel.onActivityResult(this, resultCode, data)
    }

    override fun onDestroy() {
        ReaderSystemBars.detach(this)
        FolderLocations.detach(this, isChangingConfigurations)
        DocumentImportChannel.detach(this, isChangingConfigurations)
        UserDataSave.detach(this, isChangingConfigurations)
        super.onDestroy()
    }
}
