package com.afreto.onenote

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterFragmentActivity() {
    private val custodyAlias = "onenote_content_key"
    private val custodyPrefs by lazy {
        getSharedPreferences("onenote_key_custody", Context.MODE_PRIVATE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "onenote/key_custody")
            .setMethodCallHandler { call, result ->
                try {
                    handleKeyCustody(call.method, call.arguments as? Map<*, *> ?: emptyMap<Any, Any>(), result)
                } catch (err: Exception) {
                    Log.e("onenote", "key custody ${call.method} failed: ${err.message}")
                    result.error("custody_failed", err.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "onenote/update")
            .setMethodCallHandler { call, result ->
                if (call.method == "openUrl") {
                    val intent = Intent(
                        Intent.ACTION_VIEW,
                        Uri.parse(call.argument<String>("url")!!)
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success("ok")
                    return@setMethodCallHandler
                }
                if (call.method != "installApk") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (!packageManager.canRequestPackageInstalls()) {
                    val intent = Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName")
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success("need_permission")
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")!!
                val uri = FileProvider.getUriForFile(
                    this, "$packageName.update_provider", File(path)
                )
                val intent = Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                startActivity(intent)
                result.success("ok")
            }
    }

    private fun custodyKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(custodyAlias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore"
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                custodyAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    private fun handleKeyCustody(
        method: String,
        args: Map<*, *>,
        result: MethodChannel.Result
    ) {
        val account = args["account"] as? String
        when (method) {
            "put" -> {
                val payload = args["payload"] as? String
                if (account == null || payload == null) {
                    result.error("custody_args", "account or payload missing", null)
                    return
                }
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, custodyKey())
                val sealed = cipher.doFinal(payload.toByteArray(Charsets.UTF_8))
                val record = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) +
                    "|" + Base64.encodeToString(sealed, Base64.NO_WRAP)
                custodyPrefs.edit().putString(account, record).apply()
                Log.i("onenote", "key custody put ok, account=$account")
                result.success(true)
            }
            "take" -> {
                if (account == null) {
                    result.error("custody_args", "account missing", null)
                    return
                }
                val record = custodyPrefs.getString(account, null)
                if (record == null || !record.contains("|")) {
                    Log.i("onenote", "key custody take miss, account=$account")
                    result.success(null)
                    return
                }
                val iv = Base64.decode(record.substringBefore("|"), Base64.NO_WRAP)
                val sealed = Base64.decode(record.substringAfter("|"), Base64.NO_WRAP)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                try {
                    cipher.init(Cipher.DECRYPT_MODE, custodyKey(), GCMParameterSpec(128, iv))
                    val payload = String(cipher.doFinal(sealed), Charsets.UTF_8)
                    Log.i("onenote", "key custody take hit, account=$account")
                    result.success(payload)
                } catch (err: Exception) {
                    custodyPrefs.edit().remove(account).apply()
                    Log.e("onenote", "key custody take undecryptable dropped, account=$account, err=${err.message}")
                    result.success(null)
                }
            }
            "has" -> result.success(account != null && custodyPrefs.contains(account))
            "drop" -> {
                if (account != null) {
                    custodyPrefs.edit().remove(account).apply()
                    Log.i("onenote", "key custody drop, account=$account")
                }
                result.success(true)
            }
            "dropSpace" -> {
                val prefix = args["prefix"] as? String
                if (prefix == null) {
                    result.error("custody_args", "prefix missing", null)
                    return
                }
                val victims = custodyPrefs.all.keys.filter { it.startsWith(prefix) }
                val editor = custodyPrefs.edit()
                victims.forEach { editor.remove(it) }
                editor.apply()
                Log.i("onenote", "key custody dropSpace, prefix=$prefix, dropped=${victims.size}")
                result.success(victims.size)
            }
            else -> result.notImplemented()
        }
    }
}