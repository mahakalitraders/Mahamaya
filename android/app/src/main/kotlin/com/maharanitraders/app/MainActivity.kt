package com.maharanitraders.app

import android.os.Bundle
import androidx.fragment.app.FragmentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.activity.viewModels
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import com.maharanitraders.app.ui.MaharaniApp
import com.maharanitraders.app.update.AppUpdateViewModel
import com.maharanitraders.core.auth.BiometricAvailability
import com.maharanitraders.core.auth.BiometricUnlockController
import com.maharanitraders.core.auth.BiometricUnlockState
import com.maharanitraders.core.auth.SessionController
import com.maharanitraders.core.auth.SessionState
import com.maharanitraders.core.auth.SignOutReason
import com.maharanitraders.core.datastore.AppPreferences
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.launch

/**
 * The app's only Activity.
 *
 * Installs the native Theme 8 splash, hydrates persisted UI preferences
 * (Light/Dark/System theme, English/Hindi language, and first-launch onboarding
 * state) from DataStore, observes the session state lifecycle-aware, and
 * forwards user intents.
 */
@AndroidEntryPoint
class MainActivity : FragmentActivity() {

  @Inject
  lateinit var session: SessionController

  @Inject
  lateinit var preferences: AppPreferences

  @Inject
  lateinit var biometricUnlockController: BiometricUnlockController

  private val updateViewModel: AppUpdateViewModel by viewModels()

  override fun onResume() {
    super.onResume()
    // Returning from the system installer: do not claim success, but make the
    // verified release's prompt available again so the customer can finish.
    // `by viewModels()` is lazy, so accessing it here is safe and initializes it
    // only when the activity is already past onCreate().
    updateViewModel.onInstallerReturned()
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    installSplashScreen()
    super.onCreate(savedInstanceState)
    enableEdgeToEdge()

    setContent {
      LaunchedEffect(Unit) {
        preferences.hydrateUiPreferences()
        // The lifecycle observer in MaharaniApp performs the launch check and
        // every later foreground check (both throttled by the view model).
      }

      val state by session.state.collectAsStateWithLifecycle()
      val biometricState by biometricUnlockController.state.collectAsStateWithLifecycle()

      LaunchedEffect(Unit) {
        biometricUnlockController.refresh()
      }
      LaunchedEffect(state) {
        when (val current = state) {
          is SessionState.Authenticated -> {
            val user = current.snapshot.user
            val rememberedId = preferences.rememberedAccountId.value
            if (rememberedId != null && rememberedId != user.id) {
              // A different account signed in on this device: fingerprint
              // login belonged to the previous account — forget it.
              biometricUnlockController.clearEnrollment()
            }
            preferences.rememberAccount(user.id, user.email, user.fullName)
          }
          is SessionState.SignedOut -> {
            val viaPasswordFallback =
              biometricUnlockController.consumePasswordFallbackRequest()
            val explicitSignOut =
              current.reason == SignOutReason.SIGNED_OUT && !viaPasswordFallback
            biometricUnlockController.onSessionSignedOut(explicit = explicitSignOut)
            if (explicitSignOut) preferences.clearRememberedAccount()
          }
          else -> Unit
        }
      }
      val themeMode by preferences.themeMode.collectAsStateWithLifecycle()
      val languageCode by preferences.languageCode.collectAsStateWithLifecycle()
      val onboardingCompleted by preferences.onboardingCompleted.collectAsStateWithLifecycle()
      val rememberedAccountName by
        preferences.rememberedAccountName.collectAsStateWithLifecycle()
      val rememberedAccountEmail by
        preferences.rememberedAccountEmail.collectAsStateWithLifecycle()
      val fingerprintOfferDismissed by
        preferences.fingerprintEnrollOfferDismissed.collectAsStateWithLifecycle()
      val updateState by updateViewModel.state.collectAsStateWithLifecycle()

      MaharaniApp(
        sessionState = state,
        onRetrySession = { lifecycleScope.launch { session.restore() } },
        onSignOut = { lifecycleScope.launch { session.signOut() } },
        onSignedIn = {
          lifecycleScope.launch { biometricUnlockController.onCredentialSignIn() }
        },
        themeMode = themeMode,
        languageCode = languageCode,
        showWelcome = !onboardingCompleted,
        onChangeThemeMode = { mode -> lifecycleScope.launch { preferences.setThemeMode(mode) } },
        onChangeLanguage = { code -> lifecycleScope.launch { preferences.setLanguageCode(code) } },
        onCompleteWelcome = { lifecycleScope.launch { preferences.setOnboardingCompleted(true) } },
        updateState = updateState,
        onAppForegrounded = { updateViewModel.onAppForegrounded() },
        onUpdateNow = updateViewModel::onUpdateNow,
        onUpdateLater = updateViewModel::onLater,
        onInstallUpdate = { updateViewModel.onInstall(this@MainActivity) },
        onOpenInstallSettings = { updateViewModel.onOpenInstallSettings(this@MainActivity) },
        onRetryUpdate = updateViewModel::retry,
        onDismissUpdateFailure = updateViewModel::dismissFailure,
        biometricUnlockState = biometricState,
        biometricAccountName = rememberedAccountName,
        biometricAccountEmail = rememberedAccountEmail,
        onBiometricUnlock = {
          lifecycleScope.launch { biometricUnlockController.unlock(this@MainActivity) }
        },
        onBiometricLogin = {
          val unlocked = biometricUnlockController.unlock(this@MainActivity)
          if (!unlocked) {
            false
          } else if (session.restore() is SessionState.Authenticated) {
            true
          } else {
            biometricUnlockController.relock(
              "Session expire ho gaya hai. Password se login karo.",
            )
            false
          }
        },
        onUsePasswordFallback = {
          biometricUnlockController.onPasswordFallbackRequested()
          lifecycleScope.launch { session.signOut() }
        },
        showFingerprintEnrollOffer =
          state is SessionState.Authenticated &&
            biometricState is BiometricUnlockState.Disabled &&
            !fingerprintOfferDismissed &&
            biometricUnlockController.availability == BiometricAvailability.AVAILABLE,
        onEnrollFingerprintOffer = {
          lifecycleScope.launch {
            val enrolled = biometricUnlockController.enroll(this@MainActivity)
            if (!enrolled) preferences.markFingerprintEnrollOfferDismissed()
          }
        },
        onDismissFingerprintEnrollOffer = {
          lifecycleScope.launch { preferences.markFingerprintEnrollOfferDismissed() }
        },
      )
    }
  }
}
