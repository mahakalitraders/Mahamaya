/**
 * UPI deep-link payments (upi://pay).
 *
 * Retailers pay an order directly from their own UPI app (PhonePe / GPay /
 * Paytm / BHIM) into the business UPI ID the owner configured in Business
 * Settings. There is no payment-gateway middleman and no money touches the
 * platform: the retailer shares the payment reference with the salesman,
 * and staff record the receipt through the existing order-payment
 * confirmation flow (which already supports the `upi` method).
 *
 * A VPA (virtual payment address) is `handle@psp`, e.g. `shop@paytm` or
 * `9876543210@okhdfcbank`. The PSP handle is a single label — no dots.
 */
export const UPI_ID_REGEX = /^[A-Za-z0-9._-]{2,}@[A-Za-z][A-Za-z0-9]{1,}$/;

export function isValidUpiId(value: unknown): value is string {
  return typeof value === 'string' && UPI_ID_REGEX.test(value.trim());
}

export interface UpiPayParams {
  /** Payee VPA, e.g. `maharanitraders@paytm`. Must have passed isValidUpiId. */
  vpa: string;
  /** Display name shown in the UPI app (business public brand name). */
  payeeName?: string | null;
  /** Amount in paise; omitted from the link when null or not positive. */
  amountPaise?: number | null;
  /** Transaction note, e.g. `Order MM-1042`. */
  note?: string | null;
}

/** Format paise as a rupee string with exactly two decimals, e.g. 150050 -> "1500.50". */
export function formatUpiAmount(amountPaise: number): string {
  const safe = Math.trunc(Math.abs(amountPaise));
  const rupees = Math.floor(safe / 100);
  const paise = safe % 100;
  return `${rupees}.${String(paise).padStart(2, '0')}`;
}

/**
 * Build a `upi://pay` deep link. Pure and dependency-free so the web pages,
 * the mobile API serializer and tests all share one definition.
 */
export function buildUpiPayUri(params: UpiPayParams): string {
  const parts: string[] = [`pa=${encodeURIComponent(params.vpa.trim())}`];
  const payeeName = params.payeeName?.trim().replace(/\s+/g, ' ');
  if (payeeName) {
    parts.push(`pn=${encodeURIComponent(payeeName.slice(0, 50))}`);
  }
  if (
    params.amountPaise != null &&
    Number.isSafeInteger(params.amountPaise) &&
    params.amountPaise > 0
  ) {
    parts.push(`am=${formatUpiAmount(params.amountPaise)}`);
  }
  parts.push('cu=INR');
  const note = params.note?.trim().replace(/\s+/g, ' ');
  if (note) {
    parts.push(`tn=${encodeURIComponent(note.slice(0, 80))}`);
  }
  return `upi://pay?${parts.join('&')}`;
}
