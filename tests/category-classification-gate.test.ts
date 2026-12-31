import { describe, expect, it, vi } from 'vitest';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const root = join(__dirname, '..');
const read = (path: string) => readFileSync(join(root, path), 'utf8');

vi.mock('server-only', () => ({}));

import { checkAllowedCatalogCategory } from '@/lib/compliance/catalog-compliance';

const CATEGORY_ID = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

/**
 * Stub of the exact chain the gate uses:
 * from('categories').select(cols).eq('id', id).maybeSingle()
 */
function categoryClient(row: unknown, error: { message: string } | null = null) {
  const captured: { columns?: string; filter?: [string, string] } = {};
  return {
    captured,
    client: {
      from: (table: 'categories') => {
        expect(table).toBe('categories');
        return {
          select: (columns: string) => {
            captured.columns = columns;
            return {
              eq: (column: 'id', value: string) => {
                captured.filter = [column, value];
                return { maybeSingle: async () => ({ data: row, error }) };
              },
            };
          },
        };
      },
    },
  };
}

describe('category gate — readable, field-specific failures', () => {
  it('accepts an existing active category', async () => {
    const { client } = categoryClient({
      id: CATEGORY_ID,
      name: 'Serums',
      is_active: true,
    });
    await expect(checkAllowedCatalogCategory(client as never, CATEGORY_ID)).resolves.toEqual({
      ok: true,
    });
  });

  it('accepts a category regardless of its name (0134 retired classification)', async () => {
    // Before 0134 a "Beverages" row could be refused as food_blocked/unapproved;
    // category names are no longer a legal classification at all.
    const { client } = categoryClient({
      id: CATEGORY_ID,
      name: 'Beverages',
      is_active: true,
    });
    await expect(checkAllowedCatalogCategory(client as never, CATEGORY_ID)).resolves.toEqual({
      ok: true,
    });
  });

  it('names categories.is_active when the category is inactive', async () => {
    const { client } = categoryClient({
      id: CATEGORY_ID,
      name: 'Retired',
      is_active: false,
    });
    const result = await checkAllowedCatalogCategory(client as never, CATEGORY_ID);
    expect(result.ok).toBe(false);
    if (result.ok) throw new Error('expected refusal');
    expect(result.field).toBe('categories.is_active');
    expect(result.cause).toBe('inactive');
  });

  it('reports a genuinely missing category as missing, not as a compliance failure', async () => {
    const { client } = categoryClient(null);
    const result = await checkAllowedCatalogCategory(client as never, CATEGORY_ID);
    expect(result.ok).toBe(false);
    if (result.ok) throw new Error('expected refusal');
    expect(result.cause).toBe('missing');
    expect(result.error).toMatch(/no longer exists/);
  });

  it('rejects a non-UUID category id before querying', async () => {
    // `from` is reached by the helper's typed-client scaffolding, so assert on
    // the actual read: no `select('...categories columns...')` may be issued.
    const select = vi.fn();
    const from = vi.fn(() => ({ select }));
    const result = await checkAllowedCatalogCategory({ from } as never, 'not-a-uuid');
    expect(result.ok).toBe(false);
    if (result.ok) throw new Error('expected refusal');
    expect(result.field).toBe('categoryId');
    expect(select).not.toHaveBeenCalled();
  });

  it('surfaces the database message when the read itself fails', async () => {
    const { client } = categoryClient(null, { message: 'permission denied for table categories' });
    const result = await checkAllowedCatalogCategory(client as never, CATEGORY_ID);
    expect(result.ok).toBe(false);
    if (result.ok) throw new Error('expected refusal');
    expect(result.cause).toBe('unreadable');
    expect(result.error).toContain('permission denied');
  });
});

describe('product creation path is not blocked by the retired dashboard', () => {
  it('createProductAction gates on the category, never on launch readiness', () => {
    const source = read('lib/admin/products-actions.ts');
    expect(source).toContain('checkAllowedCatalogCategory');
    expect(source).not.toContain('isOrderingReady');
    expect(source).not.toContain('ORDERING_NOT_ENABLED');
    expect(source).not.toContain('ordering_launch_readiness');
  });

  it('the product form lists active categories and does not pre-filter by scope', () => {
    const source = read('app/admin/products/new/page.tsx');
    expect(source).toContain("from('categories').select('id, name').eq('is_active', true)");
    expect(source).not.toContain('compliance_scope');
  });

  it('the category edit screen has no compliance classification UI (0134)', () => {
    const page = read('app/admin/catalog/categories/[id]/page.tsx');
    expect(page).not.toContain('CategoryComplianceScopeForm');
    expect(page).not.toContain('compliance_scope');
    expect(page).not.toContain('Compliance classification');
    expect(existsSync(join(root, 'components/admin/category-compliance-scope-form.tsx'))).toBe(false);
  });

  it('no server action exposes category compliance classification (0134)', () => {
    const source = read('lib/admin/master-data-actions.ts');
    expect(source).not.toContain('setCategoryComplianceScopeAction');
    expect(source).not.toContain('compliance_scope');
  });
});
