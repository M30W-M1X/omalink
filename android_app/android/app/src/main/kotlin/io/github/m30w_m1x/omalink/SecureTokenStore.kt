package io.github.m30w_m1x.omalink

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Hardware-backed AndroidKeyStore AES-GCM token vault (zero external dependencies).
 * Falls back cleanly to reading legacy FlutterSharedPreferences until migrated.
 */
object SecureTokenStore {
    private const val PREFS_NAME = "omalink_secure_vault"
    private const val KEY_ALIAS = "omalink_bearer_token_key_v1"
    private const val PREF_TOKEN_ENC = "enc_bearer_token"
    private const val PREF_SAVED_HOSTS_ENC = "enc_saved_hosts_json"

    private fun getOrCreateKey(): SecretKey? {
        return try {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val existing = ks.getKey(KEY_ALIAS, null) as? SecretKey
            if (existing != null) return existing
            val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            val spec = KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
            gen.init(spec)
            gen.generateKey()
        } catch (_: Exception) {
            null
        }
    }

    private fun saveEncryptedString(context: Context, prefKey: String, value: String): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val clean = value.trim()
        if (clean.isEmpty()) {
            prefs.edit().remove(prefKey).apply()
            return true
        }
        val key = getOrCreateKey() ?: return false
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(prefKey.toByteArray(Charsets.UTF_8))
            val iv = cipher.iv
            val ct = cipher.doFinal(clean.toByteArray(Charsets.UTF_8))
            val combined = ByteArray(1 + iv.size + ct.size)
            combined[0] = iv.size.toByte()
            System.arraycopy(iv, 0, combined, 1, iv.size)
            System.arraycopy(ct, 0, combined, 1 + iv.size, ct.size)
            val encoded = Base64.encodeToString(combined, Base64.NO_WRAP)
            prefs.edit().putString(prefKey, encoded).apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun readEncryptedString(context: Context, prefKey: String): String? {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val encoded = prefs.getString(prefKey, null) ?: return null
        if (encoded.isEmpty()) return null
        val key = getOrCreateKey() ?: return null
        val combined = try {
            Base64.decode(encoded, Base64.NO_WRAP)
        } catch (_: Exception) {
            return null
        }
        if (combined.size <= 14) return null
        val ivLen = combined[0].toInt() and 0xFF
        if (ivLen !in 12..16 || combined.size <= 1 + ivLen) return null
        val iv = combined.copyOfRange(1, 1 + ivLen)
        val ct = combined.copyOfRange(1 + ivLen, combined.size)
        // Decrypt with key-bound AAD first; migrate legacy pre-AAD ciphertexts seamlessly
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            cipher.updateAAD(prefKey.toByteArray(Charsets.UTF_8))
            return String(cipher.doFinal(ct), Charsets.UTF_8).trim()
        } catch (_: Exception) {}
        return try {
            val legacyCipher = Cipher.getInstance("AES/GCM/NoPadding")
            legacyCipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            val plain = String(legacyCipher.doFinal(ct), Charsets.UTF_8).trim()
            if (plain.isNotEmpty()) {
                saveEncryptedString(context, prefKey, plain)
            }
            plain
        } catch (_: Exception) {
            null
        }
    }

    fun saveToken(context: Context, token: String): Boolean {
        val ok = saveEncryptedString(context, PREF_TOKEN_ENC, token)
        if (ok) {
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .edit()
                .remove("flutter.wizard_token")
                .apply()
        }
        return ok
    }

    fun readToken(context: Context): String {
        val decrypted = readEncryptedString(context, PREF_TOKEN_ENC)
        if (!decrypted.isNullOrEmpty()) return decrypted
        val legacyPrefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val legacy = (legacyPrefs.all["flutter.wizard_token"] as? String)?.trim() ?: ""
        if (legacy.isNotEmpty() && saveEncryptedString(context, PREF_TOKEN_ENC, legacy)) {
            legacyPrefs.edit().remove("flutter.wizard_token").apply()
        }
        return legacy
    }

    fun saveHostsJson(context: Context, jsonStr: String): Boolean {
        val ok = saveEncryptedString(context, PREF_SAVED_HOSTS_ENC, jsonStr)
        if (ok) {
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .edit()
                .remove("flutter.wizard_saved_hosts_json")
                .apply()
        }
        return ok
    }

    fun readHostsJson(context: Context): String {
        val decrypted = readEncryptedString(context, PREF_SAVED_HOSTS_ENC)
        if (!decrypted.isNullOrEmpty()) return decrypted
        val legacyPrefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val legacy = (legacyPrefs.all["flutter.wizard_saved_hosts_json"] as? String)?.trim() ?: ""
        if (legacy.isNotEmpty() && saveEncryptedString(context, PREF_SAVED_HOSTS_ENC, legacy)) {
            legacyPrefs.edit().remove("flutter.wizard_saved_hosts_json").apply()
        }
        return legacy
    }
}
