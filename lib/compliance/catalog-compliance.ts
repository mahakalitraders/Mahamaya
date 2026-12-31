import 'server-only';

import type { createClient } from '@/lib/supabase/server';

/**
 * CATEGORY GATE FOR PRODUCT WRITES
 * -------------------------------
 * Products may be created in any existing, active category. Category-level
 * compliance classification (`categories.compliance_scope`, migration 0086)
 * was retired by migration 0134 at the owner's request: a category name is
 * not a legal classification, and the scope gate blocked ordinary catalog
 * work. What remains is the useful part — tell the operator exactly which
 * field is wrong (missing category, unknown id, inactive category, unreadable
 * row) instead of a generic compliance failure.
 *
 * Product-level regulatory classification and compliance reviews (0087) are
 * a separate workflow and are unchanged; see product-review-actions.ts.
 */

type CategoryComplianceRow = {
  id: string;
  name: string | null;
  is_active: boolean;
};

export type ComplianceGate =
  | { ok: true }
  | {
      ok: false;
      error: string;
      /** The exact column the operator must fix, for a field-level message. */
      field:
        | 'categoryId'
        | 'categories'
        | 'categories.is_active';
      /** Machine-readable cause so the UI can offer the fix, not just complain. */
      cause: 'missing' | 'inactive' | 'unreadable';
    };

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Friendly server-action guard for product form/import callers: the category
 * must exist and be active. (Category compliance classification was retired
 * by migration 0134; there is no scope left to check.)
 */
export async function checkAllowedCatalogCategory(
  supabase: Awaited<ReturnType<typeof createClient>>,
  categoryId: string
): Promise<ComplianceGate> {
  // The typed client's builder is narrowed locally so this module does not
  // depend on the generated database types for a three-column read.
  const categories = supabase.from('categories' as never) as unknown as {
    select: (columns: string) => {
      eq: (column: 'id', value: string) => {
        maybeSingle: <T>() => Promise<{ data: T | null; error: { message: string } | null }>;
      };
    };
  };
  const id = (categoryId ?? '').trim();
  if (!id) {
    return {
      ok: false,
      error: 'Select a category before saving the product.',
      field: 'categoryId',
      cause: 'missing',
    };
  }
  // A non-UUID id can never match a row; say so instead of reporting a failed
  // compliance lookup, which sent operators hunting for a configuration bug.
  if (!UUID_RE.test(id)) {
    return {
      ok: false,
      error: 'The selected category identifier is not valid. Reload the product form and pick the category again.',
      field: 'categoryId',
      cause: 'missing',
    };
  }

  const { data, error } = await categories
    .select('id, name, is_active')
    .eq('id', id)
    .maybeSingle<CategoryComplianceRow>();

  if (error) {
    return {
      ok: false,
      error: `The category could not be read (${error.message}). Check that the category still exists and try again.`,
      field: 'categories',
      cause: 'unreadable',
    };
  }
  if (!data) {
    return {
      ok: false,
      error: 'That category no longer exists. Pick another category.',
      field: 'categories',
      cause: 'missing',
    };
  }
  if (!data.is_active) {
    return {
      ok: false,
      error: `The category “${data.name ?? data.id}” is inactive. Activate it in Categories & Brands, or pick another category.`,
      field: 'categories.is_active',
      cause: 'inactive',
    };
  }

return { ok: true };
}

/**
 * Publication preflight. It is intentionally duplicated by the product
 * trigger so direct PostgREST, import, mobile, service-role and future APIs
 * cannot bypass it. The message now says which review is missing rather than
 * asserting a generic "compliance" failure.
 */
export async function checkProductCanBeSold(
  supabase: Awaited<ReturnType<typeof createClient>>,
  productId: string
): Promise<{ ok: true } | { ok: false; error: string }> {
  const rpc = supabase.rpc as unknown as (
    fn: string,
    args: Record<string, unknown>
  ) => Promise<{ data: unknown; error: unknown | null }>;
  const { data, error } = await rpc('product_is_sale_eligible', { p_product_id: productId });
  if (error || data !== true) {
    return {
      ok: false,
      error:
        'This product cannot be published yet. It needs an approved, unexpired product compliance review and a regulatory classification (Cosmetics or non-food FMCG) recorded on the product page.',
    };
  }
  return { ok: true };
}

/** Same preflight for offer writers; activation/moderation/order triggers remain authoritative. */
export async function checkSellerCanTrade(
  supabase: Awaited<ReturnType<typeof createClient>>,
  sellerId: string
): Promise<{ ok: true } | { ok: false; error: string }> {
  const rpc = supabase.rpc as unknown as (
    fn: string,
    args: Record<string, unknown>
  ) => Promise<{ data: unknown; error: unknown | null }>;
  const { data, error } = await rpc('seller_is_trade_eligible', { p_seller_id: sellerId });
  if (error || data !== true) {
    return {
      ok: false,
      error: 'This seller has no approved, unexpired seller compliance review, so it cannot publish or fulfil new marketplace offers.',
    };
  }
  return { ok: true };
}
