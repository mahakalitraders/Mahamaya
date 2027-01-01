package com.maharanitraders.app.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.maharanitraders.core.designsystem.theme.MaharaniDimens

/** Test tags for the fingerprint login surface. */
object FingerprintLoginTags {
  const val SCREEN = "fingerprint_login_screen"
  const val ACCOUNT = "fingerprint_login_account"
  const val ERROR = "fingerprint_login_error"
  const val FINGERPRINT = "fingerprint_login_fingerprint"
  const val PASSWORD = "fingerprint_login_password"
}

/** Test tags for the one-time fingerprint enrolment offer dialog. */
object FingerprintOfferTags {
  const val ENROLL = "fingerprint_offer_enroll"
  const val DISMISS = "fingerprint_offer_dismiss"
}

/**
 * The login screen shown when fingerprint login is enrolled: the account is
 * remembered, so the user logs in with a fingerprint instead of typing the
 * email and password. When the session underneath is still valid this
 * screen simply gates it; when the session has expired, a successful
 * fingerprint lets the shell restore it. Password login stays one tap away
 * as the fallback.
 */
@Composable
fun FingerprintLoginScreen(
  accountName: String?,
  accountEmail: String?,
  errorMessage: String?,
  busy: Boolean,
  onFingerprintClick: () -> Unit,
  onPasswordClick: () -> Unit,
  modifier: Modifier = Modifier,
) {
  val primary = MaterialTheme.colorScheme.primary
  Column(
    modifier = modifier
      .fillMaxSize()
      .padding(MaharaniDimens.pageGutter)
      .testTag(FingerprintLoginTags.SCREEN),
    horizontalAlignment = Alignment.CenterHorizontally,
    verticalArrangement = Arrangement.spacedBy(MaharaniDimens.spaceLg, Alignment.CenterVertically),
  ) {
    FingerprintMark(color = primary)
    Text(
      "Welcome back",
      style = MaterialTheme.typography.headlineSmall,
      fontWeight = FontWeight.SemiBold,
    )
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
      if (!accountName.isNullOrBlank()) {
        Text(
          accountName,
          style = MaterialTheme.typography.titleMedium,
          fontWeight = FontWeight.SemiBold,
          textAlign = TextAlign.Center,
          modifier = Modifier.testTag(FingerprintLoginTags.ACCOUNT),
        )
      }
      if (!accountEmail.isNullOrBlank() && accountEmail != accountName) {
        Text(
          accountEmail,
          style = MaterialTheme.typography.bodyMedium,
          color = MaterialTheme.colorScheme.onSurfaceVariant,
          textAlign = TextAlign.Center,
          modifier = Modifier.testTag(FingerprintLoginTags.ACCOUNT),
        )
      }
    }
    Text(
      "Use your fingerprint to login. No password needed.",
      style = MaterialTheme.typography.bodyMedium,
      color = MaterialTheme.colorScheme.onSurfaceVariant,
      textAlign = TextAlign.Center,
    )
    if (errorMessage != null) {
      Text(
        errorMessage,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.error,
        textAlign = TextAlign.Center,
        modifier = Modifier.testTag(FingerprintLoginTags.ERROR),
      )
    }
    Button(
      onClick = onFingerprintClick,
      enabled = !busy,
      modifier = Modifier.fillMaxWidth().testTag(FingerprintLoginTags.FINGERPRINT),
    ) {
      Text(if (busy) "Waiting for fingerprint…" else "Login with fingerprint")
    }
    TextButton(
      onClick = onPasswordClick,
      enabled = !busy,
      modifier = Modifier.testTag(FingerprintLoginTags.PASSWORD),
    ) {
      Text("Use password instead")
    }
  }
}

/**
 * One-time offer after the first password sign-in on a fingerprint-capable
 * device: turn fingerprint login on now, or dismiss (Security settings can
 * turn it on later).
 */
@Composable
fun FingerprintEnrollOfferDialog(
  onEnroll: () -> Unit,
  onDismiss: () -> Unit,
) {
  AlertDialog(
    onDismissRequest = onDismiss,
    title = { Text("Turn on fingerprint login?") },
    text = {
      Text(
        "You're signed in with your password. Next time, open the app " +
          "with your fingerprint instead of typing your password every time.",
      )
    },
    dismissButton = {
      TextButton(
        onClick = onDismiss,
        modifier = Modifier.testTag(FingerprintOfferTags.DISMISS),
      ) {
        Text("Later")
      }
    },
    confirmButton = {
      Button(
        onClick = onEnroll,
        modifier = Modifier.testTag(FingerprintOfferTags.ENROLL),
      ) {
        Text("Turn on fingerprint")
      }
    },
  )
}

/**
 * Concentric-ridge fingerprint mark drawn with Canvas strokes — no icon
 * font dependency, themed with the brand primary colour.
 */
@Composable
private fun FingerprintMark(color: Color) {
  Canvas(modifier = Modifier.size(104.dp)) {
    val center = Offset(size.width / 2f, size.height / 2f)
    val strokeWidth = 7.dp.toPx()
    val baseRadius = size.minDimension / 2f - strokeWidth
    listOf(0.34f, 0.58f, 0.82f, 1f).forEach { fraction ->
      drawCircle(
        color = color,
        radius = baseRadius * fraction,
        center = center,
        style = Stroke(width = strokeWidth, cap = StrokeCap.Round),
      )
    }
    drawCircle(color = color, radius = strokeWidth * 0.9f, center = center)
  }
}
