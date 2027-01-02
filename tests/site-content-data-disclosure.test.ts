import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { createMigratedDb } from './helpers/pg-harness';

const MIGRATION = 'supabase/migrations/0137_disclose_collected_information_in_terms.sql';
const ROLLBACK = 'supabase/rollbacks/0137_disclose_collected_information_in_terms.down.sql';
const up = readFileSync(MIGRATION, 'utf8');
const down = readFileSync(ROLLBACK, 'utf8');

async function disclosureCount(db: Awaited<ReturnType<typeof createMigratedDb>>) {
  const { rows } = await db.query<{ count: number }>(
    `select count(*)::int as count
       from public.site_page_sections s
       join public.site_pages p on p.id = s.page_id
      where p.slug = 'terms' and s.heading = 'Information we collect'`,
  );
  return rows[0]!.count;
}

describe('Terms data-collection disclosure (0137)', () => {
  it('adds the actual data categories only to an eligible draft and is idempotent', async () => {
    const db = await createMigratedDb({ lastMigration: '0136_retire_product_compliance_gate.sql' });
    try {
      await db.exec(up);
      expect(await disclosureCount(db)).toBe(1);

      const { rows } = await db.query<{
        status: string;
        has_snapshot: boolean;
        body: string;
        bullets: string;
      }>(
        `select p.status,
                p.published_snapshot is not null as has_snapshot,
                array_to_string(s.body, ' ') as body,
                array_to_string(s.bullets, ' ') as bullets
           from public.site_pages p
           join public.site_page_sections s on s.page_id = p.id
          where p.slug = 'terms' and s.heading = 'Information we collect'`,
      );
      expect(rows).toHaveLength(1);
      expect(rows[0]!.status).toBe('draft');
      expect(rows[0]!.has_snapshot).toBe(false);
      for (const text of [
        'name, mobile number, email',
        'billing and delivery addresses',
        'order and purchase history',
        'Cash on Delivery collection and payment status',
        'AI shopping preference',
        'Vercel Web Analytics',
        'salted session hash',
        'Privacy Policy',
      ]) {
        expect(`${rows[0]!.body} ${rows[0]!.bullets}`).toContain(text);
      }

      // Replaying the migration must not duplicate the disclosure.
      await db.exec(up);
      expect(await disclosureCount(db)).toBe(1);

      // The rollback removes only this exact draft section.
      await db.exec(down);
      expect(await disclosureCount(db)).toBe(0);
      await db.exec(up);
      expect(await disclosureCount(db)).toBe(1);

      // A published snapshot is never rewritten by this content migration.
      const { rows: pageRows } = await db.query<{ id: string }>(
        `select id from public.site_pages where slug = 'terms'`,
      );
      const pageId = pageRows[0]!.id;
      await db.query(
        `update public.site_pages
            set status = 'published', published_at = now(),
                published_snapshot = public.site_page_snapshot(id)
          where id = $1`,
        [pageId],
      );
      const before = await db.query<{ snapshot: string }>(
        `select published_snapshot::text as snapshot from public.site_pages where id = $1`,
        [pageId],
      );
      await db.exec(up);
      const after = await db.query<{ snapshot: string }>(
        `select published_snapshot::text as snapshot from public.site_pages where id = $1`,
        [pageId],
      );
      expect(after.rows[0]!.snapshot).toBe(before.rows[0]!.snapshot);
    } finally {
      await db.close();
    }
  }, 180_000);

  it('does not contain a verification or publication shortcut', () => {
    expect(up).not.toMatch(/verificationStatus|verification_status|isGstRegistered/i);
    expect(up).not.toMatch(/published_snapshot\s*=/i);
    expect(up).not.toMatch(/status\s*=\s*'published'/i);
    expect(up).toContain("p.status = 'draft'");
    expect(up).toContain("n.review_status = 'owner_review_pending'");
  });
});
