import { createHmac } from 'node:crypto';
import { describe, expect, it, vi } from 'vitest';
import {
  buildWhatsAppTextMessage,
  extractMetaStatusUpdates,
  isWhatsAppConfigured,
  normalizeWhatsAppPhone,
  parseWhatsAppMessageId,
  sendWhatsAppText,
  verifyMetaWebhookSignature,
  type WhatsAppEnv,
} from '@/lib/notifications/whatsapp';

const CONFIGURED: WhatsAppEnv = { token: 'test-token', phoneNumberId: '1234567890' };

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

describe('normalizeWhatsAppPhone', () => {
  it('normalizes common Indian formats to country-code digits', () => {
    expect(normalizeWhatsAppPhone('9876543210')).toBe('919876543210');
    expect(normalizeWhatsAppPhone('+91 98765 43210')).toBe('919876543210');
    expect(normalizeWhatsAppPhone('919876543210')).toBe('919876543210');
    expect(normalizeWhatsAppPhone('09876543210')).toBe('919876543210');
    expect(normalizeWhatsAppPhone('0091-9876543210')).toBe('919876543210');
  });

  it('rejects unusable values', () => {
    for (const raw of ['', '   ', '12345', 'abc', null, undefined, 919876543210, {}]) {
      expect(normalizeWhatsAppPhone(raw), String(raw)).toBeNull();
    }
  });
});

describe('buildWhatsAppTextMessage / parseWhatsAppMessageId', () => {
  it('builds the Meta text-message payload', () => {
    expect(buildWhatsAppTextMessage('919876543210', 'Order confirmed')).toEqual({
      messaging_product: 'whatsapp',
      recipient_type: 'individual',
      to: '919876543210',
      type: 'text',
      text: { body: 'Order confirmed' },
    });
  });

  it('extracts the wamid from a send response and rejects junk', () => {
    expect(
      parseWhatsAppMessageId({ messages: [{ id: 'wamid.ABC123' }] }),
    ).toBe('wamid.ABC123');
    expect(parseWhatsAppMessageId({ messages: [] })).toBeNull();
    expect(parseWhatsAppMessageId({})).toBeNull();
    expect(parseWhatsAppMessageId(null)).toBeNull();
    expect(parseWhatsAppMessageId({ messages: [{ id: 42 }] })).toBeNull();
  });
});

describe('isWhatsAppConfigured', () => {
  it('requires both token and phone number id', () => {
    expect(isWhatsAppConfigured(CONFIGURED)).toBe(true);
    expect(isWhatsAppConfigured({ token: 't' })).toBe(false);
    expect(isWhatsAppConfigured({ phoneNumberId: '1' })).toBe(false);
    expect(isWhatsAppConfigured({})).toBe(false);
  });
});

describe('sendWhatsAppText', () => {
  it('skips without credentials and never calls the network', async () => {
    const fetchFn = vi.fn(async () => jsonResponse(200, {}));
    const result = await sendWhatsAppText(
      { to: '9876543210', body: 'Hello' },
      { fetchFn, env: {} },
    );
    expect(result.outcome).toBe('skipped');
    expect(fetchFn).not.toHaveBeenCalled();
  });

  it('sends and returns the provider message id', async () => {
    const fetchFn = vi.fn(async (url: unknown, init?: RequestInit) => {
      expect(String(url)).toBe('https://graph.facebook.com/v21.0/1234567890/messages');
      expect((init?.headers as Record<string, string>).Authorization).toBe('Bearer test-token');
      const sent = JSON.parse(String(init?.body)) as { to: string; text: { body: string } };
      expect(sent.to).toBe('919876543210');
      expect(sent.text.body).toBe('Namaste');
      return jsonResponse(200, { messages: [{ id: 'wamid.XYZ' }] });
    });
    const result = await sendWhatsAppText(
      { to: '98765 43210', body: 'Namaste' },
      { fetchFn, env: CONFIGURED },
    );
    expect(result).toEqual({ outcome: 'sent', providerId: 'wamid.XYZ' });
  });

  it('maps provider HTTP errors to a failed result without the body', async () => {
    const fetchFn = vi.fn(async () =>
      jsonResponse(400, { error: { message: 'Invalid phone number' } }),
    );
    const result = await sendWhatsAppText(
      { to: '9876543210', body: 'secret order text' },
      { fetchFn, env: CONFIGURED },
    );
    expect(result.outcome).toBe('failed');
    if (result.outcome === 'failed') {
      expect(result.error).toContain('400');
      expect(result.error).not.toContain('secret order text');
      expect(result.error).not.toContain('9876543210');
    }
  });

  it('rejects invalid recipients and empty bodies before any network call', async () => {
    const fetchFn = vi.fn(async () => jsonResponse(200, {}));
    expect(
      (await sendWhatsAppText({ to: '123', body: 'Hi' }, { fetchFn, env: CONFIGURED })).outcome,
    ).toBe('failed');
    expect(
      (await sendWhatsAppText({ to: '9876543210', body: '  ' }, { fetchFn, env: CONFIGURED })).outcome,
    ).toBe('failed');
    expect(fetchFn).not.toHaveBeenCalled();
  });
});

describe('verifyMetaWebhookSignature', () => {
  const secret = 'app-secret';
  const body = '{"entry":[]}';
  const good = `sha256=${createHmac('sha256', secret).update(body, 'utf8').digest('hex')}`;

  it('accepts a correct signature and rejects tampering', () => {
    expect(verifyMetaWebhookSignature(body, good, secret)).toBe(true);
    expect(verifyMetaWebhookSignature(`${body} `, good, secret)).toBe(false);
    expect(verifyMetaWebhookSignature(body, 'sha256=deadbeef', secret)).toBe(false);
    expect(verifyMetaWebhookSignature(body, null, secret)).toBe(false);
    expect(verifyMetaWebhookSignature(body, good, '')).toBe(false);
  });
});

describe('extractMetaStatusUpdates', () => {
  it('extracts sent/delivered/read/failed statuses from a Meta payload', () => {
    const payload = {
      entry: [
        {
          changes: [
            {
              value: {
                statuses: [
                  { id: 'wamid.1', status: 'sent', timestamp: '1' },
                  { id: 'wamid.2', status: 'delivered', timestamp: '2' },
                  { id: 'wamid.3', status: 'read', timestamp: '3' },
                  {
                    id: 'wamid.4',
                    status: 'failed',
                    errors: [{ title: 'Message undeliverable' }],
                  },
                  { id: 'wamid.5', status: 'accepted', timestamp: '4' },
                  { status: 'sent' },
                ],
              },
            },
            { value: {} },
          ],
        },
        { changes: [] },
      ],
    };
    expect(extractMetaStatusUpdates(payload)).toEqual([
      { providerId: 'wamid.1', status: 'sent' },
      { providerId: 'wamid.2', status: 'delivered' },
      { providerId: 'wamid.3', status: 'delivered' },
      { providerId: 'wamid.4', status: 'failed', error: 'Message undeliverable' },
    ]);
  });

  it('returns an empty list for malformed payloads', () => {
    expect(extractMetaStatusUpdates(null)).toEqual([]);
    expect(extractMetaStatusUpdates({})).toEqual([]);
    expect(extractMetaStatusUpdates({ entry: 'nope' })).toEqual([]);
    expect(extractMetaStatusUpdates('text')).toEqual([]);
  });
});
