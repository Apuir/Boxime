package com.boxime.ime

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

/**
 * Manages the user-editable Rime directory (`<externalFilesDir>/rime`).
 * On first launch, extracts the full bundled Rime starter directory (`assets/rime/`)
 * into `<externalFilesDir>/rime/` so users see and edit real `.yaml`, `dicts/`,
 * `opencc/`, `lua/`, and `custom/` files directly via Android's Files app.
 */
object BoximeSchemeManager {
    private const val TAG = "BoximeSchemes"
    private const val CHANNEL_NAME = "com.boxime.ime/schemes"
    private const val STATE_FILE = "scheme_state.json"
    private const val SEED_MARKER = ".rime_tree_seeded_v1"
    private const val ASSET_RIME_ROOT = "rime"

    @Volatile
    private var appContext: Context? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val channels = CopyOnWriteArrayList<MethodChannel>()
    // Settings and the IME have separate channels but share one source directory.
    private val fileJobs = Executors.newSingleThreadExecutor { task ->
        Thread(task, "boxime-scheme-files").apply { isDaemon = true }
    }

    private fun runFileJob(result: MethodChannel.Result, work: () -> Any) {
        fileJobs.execute {
            val outcome = runCatching(work)
            mainHandler.post {
                outcome.fold(result::success) { result.error("SCHEME_ERR", it.message, null) }
            }
        }
    }

    @Volatile
    private var seedLatch: CountDownLatch = CountDownLatch(0)

    @Volatile
    private var activeSchemeId: String = ""

    @Volatile
    private var activeSchemeName: String = ""

    @Volatile
    private var activeLexiconPath: String = ""

    @Volatile
    private var lastDeployMs: Long = 0L

    fun init(context: Context) {
        val ctx = context.applicationContext
        val firstInit = appContext == null
        appContext = ctx
        if (!firstInit) return
        ensureRimeDirs(ctx)
        loadState(ctx)
        startSeedIfNeeded(ctx)
    }

    private fun requireCtx(): Context =
        checkNotNull(appContext) { "BoximeSchemeManager.init() not called" }

    fun schemeDir(): File = BoximeDocumentsProvider.schemeRootDir(requireCtx())

    fun buildDir(): File = File(schemeDir(), "build").apply { mkdirs() }

    fun compiledPathFor(schemaId: String?): File {
        val safe = (schemaId ?: "custom")
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
            .ifEmpty { "custom" }
        return File(buildDir(), "$safe.bxlex")
    }

    fun awaitSeedIfInitialized() {
        if (Looper.myLooper() == mainHandler.looper) return
        try {
            seedLatch.await(15, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
        }
    }

    private fun ensureRimeDirs(ctx: Context) {
        val root = BoximeDocumentsProvider.schemeRootDir(ctx)
        File(root, "dicts").mkdirs()
        File(root, "opencc").mkdirs()
        File(root, "build").mkdirs()
    }

    private fun hasAnySchemaYaml(root: File): Boolean =
        root.listFiles()?.any { it.isFile && it.name.endsWith(".schema.yaml") } == true

    private fun startSeedIfNeeded(ctx: Context) {
        val root = BoximeDocumentsProvider.schemeRootDir(ctx)
        val marker = File(ctx.filesDir, SEED_MARKER)
        if (marker.exists() || hasAnySchemaYaml(root)) {
            if (!marker.exists()) {
                try {
                    marker.writeText("1")
                } catch (_: Exception) {
                }
            }
            return
        }
        val latch = CountDownLatch(1)
        seedLatch = latch
        fileJobs.execute {
            try {
                val copied = SchemeImport(root, ::validLexicon).use { batch ->
                    for (path in assetPaths(ctx)) {
                        ctx.assets.open("$ASSET_RIME_ROOT/$path").use { batch.add(path, it) }
                    }
                    batch.install { target, _ -> !target.exists() }
                }
                Log.i(TAG, "Extracted $copied Rime files into ${root.absolutePath}")
                marker.writeText("1")
            } catch (e: Exception) {
                Log.e(TAG, "Failed extracting bundled Rime tree", e)
            } finally {
                latch.countDown()
            }
        }
    }

    private fun assetPaths(ctx: Context, prefix: String = ""): Sequence<String> = sequence {
        val path = if (prefix.isEmpty()) ASSET_RIME_ROOT else "$ASSET_RIME_ROOT/$prefix"
        val children = ctx.assets.list(path)
        if (children.isNullOrEmpty()) {
            if (prefix.isNotEmpty()) yield(prefix)
            return@sequence
        }
        for (name in children) {
            yieldAll(assetPaths(ctx, if (prefix.isEmpty()) name else "$prefix/$name"))
        }
    }

    fun effectiveLexiconPath(): String {
        val custom = activeLexiconPath
        if (custom.isNotEmpty() && File(custom).isFile && File(custom).length() > 0L) {
            return custom
        }
        val (defaultId, _) = detectDefaultSchema(schemeDir())
        if (defaultId.isNotEmpty()) {
            val compiled = compiledPathFor(defaultId)
            if (compiled.isFile && compiled.length() > 0L) {
                return compiled.absolutePath
            }
        }
        val firstInBuild = buildDir().listFiles()
            ?.firstOrNull { it.isFile && it.name.endsWith(".bxlex") && it.length() > 0L }
        if (firstInBuild != null) return firstInBuild.absolutePath
        val firstInRoot = schemeDir().listFiles()
            ?.firstOrNull { it.isFile && it.name.endsWith(".bxlex") && it.length() > 0L }
        return firstInRoot?.absolutePath ?: ""
    }

    fun effectiveEmojiMapPath(): String {
        val openccDir = File(schemeDir(), "opencc")
        if (openccDir.isDirectory) return openccDir.absolutePath
        return ""
    }

    private fun stateFile(ctx: Context = requireCtx()): File = File(ctx.filesDir, STATE_FILE)

    private fun loadState(ctx: Context) {
        val f = stateFile(ctx)
        if (!f.isFile) return
        try {
            val obj = JSONObject(f.readText())
            val id = obj.optString("active_scheme_id", "")
            val name = obj.optString("active_scheme_name", "")
            val path = obj.optString("active_lexicon_path", "")
            if (id != "wanxiang_builtin" && id != "default") {
                activeSchemeId = id
                activeSchemeName = name
                activeLexiconPath = path
            }
            lastDeployMs = obj.optLong("last_deploy_ms", 0L)
        } catch (e: Exception) {
            Log.w(TAG, "Failed reading scheme state", e)
        }
    }

    private fun saveState() {
        try {
            val obj = JSONObject().apply {
                put("active_scheme_id", activeSchemeId)
                put("active_scheme_name", activeSchemeName)
                put("active_lexicon_path", activeLexiconPath)
                put("last_deploy_ms", lastDeployMs)
            }
            stateFile().writeText(obj.toString(2))
        } catch (e: Exception) {
            Log.w(TAG, "Failed saving scheme state", e)
        }
    }

    fun notifyReloadToAll() {
        val payload = mapOf(
            "activeSchemeId" to activeSchemeId,
            "activeSchemeName" to activeSchemeName,
            "lexiconPath" to effectiveLexiconPath(),
            "emojiMapPath" to effectiveEmojiMapPath(),
        )
        mainHandler.post {
            for (ch in channels) {
                try {
                    ch.invokeMethod("schemeReloaded", payload)
                } catch (_: Exception) {
                }
            }
        }
    }

    fun activateScheme(schemeId: String, schemeName: String, lexiconPath: String) {
        activeSchemeId = schemeId
        activeSchemeName = schemeName
        activeLexiconPath = lexiconPath
        lastDeployMs = System.currentTimeMillis()
        saveState()
        notifyReloadToAll()
    }

    private fun parseDefaultSchemaOrder(root: File): List<String> {
        val order = mutableListOf<String>()
        for (name in listOf("default.custom.yaml", "default.yaml")) {
            val f = File(root, name)
            if (!f.isFile) continue
            try {
                var inSchemaList = false
                f.bufferedReader().useLines { lines ->
                    for (raw in lines) {
                        val stripped = raw.substringBefore('#').trimEnd()
                        val trimmed = stripped.trim()
                        if (trimmed.isEmpty()) continue
                        if (trimmed == "schema_list:") {
                            inSchemaList = true
                            continue
                        }
                        if (inSchemaList) {
                            if (trimmed.startsWith("-")) {
                                val afterDash = trimmed.removePrefix("-").trim()
                                val sid = if (afterDash.startsWith("schema:")) {
                                    afterDash.removePrefix("schema:").trim().trim('"', '\'')
                                } else {
                                    afterDash.trim('"', '\'')
                                }
                                if (sid.isNotEmpty() && sid !in order) order.add(sid)
                            } else if (!stripped.startsWith(" ") && !stripped.startsWith("\t")) {
                                inSchemaList = false
                            }
                        }
                    }
                }
            } catch (_: Exception) {
            }
            if (order.isNotEmpty()) break
        }
        return order
    }

    private fun parseSchemaMeta(file: File): Pair<String, String> {
        var id = file.name.removeSuffix(".schema.yaml")
        var name = id
        try {
            var inSchema = false
            file.bufferedReader().useLines { lines ->
                for (raw in lines.take(40)) {
                    val trimmed = raw.trim()
                    if (trimmed == "schema:") {
                        inSchema = true
                        continue
                    }
                    if (inSchema && raw.isNotEmpty() && !raw.startsWith(" ") && !raw.startsWith("\t")) {
                        break
                    }
                    if (inSchema) {
                        if (trimmed.startsWith("schema_id:")) {
                            id = trimmed.removePrefix("schema_id:").trim().trim('"', '\'')
                        } else if (trimmed.startsWith("name:")) {
                            name = trimmed.removePrefix("name:").trim().trim('"', '\'')
                        }
                    }
                }
            }
        } catch (_: Exception) {
        }
        return id to name
    }

    private fun detectDefaultSchema(root: File): Pair<String, String> {
        val preferred = parseDefaultSchemaOrder(root)
        for (sid in preferred) {
            if (sid.contains('/') || sid.contains('\\')) continue
            val f = File(root, "$sid.schema.yaml")
            if (f.isFile) return parseSchemaMeta(f)
        }
        val first = root.listFiles()
            ?.filter { it.isFile && it.name.endsWith(".schema.yaml") }
            ?.sortedBy { it.name }
            ?.firstOrNull()
        return if (first != null) parseSchemaMeta(first) else ("" to "")
    }

    fun getStatusMap(): Map<String, Any?> {
        awaitSeedIfInitialized()
        val root = schemeDir()
        val build = buildDir()
        val preferredOrder = parseDefaultSchemaOrder(root)
        val (defaultSchemaId, defaultSchemaName) = detectDefaultSchema(root)

        var dictYamlCount = 0
        var openccEmojiCount = 0
        val schemaEntries = mutableListOf<Pair<Int, Map<String, Any?>>>()
        val seenSchemaIds = mutableSetOf<String>()

        root.walkTopDown().maxDepth(3).forEach { f ->
            if (f.name.startsWith(".") || !f.isFile) return@forEach
            val rel = f.relativeTo(root).path
            val topDir = rel.substringBefore('/', "")
            when {
                f.name.endsWith(".dict.yaml") && topDir != "build" && topDir != "sync" -> {
                    dictYamlCount += 1
                }
                topDir == "opencc" && f.name.lowercase().endsWith(".txt") && f.name.lowercase().contains("emoji") -> {
                    openccEmojiCount += 1
                }
                f.name.endsWith(".schema.yaml") && topDir != "build" && topDir != "sync" -> {
                    val (sid, sname) = parseSchemaMeta(f)
                    if (seenSchemaIds.add(sid)) {
                        val compiledFile = compiledPathFor(sid)
                        val itemId = "schema:$sid"
                        val orderIdx = preferredOrder.indexOf(sid).let { if (it >= 0) it else 1000 }
                        val active = activeSchemeId == itemId ||
                            (activeSchemeId.isEmpty() && sid == defaultSchemaId)
                        schemaEntries += orderIdx to mapOf(
                            "id" to itemId,
                            "schemaId" to sid,
                            "name" to sname,
                            "kind" to "rime_schema",
                            "path" to f.absolutePath,
                            "compiledPath" to compiledFile.absolutePath,
                            "relativePath" to rel,
                            "sizeBytes" to (if (compiledFile.isFile) compiledFile.length() else f.length()),
                            "compiledReady" to (compiledFile.isFile && compiledFile.length() > 0L),
                            "active" to active,
                        )
                    }
                }
            }
        }

        val schemes = mutableListOf<Map<String, Any?>>()
        schemaEntries
            .sortedWith(compareBy<Pair<Int, Map<String, Any?>>> { it.first }.thenBy { it.second["schemaId"].toString() })
            .forEach { schemes += it.second }

        // Also expose any standalone user .bxlex files placed directly in rime/ root.
        val rootBxlex = root.listFiles()
            ?.filter { it.isFile && it.name.endsWith(".bxlex") }
            ?.sortedBy { it.name.lowercase() }
            ?: emptyList()
        for (f in rootBxlex) {
            val rel = f.relativeTo(root).path
            val sid = "bxlex:$rel"
            schemes += mapOf(
                "id" to sid,
                "schemaId" to "",
                "name" to f.name.removeSuffix(".bxlex"),
                "kind" to "bxlex",
                "path" to f.absolutePath,
                "compiledPath" to f.absolutePath,
                "relativePath" to rel,
                "sizeBytes" to f.length(),
                "compiledReady" to (f.length() > 0L),
                "active" to (activeSchemeId == sid),
            )
        }

        val effectiveId = activeSchemeId.ifEmpty {
            if (defaultSchemaId.isNotEmpty()) "schema:$defaultSchemaId" else ""
        }
        val effectiveName = activeSchemeName.ifEmpty {
            defaultSchemaName.ifEmpty { "Rime 方案" }
        }
        val defaultCompiled = if (defaultSchemaId.isNotEmpty()) {
            compiledPathFor(defaultSchemaId).absolutePath
        } else {
            compiledPathFor("user").absolutePath
        }

        return mapOf(
            "rootDir" to root.absolutePath,
            "buildDir" to build.absolutePath,
            "defaultSchemaId" to defaultSchemaId,
            "defaultSchemaName" to defaultSchemaName,
            "compiledOutPath" to defaultCompiled,
            "activeSchemeId" to effectiveId,
            "activeSchemeName" to effectiveName,
            "activeLexiconPath" to effectiveLexiconPath(),
            "emojiMapPath" to effectiveEmojiMapPath(),
            "dictYamlCount" to dictYamlCount,
            "openccEmojiCount" to openccEmojiCount,
            "lastDeployMs" to lastDeployMs,
            "schemes" to schemes,
        )
    }

    private fun resolveRelative(relativePath: String): File {
        awaitSeedIfInitialized()
        val root = schemeDir().canonicalFile
        val clean = relativePath.trim().trimStart('/')
        val target = if (clean.isEmpty()) root else File(root, clean).canonicalFile
        require(target.path == root.path || target.path.startsWith("${root.path}${File.separator}")) {
            "Path escapes rime directory"
        }
        return target
    }

    fun listFiles(relativePath: String): List<Map<String, Any?>> {
        val dir = resolveRelative(relativePath)
        if (!dir.isDirectory) return emptyList()
        val root = schemeDir().canonicalFile
        return dir.listFiles()
            ?.filter { !it.name.startsWith(".") }
            ?.sortedWith(compareBy<File> { !it.isDirectory }.thenBy { it.name.lowercase() })
            ?.map { f ->
                mapOf(
                    "name" to f.name,
                    "relativePath" to f.canonicalFile.relativeTo(root).path,
                    "isDir" to f.isDirectory,
                    "sizeBytes" to (if (f.isFile) f.length() else 0L),
                    "modifiedMs" to f.lastModified(),
                )
            } ?: emptyList()
    }

    fun readFileText(relativePath: String): String {
        val file = resolveRelative(relativePath)
        require(file.isFile) { "Not a file" }
        require(file.length() <= 2 * 1024 * 1024) { "文件超过 2 MB，请使用系统文件管理器编辑" }
        return file.readText()
    }

    fun writeFileText(relativePath: String, content: String) {
        val file = resolveRelative(relativePath)
        require(file.extension.lowercase() !in setOf("bxlex", "bxlm")) { "请通过文件导入替换二进制词库" }
        file.parentFile?.mkdirs()
        file.writeText(content)
    }

    fun deleteRelative(relativePath: String): Boolean {
        val file = resolveRelative(relativePath)
        if (file.canonicalPath == schemeDir().canonicalPath) return false
        return file.deleteRecursively()
    }

    fun createDirectory(relativePath: String): Boolean {
        val dir = resolveRelative(relativePath)
        return dir.mkdirs() || dir.isDirectory
    }

    /**
     * Opens Android's DocumentsUI ("文件") directly on our DocumentsProvider root
     * using `Intent(ACTION_VIEW, DocumentsContract.buildRootUri(...))` without
     * overriding MIME type, matching standard Android DocumentsProvider behavior.
     */
    fun openInFileManager(activity: Activity?): Boolean {
        awaitSeedIfInitialized()
        val ctx: Context = activity ?: requireCtx()
        val intent = Intent(
            Intent.ACTION_VIEW,
            DocumentsContract.buildRootUri(
                BoximeDocumentsProvider.AUTHORITY,
                BoximeDocumentsProvider.ROOT_ID,
            ),
        ).apply {
            if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            ctx.startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Failed opening system Files root", e)
            false
        }
    }

    fun openFileExternal(activity: Activity?, relativePath: String): Boolean {
        val ctx: Context = activity ?: requireCtx()
        val file = resolveRelative(relativePath)
        if (!file.isFile) return false
        val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_EDIT).apply {
            setDataAndType(uri, "text/plain")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            ctx.startActivity(Intent.createChooser(intent, "打开 ${file.name}"))
            true
        } catch (_: Exception) {
            try {
                val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "text/plain")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                ctx.startActivity(Intent.createChooser(viewIntent, "打开 ${file.name}"))
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private external fun validateLexicon(fd: Int): Boolean

    private fun validLexicon(file: File): Boolean {
        try {
            System.loadLibrary("boxime_ffi")
            return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use {
                validateLexicon(it.fd)
            }
        } catch (e: LinkageError) {
            throw IllegalStateException("无法加载词库校验模块", e)
        }
    }

    private fun importFiles(
        onDone: (Map<String, Any?>) -> Unit,
        stage: (SchemeImport) -> Pair<String, File?>,
    ) {
        fileJobs.execute {
            val result = try {
                awaitSeedIfInitialized()
                val root = schemeDir()
                SchemeImport(root, ::validLexicon).use { batch ->
                    val (name, dest) = stage(batch)
                    val count = batch.install()
                    if (dest != null && dest.extension.equals("bxlex", ignoreCase = true)) {
                        activateScheme("bxlex:${dest.name}", dest.nameWithoutExtension, dest.absolutePath)
                    }
                    mapOf("ok" to true, "importedFiles" to count, "name" to name, "path" to dest?.absolutePath)
                }
            } catch (e: Exception) {
                Log.w(TAG, "Import failed: ${e.javaClass.simpleName}")
                mapOf("ok" to false, "error" to (e.message ?: "导入失败"))
            }
            mainHandler.post { onDone(result) }
        }
    }

    fun importDocumentUri(uri: Uri, onDone: (Map<String, Any?>) -> Unit) {
        importFiles(onDone) { batch ->
            val name = checkNotNull(queryDisplayName(uri)) { "无法读取文件名" }
            val target = requireCtx().contentResolver.openInputStream(uri).use { batch.document(name, it) }
            name to target
        }
    }

    fun importTreeUri(treeUri: Uri, onDone: (Map<String, Any?>) -> Unit) {
        importFiles(onDone) { batch ->
            val ctx = requireCtx()
            val srcRoot = checkNotNull(DocumentFile.fromTreeUri(ctx, treeUri)) { "无法读取所选目录" }
            fun copyNode(doc: DocumentFile, prefix: String, depth: Int) {
                require(depth <= 24) { "方案目录超过 24 层" }
                val name = SchemeImport.checkName(checkNotNull(doc.name) { "无法读取文件名" })
                if (name.startsWith(".")) return
                val path = prefix + name
                if (doc.isDirectory) {
                    for (child in doc.listFiles()) copyNode(child, "$path/", depth + 1)
                } else {
                    check(doc.isFile) { "无法读取所选文件" }
                    checkNotNull(ctx.contentResolver.openInputStream(doc.uri)) { "无法读取所选文件" }.use {
                        batch.add(path, it)
                    }
                }
            }
            for (child in srcRoot.listFiles()) copyNode(child, "", 1)
            (srcRoot.name ?: "目录") to null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            requireCtx().contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
        } catch (_: Exception) {
            null
        }
    }

    private class BackupSession(private val picker: LocalDocuments?) : AutoCloseable {
        private val pending = AtomicReference<SchemeBackup?>()
        private val closed = AtomicBoolean(false)

        private fun preview(backup: SchemeBackup): Map<String, Any> {
            pending.getAndSet(backup)?.close()
            if (closed.get()) pending.getAndSet(null)?.close()
            return backup.preview()
        }

        fun starter(result: MethodChannel.Result) {
            runFileJob(result) {
                check(seedLatch.await(30, TimeUnit.SECONDS)) { "初始文件仍在解压，请稍后重试" }
                val ctx = requireCtx()
                preview(SchemeBackup.starter(schemeDir(), assetPaths(ctx)) { path ->
                    ctx.assets.open("$ASSET_RIME_ROOT/$path")
                })
            }
        }

        fun pick(export: Boolean, result: MethodChannel.Result) {
            if (picker == null) return result.error("UNAVAILABLE", "请在设置应用内操作", null)
            val intent = if (export) Intent(Intent.ACTION_CREATE_DOCUMENT)
                .setType("application/zip")
                .putExtra(Intent.EXTRA_TITLE, "Boxime-schemes.zip")
            else Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
            picker.pick(intent.addCategory(Intent.CATEGORY_OPENABLE), result) { uri ->
                check(seedLatch.await(30, TimeUnit.SECONDS))
                val resolver = requireCtx().contentResolver
                if (export) {
                    checkNotNull(resolver.openOutputStream(uri, "wt")).use { SchemeBackup.export(schemeDir(), it) }
                } else {
                    val backup = checkNotNull(resolver.openInputStream(uri)).use { SchemeBackup.open(schemeDir(), it) }
                    preview(backup)
                }
            }
        }

        fun finish(token: String?, overwrite: Boolean?, result: MethodChannel.Result) {
            val backup = pending.get()
            if (backup == null || backup.token != token || !pending.compareAndSet(backup, null)) {
                return result.error("STALE", "方案预览已失效，请重新选择备份", null)
            }
            fileJobs.execute {
                try {
                    val count = backup.use { if (overwrite == null) 0 else it.apply(overwrite) }
                    mainHandler.post { result.success(count) }
                } catch (e: Exception) {
                    val message = if (e is IllegalStateException) e.message else "方案恢复失败，请检查可用空间"
                    mainHandler.post { result.error("RESTORE", message, null) }
                }
            }
        }

        override fun close() {
            closed.set(true)
            val backup = pending.getAndSet(null) ?: return
            thread(name = "boxime-scheme-cleanup") { backup.close() }
        }
    }

    internal fun attachChannel(
        messenger: BinaryMessenger,
        activityProvider: () -> Activity? = { null },
        documents: LocalDocuments? = null,
        onRequestPickFile: ((MethodChannel.Result) -> Unit)? = null,
        onRequestPickFolder: ((MethodChannel.Result) -> Unit)? = null,
    ): AutoCloseable {
        val channel = MethodChannel(messenger, CHANNEL_NAME)
        val backups = BackupSession(documents)
        channels.add(channel)
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "previewStarter" -> backups.starter(result)
                    "exportBackup" -> backups.pick(true, result)
                    "previewBackup" -> backups.pick(false, result)
                    "finishBackup" -> backups.finish(call.argument("token"), call.argument("overwrite"), result)
                    "getStatus" -> runFileJob(result, ::getStatusMap)
                    "listFiles" -> {
                        val rel = call.argument<String>("path") ?: ""
                        runFileJob(result) { listFiles(rel) }
                    }
                    "readFile" -> {
                        val rel = call.argument<String>("path") ?: ""
                        runFileJob(result) { readFileText(rel) }
                    }
                    "writeFile" -> {
                        val rel = call.argument<String>("path") ?: ""
                        val content = call.argument<String>("content") ?: ""
                        runFileJob(result) {
                            writeFileText(rel, content)
                            true
                        }
                    }
                    "deleteFile" -> {
                        val rel = call.argument<String>("path") ?: ""
                        runFileJob(result) { deleteRelative(rel) }
                    }
                    "createDir" -> {
                        val rel = call.argument<String>("path") ?: ""
                        runFileJob(result) { createDirectory(rel) }
                    }
                    "openInFileManager" -> {
                        result.success(openInFileManager(activityProvider()))
                    }
                    "openFileExternal" -> {
                        val rel = call.argument<String>("path") ?: ""
                        result.success(openFileExternal(activityProvider(), rel))
                    }
                    "importFile" -> {
                        if (onRequestPickFile != null) {
                            onRequestPickFile(result)
                        } else {
                            result.success(mapOf("ok" to false, "error" to "请在设置应用内导入"))
                        }
                    }
                    "importFolder" -> {
                        if (onRequestPickFolder != null) {
                            onRequestPickFolder(result)
                        } else {
                            result.success(mapOf("ok" to false, "error" to "请在设置应用内导入"))
                        }
                    }
                    "activateScheme" -> {
                        val id = call.argument<String>("id") ?: ""
                        val name = call.argument<String>("name") ?: ""
                        val lex = call.argument<String>("lexiconPath") ?: ""
                        runFileJob(result) {
                            activateScheme(id, name, lex)
                            getStatusMap()
                        }
                    }
                    "reloadEngine" -> runFileJob(result) {
                        notifyReloadToAll()
                        getStatusMap()
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("SCHEME_ERR", e.message, null)
            }
        }
        return AutoCloseable {
            backups.close()
            channels.remove(channel)
            channel.setMethodCallHandler(null)
        }
    }
}
