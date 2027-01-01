package com.maharanitraders.core.auth

import android.os.CancellationSignal
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import javax.crypto.Cipher
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/** How a biometric prompt interaction ended, from the caller's point of view. */
enum class BiometricPromptOutcome {
  AUTHENTICATED,

  /** The user backed out (cancel button, back press, dismiss). Not a failure. */
  CANCELLED,

  /** The sensor/hardware failed or the prompt could not be completed. */
  FAILED,
}

/**
 * Shows the system fingerprint prompt. Abstracted so the unlock controller
 * can be unit-tested with a fake prompter (no device, no Activity).
 *
 * The [Cipher] overloads bind the prompt to a vault cipher: authentication
 * success is what authorizes the caller to run `cipher.doFinal(...)`
 * immediately afterwards. Strictly fingerprint-only
 * ([BiometricManager.Authenticators.BIOMETRIC_STRONG]) — the app's own
 * password screen is the fallback, never the device PIN.
 */
interface BiometricPrompter {
  suspend fun authenticateWithCipher(
    activity: FragmentActivity,
    cipher: Cipher,
    title: String,
    subtitle: String,
  ): BiometricPromptOutcome

  suspend fun authenticate(
    activity: FragmentActivity,
    title: String,
    subtitle: String,
  ): BiometricPromptOutcome
}

@Singleton
class AndroidBiometricPrompter @Inject constructor() : BiometricPrompter {

  override suspend fun authenticateWithCipher(
    activity: FragmentActivity,
    cipher: Cipher,
    title: String,
    subtitle: String,
  ): BiometricPromptOutcome = prompt(activity, BiometricPrompt.CryptoObject(cipher), title, subtitle)

  override suspend fun authenticate(
    activity: FragmentActivity,
    title: String,
    subtitle: String,
  ): BiometricPromptOutcome = prompt(activity, null, title, subtitle)

  private suspend fun prompt(
    activity: FragmentActivity,
    cryptoObject: BiometricPrompt.CryptoObject?,
    title: String,
    subtitle: String,
  ): BiometricPromptOutcome = suspendCancellableCoroutine { continuation ->
    val prompt = BiometricPrompt(
      activity,
      ContextCompat.getMainExecutor(activity),
      object : BiometricPrompt.AuthenticationCallback() {
        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
          if (continuation.isActive) continuation.resume(BiometricPromptOutcome.AUTHENTICATED)
        }

        override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
          if (!continuation.isActive) return
          continuation.resume(
            when (errorCode) {
              BiometricPrompt.ERROR_CANCELED,
              BiometricPrompt.ERROR_USER_CANCELED,
              BiometricPrompt.ERROR_NEGATIVE_BUTTON,
              -> BiometricPromptOutcome.CANCELLED
              else -> BiometricPromptOutcome.FAILED
            },
          )
        }

        // onAuthenticationFailed (one finger not recognised) is non-terminal:
        // the prompt stays up and fires another callback. Deliberately ignored.
      },
    )
    val info = BiometricPrompt.PromptInfo.Builder()
      .setTitle(title)
      .setSubtitle(subtitle)
      .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
      .build()
    continuation.invokeOnCancellation {
      prompt.cancelAuthentication()
    }
    if (cryptoObject != null) {
      prompt.authenticate(info, cryptoObject)
    } else {
      prompt.authenticate(info)
    }
  }
}
