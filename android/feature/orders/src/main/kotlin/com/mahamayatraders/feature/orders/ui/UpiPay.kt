package com.mahamayatraders.feature.orders.ui

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import com.mahamayatraders.feature.orders.OrderPaymentInfo
import java.net.URLEncoder

/**
 * UPI deep-link payments (upi://pay) for retailer orders.
 *
 * Mirrors the web builder in `lib/payments/upi.ts`: the business UPI ID and
 * amount come from the server (order detail `payment` block); this file
 * only formats the link and opens the retailer's UPI app. Money settles
 * directly into the business bank account — the platform never custodies
 * it — and staff confirm the payment afterwards through the existing
 * payment-confirmation workflow.
 */
object UpiPay {
  fun buildUri(upiId: String, payeeName: String, amountPaise: Long, note: String?): String {
    val params = mutableListOf("pa=${encode(upiId.trim())}")
    payeeName.trim().replace(Regex("\\s+"), " ").takeIf { it.isNotEmpty() }?.let {
      params += "pn=${encode(it.take(50))}"
    }
    if (amountPaise > 0) {
      params += "am=${formatAmount(amountPaise)}"
    }
    params += "cu=INR"
    note?.trim()?.replace(Regex("\\s+"), " ")?.takeIf { it.isNotEmpty() }?.let {
      params += "tn=${encode(it.take(80))}"
    }
    return params.joinToString("&", prefix = "upi://pay?")
  }

  fun formatAmount(amountPaise: Long): String {
    val rupees = amountPaise / 100
    val paise = amountPaise % 100
    return "$rupees.${paise.toString().padStart(2, '0')}"
  }

  private fun encode(value: String): String =
    URLEncoder.encode(value, "UTF-8").replace("+", "%20")
}

/**
 * Open the retailer's UPI app with [payment] prefilled. When no UPI app is
 * installed, say so instead of failing silently.
 */
fun openUpiPayment(context: Context, payment: OrderPaymentInfo, note: String? = null) {
  val uri = UpiPay.buildUri(
    upiId = payment.upiId,
    payeeName = payment.payeeName,
    amountPaise = payment.amountPaise,
    note = note,
  )
  try {
    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uri)))
  } catch (error: ActivityNotFoundException) {
    Toast.makeText(context, "No UPI app found on this device", Toast.LENGTH_SHORT).show()
  }
}
