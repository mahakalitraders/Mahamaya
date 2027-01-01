package com.maharanitraders.core.auth

import android.content.Context
import android.security.keystore.KeyPermanentlyInvalidatedException
import androidx.biometric.BiometricManager
import androidx.fragment.app.FragmentActivity
import com.maharanitraders.core.common.di.IoDispatcher
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.crypto.AEADBadTagException
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Fingerprint login: enrolment, cold-start locking, unlock and removal.
 *
 * This controller owns ONLY the gate ([BiometricUnlockState]); it never
 * holds session tokens and never changes who is signed in. The shell shows
 * the workspace when the session is authenticated AND this gate is not
 * locked; when the session has ended but a fingerprint is enrolled, the
 * login screen offers fingerprint login instead of the password form.
 *
 * The enrolment deliberately SURVIVES session expiry (that is what makes
 * "password once, fingerprint from then on" possible) and is wiped only
 * when the user deliberately signs out, turns it off in Security, signs
 * in as a different account, or the fingerprint set changes on the device
 * (the Keystore key invalidates itself — handled fail-closed in [unlock]).
 * Password sign-in/out stays entirely with [SessionController]; this
 * controller is merely notified via [onSessionSignedOut] /
 * [onCredentialSignIn] so the gate follows the session.
 *
 * All prompt operations are serialized behind one mutex: two prompts can
 * never be on screen at once, and state transitions are atomic.
 */
interface BiometricUnlockController {

  val state: StateFlow<BiometricUnlockState>

  /** Device capability snapshot, computed once from [BiometricManager]. */
  val availability: BiometricAvailability

  /** Read the vault and resolve [BiometricUnlockState.Unknown]. Idempotent. */
  suspend fun refresh()

  /**
   * Turn fingerprint login on: prompt, seal the sentinel, persist.
   * Returns true only when the vault now holds a sealed payload.
   */
  suspend fun enroll(activity: FragmentActivity): Boolean

  /**
   * Turn fingerprint login off: confirm with a prompt, then delete the
   * vault payload and the Keystore key. Returns true when now disabled.
   */
  suspend fun disable(activity: FragmentActivity): Boolean

  /**
   * Unlock the gate with a fingerprint. Returns true when the gate opened.
   * A permanently invalidated key (fingerprint changed on the device)
   * deletes the dead seal and leaves the gate Locked with an explanation —
   * the password path is the way back in.
   */
  suspend fun unlock(activity: FragmentActivity): Boolean

  /**
   * The session ended. [explicit] is true only for a deliberate sign-out:
   * the enrolment is wiped. For expiry/blocked sessions the enrolment
   * survives (state becomes Locked) so the login screen can offer
   * fingerprint login.
   */
  suspend fun onSessionSignedOut(explicit: Boolean)

  /**
   * A password (or email-OTP) sign-in just succeeded: the credential proof
   * opens the gate when a fingerprint is enrolled.
   */
  suspend fun onCredentialSignIn()

  /** Silently forget the enrolment (account switched on this device). */
  suspend fun clearEnrollment()

  /**
   * Re-lock an unlocked gate with [message] — used when fingerprint login
   * proved presence but the stored session could no longer be restored.
   */
  suspend fun relock(message: String)

  /**
   * The user chose "use password instead" on the fingerprint login screen:
   * the following sign-out must NOT wipe the enrolment.
   */
  fun onPasswordFallbackRequested()

  /** Consumes [onPasswordFallbackRequested]; true exactly once per request. */
  fun consumePasswordFallbackRequest(): Boolean
}

@Singleton
class BiometricUnlockControllerImpl(
  private val vaultStore: BiometricVaultStore,
  private val prompter: BiometricPrompter,
  private val availabilityProvider: () -> BiometricAvailability,
  private val ioDispatcher: CoroutineDispatcher,
) : BiometricUnlockController {

  /** Production entry point (Hilt): the probe binds BiometricManager once. */
  @Inject
  constructor(
    vaultStore: BiometricVaultStore,
    prompter: BiometricPrompter,
    @ApplicationContext context: Context,
    @IoDispatcher ioDispatcher: CoroutineDispatcher,
  ) : this(vaultStore, prompter, availabilityProbe(context), ioDispatcher)

  private val mutex = Mutex()
  private val _state = MutableStateFlow<BiometricUnlockState>(BiometricUnlockState.Unknown)

  @Volatile private var passwordFallbackRequested = false

  override val state: StateFlow<BiometricUnlockState> = _state.asStateFlow()

  override val availability: BiometricAvailability by lazy { availabilityProvider() }

  override suspend fun refresh(): Unit = mutex.withLock {
    val enrolled = withContext(ioDispatcher) { vaultStore.load() } != null
    _state.value = when {
      !enrolled -> BiometricUnlockState.Disabled
      _state.value is BiometricUnlockState.Unlocked -> BiometricUnlockState.Unlocked
      else -> BiometricUnlockState.Locked()
    }
  }

  override suspend fun enroll(activity: FragmentActivity): Boolean = mutex.withLock {
    if (availability != BiometricAvailability.AVAILABLE) return@withLock false
    val wasEnrolled = withContext(ioDispatcher) { vaultStore.load() } != null
    _state.value = BiometricUnlockState.Prompting(PromptPurpose.ENROLL)
    val cipher = try {
      withContext(ioDispatcher) { vaultStore.encryptCipher() }
    } catch (cancellation: CancellationException) {
      throw cancellation
    } catch (_: Exception) {
      _state.value = if (wasEnrolled) BiometricUnlockState.Unlocked else BiometricUnlockState.Disabled
      return@withLock false
    }
    when (
      prompter.authenticateWithCipher(
        activity,
        cipher,
        title = "Enable fingerprint login",
        subtitle = "Confirm your fingerprint to use it instead of your password",
      )
    ) {
      BiometricPromptOutcome.AUTHENTICATED -> {
        try {
          val sealed = withContext(ioDispatcher) {
            val protected = cipher.doFinal(BIOMETRIC_SENTINEL)
            cipher.iv + protected
          }
          withContext(ioDispatcher) { vaultStore.save(sealed) }
          _state.value = BiometricUnlockState.Unlocked
          true
        } catch (cancellation: CancellationException) {
          throw cancellation
        } catch (_: Exception) {
          _state.value = if (wasEnrolled) BiometricUnlockState.Unlocked else BiometricUnlockState.Disabled
          false
        }
      }
      BiometricPromptOutcome.CANCELLED,
      BiometricPromptOutcome.FAILED,
      -> {
        _state.value = if (wasEnrolled) BiometricUnlockState.Unlocked else BiometricUnlockState.Disabled
        false
      }
    }
  }

  override suspend fun disable(activity: FragmentActivity): Boolean = mutex.withLock {
    val enrolled = withContext(ioDispatcher) { vaultStore.load() } != null
    if (!enrolled) {
      _state.value = BiometricUnlockState.Disabled
      return@withLock true
    }
    _state.value = BiometricUnlockState.Prompting(PromptPurpose.DISABLE)
    when (
      prompter.authenticate(
        activity,
        title = "Turn off fingerprint login",
        subtitle = "Confirm your fingerprint to disable it",
      )
    ) {
      BiometricPromptOutcome.AUTHENTICATED -> {
        clearVaultBestEffort()
        _state.value = BiometricUnlockState.Disabled
        true
      }
      BiometricPromptOutcome.CANCELLED,
      BiometricPromptOutcome.FAILED,
      -> {
        // Still enrolled and already inside the app: stay unlocked.
        _state.value = BiometricUnlockState.Unlocked
        false
      }
    }
  }

  override suspend fun unlock(activity: FragmentActivity): Boolean = mutex.withLock {
    if (_state.value is BiometricUnlockState.Unlocked) return@withLock true
    val payload = withContext(ioDispatcher) { vaultStore.load() }
    if (payload == null) {
      _state.value = BiometricUnlockState.Disabled
      return@withLock false
    }
    val cipher = try {
      withContext(ioDispatcher) { vaultStore.decryptCipher(payload) }
    } catch (cancellation: CancellationException) {
      throw cancellation
    } catch (_: KeyPermanentlyInvalidatedException) {
      lockForInvalidatedKey()
      return@withLock false
    } catch (_: Exception) {
      _state.value = BiometricUnlockState.Locked(
        "Fingerprint unlock is unavailable right now. Please try again or use your password.",
      )
      return@withLock false
    }

    _state.value = BiometricUnlockState.Prompting(PromptPurpose.UNLOCK)
    when (
      prompter.authenticateWithCipher(
        activity,
        cipher,
        title = "Login with fingerprint",
        subtitle = "Use your fingerprint instead of your password",
      )
    ) {
      BiometricPromptOutcome.AUTHENTICATED -> {
        try {
          val plain = withContext(ioDispatcher) {
            cipher.doFinal(payload.copyOfRange(BIOMETRIC_IV_LENGTH, payload.size))
          }
          if (plain.contentEquals(BIOMETRIC_SENTINEL)) {
            _state.value = BiometricUnlockState.Unlocked
            true
          } else {
            _state.value = BiometricUnlockState.Locked(
              "Fingerprint check failed. Please try again.",
            )
            false
          }
        } catch (cancellation: CancellationException) {
          throw cancellation
        } catch (_: KeyPermanentlyInvalidatedException) {
          lockForInvalidatedKey()
          false
        } catch (_: AEADBadTagException) {
          _state.value = BiometricUnlockState.Locked(
            "Fingerprint check failed. Please try again.",
          )
          false
        } catch (_: Exception) {
          _state.value = BiometricUnlockState.Locked(
            "Fingerprint check failed. Please try again.",
          )
          false
        }
      }
      BiometricPromptOutcome.CANCELLED -> {
        _state.value = BiometricUnlockState.Locked()
        false
      }
      BiometricPromptOutcome.FAILED -> {
        _state.value = BiometricUnlockState.Locked(
          "Fingerprint not recognised. Please try again.",
        )
        false
      }
    }
  }

  override suspend fun onSessionSignedOut(explicit: Boolean): Unit = mutex.withLock {
    if (explicit) {
      clearVaultBestEffort()
      _state.value = BiometricUnlockState.Disabled
    } else {
      val enrolled = withContext(ioDispatcher) { vaultStore.load() } != null
      _state.value =
        if (enrolled) BiometricUnlockState.Locked() else BiometricUnlockState.Disabled
    }
  }

  override suspend fun onCredentialSignIn(): Unit = mutex.withLock {
    passwordFallbackRequested = false
    val enrolled = withContext(ioDispatcher) { vaultStore.load() } != null
    _state.value =
      if (enrolled) BiometricUnlockState.Unlocked else BiometricUnlockState.Disabled
  }

  override suspend fun clearEnrollment(): Unit = mutex.withLock {
    clearVaultBestEffort()
    _state.value = BiometricUnlockState.Disabled
  }

  override suspend fun relock(message: String): Unit = mutex.withLock {
    val enrolled = withContext(ioDispatcher) { vaultStore.load() } != null
    _state.value =
      if (enrolled) BiometricUnlockState.Locked(message) else BiometricUnlockState.Disabled
  }

  override fun onPasswordFallbackRequested() {
    passwordFallbackRequested = true
  }

  override fun consumePasswordFallbackRequest(): Boolean {
    val requested = passwordFallbackRequested
    passwordFallbackRequested = false
    return requested
  }

  /**
   * The fingerprint set changed since enrolment: the seal can never open.
   * Delete payload + key so a later re-enrolment starts from a fresh key,
   * and stay Locked with guidance until password sign-in settles the gate.
   * Caller must hold [mutex].
   */
  private suspend fun lockForInvalidatedKey() {
    clearVaultBestEffort()
    _state.value = BiometricUnlockState.Locked(FINGERPRINT_CHANGED_MESSAGE)
  }

  /** Caller must hold [mutex]. */
  private suspend fun clearVaultBestEffort() {
    try {
      withContext(ioDispatcher) { vaultStore.clear() }
    } catch (cancellation: CancellationException) {
      throw cancellation
    } catch (_: Exception) {
      // Best effort: the in-memory gate closes regardless.
    }
  }

  companion object {
    /** Production availability probe bound to the application context. */
    fun availabilityProbe(context: Context): () -> BiometricAvailability = {
      biometricAvailabilityFromManagerCode(
        BiometricManager.from(context).canAuthenticate(
          BiometricManager.Authenticators.BIOMETRIC_STRONG,
        ),
      )
    }

    const val FINGERPRINT_CHANGED_MESSAGE =
      "Your fingerprint changed on this device. Sign in with your password, " +
        "then turn fingerprint login on again from Security."
  }
}
