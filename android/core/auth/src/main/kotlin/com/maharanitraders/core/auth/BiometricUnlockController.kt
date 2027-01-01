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
 * Fingerprint app-lock: enrolment, cold-start locking, unlock and removal.
 *
 * This controller owns ONLY the gate ([BiometricUnlockState]); it never
 * holds session tokens and never changes who is signed in. The shell shows
 * content when the session is authenticated AND this gate is not locked.
 * Password sign-in/out stays entirely with [SessionController]; the only
 * coupling is [onSessionSignedOut], which wipes the vault whenever the
 * session ends so a fingerprint enrolled for one account can never unlock
 * another account's app session.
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
   * Turn fingerprint unlock on: prompt, seal the sentinel, persist.
   * Returns true only when the vault now holds a sealed payload.
   */
  suspend fun enroll(activity: FragmentActivity): Boolean

  /**
   * Turn fingerprint unlock off: confirm with a prompt, then delete the
   * vault payload and the Keystore key. Returns true when now disabled.
   */
  suspend fun disable(activity: FragmentActivity): Boolean

  /**
   * Unlock the gate with a fingerprint. Returns true when the gate opened.
   * A permanently invalidated key (fingerprint changed on the device)
   * leaves the gate Locked with an explanation — the password path is the
   * way back in, and sign-out clears the dead vault.
   */
  suspend fun unlock(activity: FragmentActivity): Boolean

  /** The session ended (signed out / expired / blocked): wipe the vault. */
  suspend fun onSessionSignedOut()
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
    _state.value = BiometricUnlockState.Prompting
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
        title = "Enable fingerprint unlock",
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
    _state.value = BiometricUnlockState.Prompting
    when (
      prompter.authenticate(
        activity,
        title = "Turn off fingerprint unlock",
        subtitle = "Confirm your fingerprint to disable it",
      )
    ) {
      BiometricPromptOutcome.AUTHENTICATED -> {
        withContext(ioDispatcher) { vaultStore.clear() }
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
      // Fingerprint set changed since enrolment: this seal can never open.
      // Stay locked; the password path (which signs out and clears the
      // vault) is the way back in.
      _state.value = BiometricUnlockState.Locked(
        "Your fingerprint changed on this device. Sign in with your password to continue.",
      )
      return@withLock false
    } catch (_: Exception) {
      _state.value = BiometricUnlockState.Locked(
        "Fingerprint unlock is unavailable right now. Please try again or use your password.",
      )
      return@withLock false
    }

    _state.value = BiometricUnlockState.Prompting
    when (
      prompter.authenticateWithCipher(
        activity,
        cipher,
        title = "Unlock Mahamaya",
        subtitle = "Use your fingerprint to continue",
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

  override suspend fun onSessionSignedOut(): Unit = mutex.withLock {
    try {
      withContext(ioDispatcher) { vaultStore.clear() }
    } catch (cancellation: CancellationException) {
      throw cancellation
    } catch (_: Exception) {
      // Clearing is best-effort here; the in-memory gate closes regardless.
    }
    _state.value = BiometricUnlockState.Disabled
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
  }
}
