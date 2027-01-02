-- 0136_retire_product_compliance_gate.sql
--
-- Retires the product & seller compliance gate (0086/0087) at the owner's
-- request: products no longer need a regulatory classification or an
-- approved compliance review to be published or ordered, and sellers no
-- longer need an approved compliance review to trade.
--
-- Verified empty before removal (2027-01-01): product_compliance_reviews,
-- product_compliance_evidence, seller_compliance_reviews,
-- seller_compliance_evidence and the compliance-evidence bucket all hold
-- 0 rows/objects, so dropping them loses no recorded data. The application
-- surfaces (admin panel, review actions, publish/order preflights) were
-- removed in the same change; this migration removes the database half:
--
--   1. The four live functions that consulted eligibility
--      (create_order_atomic_v2, marketplace_offer_quotes,
--      marketplace_offer_tiers, marketplace_offers_for_product) are
--      rewritten server-side from their current definitions with the
--      eligibility checks excised — no behaviour other than the gate
--      changes, and grants are preserved by CREATE OR REPLACE.
--   2. Every gate trigger on products/product_packs/brands/categories/
--      sellers/seller_offers/order_items is dropped.
--   3. The report view, all compliance helper/enforce functions, the six
--      compliance tables, the classification/revision columns on
--      products/sellers, and the private evidence bucket are dropped.
--
-- The seller-of-record order gate in lib/compliance/ordering-readiness.ts
-- (verified business identity + grievance contacts in platform_settings)
-- is a separate, retained control and is untouched by this migration, as
-- are GST/tax settings and invoice issuance.

begin;

-- ---------------------------------------------------------------------
-- 1) Excise eligibility checks from the four referencing functions.
--    Surgery runs on the live definitions so nothing else in these
--    business-critical bodies can drift.
-- ---------------------------------------------------------------------
do $$
declare
  v_def text;
  v_name text;
begin
  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = 'create_order_atomic_v2';

  v_def := regexp_replace(
    v_def,
    '\s*-- 0126: eligibility is PER SELLER.*?authorises another seller''s goods\.',
    E'\n      -- 0136: product/seller compliance gate retired at the owner''s request; eligibility checks removed.',
    'g');
  v_def := regexp_replace(
    v_def,
    '\s*if not public\.seller_is_trade_eligible\(v_offer_seller\) then[^;]*;\s*end if;',
    '',
    'g');
  v_def := regexp_replace(
    v_def,
    '\s*if not public\.product_is_sale_eligible\(v_offer_product\) then[^;]*;\s*end if;',
    '',
    'g');
  v_def := replace(v_def, 'CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION');
  execute v_def;

  foreach v_name in array array[
    'marketplace_offer_quotes',
    'marketplace_offers_for_product',
    'marketplace_offer_tiers'
  ] loop
    select pg_get_functiondef(p.oid) into v_def
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = v_name;
    v_def := regexp_replace(v_def, '\s*and public\.product_is_sale_eligible\(so\.product_id\)', '', 'g');
    v_def := regexp_replace(v_def, '\s*and public\.seller_is_trade_eligible\(so\.seller_id\)', '', 'g');
    v_def := replace(v_def, 'CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION');
    execute v_def;
  end loop;

end
$$;

-- ---------------------------------------------------------------------
-- 1b) RLS read policies that consulted eligibility: recreate them
--     without the gate term so the helper functions can be dropped.
-- ---------------------------------------------------------------------
drop policy if exists products_read on public.products;
create policy products_read on public.products
  for select to authenticated
  using (is_staff_or_above() or is_active);

drop policy if exists product_packs_read on public.product_packs;
create policy product_packs_read on public.product_packs
  for select to authenticated
  using (is_staff_or_above() or is_active);

-- ---------------------------------------------------------------------
-- 2) Gate triggers on live tables.
-- ---------------------------------------------------------------------
drop trigger if exists trg_compliance_order_item on public.order_items;
drop trigger if exists trg_compliance_product_pack_change on public.product_packs;
drop trigger if exists trg_0087_bump_product_revision_from_pack_change on public.product_packs;
drop trigger if exists trg_0087_bump_product_revision_from_brand_change on public.brands;
drop trigger if exists trg_0087_bump_product_revision_from_category_change on public.categories;
drop trigger if exists trg_compliance_product_publication on public.products;
drop trigger if exists trg_0087_enforce_product_regulatory_classification on public.products;
drop trigger if exists trg_0087_bump_product_compliance_revision on public.products;
drop trigger if exists trg_0087_audit_product_compliance_revision_invalidation on public.products;
drop trigger if exists trg_compliance_seller_offer on public.seller_offers;
drop trigger if exists trg_compliance_seller_activation on public.sellers;
drop trigger if exists trg_compliance_seller_profile_change on public.sellers;
drop trigger if exists trg_0087_bump_seller_compliance_revision on public.sellers;
drop trigger if exists trg_0087_audit_seller_compliance_revision_invalidation on public.sellers;

-- Triggers on the compliance tables themselves (their functions are
-- dropped in section 3, before the tables in section 4).
drop trigger if exists trg_0087_stamp_product_compliance_approval_revision on public.product_compliance_reviews;
drop trigger if exists trg_audit_product_compliance_review on public.product_compliance_reviews;
drop trigger if exists trg_enforce_product_compliance_review on public.product_compliance_reviews;
drop trigger if exists trg_0087_stamp_seller_compliance_approval_revision on public.seller_compliance_reviews;
drop trigger if exists trg_audit_seller_compliance_review on public.seller_compliance_reviews;
drop trigger if exists trg_enforce_seller_compliance_review on public.seller_compliance_reviews;
drop trigger if exists trg_0087_enforce_product_compliance_evidence_storage_binding on public.product_compliance_evidence;
drop trigger if exists trg_0087_enforce_seller_compliance_evidence_storage_binding on public.seller_compliance_evidence;

-- ---------------------------------------------------------------------
-- 3) Report view, then every compliance helper/enforce function.
-- ---------------------------------------------------------------------
drop view if exists public.catalog_compliance_review_report;

-- Storage policies that consulted the evidence helpers.
drop policy if exists compliance_evidence_read on storage.objects;
drop policy if exists compliance_evidence_write on storage.objects;

drop function if exists public.assert_product_compliance_approvable(public.product_compliance_reviews);
drop function if exists public.assert_seller_compliance_approvable(public.seller_compliance_reviews);
drop function if exists public.audit_product_compliance_review();
drop function if exists public.audit_product_compliance_revision_invalidation();
drop function if exists public.audit_seller_compliance_review();
drop function if exists public.audit_seller_compliance_revision_invalidation();
drop function if exists public.bump_product_compliance_revision();
drop function if exists public.bump_product_revision_from_brand_change();
drop function if exists public.bump_product_revision_from_category_change();
drop function if exists public.bump_product_revision_from_pack_change();
drop function if exists public.bump_seller_compliance_revision();
drop function if exists public.can_read_compliance_evidence_object(text);
drop function if exists public.can_write_compliance_evidence_object(text);
drop function if exists public.compliance_boolean(jsonb, text);
drop function if exists public.compliance_evidence_content_type_matches_key(text, text);
drop function if exists public.enforce_order_item_compliance();
drop function if exists public.enforce_product_compliance_evidence_storage_binding();
drop function if exists public.enforce_product_compliance_publication();
drop function if exists public.enforce_product_compliance_review();
drop function if exists public.enforce_product_pack_compliance_change();
drop function if exists public.enforce_product_regulatory_classification();
drop function if exists public.enforce_seller_compliance_activation();
drop function if exists public.enforce_seller_compliance_evidence_storage_binding();
drop function if exists public.enforce_seller_compliance_profile_change();
drop function if exists public.enforce_seller_compliance_review();
drop function if exists public.enforce_seller_offer_compliance();
drop function if exists public.get_catalog_compliance_review_report();
drop function if exists public.product_compliance_has_evidence(uuid, text);
drop function if exists public.product_compliance_review_fingerprint(public.product_compliance_reviews);
drop function if exists public.product_has_sale_eligible_compliance(uuid);
drop function if exists public.product_is_sale_eligible(uuid);
drop function if exists public.seller_compliance_has_evidence(uuid, text);
drop function if exists public.seller_compliance_review_fingerprint(public.seller_compliance_reviews);
drop function if exists public.seller_has_trade_eligible_compliance(uuid);
drop function if exists public.seller_is_trade_eligible(uuid);
drop function if exists public.stamp_product_compliance_approval_revision();
drop function if exists public.stamp_seller_compliance_approval_revision();

-- Fail loudly (whole migration rolls back) if any surviving function
-- still references the abolished eligibility helpers.
do $$
declare
  v_refs integer;
begin
  select count(*) into v_refs
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and (p.prosrc like '%product_is_sale_eligible%'
       or p.prosrc like '%seller_is_trade_eligible%');
  if v_refs > 0 then
    raise exception '0136 aborted: % surviving function(s) still reference abolished eligibility helpers', v_refs;
  end if;
end
$$;

-- ---------------------------------------------------------------------
-- 4) Compliance tables (verified empty; triggers/policies cascade).
-- ---------------------------------------------------------------------
drop table if exists public.product_compliance_evidence cascade;
drop table if exists public.product_compliance_review_audit cascade;
drop table if exists public.product_compliance_reviews cascade;
drop table if exists public.seller_compliance_evidence cascade;
drop table if exists public.seller_compliance_review_audit cascade;
drop table if exists public.seller_compliance_reviews cascade;

-- ---------------------------------------------------------------------
-- 5) Classification / revision columns the gate maintained.
-- ---------------------------------------------------------------------
alter table public.products
  drop column if exists regulatory_classification,
  drop column if exists regulatory_classification_reason,
  drop column if exists regulatory_classification_reviewed_by,
  drop column if exists regulatory_classification_reviewed_at,
  drop column if exists compliance_revision;

alter table public.sellers
  drop column if exists compliance_revision;

-- ---------------------------------------------------------------------
-- 6) Private evidence bucket (verified 0 objects).
--    Supabase restricts direct deletes on storage tables for API roles
--    (42501), so where that restriction applies the empty private bucket
--    is left in place to be removed via the Storage dashboard instead.
-- ---------------------------------------------------------------------
do $$
begin
  delete from storage.objects where bucket_id = 'compliance-evidence';
  delete from storage.buckets where id = 'compliance-evidence';
exception
  when insufficient_privilege then
    raise notice '0136: compliance-evidence bucket left in place (0 objects, private); delete via Storage dashboard.';
end
$$;

commit;
