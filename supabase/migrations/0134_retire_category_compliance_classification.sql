-- ============================================================================
-- 0134: Retire the category compliance classification (owner request).
--
-- 0086 made `categories.compliance_scope` (cosmetics | fmcg | food_blocked |
-- unapproved) the legal gate for whether a category may hold products at all:
-- a BEFORE trigger restricted who could set it, the products publication
-- trigger refused inserts into unclassified categories, the retail RLS policy
-- hid unclassified categories, and sale eligibility required the product's
-- regulatory classification and its review to match the category scope.
--
-- The owner has directed that this feature be removed entirely: a category
-- name is not a legal classification, and the gate blocked ordinary catalog
-- work. This migration therefore:
--   1. drops the category-scope trigger and its function,
--   2. removes the category-scope checks from the product publication
--      trigger, the product-review approval assertion, the sale-eligibility
--      function and the product-draft submission RPC,
--   3. replaces the categories_read RLS policy with a plain is_active read,
--   4. recreates the compliance review report view without the
--      unclassified-category branch, and
--   5. drops the four compliance_scope* columns (values discarded).
--
-- What deliberately does NOT change: product-level regulatory classification
-- (0087: products.regulatory_classification, Super-Admin-set with a reason)
-- and the product/seller compliance review workflows. Sale eligibility now
-- couples the product's own classification to its approved review directly,
-- with no category-scope term.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Drop the category-scope enforcement trigger.
-- ---------------------------------------------------------------------------
drop trigger if exists trg_enforce_category_compliance_scope on public.categories;
drop function if exists public.enforce_category_compliance_scope();

-- ---------------------------------------------------------------------------
-- 2. Product review approval assertion: no category-scope agreement check.
--    (Latest body was 0086; only the v_scope validation block is removed.
--    The cosmetics/FMCG evidence branches key off the review's own
--    category_scope value, which the application now derives from the
--    product's regulatory classification.)
-- ---------------------------------------------------------------------------
create or replace function public.assert_product_compliance_approvable(p_review public.product_compliance_reviews)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_required boolean;
begin
  if char_length(btrim(p_review.applicability_reason)) < 3 then
    raise exception 'The reviewer must record an applicability decision and reason.' using errcode = '22023';
  end if;
  if p_review.expires_at is not null and p_review.expires_at <= clock_timestamp() then
    raise exception 'An approved product review cannot already be expired.' using errcode = '22023';
  end if;

  if p_review.category_scope = 'cosmetics' then
    foreach v_required in array array[
      public.compliance_boolean(p_review.applicability, 'batch_expiry_required'),
      public.compliance_boolean(p_review.applicability, 'manufacturing_licence_required'),
      public.compliance_boolean(p_review.applicability, 'import_registration_required')
    ] loop
      if v_required is null then
        raise exception 'Cosmetics approval requires explicit applicability decisions.' using errcode = '22023';
      end if;
    end loop;
    if nullif(btrim(p_review.manufacturer_or_importer), '') is null
       or nullif(btrim(p_review.country_of_origin), '') is null
       or nullif(btrim(p_review.net_contents), '') is null
       or nullif(btrim(p_review.ingredients), '') is null
       or nullif(btrim(p_review.warnings), '') is null
       or nullif(btrim(p_review.supplier_invoice_reference), '') is null
       or not public.product_compliance_has_evidence(p_review.product_id, 'supplier_invoice')
       or not public.product_compliance_has_evidence(p_review.product_id, 'label_photo') then
      raise exception 'Cosmetics approval is missing core label, source, manufacturer, origin, contents, ingredients or warning evidence.' using errcode = '23514';
    end if;
    if public.compliance_boolean(p_review.applicability, 'batch_expiry_required') then
      if nullif(btrim(p_review.batch_identifier), '') is null or p_review.expiry_date is null or p_review.expiry_date <= current_date then
        raise exception 'This cosmetics product requires a current batch and expiry record.' using errcode = '23514';
      end if;
    end if;
    if public.compliance_boolean(p_review.applicability, 'manufacturing_licence_required')
       and (nullif(btrim(p_review.manufacturing_licence_reference), '') is null
            or not public.product_compliance_has_evidence(p_review.product_id, 'manufacturing_licence')) then
      raise exception 'Manufacturing licence evidence is required for this cosmetics product.' using errcode = '23514';
    end if;
    if public.compliance_boolean(p_review.applicability, 'import_registration_required')
       and (nullif(btrim(p_review.import_registration_reference), '') is null
            or not public.product_compliance_has_evidence(p_review.product_id, 'import_registration')) then
      raise exception 'Import-registration evidence is required for this cosmetics product.' using errcode = '23514';
    end if;
  else
    v_required := public.compliance_boolean(p_review.applicability, 'country_of_origin_required');
    if v_required is null then
      raise exception 'FMCG approval requires a country-of-origin applicability decision.' using errcode = '22023';
    end if;
    if p_review.mrp is null or p_review.selling_price is null
       or nullif(btrim(p_review.net_quantity), '') is null
       or nullif(btrim(p_review.uqc), '') is null
       or nullif(btrim(p_review.pack_size), '') is null
       or nullif(btrim(p_review.manufacturer_or_importer), '') is null
       or nullif(btrim(p_review.consumer_care_details), '') is null
       or not public.product_compliance_has_evidence(p_review.product_id, 'label_photo') then
      raise exception 'FMCG approval is missing MRP/price, quantity/UQC, pack, manufacturer, consumer-care or label evidence.' using errcode = '23514';
    end if;
    if v_required and (nullif(btrim(p_review.country_of_origin), '') is null
                       or not public.product_compliance_has_evidence(p_review.product_id, 'country_of_origin')) then
      raise exception 'Country-of-origin evidence is required for this FMCG product.' using errcode = '23514';
    end if;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Sale eligibility: product classification coupled directly to its review.
--    (Latest body was 0087; the category-scope terms are removed and the
--    review's recorded scope must now match the product classification.)
-- ---------------------------------------------------------------------------
create or replace function public.product_has_sale_eligible_compliance(p_product_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1
    from public.products p
    join public.categories c on c.id = p.category_id
    join public.product_compliance_reviews r on r.product_id = p.id
    where p.id = p_product_id
      and c.is_active
      and (
        (p.regulatory_classification = 'cosmetics' and r.category_scope = 'cosmetics')
        or (p.regulatory_classification = 'non_food_fmcg' and r.category_scope = 'fmcg')
      )
      and p.regulatory_classification_reviewed_by is not null
      and p.regulatory_classification_reviewed_at is not null
      and r.review_status = 'approved'
      and r.approved_product_revision = p.compliance_revision
      and r.approved_review_fingerprint = public.product_compliance_review_fingerprint(r)
      and (r.expires_at is null or r.expires_at > clock_timestamp())
  );
$$;

-- ---------------------------------------------------------------------------
-- 4. Product publication trigger: no category-scope refusal on insert or
--    category change. Publication still requires sale eligibility (above).
--    (Latest body was 0086; only the v_scope block is removed.)
-- ---------------------------------------------------------------------------
create or replace function public.enforce_product_compliance_publication()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'UPDATE' and old.is_active and new.is_active
     and (new.name is distinct from old.name
       or new.brand_id is distinct from old.brand_id
       or new.category_id is distinct from old.category_id
       or new.unit is distinct from old.unit
       or new.units_per_case is distinct from old.units_per_case
       or new.base_price is distinct from old.base_price
       or new.gst_percent is distinct from old.gst_percent
       or new.hsn_code is distinct from old.hsn_code
       or new.barcode is distinct from old.barcode) then
    raise exception 'PRODUCT_REVIEW_REQUIRED: deactivate the product and resubmit its compliance review before changing sale-relevant product facts.' using errcode = '23514';
  end if;
  if (tg_op = 'INSERT' and new.is_active)
     or (tg_op = 'UPDATE' and new.is_active and (
       new.is_active is distinct from old.is_active
       or new.category_id is distinct from old.category_id
     )) then
    if not public.product_has_sale_eligible_compliance(new.id) then
      raise exception 'PRODUCT_COMPLIANCE_REQUIRED: product publication requires an approved, unexpired Cosmetics/FMCG compliance review.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Category-change revision bump: taxonomy edits (name/parent) still
--    invalidate product reviews; the retired scope column no longer counts.
--    (Latest body was 0087.)
-- ---------------------------------------------------------------------------
create or replace function public.bump_product_revision_from_category_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.name is distinct from old.name
     or new.parent_id is distinct from old.parent_id then
    update public.products
       set compliance_revision = compliance_revision + 1
     where category_id = new.id;
  end if;
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Draft submission: any existing category may be chosen. (Latest body
--    was 0130; the CATALOG_CATEGORY_BLOCKED scope check is removed.)
-- ---------------------------------------------------------------------------
create or replace function public.submit_product_draft(p_draft_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_draft public.product_drafts%rowtype;
begin
  if not (public.is_business_admin() or public.is_super_admin()) then
    raise exception 'DRAFT_FORBIDDEN: only the Business Admin (or the Super Admin) may submit a product draft.' using errcode = '42501';
  end if;

  select * into v_draft from public.product_drafts where id = p_draft_id for update;
  if not found then
    raise exception 'DRAFT_NOT_FOUND: no product draft with that id.' using errcode = 'P0002';
  end if;
  if v_draft.created_by is distinct from auth.uid() and not public.is_super_admin() then
    raise exception 'DRAFT_FORBIDDEN: this draft belongs to another account.' using errcode = '42501';
  end if;
  if v_draft.status not in ('draft', 'rejected') then
    raise exception 'DRAFT_STATE: only a draft or a rejected draft can be submitted (status is %).', v_draft.status using errcode = '22023';
  end if;
  if v_draft.category_id is null then
    raise exception 'DRAFT_INCOMPLETE: choose a category before submitting.' using errcode = '22023';
  end if;

  update public.product_drafts
     set status = 'submitted',
         submitted_at = now(),
         review_note = null,
         updated_at = now()
   where id = p_draft_id;

  return jsonb_build_object('id', p_draft_id, 'status', 'submitted');
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Retail catalogue read: active categories are visible; no scope term.
-- ---------------------------------------------------------------------------
drop policy if exists "categories_read" on public.categories;
create policy "categories_read" on public.categories for select using (
  public.is_staff_or_above()
  or is_active
);

-- ---------------------------------------------------------------------------
-- 8. Compliance review report: the unclassified-category branch is gone;
--    product rows now describe the review's recorded scope.
-- ---------------------------------------------------------------------------
create or replace view public.catalog_compliance_review_report
with (security_invoker = true)
as
select
  'product'::text as record_type,
  p.id as record_id,
  p.name as record_name,
  coalesce(r.review_status, 'missing_review') || ':' || coalesce(r.category_scope, 'missing_category') as issue,
  p.created_at as recorded_at
from public.products p
left join public.categories c on c.id = p.category_id
left join public.product_compliance_reviews r on r.product_id = p.id
where p.is_active and not public.product_is_sale_eligible(p.id)
union all
select
  'seller_offer'::text,
  so.id,
  so.id::text,
  case
    when not public.product_is_sale_eligible(so.product_id) then 'product_not_eligible'
    when not public.seller_is_trade_eligible(so.seller_id) then 'seller_not_eligible'
    else 'not_trade_eligible'
  end,
  so.created_at
from public.seller_offers so
where so.is_active and so.moderation_status = 'approved'
  and (not public.product_is_sale_eligible(so.product_id)
       or not public.seller_is_trade_eligible(so.seller_id));

revoke all on public.catalog_compliance_review_report from public, anon, authenticated;

comment on view public.catalog_compliance_review_report is
  'Non-mutating review report for products/offers needing Phase 2D compliance decisions; it does not certify or alter historical data.';

-- ---------------------------------------------------------------------------
-- 9. Drop the classification columns (constraints go with them).
-- ---------------------------------------------------------------------------
alter table public.categories
  drop constraint if exists categories_compliance_scope_check,
  drop constraint if exists categories_compliance_scope_reason_check;

alter table public.categories
  drop column if exists compliance_scope,
  drop column if exists compliance_scope_reason,
  drop column if exists compliance_scope_reviewed_by,
  drop column if exists compliance_scope_reviewed_at;
