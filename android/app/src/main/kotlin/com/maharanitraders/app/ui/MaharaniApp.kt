package com.maharanitraders.app.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.maharanitraders.app.navigation.AuthenticatedShell
import com.maharanitraders.app.ui.update.AppUpdateSurface
import com.maharanitraders.app.update.AppUpdateState
import com.maharanitraders.core.auth.BiometricUnlockState
import com.maharanitraders.core.auth.PromptPurpose
import com.maharanitraders.core.auth.SessionState
import com.maharanitraders.core.auth.SignOutReason
import com.maharanitraders.core.datastore.AppPreferences
import com.maharanitraders.core.designsystem.i18n.AppUiPreferencesState
import com.maharanitraders.core.designsystem.i18n.MaharaniStrings
import com.maharanitraders.core.designsystem.i18n.MaharaniText
import com.maharanitraders.core.designsystem.theme.MaharaniTheme
import com.maharanitraders.feature.auth.AuthFlowScreen
import kotlinx.coroutines.launch

/**
 * Root of the native UI: provides Theme 8 Light/Dark/System colours, bilingual
 * English/Hindi strings, first-launch Welcome onboarding, and server-verified
 * session routing.
 *
 * Fingerprint login sits on top of session routing: when it is enrolled the
 * user meets the fingerprint login screen instead of email/password — both
 * while a verified session is waiting underneath ([SessionState.Authenticated]
 * gated) and after the session expired ([SessionState.SignedOut] with the
 * enrolment kept). The password form remains the fallback in both cases.
 */
@Composable
fun MaharaniApp(
  sessionState: SessionState,
  onRetrySession: () -> Unit,
  onSignOut: () -> Unit,
  onSignedIn: () -> Unit = {},
  themeMode: String = AppPreferences.THEME_SYSTEM,
  languageCode: String = AppPreferences.LANG_EN,
  showWelcome: Boolean = false,
  onChangeThemeMode: (String) -> Unit = {},
  onChangeLanguage: (String) -> Unit = {},
  onCompleteWelcome: () -> Unit = {},
  updateState: AppUpdateState = AppUpdateState.Idle,
  onAppForegrounded: () -> Unit = {},
  onUpdateNow: () -> Unit = {},
  onUpdateLater: () -> Unit = {},
  onInstallUpdate: () -> Unit = {},
  onOpenInstallSettings: () -> Unit = {},
  onRetryUpdate: () -> Unit = {},
  onDismissUpdateFailure: () -> Unit = {},
  biometricUnlockState: BiometricUnlockState = BiometricUnlockState.Disabled,
  biometricAccountName: String? = null,
  biometricAccountEmail: String? = null,
  onBiometricUnlock: () -> Unit = {},
  onBiometricLogin: suspend () -> Boolean = { false },
  onUsePasswordFallback: () -> Unit = onSignOut,
  showFingerprintEnrollOffer: Boolean = false,
  onEnrollFingerprintOffer: () -> Unit = {},
  onDismissFingerprintEnrollOffer: () -> Unit = {},
) {
  val systemDark = isSystemInDarkTheme()
  val resolvedDark = when (themeMode) {
    AppPreferences.THEME_DARK -> true
    AppPreferences.THEME_LIGHT -> false
    else -> systemDark
  }
  val stringTable = MaharaniStrings.forCode(languageCode)
  val lifecycleOwner = LocalLifecycleOwner.current
  DisposableEffect(lifecycleOwner) {
    val observer = LifecycleEventObserver { _, event ->
      // Fires on launch and on every return to the foreground; the view model
      // throttles the actual network check.
      if (event == Lifecycle.Event.ON_START) onAppForegrounded()
    }
    lifecycleOwner.lifecycle.addObserver(observer)
    onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
  }
  val uiPrefs = AppUiPreferencesState(
    themeMode = themeMode,
    languageCode = languageCode,
    onThemeModeChange = onChangeThemeMode,
    onLanguageChange = onChangeLanguage,
  )

  val coroutineScope = rememberCoroutineScope()
  // The user tapped "use password instead": show the password form even
  // though a fingerprint is enrolled. Reset once signed in again.
  var passwordFormRequested by remember { mutableStateOf(false) }
  LaunchedEffect(sessionState) {
    if (sessionState is SessionState.Authenticated) passwordFormRequested = false
  }

  CompositionLocalProvider(
    MaharaniText.LocalStrings provides stringTable,
    MaharaniText.LocalUiPreferences provides uiPrefs,
  ) {
    MaharaniTheme(darkTheme = resolvedDark) {
      Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
      ) {
        Box(modifier = Modifier.fillMaxSize()) {
          when (sessionState) {
          SessionState.Restoring -> BrandSplash()

          is SessionState.Authenticated -> when (val gate = biometricUnlockState) {
            // Fingerprint login enrolled: the verified session stays hidden
            // behind the login screen until a fingerprint (or the password
            // fallback) opens it. No auto-prompt: this IS the login screen,
            // the user taps the fingerprint button.
            is BiometricUnlockState.Locked -> FingerprintLoginScreen(
              accountName = biometricAccountName,
              accountEmail = biometricAccountEmail,
              errorMessage = gate.errorMessage,
              busy = false,
              onFingerprintClick = onBiometricUnlock,
              onPasswordClick = {
                passwordFormRequested = true
                onUsePasswordFallback()
              },
            )

            // Only an unlock prompt covers the workspace; enrol/disable
            // prompts (Security screen) run over the live shell.
            is BiometricUnlockState.Prompting ->
              if (gate.purpose == PromptPurpose.UNLOCK) {
                FingerprintLoginScreen(
                  accountName = biometricAccountName,
                  accountEmail = biometricAccountEmail,
                  errorMessage = null,
                  busy = true,
                  onFingerprintClick = {},
                  onPasswordClick = {},
                )
              } else {
                AuthenticatedShell(
                  snapshot = sessionState.snapshot,
                  onSignOut = onSignOut,
                )
              }

            // Vault not read yet (cold start): never flash content first.
            BiometricUnlockState.Unknown -> BrandSplash()

            else -> {
              AuthenticatedShell(
                snapshot = sessionState.snapshot,
                onSignOut = onSignOut,
              )
              if (showFingerprintEnrollOffer) {
                FingerprintEnrollOfferDialog(
                  onEnroll = onEnrollFingerprintOffer,
                  onDismiss = onDismissFingerprintEnrollOffer,
                )
              }
            }
          }

          is SessionState.Unavailable -> ConnectionProblemScreen(
            message = sessionState.message,
            retryable = sessionState.retryable,
            onRetry = onRetrySession,
            onSignOut = onSignOut,
            storageFailure = sessionState.storageFailure,
          )

          is SessionState.SignedOut -> when (sessionState.reason) {
            SignOutReason.NEVER_SIGNED_IN,
            SignOutReason.SIGNED_OUT,
            SignOutReason.SESSION_EXPIRED,
            -> {
              val fingerprintGate = biometricUnlockState
              val showFingerprintLogin =
                !passwordFormRequested &&
                  (fingerprintGate is BiometricUnlockState.Locked ||
                    fingerprintGate is BiometricUnlockState.Prompting)
              if (showFingerprintLogin) {
                FingerprintLoginScreen(
                  accountName = biometricAccountName,
                  accountEmail = biometricAccountEmail,
                  errorMessage =
                    (fingerprintGate as? BiometricUnlockState.Locked)?.errorMessage,
                  busy = fingerprintGate is BiometricUnlockState.Prompting,
                  onFingerprintClick = { coroutineScope.launch { onBiometricLogin() } },
                  onPasswordClick = { passwordFormRequested = true },
                )
              } else if (
                showWelcome && sessionState.reason == SignOutReason.NEVER_SIGNED_IN
              ) {
                WelcomeScreen(onGetStarted = onCompleteWelcome)
              } else {
                AuthFlowScreen(
                  onSignedIn = onSignedIn,
                  onSignOut = onSignOut,
                )
              }
            }

            else -> SessionGateScreen(
              reason = sessionState.reason,
              onRetry = onRetrySession,
              onSignOut = onSignOut,
            )
            }
          }

          // Root-level update surface: shown over whatever session state the app
          // is in, because a mandatory security update must not depend on a
          // successful sign-in.
          AppUpdateSurface(
            state = updateState,
            onUpdateNow = onUpdateNow,
            onLater = onUpdateLater,
            onInstall = onInstallUpdate,
            onOpenSettings = onOpenInstallSettings,
            onRetry = onRetryUpdate,
            onDismissFailure = onDismissUpdateFailure,
          )
        }
      }
    }
  }
}
