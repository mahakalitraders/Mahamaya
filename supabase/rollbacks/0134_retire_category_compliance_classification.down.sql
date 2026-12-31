-- ============================================================================
-- DOWN for 0134: restore the category compliance classification feature.
-- Re-adds the compliance_scope* columns (scope VALUES ARE NOT RESTORED — every
-- category returns as 'unapproved' and must be re-classified by a Super Admin),
-- the 0086 trigger, and the pre-0134 bodies of every function 0134 rewrote.
-- ============================================================================

alter table public.categories
  add column if not exists compliance_scope text not null default 'unapproved',
  add column if not exists compliance_scope_reason text,
  add column if not exists compliance_scope_reviewed_by uuid references public.profiles(id),
  add column if not exists compliance_scope_reviewed_at timestamptz;

alter table public.categories
  drop constraint if exists categories_compliance_scope_check;
alter table public.categories
  add constraint categories_compliance_scope_check
  check (compliance_scope in ('cosmetics', 'fmcg', 'food_blocked', 'unapproved'));

alter table public.categories
  drop constraint if exists categories_compliance_scope_reason_check;
alter table public.categories
  add constraint categories_compliance_scope_reason_check
  check (compliance_scope_reason is null or char_length(btrim(compliance_scope_reason)) between 3 and 1000);

create or replace function public.enforce_category_compliance_scope()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_is_super_admin boolean := public.is_authenticated_super_admin();
begin
  if tg_op = 'INSERT' then
    -- Staff can create a taxonomy draft but it is unusable until a Super Admin
    -- classifies it. Direct API inserts cannot create an allowed category.
    if new.compliance_scope <> 'unapproved' and not v_is_super_admin then
      raise exception 'Only a Super Admin can classify a catalogue category.' using errcode = '42501';
    end if;
  elsif new.compliance_scope is distinct from old.compliance_scope
        or new.compliance_scope_reason is distinct from old.compliance_scope_reason then
    if not v_is_super_admin then
      raise exception 'Only a Super Admin can change catalogue compliance scope.' using errcode = '42501';
    end if;
  end if;
  if tg_op = 'UPDATE' and old.compliance_scope in ('cosmetics', 'fmcg')
     and (new.name is distinct from old.name or new.parent_id is distinct from old.parent_id)
     and not v_is_super_admin then
    raise exception 'Only a Super Admin can alter the taxonomy of an allowed catalogue category.' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' and new.compliance_scope in ('cosmetics', 'fmcg')
     and (new.name is distinct from old.name or new.parent_id is distinct from old.parent_id)
     and new.compliance_scope_reason is not distinct from old.compliance_scope_reason then
    raise exception 'Record an updated scope reason when changing an allowed catalogue category taxonomy.' using errcode = '22023';
  end if;

  if new.compliance_scope in ('cosmetics', 'fmcg')
     and lower(btrim(new.name)) ~ '(^|[^a-z])(food|foods|beverage|beverages|drink|drinks|edible)([^a-z]|$)' then
    raise exception 'Food categories cannot be classified as Cosmetics or FMCG.' using errcode = '23514';
  end if;

  if new.compliance_scope in ('cosmetics', 'fmcg') then
    if new.compliance_scope_reason is null or char_length(btrim(new.compliance_scope_reason)) < 3 then
      raise exception 'An owner-recorded scope reason is required for an allowed category.' using errcode = '22023';
    end if;
    new.compliance_scope_reviewed_by := auth.uid();
    new.compliance_scope_reviewed_at := clock_timestamp();
  elsif tg_op = 'INSERT' then
    new.compliance_scope_reviewed_by := null;
    new.compliance_scope_reviewed_at := null;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_category_compliance_scope on public.categories;
create trigger trg_enforce_category_compliance_scope
before insert or update on public.categories
for each row execute function public.enforce_category_compliance_scope();

create or replace function public.assert_product_compliance_approvable(p_review public.product_compliance_reviews)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_scope text;
  v_required boolean;
begin
  select c.compliance_scope into v_scope
  from public.products p join public.categories c on c.id = p.category_id
  where p.id = p_review.product_id;

  if v_scope is null or v_scope not in ('cosmetics', 'fmcg') or v_scope <> p_review.category_scope then
    raise exception 'Product approval requires an owner-classified Cosmetics or FMCG category.' using errcode = '23514';
  end if;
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
        (c.compliance_scope = 'cosmetics' and p.regulatory_classification = 'cosmetics')
        or (c.compliance_scope = 'fmcg' and p.regulatory_classification = 'non_food_fmcg')
      )
      and p.regulatory_classification_reviewed_by is not null
      and p.regulatory_classification_reviewed_at is not null
      and r.category_scope = c.compliance_scope
      and r.review_status = 'approved'
      and r.approved_product_revision = p.compliance_revision
      and r.approved_review_fingerprint = public.product_compliance_review_fingerprint(r)
      and (r.expires_at is null or r.expires_at > clock_timestamp())
  );
$$;

create or replace function public.enforce_product_compliance_publication()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_scope text;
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
  if tg_op = 'INSERT' or new.category_id is distinct from old.category_id then
    select compliance_scope into v_scope from public.categories where id = new.category_id;
    if v_scope is null or v_scope not in ('cosmetics', 'fmcg') then
      raise exception 'CATALOG_CATEGORY_BLOCKED: only owner-classified Cosmetics and FMCG categories may contain products.' using errcode = '23514';
    end if;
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

create or replace function public.bump_product_revision_from_category_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.compliance_scope is distinct from old.compliance_scope
     or new.name is distinct from old.name
     or new.parent_id is distinct from old.parent_id then
    update public.products
       set compliance_revision = compliance_revision + 1
     where category_id = new.id;
  end if;
  return new;
end;
$$;

create or replace function public.submit_product_draft(p_draft_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_draft public.product_drafts%rowtype;
  v_scope text;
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
    raise exception 'DRAFT_INCOMPLETE: choose a category before submitting — it decides the compliance scope.' using errcode = '22023';
  end if;

  -- Same rule as 0086: only owner-classified Cosmetics and FMCG categories.
  select compliance_scope into v_scope from public.categories where id = v_draft.category_id;
  if v_scope is null or v_scope not in ('cosmetics', 'fmcg') then
    raise exception 'CATALOG_CATEGORY_BLOCKED: only Cosmetics and non-food FMCG categories may hold products. This platform does not sell food.' using errcode = '23514';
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

drop policy if exists "categories_read" on public.categories;
create policy "categories_read" on public.categories for select using (
  public.is_staff_or_above()
  or (is_active and compliance_scope in ('cosmetics', 'fmcg'))
);

create or replace view public.catalog_compliance_review_report
with (security_invoker = true)
as
select
  'category'::text as record_type,
  c.id as record_id,
  c.name as record_name,
  c.compliance_scope as issue,
  c.created_at as recorded_at
from public.categories c
where c.is_active and c.compliance_scope not in ('cosmetics', 'fmcg')
union all
select
  'product'::text,
  p.id,
  p.name,
  coalesce(r.review_status, 'missing_review') || ':' || coalesce(c.compliance_scope, 'missing_category'),
  p.created_at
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
  'Non-mutating review report for categories/products/offers needing Phase 2D compliance decisions; it does not certify or alter historical data.';
