package com.yimo.xchat

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.util.concurrent.Executors

/** Stream through the provider on a worker thread, including cloud-backed trees. */
class SharedTree(private val activity: Activity) {
    companion object {
        const val REQUEST = 0x5843
        private const val ACCESS = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        private val worker = Executors.newSingleThreadExecutor()
    }

    private val resolver = activity.contentResolver
    private var pending: Result? = null

    fun selected(code: Int, data: Intent?) {
        val reply = pending ?: return
        pending = null
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null) return reply.success(null)
        try {
            val flags = data.flags and ACCESS
            resolver.takePersistableUriPermission(uri, flags)
            reply.success(mapOf("uri" to uri.toString(), "write" to (flags == ACCESS)))
        } catch (e: Exception) {
            reply.error("grant", e.message, null)
        }
    }

    fun handle(call: MethodCall, reply: Result) {
        if (call.method == "pick") {
            if (pending != null) return reply.error("busy", "正在选择目录", null)
            pending = reply
            try {
                activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    .addFlags(ACCESS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION), REQUEST)
            } catch (e: Exception) {
                pending = null
                reply.error("picker", e.message, null)
            }
            return
        }
        worker.execute {
            try {
                reply.success(perform(call))
            } catch (e: Exception) {
                reply.error("tree", e.message ?: "请重新授权目录", null)
            }
        }
    }

    private fun perform(call: MethodCall): Any? {
        val tree = Uri.parse(call.argument<String>("tree")!!)
        if (call.method == "release") {
            resolver.releasePersistableUriPermission(tree, ACCESS)
            return null
        }
        val id = call.argument<String>("id") ?: Docs.getTreeDocumentId(tree)
        val doc = Docs.buildDocumentUriUsingTree(tree, id)
        if (call.method == "list") {
            val children = Docs.buildChildDocumentsUriUsingTree(tree, id)
            val fields = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
                Document.COLUMN_MIME_TYPE, Document.COLUMN_LAST_MODIFIED, Document.COLUMN_SIZE)
            return checkNotNull(resolver.query(children, fields, null, null, null)).use { cursor ->
                check(!cursor.extras.getBoolean(Docs.EXTRA_LOADING)) { "目录加载中，请稍后重试" }
                val entries = mutableMapOf<String, Any>()
                while (cursor.moveToNext()) {
                    val name = cursor.getString(1) ?: continue
                    check(name !in entries) { "目录中有重名文件 $name" }
                    entries[name] = mapOf("id" to cursor.getString(0),
                        "dir" to (cursor.getString(2) == Document.MIME_TYPE_DIR),
                        "stamp" to "${cursor.getLong(3)}:${cursor.getLong(4)}")
                }
                entries
            }
        }
        val name = call.argument<String>("name")
        fun create(type: String): Uri {
            require(!name.isNullOrEmpty() && '/' !in name && name != "." && name != "..")
            return checkNotNull(Docs.createDocument(resolver, doc, type, name))
        }
        if (call.method == "mkdir") return Docs.getDocumentId(create(Document.MIME_TYPE_DIR))
        val file = File(call.argument<String>("file")!!)
        require(file.canonicalPath.startsWith(activity.applicationInfo.dataDir + "/") ||
            file.canonicalPath.startsWith(activity.filesDir.parentFile!!.canonicalPath + "/"))
        when (call.method) {
            "read" -> checkNotNull(resolver.openInputStream(doc)).use { input ->
                file.outputStream().use { input.copyTo(it) }
            }
            "write" -> {
                val dest = if (name == null) doc else create("application/octet-stream")
                try {
                    file.inputStream().use { input ->
                        checkNotNull(resolver.openOutputStream(dest, "wt")).use { input.copyTo(it) }
                    }
                } catch (e: Exception) {
                    if (name != null) runCatching { Docs.deleteDocument(resolver, dest) }
                    throw e
                }
                return Docs.getDocumentId(dest)
            }
            else -> error("Unknown tree operation")
        }
        return null
    }
}
