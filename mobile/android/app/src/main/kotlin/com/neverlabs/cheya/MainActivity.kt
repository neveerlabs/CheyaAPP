package com.neverlabs.cheya

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import androidx.activity.result.contract.ActivityResultContracts
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

class MainActivity : FlutterFragmentActivity() {
    private val chatBackupLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val pendingResult = pendingChatBackupResult ?: return@registerForActivityResult
            val operation = pendingChatBackupOperation
            val contents = pendingChatBackupContents
            pendingChatBackupResult = null
            pendingChatBackupOperation = null
            pendingChatBackupContents = null

            if (result.resultCode != Activity.RESULT_OK) {
                pendingResult.success(null)
                return@registerForActivityResult
            }

            try {
                val uri = result.data?.data
                    ?: throw IllegalStateException("The selected document has no content URI.")
                if (operation == "import") {
                    val json = contentResolver.openInputStream(uri).use { input ->
                        requireNotNull(input) { "Could not read the selected backup." }
                            .bufferedReader(Charsets.UTF_8)
                            .use { it.readText() }
                    }
                    pendingResult.success(json)
                } else {
                    contentResolver.openOutputStream(uri, "wt").use { output ->
                        requireNotNull(output) { "Could not write the backup file." }
                            .write(requireNotNull(contents).toByteArray(Charsets.UTF_8))
                    }
                    pendingResult.success(true)
                }
            } catch (error: Exception) {
                pendingResult.error("CHAT_BACKUP_FAILED", error.message, null)
            }
        }

    private val filePickerLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val pendingResult = pendingFilePickerResult ?: return@registerForActivityResult
            pendingFilePickerResult = null

            if (result.resultCode != Activity.RESULT_OK) {
                pendingResult.success(emptyList<Map<String, String>>())
                return@registerForActivityResult
            }

            try {
                val uris = mutableListOf<Uri>()
                result.data?.clipData?.let { clip ->
                    for (index in 0 until clip.itemCount) {
                        uris.add(clip.getItemAt(index).uri)
                    }
                } ?: result.data?.data?.let(uris::add)

                val files = uris.map(::copyPickedFile)
                pendingResult.success(files)
            } catch (error: Exception) {
                pendingResult.error("FILE_PICK_FAILED", error.message, null)
            }
        }

    private var pendingFilePickerResult: MethodChannel.Result? = null
    private var pendingChatBackupResult: MethodChannel.Result? = null
    private var pendingChatBackupOperation: String? = null
    private var pendingChatBackupContents: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.neverlabs.cheya/file_picker",
        ).setMethodCallHandler { call, result ->
            if (pendingFilePickerResult != null || pendingChatBackupResult != null) {
                result.error("PICKER_BUSY", "A file selection is already in progress.", null)
                return@setMethodCallHandler
            }

            try {
                when (call.method) {
                    "pickFiles" -> {
                        pendingFilePickerResult = result
                        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                            type = "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                            setPackage("ru.zdevs.zarchiver")
                        }
                        filePickerLauncher.launch(intent)
                    }
                    "importChatBackup" -> {
                        pendingChatBackupOperation = "import"
                        pendingChatBackupResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "application/json"
                            addCategory(Intent.CATEGORY_OPENABLE)
                        }
                        chatBackupLauncher.launch(intent)
                    }
                    "exportChatBackup" -> {
                        val contents = call.argument<String>("contents")
                        if (contents == null) {
                            result.error("INVALID_BACKUP", "Backup content is missing.", null)
                            return@setMethodCallHandler
                        }
                        pendingChatBackupOperation = "export"
                        pendingChatBackupContents = contents
                        pendingChatBackupResult = result
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/json"
                            putExtra(Intent.EXTRA_TITLE, "cheyaverse-chat-backup.json")
                        }
                        chatBackupLauncher.launch(intent)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                pendingFilePickerResult = null
                pendingChatBackupResult = null
                pendingChatBackupOperation = null
                pendingChatBackupContents = null
                result.error("FILE_PICKER_UNAVAILABLE", error.message, null)
            }
        }
    }

    private fun copyPickedFile(uri: Uri): Map<String, String> {
        val displayName = contentResolver.query(uri, null, null, null, null).use { cursor ->
            if (cursor == null) "attachment" else readDisplayName(cursor)
        }
        val name = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val destination = File(cacheDir, "picked-${UUID.randomUUID()}-$name")
        contentResolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "Could not read the selected file." }
            FileOutputStream(destination).use { output -> input.copyTo(output) }
        }
        return mapOf(
            "path" to destination.absolutePath,
            "name" to displayName,
            "mimeType" to (contentResolver.getType(uri) ?: ""),
        )
    }

    private fun readDisplayName(cursor: Cursor): String {
        val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
        if (nameColumn < 0 || !cursor.moveToFirst()) return "attachment"
        return cursor.getString(nameColumn)?.takeIf(String::isNotBlank) ?: "attachment"
    }
}
