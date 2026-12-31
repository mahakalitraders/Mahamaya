import 'server-only';
import { randomUUID } from 'node:crypto';
import { createClient, createServiceRoleClient } from '@/lib/supabase/server';
import type { Database } from '@/types/database.types';
import {
  isWhatsAppConfigured,
  normalizeWhatsAppPhone,
  sendWhatsAppText,
} from './whatsapp';

export type NotificationChannel = 'whatsapp' | 'sms' | 'push' | 'in_app';

/**
 * Explicit retailer-facing order, payment, wallet and promotional messages
 * respect the matching preference. Critical/account notices and legacy
 * unclassified transactional messages remain deliverable. The preferences are
 * for the in-app feed; external channel queues retain their existing behavior.
 */
export type NotificationCategory = 'transactional' | 'account' | 'order' | 'payment' | 'wallet' | 'promotional';

export interface NotifyInput {
  recipientId: string;
  title: string;
  body: string;
  /**
   * Text persisted in the outbound channel queue (`notification_logs`)
   * instead of `body`. REQUIRED whenever `body` contains a secret (e.g. a
   * delivery OTP): the queue is an operational log, so secrets must never be
   * written there. The in-app notification (recipient-only RLS) keeps `body`.
   */
  channelBody?: string;
  linkUrl?: string;
  category?: NotificationCategory;
}

type NotificationInsert = Database['public']['Tables']['notifications']['Insert'];
type NotificationLogInsert = Database['public']['Tables']['notification_logs']['Insert'];
type PreferenceColumn = 'order_updates' | 'payment_updates' | 'wallet_updates' | 'offer_updates';
const PREFERENCE_COLUMNS: Partial<Record<NotificationCategory, PreferenceColumn>> = {
  order: 'order_updates',
  payment: 'payment_updates',
  wallet: 'wallet_updates',
  promotional: 'offer_updates',
};

/**
 * Notification architecture (real DB writes; WhatsApp delivery is wired
 * behind Meta Cloud API credentials — see lib/notifications/whatsapp.ts):
 *
 * 1. `createInAppNotification` writes to `notifications`, which the
 *    recipient sees immediately via Supabase Realtime (Notification
 *    Center — Phase 2 UI).
 * 2. `queueChannelNotification` writes a `notification_logs` row with
 *    status 'queued'. For the WhatsApp channel, when the Meta Cloud API
 *    credentials are configured, delivery is attempted immediately and
 *    the row is updated to 'sent' | 'failed' with the provider message
 *    id; delivery receipts then arrive through /api/webhooks. Without
 *    credentials the row simply stays 'queued' — nothing is faked.
 *    SMS and push remain queue-only until their providers are wired.
 *
 * Deliberately no demo sends, no fake provider responses — this is
 * the pipeline, not a simulation of it.
 *
 * Both inserts below are explicitly typed against the real Insert
 * shape, then passed through an `unknown` cast at the call site only
 * — the same targeted workaround used in lib/auth/actions.ts for the
 * `.insert()` overload quirk that can resolve to `never[]`.
 */

export async function createInAppNotification(input: NotifyInput) {
  const supabase = (await createClient());

  const preferenceColumn = input.category ? PREFERENCE_COLUMNS[input.category] : undefined;

  // `account`, unclassified/legacy transactional notices, admins, and
  // recipients without a preferences row remain unaffected. A preference
  // read failure is fail-open so a settings outage cannot suppress a notice.
  if (preferenceColumn) {
    try {
      const { data: prefs } = await supabase
        .from('retailer_notification_prefs')
        .select('order_updates, payment_updates, wallet_updates, offer_updates')
        .eq('retailer_id', input.recipientId)
        .maybeSingle<{
          order_updates: boolean;
          payment_updates: boolean;
          wallet_updates: boolean;
          offer_updates: boolean;
        }>();
      if (prefs && prefs[preferenceColumn] === false) return;
    } catch {
      // On any prefs read failure, deliver — missing prefs row means "on".
    }
  }

  const payload: NotificationInsert = {
    recipient_id: input.recipientId,
    title: input.title,
    body: input.body,
    link_url: input.linkUrl ?? null,
  };
  const { error } = await supabase.from('notifications').insert(payload as unknown as never);
  if (error) throw new Error(`Failed to create notification: ${error.message}`);
}

export async function queueChannelNotification(
  channel: Exclude<NotificationChannel, 'in_app'>,
  input: NotifyInput
) {
  const supabase = (await createClient());
  const logId = randomUUID();
  const payload: NotificationLogInsert = {
    id: logId,
    recipient_id: input.recipientId,
    channel,
    status: 'queued',
    payload: { title: input.title, body: input.channelBody ?? input.body, link_url: input.linkUrl ?? null },
  };
  const { error } = await supabase.from('notification_logs').insert(payload as unknown as never);
  if (error) throw new Error(`Failed to queue ${channel} notification: ${error.message}`);

  // WhatsApp delivery is best-effort and must never break the caller's
  // flow (usually an order mutation that already succeeded). Without
  // configured Meta credentials the row stays 'queued' for a later pass.
  if (channel === 'whatsapp') {
    try {
      await attemptWhatsAppDelivery({
        logId,
        recipientId: input.recipientId,
        title: input.title,
        body: input.channelBody ?? input.body,
      });
    } catch (deliveryError) {
      console.error(
        'WhatsApp delivery attempt failed before completion:',
        deliveryError instanceof Error ? deliveryError.message : 'unknown error'
      );
    }
  }
}

type NotificationLogPatch = Partial<Database['public']['Tables']['notification_logs']['Insert']>;

/** Privileged client for queue bookkeeping; null when unconfigured. */
function notificationAdminClient(): Awaited<ReturnType<typeof createClient>> | null {
  try {
    return createServiceRoleClient() as unknown as Awaited<ReturnType<typeof createClient>>;
  } catch {
    return null;
  }
}

/** Best-effort status update on a queued row; never throws to the caller. */
async function updateNotificationLog(logId: string, patch: NotificationLogPatch): Promise<void> {
  try {
    const client = notificationAdminClient() ?? (await createClient());
    await client.from('notification_logs').update(patch as never).eq('id', logId);
  } catch {
    // The queued row remains the operational record either way.
  }
}

/** The recipient's stored profile phone, read privileged-first. */
async function resolveRecipientPhone(recipientId: string): Promise<string | null> {
  const readPhone = async (client: Awaited<ReturnType<typeof createClient>>): Promise<string | null> => {
    const { data } = await client
      .from('profiles')
      .select('phone')
      .eq('id', recipientId)
      .maybeSingle<{ phone: string | null }>();
    return data?.phone ?? null;
  };
  try {
    const admin = notificationAdminClient();
    if (admin) return await readPhone(admin);
  } catch {
    // Fall through to the caller's own session client below.
  }
  try {
    return await readPhone(await createClient());
  } catch {
    return null;
  }
}

async function attemptWhatsAppDelivery(args: {
  logId: string;
  recipientId: string;
  title: string;
  body: string;
}): Promise<void> {
  if (!isWhatsAppConfigured()) return;

  const to = normalizeWhatsAppPhone(await resolveRecipientPhone(args.recipientId));
  if (!to) {
    await updateNotificationLog(args.logId, {
      status: 'failed',
      error: 'Recipient has no valid WhatsApp phone number on their profile.',
    });
    return;
  }

  const text = args.title && args.body !== args.title ? `${args.title}\n\n${args.body}` : args.body;
  const result = await sendWhatsAppText({ to, body: text });
  if (result.outcome === 'sent') {
    await updateNotificationLog(args.logId, {
      status: 'sent',
      provider_message_id: result.providerId,
      error: null,
    });
  } else if (result.outcome === 'failed') {
    await updateNotificationLog(args.logId, {
      status: 'failed',
      error: result.error.slice(0, 300),
    });
  }
  // 'skipped' cannot happen here (configuration was checked above), and a
  // skipped row would simply remain 'queued' if it ever did.
}

/**
 * Convenience wrapper: raises an in-app notification and queues the
 * same message on WhatsApp, mirroring how order-status updates should
 * reach a retailer in Phase 2.
 */
export async function notifyOrderEvent(input: NotifyInput) {
  await createInAppNotification(input);
  await queueChannelNotification('whatsapp', input);
}
