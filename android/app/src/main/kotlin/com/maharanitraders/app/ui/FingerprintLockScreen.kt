package com.maharanitraders.app.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.maharanitraders.core.designsystem.theme.MaharaniDimens

/** Test tags for the fingerprint lock surface. */
object FingerprintLockTags {
  const val SCREEN = "fingerprint_lock_screen"
  const val UNLOCK = "fingerprint_lock_unlock"
  const val USE_PASSWORD = "fingerprint_lock_password"
  const val ERROR = "fingerprint_lock_error"
}

/**
 * Shown instead of the signed-in workspace while fingerprint unlock is
 * enrolled but locked. The session underneath is untouched — this screen
 * only gates its visibility until a fingerprint opens the vault seal.
 */
@Composable
fun FingerprintLockScreen(
  errorMessage: String?,
  onUnlock: () -> Unit,
  onUsePassword: () -> Unit,
  modifier: Modifier = Modifier,
) {
  FingerprintLockContent(
    errorMessage = errorMessage,
    onUnlock = onUnlock,
    onUsePassword = onUsePassword,
    modifier = modifier,
  )
}

@Composable
fun FingerprintLockContent(
  errorMessage: String?,
  onUnlock: () -> Unit,
  onUsePassword: () -> Unit,
  modifier: Modifier = Modifier,
) {
  val primary = MaterialTheme.colorScheme.primary
  Column(
    modifier = modifier
      .fillMaxSize()
      .padding(MaharaniDimens.pageGutter)
      .testTag(FingerprintLockTags.SCREEN),
    horizontalAlignment = Alignment.CenterHorizontally,
    verticalArrangement = Arrangement.spacedBy(MaharaniDimens.spaceLg, Alignment.CenterVertically),
  ) {
    FingerprintMark(color = primary)
    Text(
      "Unlock Mahamaya",
      style = MaterialTheme.typography.headlineSmall,
      fontWeight = FontWeight.SemiBold,
    )
    Text(
      "Use your fingerprint to continue. No password needed.",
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
        modifier = Modifier.testTag(FingerprintLockTags.ERROR),
      )
    }
    Button(
      onClick = onUnlock,
      modifier = Modifier.fillMaxWidth().testTag(FingerprintLockTags.UNLOCK),
    ) {
      Text("Use fingerprint")
    }
    TextButton(
      onClick = onUsePassword,
      modifier = Modifier.testTag(FingerprintLockTags.USE_PASSWORD),
    ) {
      Text("Use password instead")
    }
  }
}

/**
 * Concentric-ridge fingerprint mark drawn with Canvas strokes — no icon
 * font dependency, themed with the brand primary colour.
 */
@Composable
private fun FingerprintMark(color: androidx.compose.ui.graphics.Color) {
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
