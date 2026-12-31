/**
 * WhatsApp Cloud API (Meta) delivery for queued notifications.
 *
 * `lib/notifications/notify.ts` writes a `notification_logs` row first
 * (status 'queued'), then — for the WhatsApp channel only — attempts this
 * sender. Delivery is REAL only when the owner has configured Meta
 * credentials in the environment:
 *
 *   WHATSAPP_TOKEN              permanent System-User access token
 *   WHATSAPP_PHONE_NUMBER_ID    WhatsApp Business phone number ID
 *   WHATSAPP_API_VERSION        optional, defaults to v21.0
 *
 * Without them the sender reports `skipped` and the row stays `queued` —
 * nothing is faked, dropped or marked delivered. Delivery/read receipts
 * come back through `/api/webhooks` (Meta webhook format) and update the
 * same rows by `provider_message_id` (the `wamid` returned here).
 *
 * Business messages outside a 24-hour customer-service window require an
 * approved template on Meta's side; free-form text is what this sender
 * sends, which is valid inside an open session (e.g. replies to retailer
 * messages) and for the utility templates the owner adds later.
 */
import { createHmac, timingSafeEqual } from 'node:crypto';

export interface WhatsAppEnv {
  token?: string;
  phoneNumberId?: string;
  apiVersion?: string;
}

export function readWhatsAppEnv(source: NodeJS.ProcessEnv = process.env): WhatsAppEnv {
  const token = source.WHATSAPP_TOKEN?.trim();
  const phoneNumberId = source.WHATSAPP_PHONE_NUMBER_ID?.trim();
  const apiVersion = source.WHATSAPP_API_VERSION?.trim();
  return {
    ...(token ? { token } : {}),
    ...(phoneNumberId ? { phoneNumberId } : {}),
    ...(apiVersion ? { apiVersion } : {}),
  };
}

export function isWhatsAppConfigured(env: WhatsAppEnv = readWhatsAppEnv()): boolean {
  return Boolean(env.token && env.phoneNumberId);
}

/**
 * Normalize a stored phone number to the digits-only international format
 * the WhatsApp API expects (country code + number, no `+`, spaces or
 * punctuation). Ten-digit Indian numbers gain the `91` country code;
 * an 11-digit number with a leading trunk `0` has the `0` dropped first.
 * Returns null for anything that cannot be a real WhatsApp number.
 */
export function normalizeWhatsAppPhone(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  let digits = raw.replace(/\D/g, '');
  if (digits.startsWith('00')) digits = digits.slice(2);
  if (digits.length === 10) {
    digits = `91${digits}`;
  } else if (digits.length === 11 && digits.startsWith('0')) {
    digits = `91${digits.slice(1)}`;
  }
  return /^\d{11,15}$/.test(digits) ? digits : null;
}

export function buildWhatsAppTextMessage(to: string, body: string) {
  return {
    messaging_product: 'whatsapp',
    recipient_type: 'individual',
    to,
    type: 'text',
    text: { body },
  } as const;
}

/** Extract the provider message id (`wamid.…`) from a send response. */
export function parseWhatsAppMessageId(json: unknown): string | null {
  if (!json || typeof json !== 'object') return null;
  const messages = (json as { messages?: unknown }).messages;
  if (!Array.isArray(messages) || messages.length === 0) return null;
  const first = messages[0] as { id?: unknown } | null;
  return typeof first?.id === 'string' && first.id ? first.id : null;
}

function extractProviderErrorMessage(json: unknown): string | null {
  if (!json || typeof json !== 'object') return null;
  const error = (json as { error?: { message?: unknown } }).error;
  return typeof error?.message === 'string' && error.message
    ? error.message.slice(0, 200)
    : null;
}

export type WhatsAppSendResult =
  | { outcome: 'sent'; providerId: string }
  | { outcome: 'skipped'; reason: string }
  | { outcome: 'failed'; error: string };

/**
 * Send one free-form WhatsApp text message. Never throws: every failure
 * mode is a typed result the caller persists onto the queue row. The
 * provider error text is truncated and never includes the message body
 * or the recipient number.
 */
export async function sendWhatsAppText(
  input: { to: string; body: string },
  deps: { fetchFn?: typeof fetch; env?: WhatsAppEnv } = {},
): Promise<WhatsAppSendResult> {
  const env = deps.env ?? readWhatsAppEnv();
  if (!env.token || !env.phoneNumberId) {
    return { outcome: 'skipped', reason: 'WhatsApp Cloud API credentials are not configured.' };
  }
  const to = normalizeWhatsAppPhone(input.to);
  if (!to) {
    return { outcome: 'failed', error: 'Recipient phone number is not a valid WhatsApp number.' };
  }
  const bodyText = input.body.trim();
  if (!bodyText) {
    return { outcome: 'failed', error: 'WhatsApp message body is empty.' };
  }

  const fetchFn = deps.fetchFn ?? fetch;
  const version = env.apiVersion || 'v21.0';
  let response: Response;
  try {
    response = await fetchFn(
      `https://graph.facebook.com/${version}/${env.phoneNumberId}/messages`,
      {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${env.token}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(buildWhatsAppTextMessage(to, bodyText)),
      },
    );
  } catch (cause) {
    return {
      outcome: 'failed',
      error: `WhatsApp request failed: ${cause instanceof Error ? cause.message : 'network error'}`.slice(0, 300),
    };
  }

  let json: unknown = null;
  try {
    json = await response.json();
  } catch {
    json = null;
  }

  if (!response.ok) {
    const providerMessage = extractProviderErrorMessage(json);
    return {
      outcome: 'failed',
      error: `WhatsApp API HTTP ${response.status}${providerMessage ? `: ${providerMessage}` : ''}`.slice(0, 300),
    };
  }

  const providerId = parseWhatsAppMessageId(json);
  if (!providerId) {
    return { outcome: 'failed', error: 'WhatsApp API response did not include a message id.' };
  }
  return { outcome: 'sent', providerId };
}

/** Verify Meta's `x-hub-signature-256` webhook signature (constant-time). */
export function verifyMetaWebhookSignature(
  rawBody: string,
  signatureHeader: string | null,
  appSecret: string,
): boolean {
  if (!signatureHeader || !appSecret) return false;
  const expected = `sha256=${createHmac('sha256', appSecret).update(rawBody, 'utf8').digest('hex')}`;
  const a = Buffer.from(expected);
  const b = Buffer.from(signatureHeader);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

export interface MetaStatusUpdate {
  providerId: string;
  status: 'sent' | 'delivered' | 'failed';
  error?: string;
}

/**
 * Extract delivery-status updates from a Meta webhook payload of the
 * shape `entry[].changes[].value.statuses[]`. `read` receipts fold into
 * `delivered` (the queue has no separate read state). Unknown statuses
 * and malformed entries are skipped, never guessed.
 */
export function extractMetaStatusUpdates(payload: unknown): MetaStatusUpdate[] {
  const updates: MetaStatusUpdate[] = [];
  if (!payload || typeof payload !== 'object') return updates;
  const entries = (payload as { entry?: unknown }).entry;
  if (!Array.isArray(entries)) return updates;

  for (const entry of entries) {
    const changes = (entry as { changes?: unknown } | null)?.changes;
    if (!Array.isArray(changes)) continue;
    for (const change of changes) {
      const statuses = (change as { value?: { statuses?: unknown } } | null)?.value?.statuses;
      if (!Array.isArray(statuses)) continue;
      for (const raw of statuses) {
        const status = raw as { id?: unknown; status?: unknown; errors?: unknown } | null;
        if (!status || typeof status.id !== 'string' || !status.id) continue;
        if (status.status === 'sent') {
          updates.push({ providerId: status.id, status: 'sent' });
        } else if (status.status === 'delivered' || status.status === 'read') {
          updates.push({ providerId: status.id, status: 'delivered' });
        } else if (status.status === 'failed') {
          const firstError = Array.isArray(status.errors)
            ? (status.errors[0] as { title?: unknown; message?: unknown } | undefined)
            : undefined;
          const detail =
            (typeof firstError?.title === 'string' && firstError.title) ||
            (typeof firstError?.message === 'string' && firstError.message) ||
            'WhatsApp delivery failed';
          updates.push({ providerId: status.id, status: 'failed', error: String(detail).slice(0, 300) });
        }
      }
    }
  }
  return updates;
}
