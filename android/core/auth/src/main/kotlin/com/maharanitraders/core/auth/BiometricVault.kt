package com.maharanitraders.core.auth

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.maharanitraders.core.common.di.IoDispatcher
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.withContext

/**
 * Fingerprint-unlock vault: a sentinel secret sealed with an AES-256-GCM
 * Android Keystore key that REQUIRES user authentication (fingerprint) to
 * decrypt.
 *
 * The sealed payload is deliberately NOT a session token — the session
 * tokens already live encrypted in [KeystoreTokenStore]. This vault proves
 * a fresh fingerprint to the app-lock gate: successfully decrypting the
 * sentinel is possible only immediately after a biometric authentication
 * bound to this key, so the gate is cryptographic, not a UI illusion.
 * Enrolling a new fingerprint on the device invalidates the key
 * ([KeyGenParameterSpec.Builder.setInvalidatedByBiometricEnrollment]), the
 * ciphertext becomes undecryptable forever, and the user falls back to
 * password sign-in — exactly the fail-closed behaviour we want.
 *
 * Stored format mirrors the token store: 12-byte IV followed by ciphertext
 * in an app-private file, written atomically.
 */
internal const val BIOMETRIC_VAULT_FILE = "biometric_vault.bin"
internal const val BIOMETRIC_KEY_ALIAS = "mahamaya_biometric_unlock_key"
internal const val BIOMETRIC_TRANSFORMATION = "AES/GCM/NoPadding"
internal const val BIOMETRIC_IV_LENGTH = 12
internal const val BIOMETRIC_TAG_LENGTH_BITS = 128

/** The fixed plaintext whose successful decryption proves a fingerprint. */
internal val BIOMETRIC_SENTINEL: ByteArray =
  "mahamaya-biometric-unlock-v1".toByteArray(Charsets.UTF_8)

interface BiometricVaultStore {
  /** The sealed payload (IV + ciphertext), or null when not enrolled. */
  suspend fun load(): ByteArray?

  /** Persist a sealed payload (IV + ciphertext), replacing any previous one. */
  suspend fun save(payload: ByteArray)

  /** Delete the payload and the Keystore key. Fingerprint unlock is off. */
  suspend fun clear()

  /** An ENCRYPT_MODE cipher under the vault key (creating the key if absent). */
  fun encryptCipher(): Cipher

  /** A DECRYPT_MODE cipher for [payload] under the vault key. May throw
   *  [java.security.KeyStoreException] subclasses (e.g. permanently
   *  invalidated) when the key can no longer be used. */
  fun decryptCipher(payload: ByteArray): Cipher
}

@Singleton
class KeystoreBiometricVaultStore @Inject constructor(
  @ApplicationContext private val context: Context,
  @IoDispatcher private val ioDispatcher: CoroutineDispatcher,
) : BiometricVaultStore {

  private val file: File get() = File(context.filesDir, BIOMETRIC_VAULT_FILE)
  private val atomicWriter = AtomicFileWriter()

  override suspend fun load(): ByteArray? = withContext(ioDispatcher) {
    if (!file.exists()) {
      return@withContext null
    }
    try {
      val bytes = file.readBytes()
      if (bytes.size <= BIOMETRIC_IV_LENGTH) null else bytes
    } catch (cancellation: CancellationException) {
      throw cancellation
    } catch (_: Exception) {
      // Unreadable vault: treat as not enrolled rather than guessing.
      null
    }
  }

  override suspend fun save(payload: ByteArray) = withContext(ioDispatcher) {
    atomicWriter.replace(file, payload)
    Unit
  }

  override suspend fun clear() = withContext(ioDispatcher) {
    try {
      if (file.exists()) file.delete()
      atomicWriter.delete(file)
    } catch (_: Exception) {
      // Best effort: key deletion below is the security-critical half.
    }
    try {
      val keyStore = KeyStore.getInstance(KeyProperties.KEYSTORE_PROVIDER_ANDROID_KEYSTORE)
      keyStore.load(null)
      if (keyStore.containsAlias(BIOMETRIC_KEY_ALIAS)) {
        keyStore.deleteEntry(BIOMETRIC_KEY_ALIAS)
      }
    } catch (_: Exception) {
      // No key to delete (or store unavailable): nothing sealed remains usable.
    }
    Unit
  }

  override fun encryptCipher(): Cipher {
    val cipher = Cipher.getInstance(BIOMETRIC_TRANSFORMATION)
    cipher.init(Cipher.ENCRYPT_MODE, secretKey())
    return cipher
  }

  override fun decryptCipher(payload: ByteArray): Cipher {
    require(payload.size > BIOMETRIC_IV_LENGTH) { "Biometric vault payload is too short." }
    val iv = payload.copyOfRange(0, BIOMETRIC_IV_LENGTH)
    val cipher = Cipher.getInstance(BIOMETRIC_TRANSFORMATION)
    cipher.init(
      Cipher.DECRYPT_MODE,
      secretKey(),
      GCMParameterSpec(BIOMETRIC_TAG_LENGTH_BITS, iv),
    )
    return cipher
  }

  private fun secretKey(): SecretKey {
    val keyStore = KeyStore.getInstance(KeyProperties.KEYSTORE_PROVIDER_ANDROID_KEYSTORE)
    keyStore.load(null)
    val existing = keyStore.getEntry(BIOMETRIC_KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
    if (existing != null) return existing.secretKey

    val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KeyProperties.KEYSTORE_PROVIDER_ANDROID_KEYSTORE)
    val builder = KeyGenParameterSpec.Builder(
      BIOMETRIC_KEY_ALIAS,
      KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    )
      .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
      .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
      .setKeySize(256)
      // A fingerprint enrolled after this key must not unlock the old seal.
      .setInvalidatedByBiometricEnrollment(true)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      // Per-use, fingerprint-only: no device-credential (PIN) fallback.
      builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
    } else {
      @Suppress("DEPRECATION")
      builder.setUserAuthenticationRequired(true)
    }
    generator.init(builder.build())
    return generator.generateKey()
  }
}
