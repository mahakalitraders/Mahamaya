package com.mahamayatraders.core.auth

import androidx.biometric.BiometricManager

/**
 * Whether this device can offer fingerprint authentication at all.
 *
 * [AVAILABLE] is the only state in which fingerprint unlock may be enabled;
 * the others exist so the UI can explain precisely what to fix (no sensor,
 * nothing enrolled, or a transiently unavailable sensor).
 */
enum class BiometricAvailability {
  AVAILABLE,
  NO_HARDWARE,
  NONE_ENROLLED,
  UNAVAILABLE,
}

/** Map a [BiometricManager.canAuthenticate] result code to [BiometricAvailability]. */
fun biometricAvailabilityFromManagerCode(code: Int): BiometricAvailability = when (code) {
  BiometricManager.BIOMETRIC_SUCCESS -> BiometricAvailability.AVAILABLE
  BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> BiometricAvailability.NO_HARDWARE
  BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> BiometricAvailability.NONE_ENROLLED
  else -> BiometricAvailability.UNAVAILABLE
}

/**
 * The app-lock gate owned by the biometric unlock controller.
 *
 *  - [Unknown]: the vault has not been read yet (cold start). The shell
 *    shows the splash, never content or a login form, until [refresh]
 *    resolves it — so an enrolled user can never flash past the lock.
 *  - [Disabled]: fingerprint unlock is not enrolled on this device.
 *  - [Locked]: enrolled; the session may exist, but its content stays
 *    hidden until a fingerprint (or the password sign-out path) opens it.
 *  - [Prompting]: a system biometric prompt is on screen (see
 *    [PromptPurpose] — only an unlock prompt hides the workspace).
 *  - [Unlocked]: enrolled and unlocked during this app session.
 */
/** Why the system prompt is showing. */
enum class PromptPurpose {
  UNLOCK,
  ENROLL,
  DISABLE,
}

sealed interface BiometricUnlockState {
  data object Unknown : BiometricUnlockState

  data object Disabled : BiometricUnlockState

  data class Locked(val errorMessage: String? = null) : BiometricUnlockState

  data class Prompting(val purpose: PromptPurpose) : BiometricUnlockState

  data object Unlocked : BiometricUnlockState
}

/** True when fingerprint unlock is enrolled (vault present), locked or not. */
val BiometricUnlockState.isEnrolled: Boolean
  get() = this !is BiometricUnlockState.Disabled && this !is BiometricUnlockState.Unknown
