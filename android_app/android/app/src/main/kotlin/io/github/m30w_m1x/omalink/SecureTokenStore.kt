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

    fun saveToken(context: Context, token: String): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val clean = token.trim()
        if (clean.isEmpty()) {
            prefs.edit().remove(PREF_TOKEN_ENC).apply()
            return true
        }
        val key = getOrCreateKey() ?: return false
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ct = cipher.doFinal(clean.toByteArray(Charsets.UTF_8))
            val combined = ByteArray(1 + iv.size + ct.size)
            combined[0] = iv.size.toByte()
            System.arraycopy(iv, 0, combined, 1, iv.size)
            System.arraycopy(ct, 0, combined, 1 + iv.size, ct.size)
            val encoded = Base64.encodeToString(combined, Base64.NO_WRAP)
            prefs.edit().putString(PREF_TOKEN_ENC, encoded).apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    fun readToken(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val encoded = prefs.getString(PREF_TOKEN_ENC, null)
        if (!encoded.isNullOrEmpty()) {
            val key = getOrCreateKey()
            if (key != null) {
                try {
                    val combined = Base64.decode(encoded, Base64.NO_WRAP)
                    if (combined.size > 14) {
                        val ivLen = combined[0].toInt() and 0xFF
                        if (ivLen in 12..16 && combined.size > 1 + ivLen) {
                            val iv = combined.copyOfRange(1, 1 + ivLen)
                            val ct = combined.copyOfRange(1 + ivLen, combined.size)
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                            return String(cipher.doFinal(ct), Charsets.UTF_8).trim()
                        }
                    }
                } catch (_: Exception) {
                }
            }
        }
        val legacy = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        return (legacy.all["flutter.wizard_token"] as? String)?.trim() ?: ""
    }
}
