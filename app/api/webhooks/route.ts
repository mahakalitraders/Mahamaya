import { NextResponse, type NextRequest } from 'next/server';
import { createServiceRoleClient } from '@/lib/supabase/server';
import {
  extractMetaStatusUpdates,
  verifyMetaWebhookSignature,
} from '@/lib/notifications/whatsapp';
import { secretMatches } from '@/lib/notifications/webhook-secret';

/**
 * Inbound webhook receiver.
 *
 * Two kinds of senders land here:
 *
 * 1. Meta WhatsApp Cloud API — GET performs the hub verification handshake
 *    (`hub.mode` / `hub.verify_token` / `hub.challenge` against
 *    WHATSAPP_VERIFY_TOKEN); POST carries delivery receipts
 *    (`entry[].changes[].value.statuses[]`), authenticated by the
 *    `x-hub-signature-256` HMAC when WHATSAPP_APP_SECRET is set. Receipts
 *    update `notification_logs` by `provider_message_id` (the `wamid`
 *    stored when the message was sent).
 * 2. Generic shared-secret receivers (SMS gateway delivery reports,
 *    future payment callbacks) — authenticated by the `x-webhook-secret`
 *    header against WEBHOOK_SECRET, acknowledged, and logged by shape
 *    only. Provider payloads can carry phone numbers and message text,
 *    which must not end up in deployment logs.
 */
export function GET(request: NextRequest) {
  const params = request.nextUrl.searchParams;
  const mode = params.get('hub.mode');
  const token = params.get('hub.verify_token');
  const challenge = params.get('hub.challenge');
  const expected = process.env.WHATSAPP_VERIFY_TOKEN?.trim();
  if (mode === 'subscribe' && expected && challenge && secretMatches(token, expected)) {
    return new Response(challenge, {
      status: 200,
      headers: { 'Content-Type': 'text/plain' },
    });
  }
  return NextResponse.json({ error: 'Forbidden' }, { status: 403 });
}

export async function POST(request: NextRequest) {
  const rawBody = await request.text();
  let body: unknown = null;
  try {
    body = JSON.parse(rawBody);
  } catch {
    body = null;
  }

  // Meta WhatsApp webhook payloads are the only ones carrying an `entry` array.
  if (
    body !== null &&
    typeof body === 'object' &&
    Array.isArray((body as { entry?: unknown }).entry)
  ) {
    const appSecret = process.env.WHATSAPP_APP_SECRET?.trim();
    if (
      appSecret &&
      !verifyMetaWebhookSignature(
        rawBody,
        request.headers.get('x-hub-signature-256'),
        appSecret,
      )
    ) {
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    }

    const updates = extractMetaStatusUpdates(body);
    if (updates.length > 0) {
      try {
        const supabase = createServiceRoleClient();
        for (const update of updates) {
          const patch = update.error
            ? { status: update.status, error: update.error }
            : { status: update.status };
          await supabase
            .from('notification_logs')
            .update(patch as never)
            .eq('provider_message_id', update.providerId);
        }
      } catch (error) {
        console.error(
          'WhatsApp status processing failed:',
          error instanceof Error ? error.message : 'unknown error',
        );
      }
    }
    return NextResponse.json({ received: true });
  }

  // Generic shared-secret receivers. Authentication precedes body handling,
  // exactly as before.
  if (!secretMatches(request.headers.get('x-webhook-secret'), process.env.WEBHOOK_SECRET)) {
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  }
  if (body === null) {
    return NextResponse.json({ error: 'Invalid JSON body' }, { status: 400 });
  }

  console.info(
    'Webhook received. Payload keys:',
    typeof body === 'object' ? Object.keys(body as Record<string, unknown>) : typeof body,
  );

  return NextResponse.json({ received: true });
}
