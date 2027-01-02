package com.mahamayatraders.feature.orders.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class UpiPayTest {
  @Test
  fun `builds a complete pay link with encoded fields`() {
    assertEquals(
      "upi://pay?pa=maharanitraders%40paytm&pn=Maharani%20Traders&am=2450.50&cu=INR&tn=Order%20MM-1042",
      UpiPay.buildUri(
        upiId = "maharanitraders@paytm",
        payeeName = "Maharani Traders",
        amountPaise = 245_050,
        note = "Order MM-1042",
      ),
    )
  }

  @Test
  fun `omits amount and note when not provided`() {
    assertEquals(
      "upi://pay?pa=shop%40paytm&cu=INR",
      UpiPay.buildUri(upiId = "shop@paytm", payeeName = "", amountPaise = 0, note = null),
    )
    assertEquals(
      "upi://pay?pa=shop%40paytm&cu=INR",
      UpiPay.buildUri(upiId = "shop@paytm", payeeName = "  ", amountPaise = -5, note = " "),
    )
  }

  @Test
  fun `amount formatting matches the web builder`() {
    assertEquals("0.00", UpiPay.formatAmount(0))
    assertEquals("0.05", UpiPay.formatAmount(5))
    assertEquals("1.00", UpiPay.formatAmount(100))
    assertEquals("1500.50", UpiPay.formatAmount(150_050))
  }

  @Test
  fun `truncates overlong payee names and notes`() {
    val uri = UpiPay.buildUri(
      upiId = "shop@paytm",
      payeeName = "x".repeat(80),
      amountPaise = 100,
      note = "y".repeat(120),
    )
    val params = uri.substringAfter("?").split("&").associate {
      it.substringBefore("=") to it.substringAfter("=")
    }
    assertEquals(50, params["pn"]!!.length)
    assertEquals(80, params["tn"]!!.length)
  }
}
