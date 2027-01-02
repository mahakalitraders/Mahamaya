package com.mahamayatraders.core.designsystem.theme

import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color

/**
 * Maharani Mart storefront brand accents from the approved shopper mockup:
 * bright mart orange for headers, hero and primary cart actions, and the
 * deep-purple bulk-buy banner. Kept beside [MaharaniPalette] (which is
 * generated from design/tokens.json) instead of editing the generated file.
 */
object MartBrand {
  /** Deepest hero stop — white display text stays legible on it. */
  val OrangeDeep = Color(0xFF7C2D12)

  /** Primary mart orange: app-bar ramp mid-stop, selected nav pill, cart actions. */
  val Orange600 = Color(0xFF9A3412)

  /** Bright hero end stop. */
  val Orange500 = Color(0xFFC2410C)

  /** Light orange accent word on the purple banner ("Bigger Savings."). */
  val OrangeLight = Color(0xFFFFB347)

  /** Header + hero ramp, deep stop first (top-left). */
  val HeroBrush: Brush = Brush.linearGradient(listOf(OrangeDeep, Orange600, Orange500))

  /** Selected bottom-nav pill ramp. */
  val NavBrush: Brush = Brush.linearGradient(listOf(Orange500, Orange600))

  /** "Bulk Buy. Bigger Savings." banner: royal purple into deep plum. */
  val BannerPurple: Brush = Brush.horizontalGradient(
    listOf(MaharaniPalette.Violet800, MaharaniPalette.Violet950),
  )
}
