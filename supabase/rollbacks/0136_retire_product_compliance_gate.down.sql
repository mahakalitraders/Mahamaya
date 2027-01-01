-- 0136_retire_product_compliance_gate.down.sql
--
-- Best-effort structural rollback for migration 0136 (retires the 0086/0087
-- product & seller compliance gate). Restores: classification/revision
-- columns + checks, the private evidence bucket, the six compliance
-- tables, every dropped function (definitions dumped from the live
-- 0135-tip schema via pg_get_functiondef, grants excluded), the report view, RLS
-- policies, indexes and all gate triggers.
--
-- Caveats (same posture as the 0134 rollback):
--   * The tables and bucket were verified EMPTY (0 rows/objects) at
--     removal time, so this rollback restores structure, not data.
--   * Function EXECUTE grants are not recreated; re-grant per the
--     originals before exposing the restored helpers to API roles.
--   * Untested against a live replay; treat as a starting point and
--     rehearse before relying on it.

begin;

-- Helper functions call each other; defer body validation until all exist.
set local check_function_bodies = off;

-- Columns + checks -----------------------------------------------------
alter table public.products
  add column if not exists regulatory_classification text not null default 'unclassified',
  add column if not exists regulatory_classification_reason text,
  add column if not exists regulatory_classification_reviewed_by uuid references public.profiles(id),
  add column if not exists regulatory_classification_reviewed_at timestamp with time zone,
  add column if not exists compliance_revision bigint not null default 1;

alter table public.products
  drop constraint if exists products_regulatory_classification_check;
alter table public.products
  add constraint products_regulatory_classification_check
  check (regulatory_classification in ('cosmetics', 'non_food_fmcg', 'food_blocked', 'unclassified'));

alter table public.products
  drop constraint if exists products_regulatory_classification_reason_check;
alter table public.products
  add constraint products_regulatory_classification_reason_check
  check (regulatory_classification_reason is null
    or char_length(btrim(regulatory_classification_reason)) between 3 and 1000);

alter table public.products
  drop constraint if exists products_compliance_revision_check;
alter table public.products
  add constraint products_compliance_revision_check check (compliance_revision >= 1);

alter table public.sellers
  add column if not exists compliance_revision bigint not null default 1;

-- Evidence bucket -------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'compliance-evidence', 'compliance-evidence', false, 10485760,
  array['image/png', 'image/jpeg', 'image/webp', 'application/pdf']
)
on conflict (id) do nothing;

-- Tables ---------------------------------------------------------------
create table if not exists public.product_compliance_reviews (
  id uuid not null default uuid_generate_v4(),
  product_id uuid not null unique references public.products(id) on delete cascade,
  category_scope text not null,
  review_status text not null default 'pending',
  applicability jsonb not null default '{}'::jsonb,
  applicability_reason text not null default '',
  manufacturer_or_importer text,
  country_of_origin text,
  batch_identifier text,
  expiry_date date,
  net_contents text,
  ingredients text,
  warnings text,
  manufacturing_licence_reference text,
  import_registration_reference text,
  supplier_invoice_reference text,
  mrp numeric,
  selling_price numeric,
  net_quantity text,
  uqc text,
  pack_size text,
  consumer_care_details text,
  evidence_reference text,
  review_reason text,
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamp with time zone,
  expires_at timestamp with time zone,
  created_by uuid references public.profiles(id),
  created_at timestamp with time zone not null default clock_timestamp(),
  updated_at timestamp with time zone not null default clock_timestamp(),
  approved_product_revision bigint,
  approved_review_fingerprint text,
  constraint product_compliance_reviews_pkey primary key (id)
);

create table if not exists public.seller_compliance_reviews (
  id uuid not null default uuid_generate_v4(),
  seller_id uuid not null unique references public.sellers(id) on delete cascade,
  review_status text not null default 'pending',
  business_identity_verified boolean not null default false,
  business_address_verified boolean not null default false,
  business_contact_verified boolean not null default false,
  gst_applicable boolean not null default false,
  gstin_verified boolean not null default false,
  seller_agreement_version text,
  seller_agreement_accepted_at timestamp with time zone,
  product_source_evidence_verified boolean not null default false,
  cosmetics_authorization_required boolean not null default false,
  cosmetics_authorization_verified boolean not null default false,
  settlement_verified boolean not null default false,
  compliance_declaration_version text,
  compliance_declaration_accepted_at timestamp with time zone,
  evidence_reference text,
  review_reason text,
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamp with time zone,
  expires_at timestamp with time zone,
  created_by uuid references public.profiles(id),
  created_at timestamp with time zone not null default clock_timestamp(),
  updated_at timestamp with time zone not null default clock_timestamp(),
  approved_seller_revision bigint,
  approved_review_fingerprint text,
  constraint seller_compliance_reviews_pkey primary key (id)
);

create table if not exists public.product_compliance_evidence (
  id uuid not null default uuid_generate_v4(),
  product_id uuid not null references public.products(id) on delete cascade,
  seller_id uuid references public.sellers(id) on delete cascade,
  evidence_type text not null,
  storage_object_key text not null,
  file_name text,
  content_type text,
  uploaded_by uuid not null references public.profiles(id),
  created_at timestamp with time zone not null default clock_timestamp(),
  storage_bucket_id text,
  constraint product_compliance_evidence_pkey primary key (id)
);

create table if not exists public.seller_compliance_evidence (
  id uuid not null default uuid_generate_v4(),
  seller_id uuid not null references public.sellers(id) on delete cascade,
  evidence_type text not null,
  storage_object_key text not null,
  file_name text,
  content_type text,
  uploaded_by uuid not null references public.profiles(id),
  created_at timestamp with time zone not null default clock_timestamp(),
  storage_bucket_id text,
  constraint seller_compliance_evidence_pkey primary key (id)
);

create table if not exists public.product_compliance_review_audit (
  id uuid not null default uuid_generate_v4(),
  product_compliance_review_id uuid not null references public.product_compliance_reviews(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  actor_id uuid references public.profiles(id),
  action text not null,
  before_data jsonb,
  after_data jsonb not null,
  created_at timestamp with time zone not null default clock_timestamp(),
  constraint product_compliance_review_audit_pkey primary key (id)
);

create table if not exists public.seller_compliance_review_audit (
  id uuid not null default uuid_generate_v4(),
  seller_compliance_review_id uuid not null references public.seller_compliance_reviews(id) on delete cascade,
  seller_id uuid not null references public.sellers(id) on delete cascade,
  actor_id uuid references public.profiles(id),
  action text not null,
  before_data jsonb,
  after_data jsonb not null,
  created_at timestamp with time zone not null default clock_timestamp(),
  constraint seller_compliance_review_audit_pkey primary key (id)
);

alter table public.product_compliance_reviews enable row level security;
alter table public.seller_compliance_reviews enable row level security;
alter table public.product_compliance_evidence enable row level security;
alter table public.seller_compliance_evidence enable row level security;
alter table public.product_compliance_review_audit enable row level security;
alter table public.seller_compliance_review_audit enable row level security;

-- Helper functions ------------------------------------------------------
CREATE OR REPLACE FUNCTION public.product_is_sale_eligible(p_product_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.products p
    where p.id = p_product_id
      and p.is_active
      and public.product_has_sale_eligible_compliance(p.id)
  );
$function$;

CREATE OR REPLACE FUNCTION public.seller_is_trade_eligible(p_seller_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.sellers s
    where s.id = p_seller_id
      and s.status = 'active'
      and public.seller_has_trade_eligible_compliance(s.id)
  );
$function$;

CREATE OR REPLACE FUNCTION public.product_has_sale_eligible_compliance(p_product_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.seller_has_trade_eligible_compliance(p_seller_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1
    from public.sellers s
    join public.seller_compliance_reviews r on r.seller_id = s.id
    where s.id = p_seller_id
      and r.review_status = 'approved'
      and r.approved_seller_revision = s.compliance_revision
      and r.approved_review_fingerprint = public.seller_compliance_review_fingerprint(r)
      and (r.expires_at is null or r.expires_at > clock_timestamp())
  );
$function$;

CREATE OR REPLACE FUNCTION public.product_compliance_has_evidence(p_product_id uuid, p_evidence_type text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.product_compliance_evidence e
    where e.product_id = p_product_id and e.seller_id is null and e.evidence_type = p_evidence_type
  );
$function$;

CREATE OR REPLACE FUNCTION public.seller_compliance_has_evidence(p_seller_id uuid, p_evidence_type text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (
    select 1 from public.seller_compliance_evidence e
    where e.seller_id = p_seller_id and e.evidence_type = p_evidence_type
  );
$function$;

CREATE OR REPLACE FUNCTION public.product_compliance_review_fingerprint(p_review product_compliance_reviews)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select md5(concat_ws('|',
    coalesce(p_review.category_scope, ''),
    coalesce(p_review.applicability::text, ''),
    coalesce(p_review.applicability_reason, ''),
    coalesce(p_review.manufacturer_or_importer, ''),
    coalesce(p_review.country_of_origin, ''),
    coalesce(p_review.batch_identifier, ''),
    coalesce(p_review.expiry_date::text, ''),
    coalesce(p_review.net_contents, ''),
    coalesce(p_review.ingredients, ''),
    coalesce(p_review.warnings, ''),
    coalesce(p_review.manufacturing_licence_reference, ''),
    coalesce(p_review.import_registration_reference, ''),
    coalesce(p_review.supplier_invoice_reference, ''),
    coalesce(p_review.mrp::text, ''),
    coalesce(p_review.selling_price::text, ''),
    coalesce(p_review.net_quantity, ''),
    coalesce(p_review.uqc, ''),
    coalesce(p_review.pack_size, ''),
    coalesce(p_review.consumer_care_details, ''),
    coalesce(p_review.evidence_reference, '')
  ));
$function$;

CREATE OR REPLACE FUNCTION public.seller_compliance_review_fingerprint(p_review seller_compliance_reviews)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select md5(concat_ws('|',
    coalesce(s.business_name, ''), coalesce(s.pan, ''), coalesce(s.gstin, ''),
    coalesce(s.contact_name, ''), coalesce(s.phone, ''),
    coalesce(s.email, ''), coalesce(s.address_line, ''),
    p_review.business_identity_verified::text,
    p_review.business_address_verified::text,
    p_review.business_contact_verified::text,
    p_review.gst_applicable::text,
    p_review.gstin_verified::text,
    coalesce(p_review.seller_agreement_version, ''),
    coalesce(to_char(p_review.seller_agreement_accepted_at at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), ''),
    p_review.product_source_evidence_verified::text,
    p_review.cosmetics_authorization_required::text,
    p_review.cosmetics_authorization_verified::text,
    p_review.settlement_verified::text,
    coalesce(p_review.compliance_declaration_version, ''),
    coalesce(to_char(p_review.compliance_declaration_accepted_at at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), ''),
    coalesce(p_review.evidence_reference, '')
  ))
  from public.sellers s
  where s.id = p_review.seller_id;
$function$;

CREATE OR REPLACE FUNCTION public.assert_product_compliance_approvable(p_review product_compliance_reviews)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.assert_seller_compliance_approvable(p_review seller_compliance_reviews)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if p_review.expires_at is not null and p_review.expires_at <= clock_timestamp() then
    raise exception 'An approved seller review cannot already be expired.' using errcode = '22023';
  end if;
  if not p_review.business_identity_verified
     or not p_review.business_address_verified
     or not p_review.business_contact_verified
     or not p_review.product_source_evidence_verified
     or not p_review.settlement_verified
     or nullif(btrim(p_review.seller_agreement_version), '') is null
     or p_review.seller_agreement_accepted_at is null
     or nullif(btrim(p_review.compliance_declaration_version), '') is null
     or p_review.compliance_declaration_accepted_at is null
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'business_identity')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'business_address')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'business_contact')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'seller_agreement')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'settlement_verification')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'compliance_declaration')
     or not public.seller_compliance_has_evidence(p_review.seller_id, 'product_source_evidence') then
    raise exception 'Seller approval is missing identity, contact/address, agreement, settlement, declaration or source-evidence verification.' using errcode = '23514';
  end if;
  if p_review.gst_applicable and (not p_review.gstin_verified
      or not public.seller_compliance_has_evidence(p_review.seller_id, 'gst_registration')) then
    raise exception 'GSTIN evidence must be verified when GST is applicable.' using errcode = '23514';
  end if;
  if p_review.cosmetics_authorization_required and (not p_review.cosmetics_authorization_verified
      or not public.seller_compliance_has_evidence(p_review.seller_id, 'cosmetics_authorization')) then
    raise exception 'Cosmetics authorization evidence is required for this seller.' using errcode = '23514';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.compliance_boolean(p_value jsonb, p_key text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'pg_catalog', 'public', 'pg_temp'
AS $function$
  select case
    when jsonb_typeof(p_value -> p_key) = 'boolean' then (p_value ->> p_key)::boolean
    else null
  end;
$function$;

CREATE OR REPLACE FUNCTION public.compliance_evidence_content_type_matches_key(p_storage_object_key text, p_content_type text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select (p_content_type = 'application/pdf' and p_storage_object_key ~ '\.pdf$')
      or (p_content_type = 'image/png' and p_storage_object_key ~ '\.png$')
      or (p_content_type = 'image/webp' and p_storage_object_key ~ '\.webp$')
      or (p_content_type = 'image/jpeg' and p_storage_object_key ~ '\.(jpg|jpeg)$');
$function$;

CREATE OR REPLACE FUNCTION public.can_read_compliance_evidence_object(p_name text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select public.is_authenticated_super_admin()
      or exists (
        select 1
        from public.product_compliance_evidence e
        where e.storage_bucket_id = 'compliance-evidence'
          and e.storage_object_key = p_name
          and e.seller_id is not null
          and public.is_member_of_seller(e.seller_id)
      )
      or exists (
        select 1
        from public.seller_compliance_evidence e
        where e.storage_bucket_id = 'compliance-evidence'
          and e.storage_object_key = p_name
          and public.is_member_of_seller(e.seller_id)
      );
$function$;

CREATE OR REPLACE FUNCTION public.can_write_compliance_evidence_object(p_name text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_match text[];
begin
  if public.is_authenticated_super_admin() then
    return p_name ~ '^(products/[0-9a-f-]+/central|products/[0-9a-f-]+/sellers/[0-9a-f-]+|sellers/[0-9a-f-]+)/(label_photo|supplier_invoice|source_authorization|manufacturing_licence|import_registration|country_of_origin|product_source_evidence|business_identity|business_address|business_contact|gst_registration|seller_agreement|settlement_verification|compliance_declaration|cosmetics_authorization)/[0-9a-f-]+\.(png|jpg|jpeg|webp|pdf)$';
  end if;

  v_match := regexp_match(p_name, '^products/([0-9a-f-]+)/sellers/([0-9a-f-]+)/[^/]+/[0-9a-f-]+\.(png|jpg|jpeg|webp|pdf)$');
  if v_match is not null then
    return public.is_member_of_seller(v_match[2]::uuid)
      and exists (
        select 1 from public.seller_offers so
        where so.seller_id = v_match[2]::uuid and so.product_id = v_match[1]::uuid
      );
  end if;
  v_match := regexp_match(p_name, '^sellers/([0-9a-f-]+)/[^/]+/[0-9a-f-]+\.(png|jpg|jpeg|webp|pdf)$');
  if v_match is not null then
    return public.is_member_of_seller(v_match[1]::uuid);
  end if;
  return false;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_catalog_compliance_review_report()
 RETURNS TABLE(record_type text, record_id uuid, record_name text, issue text, recorded_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not public.is_authenticated_super_admin() then
    raise exception 'Only an authenticated Super Admin can read the catalogue compliance review report.' using errcode = '42501';
  end if;
  return query select * from public.catalog_compliance_review_report;
end;
$function$;

-- Trigger functions -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.enforce_order_item_compliance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_offer_product uuid;
  v_offer_seller uuid;
begin
  if not public.product_is_sale_eligible(new.product_id) then
    raise exception 'PRODUCT_COMPLIANCE_REQUIRED: a new order cannot contain an unapproved, expired or out-of-scope product.' using errcode = '23514';
  end if;

  if new.source_type = 'seller' then
    select so.product_id, so.seller_id into v_offer_product, v_offer_seller
    from public.seller_offers so
    where so.id = new.seller_offer_id
      and so.is_active
      and so.moderation_status = 'approved';
    if not found or v_offer_product is distinct from new.product_id
       or not public.seller_is_trade_eligible(v_offer_seller) then
      raise exception 'SELLER_COMPLIANCE_REQUIRED: a new order cannot contain an ineligible seller offer.' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_product_compliance_publication()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.enforce_product_regulatory_classification()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_is_super_admin boolean := public.is_authenticated_super_admin();
begin
  if tg_op = 'INSERT' then
    -- Product creators can draft only. They cannot turn a product into a
    -- Cosmetics/non-food FMCG product by crafting an API payload.
    if new.regulatory_classification <> 'unclassified' and not v_is_super_admin then
      raise exception 'Only a Super Admin can classify a product for regulatory sale scope.' using errcode = '42501';
    end if;
  elsif new.regulatory_classification is distinct from old.regulatory_classification
     or new.regulatory_classification_reason is distinct from old.regulatory_classification_reason then
    if not v_is_super_admin then
      raise exception 'Only a Super Admin can change product regulatory classification.' using errcode = '42501';
    end if;
  end if;

  if new.regulatory_classification in ('cosmetics', 'non_food_fmcg', 'food_blocked') then
    if new.regulatory_classification_reason is null
       or char_length(btrim(new.regulatory_classification_reason)) < 3 then
      raise exception 'An owner-recorded regulatory classification reason is required for every classified product.' using errcode = '22023';
    end if;
    -- A pack/category revision touch must never overwrite the actual owner who
    -- classified the product. This also keeps an explicit audit actor/time for
    -- a food_blocked decision without making that product saleable.
    if tg_op = 'INSERT'
       or new.regulatory_classification is distinct from old.regulatory_classification
       or new.regulatory_classification_reason is distinct from old.regulatory_classification_reason then
      new.regulatory_classification_reviewed_by := auth.uid();
      new.regulatory_classification_reviewed_at := clock_timestamp();
    end if;
  elsif new.regulatory_classification = 'unclassified'
     and (tg_op = 'INSERT'
          or new.regulatory_classification is distinct from old.regulatory_classification
          or new.regulatory_classification_reason is distinct from old.regulatory_classification_reason) then
    -- Unknown is not an owner approval and always fails closed.
    new.regulatory_classification_reviewed_by := null;
    new.regulatory_classification_reviewed_at := null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_product_pack_compliance_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if (tg_op = 'INSERT' and public.product_is_sale_eligible(new.product_id))
     or (tg_op = 'UPDATE' and public.product_is_sale_eligible(new.product_id)
       and (new.pack_name is distinct from old.pack_name
         or new.units_per_case is distinct from old.units_per_case
         or new.base_price is distinct from old.base_price
         or new.mrp is distinct from old.mrp
         or new.ptr is distinct from old.ptr
         or new.case_price is distinct from old.case_price
         or new.barcode is distinct from old.barcode
         or new.is_active is distinct from old.is_active)) then
    raise exception 'PRODUCT_REVIEW_REQUIRED: deactivate the product and resubmit compliance before changing sale-relevant pack facts.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_seller_offer_compliance()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_requires_eligibility boolean := tg_op = 'INSERT';
  v_locked_product uuid;
  v_locked_seller uuid;
begin
  if tg_op = 'UPDATE' then
    -- Existing listings may always be made less available. Checks occur only
    -- when an offer becomes retailer-saleable or its sale identity changes.
    v_requires_eligibility := new.is_active and new.moderation_status = 'approved'
      and (
        not (old.is_active and old.moderation_status = 'approved')
        or new.product_id is distinct from old.product_id
        or new.seller_id is distinct from old.seller_id
        or new.pack_id is distinct from old.pack_id
      );
  end if;

  if not v_requires_eligibility then
    return new;
  end if;

  -- Lock the current product and seller before evaluating eligibility. A seller
  -- suspension takes a conflicting row lock, so an offer publication cannot
  -- race a drain-mode suspension and reappear unintentionally on reinstatement.
  select p.id into v_locked_product
    from public.products p where p.id = new.product_id for share;
  if v_locked_product is null then
    raise exception 'PRODUCT_COMPLIANCE_REQUIRED: offer product does not exist.' using errcode = '23503';
  end if;
  select s.id into v_locked_seller
    from public.sellers s where s.id = new.seller_id for share;
  if v_locked_seller is null then
    raise exception 'SELLER_COMPLIANCE_REQUIRED: offer seller does not exist.' using errcode = '23503';
  end if;

  if not public.product_is_sale_eligible(new.product_id) then
    raise exception 'PRODUCT_COMPLIANCE_REQUIRED: an offer cannot use an unapproved, expired, stale-review, food, or out-of-scope product.' using errcode = '23514';
  end if;
  if not public.seller_is_trade_eligible(new.seller_id) then
    raise exception 'SELLER_COMPLIANCE_REQUIRED: an unverified, stale-review, suspended, or expired seller cannot create or publish an offer.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_seller_compliance_activation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.status = 'active'
     and (tg_op = 'INSERT' or new.status is distinct from old.status)
     and not public.seller_has_trade_eligible_compliance(new.id) then
    raise exception 'SELLER_COMPLIANCE_REQUIRED: seller activation requires an approved, current-revision, unexpired compliance review.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_seller_compliance_profile_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if old.status = 'active'
     and (new.business_name is distinct from old.business_name
       or new.gstin is distinct from old.gstin
       or new.contact_name is distinct from old.contact_name
       or new.phone is distinct from old.phone
       or new.email is distinct from old.email
       or new.address_line is distinct from old.address_line)
     and public.seller_has_trade_eligible_compliance(old.id) then
    raise exception 'SELLER_REVIEW_REQUIRED: suspend or return the seller compliance review to submitted before changing verified business/contact facts.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_product_compliance_review()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_is_super_admin boolean := public.is_authenticated_super_admin();
begin
  if tg_op = 'UPDATE' and old.review_status = 'approved' and new.review_status = 'approved'
     and (to_jsonb(new) - 'updated_at' - 'reviewed_by' - 'reviewed_at')
         is distinct from (to_jsonb(old) - 'updated_at' - 'reviewed_by' - 'reviewed_at') then
    raise exception 'Change an approved product review back to submitted before modifying its compliance facts.' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    if new.review_status not in ('pending', 'submitted') then
      raise exception 'New product compliance records must start pending or submitted.' using errcode = '23514';
    end if;
    new.reviewed_by := null;
    new.reviewed_at := null;
  elsif new.review_status is distinct from old.review_status
     or new.reviewed_by is distinct from old.reviewed_by
     or new.reviewed_at is distinct from old.reviewed_at then
    if not v_is_super_admin then
      raise exception 'Only a Super Admin may change product compliance review state.' using errcode = '42501';
    end if;
    if new.review_status not in ('pending', 'submitted', 'approved', 'rejected', 'correction_required', 'expired') then
      raise exception 'Invalid product compliance review state.' using errcode = '22023';
    end if;
    if new.review_status = 'approved' then
      perform public.assert_product_compliance_approvable(new);
    elsif new.review_status in ('rejected', 'correction_required')
       and (new.review_reason is null or char_length(btrim(new.review_reason)) < 3) then
      raise exception 'A rejection or correction request requires a reason.' using errcode = '22023';
    end if;
    new.reviewed_by := auth.uid();
    new.reviewed_at := clock_timestamp();
  end if;
  new.updated_at := clock_timestamp();
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_seller_compliance_review()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_is_super_admin boolean := public.is_authenticated_super_admin();
begin
  if tg_op = 'UPDATE' and old.review_status = 'approved' and new.review_status = 'approved'
     and (to_jsonb(new) - 'updated_at' - 'reviewed_by' - 'reviewed_at')
         is distinct from (to_jsonb(old) - 'updated_at' - 'reviewed_by' - 'reviewed_at') then
    raise exception 'Change an approved seller review back to submitted before modifying its compliance facts.' using errcode = '23514';
  end if;
  if tg_op = 'INSERT' then
    if new.review_status not in ('pending', 'submitted') then
      raise exception 'New seller compliance records must start pending or submitted.' using errcode = '23514';
    end if;
    new.reviewed_by := null;
    new.reviewed_at := null;
  elsif new.review_status is distinct from old.review_status
     or new.reviewed_by is distinct from old.reviewed_by
     or new.reviewed_at is distinct from old.reviewed_at then
    if not v_is_super_admin then
      raise exception 'Only a Super Admin may change seller compliance review state.' using errcode = '42501';
    end if;
    if new.review_status = 'approved' then
      perform public.assert_seller_compliance_approvable(new);
    elsif new.review_status in ('rejected', 'correction_required')
       and (new.review_reason is null or char_length(btrim(new.review_reason)) < 3) then
      raise exception 'A rejection or correction request requires a reason.' using errcode = '22023';
    end if;
    new.reviewed_by := auth.uid();
    new.reviewed_at := clock_timestamp();
  end if;
  new.updated_at := clock_timestamp();
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_product_compliance_evidence_storage_binding()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_pattern text;
begin
  -- Preserve legacy rows exactly as found. Any new evidence row must use the
  -- dedicated private bucket and an opaque, canonical key with no user filename.
  if tg_op = 'UPDATE' and old.storage_bucket_id is null and new.storage_bucket_id is null then
    return new;
  end if;
  if new.storage_bucket_id is distinct from 'compliance-evidence'
     or new.content_type not in ('image/png', 'image/jpeg', 'image/webp', 'application/pdf')
     or new.file_name is null
     or not public.compliance_evidence_content_type_matches_key(new.storage_object_key, new.content_type) then
    raise exception 'Compliance evidence must use the private compliance-evidence bucket and an allowed MIME/key extension.' using errcode = '23514';
  end if;

  if new.seller_id is null then
    v_pattern := '^products/' || new.product_id::text || '/central/' || new.evidence_type
      || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|jpeg|webp|pdf)$';
  else
    v_pattern := '^products/' || new.product_id::text || '/sellers/' || new.seller_id::text || '/' || new.evidence_type
      || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|jpeg|webp|pdf)$';
  end if;
  if new.storage_object_key !~ v_pattern then
    raise exception 'Product evidence object key is not canonical for its product, seller, and evidence type.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enforce_seller_compliance_evidence_storage_binding()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_pattern text;
begin
  if tg_op = 'UPDATE' and old.storage_bucket_id is null and new.storage_bucket_id is null then
    return new;
  end if;
  if new.storage_bucket_id is distinct from 'compliance-evidence'
     or new.content_type not in ('image/png', 'image/jpeg', 'image/webp', 'application/pdf')
     or new.file_name is null
     or not public.compliance_evidence_content_type_matches_key(new.storage_object_key, new.content_type) then
    raise exception 'Compliance evidence must use the private compliance-evidence bucket and an allowed MIME/key extension.' using errcode = '23514';
  end if;
  v_pattern := '^sellers/' || new.seller_id::text || '/' || new.evidence_type
    || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|jpeg|webp|pdf)$';
  if new.storage_object_key !~ v_pattern then
    raise exception 'Seller evidence object key is not canonical for its seller and evidence type.' using errcode = '23514';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bump_product_compliance_revision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_relevant_change boolean;
begin
  if tg_op <> 'UPDATE' then
    return new;
  end if;

  v_relevant_change := new.name is distinct from old.name
    or new.brand_id is distinct from old.brand_id
    or new.category_id is distinct from old.category_id
    or new.unit is distinct from old.unit
    or new.units_per_case is distinct from old.units_per_case
    or new.base_price is distinct from old.base_price
    or new.gst_percent is distinct from old.gst_percent
    or new.hsn_code is distinct from old.hsn_code
    or new.barcode is distinct from old.barcode
    or new.regulatory_classification is distinct from old.regulatory_classification
    or new.regulatory_classification_reason is distinct from old.regulatory_classification_reason;

  if v_relevant_change then
    new.compliance_revision := old.compliance_revision + 1;
  elsif new.compliance_revision is distinct from old.compliance_revision
     and new.compliance_revision <> old.compliance_revision + 1 then
    -- Only a database trigger may perform the harmless +1 invalidation touch.
    -- Callers can never forge a future revision or restore an old approval.
    raise exception 'Product compliance revision may only advance by one through a compliance invalidation trigger.' using errcode = '42501';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bump_seller_compliance_revision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.business_name is distinct from old.business_name
     or new.pan is distinct from old.pan
     or new.gstin is distinct from old.gstin
     or new.contact_name is distinct from old.contact_name
     or new.phone is distinct from old.phone
     or new.email is distinct from old.email
     or new.address_line is distinct from old.address_line then
    new.compliance_revision := old.compliance_revision + 1;
  elsif new.compliance_revision is distinct from old.compliance_revision
     and new.compliance_revision <> old.compliance_revision + 1 then
    raise exception 'Seller compliance revision may only advance by one through a compliance invalidation trigger.' using errcode = '42501';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bump_product_revision_from_pack_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_product_id uuid;
begin
  if tg_op = 'DELETE' then
    v_product_id := old.product_id;
  else
    v_product_id := new.product_id;
  end if;

  if tg_op = 'INSERT'
     or tg_op = 'DELETE'
     or new.product_id is distinct from old.product_id
     or new.pack_name is distinct from old.pack_name
     or new.pack_sku_code is distinct from old.pack_sku_code
     or new.units_per_case is distinct from old.units_per_case
     or new.base_price is distinct from old.base_price
     or new.mrp is distinct from old.mrp
     or new.ptr is distinct from old.ptr
     or new.wholesale_price is distinct from old.wholesale_price
     or new.case_price is distinct from old.case_price
     or new.barcode is distinct from old.barcode
     or new.allow_loose_pieces is distinct from old.allow_loose_pieces
     or new.image_url is distinct from old.image_url
     or new.is_active is distinct from old.is_active then
    update public.products
       set compliance_revision = compliance_revision + 1
     where id = v_product_id;
    if tg_op = 'UPDATE' and new.product_id is distinct from old.product_id then
      update public.products
         set compliance_revision = compliance_revision + 1
       where id = old.product_id;
    end if;
  end if;
  return coalesce(new, old);
end;
$function$;

CREATE OR REPLACE FUNCTION public.bump_product_revision_from_brand_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.name is distinct from old.name then
    update public.products
       set compliance_revision = compliance_revision + 1
     where brand_id = new.id;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.bump_product_revision_from_category_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.name is distinct from old.name
     or new.parent_id is distinct from old.parent_id then
    update public.products
       set compliance_revision = compliance_revision + 1
     where category_id = new.id;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.audit_product_compliance_revision_invalidation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.compliance_revision is distinct from old.compliance_revision then
    insert into public.product_compliance_review_audit (
      product_compliance_review_id, product_id, actor_id, action, before_data, after_data
    )
    select r.id, new.id, auth.uid(), 'invalidated',
           jsonb_build_object('approvedProductRevision', r.approved_product_revision),
           jsonb_build_object('currentProductRevision', new.compliance_revision,
                              'reason', 'sale-relevant product, pack, category, or product classification facts changed')
      from public.product_compliance_reviews r
     where r.product_id = new.id and r.review_status = 'approved';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.audit_seller_compliance_revision_invalidation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.compliance_revision is distinct from old.compliance_revision then
    insert into public.seller_compliance_review_audit (
      seller_compliance_review_id, seller_id, actor_id, action, before_data, after_data
    )
    select r.id, new.id, auth.uid(), 'invalidated',
           jsonb_build_object('approvedSellerRevision', r.approved_seller_revision),
           jsonb_build_object('currentSellerRevision', new.compliance_revision,
                              'reason', 'verified seller identity, contact, address, or GST facts changed')
      from public.seller_compliance_reviews r
     where r.seller_id = new.id and r.review_status = 'approved';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.audit_product_compliance_review()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_action text;
begin
  v_action := case
    when tg_op = 'INSERT' then 'created'
    when new.review_status is distinct from old.review_status then new.review_status
    else 'updated'
  end;
  insert into public.product_compliance_review_audit (
    product_compliance_review_id, product_id, actor_id, action, before_data, after_data
  ) values (
    new.id, new.product_id, auth.uid(), v_action,
    case when tg_op = 'UPDATE' then to_jsonb(old) else null end,
    to_jsonb(new)
  );
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.audit_seller_compliance_review()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_action text;
begin
  v_action := case
    when tg_op = 'INSERT' then 'created'
    when new.review_status is distinct from old.review_status then new.review_status
    else 'updated'
  end;
  insert into public.seller_compliance_review_audit (
    seller_compliance_review_id, seller_id, actor_id, action, before_data, after_data
  ) values (
    new.id, new.seller_id, auth.uid(), v_action,
    case when tg_op = 'UPDATE' then to_jsonb(old) else null end,
    to_jsonb(new)
  );
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.stamp_product_compliance_approval_revision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.review_status = 'approved'
     and (tg_op = 'INSERT' or old.review_status is distinct from 'approved') then
    -- Serialize approval stamping with product/category/pack revision writers.
    -- A later fact change waits, then records its invalidation audit against this
    -- approved revision instead of racing an un-audited stale approval.
    select p.compliance_revision into new.approved_product_revision
    from public.products p where p.id = new.product_id for share;
    if new.approved_product_revision is null then
      raise exception 'Product compliance approval requires an existing product revision.' using errcode = '23503';
    end if;
    new.approved_review_fingerprint := public.product_compliance_review_fingerprint(new);
  elsif new.review_status is distinct from 'approved' then
    new.approved_product_revision := null;
    new.approved_review_fingerprint := null;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.stamp_seller_compliance_approval_revision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.review_status = 'approved'
     and (tg_op = 'INSERT' or old.review_status is distinct from 'approved') then
    -- Serialize approval stamping with verified seller-fact writers for a
    -- deterministic revision/audit order.
    select s.compliance_revision into new.approved_seller_revision
    from public.sellers s where s.id = new.seller_id for share;
    if new.approved_seller_revision is null then
      raise exception 'Seller compliance approval requires an existing seller revision.' using errcode = '23503';
    end if;
    new.approved_review_fingerprint := public.seller_compliance_review_fingerprint(new);
    if new.approved_review_fingerprint is null then
      raise exception 'Seller compliance approval requires current seller facts.' using errcode = '23503';
    end if;
  elsif new.review_status is distinct from 'approved' then
    new.approved_seller_revision := null;
    new.approved_review_fingerprint := null;
  end if;
  return new;
end;
$function$;

-- Order / marketplace functions (originals, with eligibility checks) ----
CREATE OR REPLACE FUNCTION public.create_order_atomic_v2(p_retailer_id uuid, p_collected_by uuid, p_request_key uuid, p_request_fingerprint text, p_notes text, p_shipping_address jsonb, p_subtotal numeric, p_gst_total numeric, p_discount_total numeric, p_grand_total numeric, p_coupon_id uuid, p_coupon_code text, p_coupon_discount numeric, p_expected_coins_used_paise bigint, p_order_items jsonb, p_clear_cart_after_order boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_existing public.orders%rowtype;
  v_order public.orders%rowtype;
  v_item record;
  v_child record;
  v_product_id uuid;
  v_units_per_case integer;
  v_moq integer;
  v_pack_active boolean;
  v_product_active boolean;
  v_gst_percent numeric;
  v_pack_case_price numeric;
  v_pack_ptr numeric;
  v_pack_base_price numeric;
  v_retailer_area_id uuid;
  v_product_override numeric;
  v_current_case_price numeric;
  v_current_tier_price numeric;
  v_expected_unit_price numeric;
  v_category_piece_price numeric;
  v_has_explicit_loose_tier boolean;
  v_retailer_status text;
  v_assigned_salesman_id uuid;
  v_item_count bigint;
  v_line_identity_count bigint;
  v_line_total numeric;
  v_expected_gst numeric;
  v_order_total_paise bigint;
  v_available_coins_paise bigint;
  v_coins_used_paise bigint;
  v_coins_balance_after_paise bigint;
  v_active_coupon_id uuid;
  v_coupon public.coupons%rowtype;
  v_coupon_eligible_subtotal numeric;
  v_expected_coupon_discount numeric;
  v_ledger_coins_paise bigint;
  v_offer_price_paise bigint;
  v_offer_moq integer;
  v_offer_stock integer;
  v_offer_active boolean;
  v_offer_moderation text;
  v_offer_pack uuid;
  v_offer_product uuid;
  v_offer_fulfilment text;
  v_offer_seller uuid;
  v_seller_status text;
  v_floor bigint;
  v_profile text;
  v_maharani_count integer := 0;
  v_seller_line_count integer := 0;
  v_child_ids uuid[];
  v_child_sort integer[] := '{}';
  v_child_gross bigint[] := '{}';
  v_child_gst bigint[] := '{}';
  v_child_coupon_base bigint[] := '{}';
  v_child_payable_before_coins bigint[] := '{}';
  v_coupon_shares bigint[];
  v_coins_shares bigint[];
  v_children_json jsonb := '[]'::jsonb;
  v_sub public.sub_orders%rowtype;
  v_line_gst numeric;
  v_line_gst_paise bigint;
  v_child_coupon_total bigint := 0;
  v_child_coins_total bigint := 0;
  v_parent_gross_paise bigint;
  v_parent_gst_paise bigint;
  v_coupon_discount_paise bigint;
  v_maharani_child_id uuid;
  v_child_counter integer := 0;
  v_all_pack_stock boolean := true;
  v_all_seller_stock boolean := true;
begin

  -- ---- PACK-ONLY GUARD (0127 on v2) ------------------------------------------
  -- Under the single-seller own-inventory model there are no third-party
  -- sellers, so no checkout request may reference a seller offer.
  if exists (
    select 1
      from jsonb_to_recordset(p_order_items) as r(seller_offer_id uuid)
     where r.seller_offer_id is not null
  ) then
    raise exception 'SELLER_OFFERS_RETIRED: the marketplace was discontinued; orders may only contain own-stock pack lines.' using errcode = '42501';
  end if;

  if auth.role() is distinct from 'service_role' then
    raise exception 'Order creation is server-only.' using errcode = '42501';
  end if;

  if p_retailer_id is null
     or p_request_key is null
     or p_request_fingerprint is null
     or p_request_fingerprint !~ '^[0-9a-f]{64}$' then
    raise exception 'Order request identity is invalid.' using errcode = '22023';
  end if;
  if p_notes is not null and char_length(p_notes) > 1000 then
    raise exception 'Order notes are too long.' using errcode = '22023';
  end if;
  if p_shipping_address is not null and (
       jsonb_typeof(p_shipping_address) <> 'object'
       or nullif(btrim(p_shipping_address ->> 'line'), '') is null
  ) then
    raise exception 'The delivery address is invalid.' using errcode = '22023';
  end if;
  if p_order_items is null
     or jsonb_typeof(p_order_items) <> 'array'
     or jsonb_array_length(p_order_items) < 1
     or jsonb_array_length(p_order_items) > 200 then
    raise exception 'Order lines are invalid.' using errcode = '22023';
  end if;
  if p_subtotal is null or p_gst_total is null or p_discount_total is null
     or p_grand_total is null or p_expected_coins_used_paise is null
     or p_subtotal < 0 or p_gst_total < 0 or p_discount_total < 0
     or p_grand_total < 0 or p_expected_coins_used_paise < 0 then
    raise exception 'Order totals are invalid.' using errcode = '22023';
  end if;

  -- === Lock order (global): request-key → retailer → cart → coupon →
  --     product pricing (ASC) → offer rows (shared) → stock → wallet. ===

  perform pg_advisory_xact_lock(
    hashtextextended('order-request:' || p_request_key::text, 0)
  );
  select * into v_existing
    from public.orders o
   where o.request_key = p_request_key
   for update;
  if found then
    if v_existing.retailer_id is distinct from p_retailer_id
       or v_existing.collected_by is distinct from p_collected_by then
      raise exception 'IDEMPOTENCY_CONFLICT: request key belongs to a different order owner.' using errcode = '23505';
    end if;
    if v_existing.request_fingerprint is not null
       and v_existing.request_fingerprint is distinct from p_request_fingerprint then
      raise exception 'IDEMPOTENCY_CONFLICT: request key was reused with different order details.' using errcode = '23505';
    end if;
    if v_existing.request_fingerprint is null and p_collected_by is null then
      raise exception 'IDEMPOTENCY_CONFLICT: this legacy request cannot be verified safely.' using errcode = '23505';
    end if;
    if v_existing.status = 'cancelled' then
      raise exception 'ORDER_REQUEST_CANCELLED: this request was already cancelled.' using errcode = 'P0001';
    end if;
    if v_existing.request_completed_at is null
       or not exists (select 1 from public.order_items oi where oi.order_id = v_existing.id) then
      raise exception 'ORDER_REQUEST_INCOMPLETE: this request is not finalized.' using errcode = 'P0001';
    end if;

    if v_existing.coins_used_paise is not null then
      v_ledger_coins_paise := v_existing.coins_used_paise;
    else
      select coalesce(sum(w.amount_paise), 0)
        into v_ledger_coins_paise
        from public.retailer_wallet_ledger w
       where w.retailer_id = p_retailer_id
         and w.reference_type = 'order'
         and w.reference_id = v_existing.id
         and w.transaction_type = 'ORDER_DEBIT'
         and not w.is_reversed;
    end if;

    return jsonb_build_object(
      'id', v_existing.id,
      'orderNumber', v_existing.order_number,
      'status', v_existing.status::text,
      'grandTotalPaise', round(v_existing.grand_total * 100)::bigint,
      'coinsUsedPaise', coalesce(v_ledger_coins_paise, 0),
      'coinsBalanceAfterPaise', v_existing.coins_balance_after_paise,
      'placedAt', v_existing.placed_at,
      'replayed', true
    );
  end if;

  select r.status::text, r.assigned_salesman_id
    into v_retailer_status, v_assigned_salesman_id
    from public.retailers r
   where r.id = p_retailer_id
   for update;
  if not found or v_retailer_status <> 'active' then
    raise exception 'RETAILER_NOT_ACTIVE: orders require an active retailer.' using errcode = '42501';
  end if;
  if p_collected_by is null then
    if not exists (
      select 1 from public.profiles pr
       where pr.id = p_retailer_id and pr.role = 'retailer' and pr.is_active
    ) then
      raise exception 'RETAILER_NOT_ACTIVE: retailer profile is not eligible to order.' using errcode = '42501';
    end if;
  else
    if not exists (
      select 1 from public.profiles pr
       where pr.id = p_collected_by and pr.role = 'salesman' and pr.is_active
    ) or v_assigned_salesman_id is distinct from p_collected_by then
      raise exception 'RETAILER_ASSIGNMENT_REQUIRED: only the assigned active salesman may capture this order.' using errcode = '42501';
    end if;
  end if;

  -- Structural reconciliation on LINE IDENTITY (pack + offer), not pack alone.
  select count(*),
         count(distinct (r.pack_id::text || '|' || coalesce(r.seller_offer_id::text, 'm'))),
         round(coalesce(sum(r.line_total), 0), 2)
    into v_item_count, v_line_identity_count, v_line_total
    from jsonb_to_recordset(p_order_items) as r(
      pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
      gst_percent numeric, line_total numeric
    );
  if v_item_count <> v_line_identity_count or v_item_count < 1 then
    raise exception 'ORDER_QUOTE_INVALID: order lines contain duplicate or missing line identities.' using errcode = '22023';
  end if;
  if exists (
    select 1
      from jsonb_to_recordset(p_order_items) as r(
        pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
        gst_percent numeric, line_total numeric
      )
     where r.pack_id is null or r.quantity is null or r.quantity < 1 or r.quantity > 100000
        or r.unit_price is null or r.unit_price <= 0
        or r.gst_percent is null or r.gst_percent < 0 or r.gst_percent > 100
        or r.line_total is null or r.line_total <= 0
        or round(r.unit_price * r.quantity, 2) <> round(r.line_total, 2)
  ) then
    raise exception 'ORDER_QUOTE_INVALID: an order line is not a valid server-priced piece line.' using errcode = '22023';
  end if;
  select round(coalesce(sum(
           case when r.gst_percent = 0 then 0
                else round((r.line_total * r.gst_percent) / (100 + r.gst_percent), 2)
           end
         ), 0), 2)
    into v_expected_gst
    from jsonb_to_recordset(p_order_items) as r(
      pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
      gst_percent numeric, line_total numeric
    );
  if round(v_line_total, 2) <> round(p_subtotal + p_gst_total, 2)
     or round(v_expected_gst, 2) <> round(p_gst_total, 2)
     or round(p_subtotal + p_gst_total - p_discount_total, 2) <> round(p_grand_total, 2) then
    raise exception 'ORDER_QUOTE_INVALID: order totals do not reconcile with the quoted lines.' using errcode = '22023';
  end if;

  -- Fulfilment profile from the quoted lines (pack stock vs seller stock).
  select count(*) filter (where r.seller_offer_id is null or
           exists (select 1 from public.seller_offers so
                    where so.id = r.seller_offer_id and so.fulfilment_type = 'maharani')),
         count(*) filter (where r.seller_offer_id is not null),
         count(*) filter (where r.seller_offer_id is not null and
           exists (select 1 from public.seller_offers so
                    where so.id = r.seller_offer_id and so.fulfilment_type = 'seller'))
    into v_maharani_count, v_seller_line_count, v_item_count
    from jsonb_to_recordset(p_order_items) as r(pack_id uuid, seller_offer_id uuid);
  if v_maharani_count > 0 and v_item_count > 0 then
    v_profile := 'mixed';
  elsif v_item_count > 0 then
    v_profile := 'all_seller';
  else
    v_profile := 'all_maharani';
  end if;

  -- Warehouse rule (0054 trigger re-enforces profile-conditional): seller-only
  -- orders need no warehouse; anything touching pack stock needs exactly one.
  if v_profile <> 'all_seller' then
    if (select count(*) from public.warehouses w where w.is_active) <> 1 then
      raise exception 'WAREHOUSE_CONFIGURATION_ERROR: exactly one active warehouse is required.' using errcode = '22023';
    end if;
  end if;

  if p_clear_cart_after_order then
    perform pg_advisory_xact_lock(
      hashtextextended('retailer-cart:' || p_retailer_id::text, 0)
    );
    perform 1 from public.cart_items ci
     where ci.retailer_id = p_retailer_id
     order by ci.id
     for update;

    select count(*),
           count(distinct (r.pack_id::text || '|' || coalesce(r.seller_offer_id::text, 'm')))
      into v_item_count, v_line_identity_count
      from jsonb_to_recordset(p_order_items) as r(pack_id uuid, seller_offer_id uuid, quantity integer);
    if v_item_count <> v_line_identity_count
       or (select count(*) from public.cart_items ci where ci.retailer_id = p_retailer_id) <> v_item_count
       or exists (
         select ci.pack_id, ci.seller_offer_id, ci.quantity from public.cart_items ci where ci.retailer_id = p_retailer_id
         except
         select r.pack_id, r.seller_offer_id, r.quantity from jsonb_to_recordset(p_order_items) as r(pack_id uuid, seller_offer_id uuid, quantity integer)
       )
       or exists (
         select r.pack_id, r.seller_offer_id, r.quantity from jsonb_to_recordset(p_order_items) as r(pack_id uuid, seller_offer_id uuid, quantity integer)
         except
         select ci.pack_id, ci.seller_offer_id, ci.quantity from public.cart_items ci where ci.retailer_id = p_retailer_id
       ) then
      raise exception 'CART_CHANGED: the saved cart changed after it was reviewed.' using errcode = '40001';
    end if;
  end if;

  if p_clear_cart_after_order then
    perform pg_advisory_xact_lock(
      hashtextextended('retailer-coupon:' || p_retailer_id::text, 0)
    );
  end if;

  -- Coupon snapshot checks — exact mirror of the v1 block.
  if p_coupon_id is null then
    if coalesce(p_coupon_code, '') <> ''
       or coalesce(p_coupon_discount, 0) <> 0
       or p_discount_total <> 0 then
      raise exception 'COUPON_INVALID: coupon snapshot does not match the quote.' using errcode = '22023';
    end if;
    if p_clear_cart_after_order and exists (
      select 1 from public.retailer_active_coupons rac where rac.retailer_id = p_retailer_id
    ) then
      raise exception 'COUPON_INVALID: the active coupon changed after the quote.' using errcode = '40001';
    end if;
  else
    if nullif(btrim(p_coupon_code), '') is null
       or p_coupon_discount is null
       or round(p_coupon_discount, 2) <> round(p_discount_total, 2) then
      raise exception 'COUPON_INVALID: coupon snapshot does not match the quote.' using errcode = '22023';
    end if;
    select rac.coupon_id into v_active_coupon_id
      from public.retailer_active_coupons rac
     where rac.retailer_id = p_retailer_id
     for update;
    if v_active_coupon_id is distinct from p_coupon_id then
      raise exception 'COUPON_INVALID: the active coupon changed after the quote.' using errcode = '40001';
    end if;

    select * into v_coupon
      from public.coupons c
     where c.id = p_coupon_id
     for update;
    if not found
       or v_coupon.is_active is not true
       or now() < v_coupon.starts_at
       or now() > v_coupon.expires_at
       or (v_coupon.retailer_id is not null and v_coupon.retailer_id <> p_retailer_id)
       or upper(btrim(v_coupon.code)) <> upper(btrim(p_coupon_code)) then
      raise exception 'COUPON_INVALID: this coupon is no longer eligible.' using errcode = '23514';
    end if;
  end if;

  -- Product pricing locks (same as v1), stable ASC order.
  for v_item in
    select distinct pp.product_id
      from jsonb_to_recordset(p_order_items) as r(pack_id uuid)
      join public.product_packs pp on pp.id = r.pack_id
     order by pp.product_id
  loop
    perform pg_advisory_xact_lock(
      hashtextextended('retailer-pricing:' || v_item.product_id::text, 0)
    );
  end loop;

  -- Per-line revalidation: Maharani lines mirror v1 exactly; seller lines
  -- revalidate offer + seller + floor + offer price under a shared row lock.
  for v_item in
    select r.pack_id, r.seller_offer_id, r.quantity, r.unit_price, r.gst_percent, r.line_total
      from jsonb_to_recordset(p_order_items) as r(
        pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
        gst_percent numeric, line_total numeric
      )
     order by r.pack_id, r.seller_offer_id nulls first
  loop
    if v_item.seller_offer_id is null then
      select pp.product_id, pp.units_per_case, pp.moq, pp.is_active, p.is_active,
             p.gst_percent, pp.case_price, pp.ptr, pp.base_price, r.area_id
        into v_product_id, v_units_per_case, v_moq, v_pack_active, v_product_active,
             v_gst_percent, v_pack_case_price, v_pack_ptr, v_pack_base_price, v_retailer_area_id
        from public.product_packs pp
        join public.products p on p.id = pp.product_id
        join public.retailers r on r.id = p_retailer_id
       where pp.id = v_item.pack_id
       for share of pp, p;
      if not found or not v_pack_active or not v_product_active then
        raise exception 'PACK_UNAVAILABLE: a selected pack is no longer active.' using errcode = '23514';
      end if;
      if v_item.quantity < v_moq then
        raise exception 'MINIMUM_ORDER_QUANTITY: minimum is % pieces for this pack.', v_moq using errcode = '23514';
      end if;
      if round(v_item.gst_percent, 2) is distinct from round(v_gst_percent, 2) then
        raise exception 'ORDER_PRICE_CHANGED: the GST rate changed after the quote.' using errcode = '40001';
      end if;

      select pl.price
        into v_product_override
        from public.price_lists pl
       where pl.product_id = v_product_id
         and pl.scope = 'retailer'
         and pl.retailer_id = p_retailer_id
         and pl.is_active
         and pl.valid_from <= now()
       order by pl.priority desc
       limit 1;
      if v_product_override is null and v_retailer_area_id is not null then
        select pl.price
          into v_product_override
          from public.price_lists pl
         where pl.product_id = v_product_id
           and pl.scope = 'area'
           and pl.area_id = v_retailer_area_id
           and pl.is_active
           and pl.valid_from <= now()
         order by pl.priority desc
         limit 1;
      end if;
      v_current_case_price := coalesce(v_product_override, v_pack_case_price, v_pack_ptr, v_pack_base_price);

      -- 0082 — retailer category tier pricing is authoritative. When a category
      -- price is configured for this pack + the retailer's category, it prices
      -- the line and no slab/override/case fallback applies. The helper returns
      -- NULL when no category price is configured, so every pre-existing
      -- pricing rule is byte-for-byte unchanged for those packs.
      v_category_piece_price := public.pack_category_price_per_piece(v_item.pack_id, p_retailer_id);
      if v_category_piece_price is not null then
        if round(v_item.unit_price, 2) is distinct from round(v_category_piece_price, 2) then
          raise exception 'ORDER_PRICE_CHANGED: the retailer category price changed after the quote.' using errcode = '40001';
        end if;
        continue;
      end if;

      select exists (
        select 1 from public.product_pricing_tiers ppt
         where ppt.product_pack_id = v_item.pack_id
           and ppt.is_active and ppt.rule_type = 'loose'
      ) into v_has_explicit_loose_tier;

      select ppt.price_per_piece
        into v_current_tier_price
        from public.product_pricing_tiers ppt
       where ppt.product_pack_id = v_item.pack_id
         and ppt.is_active
         and ((v_has_explicit_loose_tier and ppt.rule_type = 'loose')
           or (not v_has_explicit_loose_tier and ppt.rule_type <> 'case'))
         and ppt.min_quantity >= 1
         and ppt.min_quantity < v_units_per_case
         and (ppt.max_quantity is null or ppt.max_quantity > ppt.min_quantity)
         and ppt.min_quantity <= v_item.quantity
         and (ppt.max_quantity is null or v_item.quantity < ppt.max_quantity)
       order by ppt.min_quantity asc
       limit 1;
      if not found then
        select ppt.price_per_piece
          into v_current_tier_price
          from public.product_pricing_tiers ppt
         where ppt.product_pack_id = v_item.pack_id
           and ppt.is_active
           and ((v_has_explicit_loose_tier and ppt.rule_type = 'loose')
             or (not v_has_explicit_loose_tier and ppt.rule_type <> 'case'))
           and ppt.min_quantity >= 1
           and ppt.min_quantity < v_units_per_case
           and (ppt.max_quantity is null or ppt.max_quantity > ppt.min_quantity)
         order by ppt.min_quantity desc
         limit 1;
      end if;

      if v_current_tier_price is null then
        v_expected_unit_price := round(v_current_case_price / greatest(v_units_per_case, 1), 2);
      else
        v_expected_unit_price := v_current_tier_price;
      end if;
      if round(v_item.unit_price, 2) is distinct from round(v_expected_unit_price, 2) then
        raise exception 'ORDER_PRICE_CHANGED: the selling price changed after the quote.' using errcode = '40001';
      end if;
    else
      -- Seller offer line.
      select so.product_id, so.pack_id, so.fulfilment_type, so.unit_price_paise,
             so.moq, so.stock_quantity, so.is_active, so.moderation_status,
             so.seller_id, p.gst_percent, s.status
        into v_offer_product, v_offer_pack, v_offer_fulfilment, v_offer_price_paise,
             v_offer_moq, v_offer_stock, v_offer_active, v_offer_moderation,
             v_offer_seller, v_gst_percent, v_seller_status
        from public.seller_offers so
        join public.products p on p.id = so.product_id
        join public.sellers s on s.id = so.seller_id
       where so.id = v_item.seller_offer_id
       for share of so, s;
      if not found or not v_offer_active or v_offer_moderation <> 'approved'
         or v_seller_status <> 'active'
         or v_offer_pack is distinct from v_item.pack_id then
        raise exception 'OFFER_UNAVAILABLE: a selected seller offer is no longer available.' using errcode = '23514';
      end if;
      -- 0126: eligibility is PER SELLER and PER PRODUCT, never inherited.
      -- seller_is_trade_eligible() requires THIS seller's own approved,
      -- unexpired compliance review (0086); product_is_sale_eligible()
      -- requires THIS product's own approved review. One seller's approval
      -- never authorises another seller's goods.
      if not public.seller_is_trade_eligible(v_offer_seller) then
        raise exception 'SELLER_NOT_VERIFIED: this seller does not hold its own approved compliance review and may not trade.' using errcode = '23514';
      end if;
      if not public.product_is_sale_eligible(v_offer_product) then
        raise exception 'PRODUCT_NOT_ELIGIBLE: this product does not hold its own approved compliance review.' using errcode = '23514';
      end if;
      v_floor := public.current_offer_floor_paise(v_item.pack_id);
      if v_floor is not null and v_offer_price_paise < v_floor then
        raise exception 'PRICE_BELOW_FLOOR: the offer price is below the admin minimum for this pack.' using errcode = '23514';
      end if;
      if v_item.quantity < greatest(v_offer_moq, 1) then
        raise exception 'MINIMUM_ORDER_QUANTITY: minimum is % pieces for this seller offer.', greatest(v_offer_moq, 1) using errcode = '23514';
      end if;
      if round(v_item.gst_percent, 2) is distinct from round(v_gst_percent, 2) then
        raise exception 'ORDER_PRICE_CHANGED: the GST rate changed after the quote.' using errcode = '40001';
      end if;
      v_expected_unit_price := round(v_offer_price_paise::numeric / 100, 2);
      if round(v_item.unit_price, 2) is distinct from round(v_expected_unit_price, 2) then
        raise exception 'ORDER_PRICE_CHANGED: the seller offer price changed after the quote.' using errcode = '40001';
      end if;
      if v_offer_fulfilment = 'seller' and v_offer_stock is not null and v_item.quantity > v_offer_stock then
        raise exception 'INSUFFICIENT_STOCK: only % available for this seller offer.', v_offer_stock using errcode = '23514';
      end if;
    end if;
  end loop;

  -- Coupon eligibility: exact mirror of v1 (GST-exclusive, product filters),
  -- now over the split line set (seller lines eligible by their product too).
  if p_coupon_id is not null then
    if p_subtotal < v_coupon.minimum_order_value then
      raise exception 'COUPON_INVALID: the order no longer meets the coupon minimum.' using errcode = '23514';
    end if;

    select round(coalesce(sum(
             r.line_total - case when r.gst_percent = 0 then 0
                                 else round((r.line_total * r.gst_percent) / (100 + r.gst_percent), 2)
                            end
           ), 0), 2)
      into v_coupon_eligible_subtotal
      from jsonb_to_recordset(p_order_items) as r(
        pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
        gst_percent numeric, line_total numeric
      )
      join public.product_packs pp on pp.id = r.pack_id
      join public.products p on p.id = pp.product_id
     where r.line_total > 0
       and (v_coupon.category_id is null or p.category_id = v_coupon.category_id)
       and (v_coupon.brand_id is null or p.brand_id = v_coupon.brand_id)
       and (v_coupon.product_id is null or p.id = v_coupon.product_id)
       and r.line_total - case when r.gst_percent = 0 then 0
                               else round((r.line_total * r.gst_percent) / (100 + r.gst_percent), 2)
                          end > 0;

    if (v_coupon.category_id is not null or v_coupon.brand_id is not null or v_coupon.product_id is not null)
       and coalesce(v_coupon_eligible_subtotal, 0) <= 0 then
      raise exception 'COUPON_INVALID: the coupon no longer applies to these products.' using errcode = '23514';
    end if;

    if v_coupon.discount_type = 'percentage' then
      v_expected_coupon_discount := round(v_coupon_eligible_subtotal * v_coupon.discount_value / 100, 2);
      if v_coupon.maximum_discount is not null and v_coupon.maximum_discount > 0 then
        v_expected_coupon_discount := least(v_expected_coupon_discount, v_coupon.maximum_discount);
      end if;
    else
      v_expected_coupon_discount := v_coupon.discount_value;
    end if;
    v_expected_coupon_discount := round(
      least(greatest(coalesce(v_expected_coupon_discount, 0), 0), coalesce(v_coupon_eligible_subtotal, 0)),
      2
    );

    if v_expected_coupon_discount <= 0
       or round(p_coupon_discount, 2) is distinct from v_expected_coupon_discount
       or round(p_discount_total, 2) is distinct from v_expected_coupon_discount then
      raise exception 'COUPON_INVALID: the coupon discount changed after the quote.' using errcode = '40001';
    end if;
  end if;

  -- === Commit phase: parent → children → lines → coupon → coins → finalize. ===

  v_parent_gross_paise := round((p_subtotal + p_gst_total) * 100)::bigint;
  v_parent_gst_paise := round(p_gst_total * 100)::bigint;
  v_coupon_discount_paise := round(coalesce(p_coupon_discount, 0) * 100)::bigint;

  insert into public.orders (
    retailer_id, collected_by, status, subtotal, gst_total, discount_total,
    grand_total, notes, shipping_address, coupon_id, coupon_code,
    coupon_discount, request_key, request_fingerprint, fulfilment_profile
  ) values (
    p_retailer_id, p_collected_by, 'pending', p_subtotal, p_gst_total,
    p_discount_total, p_grand_total, nullif(btrim(p_notes), ''),
    p_shipping_address, p_coupon_id, nullif(upper(btrim(p_coupon_code)), ''),
    coalesce(p_coupon_discount, 0), p_request_key, p_request_fingerprint, v_profile
  ) returning * into v_order;

  -- Build children: one maharani pack-stock child (if any pack-stock lines)
  -- plus one child per seller, in stable sort order (maharani first, then
  -- seller id ASC). sort_index is the largest-remainder tie-break base.
  create temp table if not exists tmp_v2_children (
    sort_index integer primary key,
    child_id uuid,
    seller_id uuid,
    fulfilment_type text,
    gross_paise bigint default 0,
    gst_paise bigint default 0,
    coupon_base_paise bigint default 0,
    payable_before_coins bigint default 0
  ) on commit drop;
  delete from tmp_v2_children;

  v_child_counter := 0;
  if v_maharani_count > 0 then
    insert into tmp_v2_children (sort_index, seller_id, fulfilment_type)
    values (v_child_counter, null, 'maharani');
    v_child_counter := v_child_counter + 1;
  end if;
  for v_child in
    select distinct so.seller_id,
           min(case when so.fulfilment_type = 'seller' then 'seller' else 'maharani' end) as any_seller,
           max(case when so.fulfilment_type = 'seller' then 1 else 0 end) as has_seller_stock
      from jsonb_to_recordset(p_order_items) as r(seller_offer_id uuid)
      join public.seller_offers so on so.id = r.seller_offer_id
     where r.seller_offer_id is not null
     group by so.seller_id
     order by so.seller_id
  loop
    insert into tmp_v2_children (sort_index, seller_id, fulfilment_type)
    values (
      v_child_counter,
      v_child.seller_id,
      case when v_child.has_seller_stock = 1 then 'seller' else 'maharani' end
    );
    v_child_counter := v_child_counter + 1;
  end loop;

  -- Per-child money accumulation from the reconciled lines.
  for v_item in
    select r.pack_id, r.seller_offer_id, r.quantity, r.unit_price, r.gst_percent, r.line_total
      from jsonb_to_recordset(p_order_items) as r(
        pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
        gst_percent numeric, line_total numeric
      )
  loop
    select so.seller_id, so.fulfilment_type
      into v_offer_seller, v_offer_fulfilment
      from public.seller_offers so
     where so.id = v_item.seller_offer_id;

    v_line_gst := case when v_item.gst_percent = 0 then 0
                       else round((v_item.line_total * v_item.gst_percent) / (100 + v_item.gst_percent), 2)
                  end;
    v_line_gst_paise := round(v_line_gst * 100)::bigint;

    if v_item.seller_offer_id is null then
      update tmp_v2_children
         set gross_paise = gross_paise + round(v_item.line_total * 100)::bigint,
             gst_paise = gst_paise + v_line_gst_paise
       where seller_id is null;
    else
      update tmp_v2_children
         set gross_paise = gross_paise + round(v_item.line_total * 100)::bigint,
             gst_paise = gst_paise + v_line_gst_paise
       where seller_id = v_offer_seller;
    end if;

    -- Coupon eligibility base (GST-exclusive) per child — ineligible stays 0.
    if p_coupon_id is not null
       and v_item.line_total > 0
       and (v_coupon.category_id is null
            or exists (select 1 from public.product_packs pp join public.products p on p.id = pp.product_id
                        where pp.id = v_item.pack_id and p.category_id = v_coupon.category_id))
       and (v_coupon.brand_id is null
            or exists (select 1 from public.product_packs pp join public.products p on p.id = pp.product_id
                        where pp.id = v_item.pack_id and p.brand_id = v_coupon.brand_id))
       and (v_coupon.product_id is null
            or exists (select 1 from public.product_packs pp
                        where pp.id = v_item.pack_id and pp.product_id = v_coupon.product_id)) then
      update tmp_v2_children
         set coupon_base_paise = coupon_base_paise
             + greatest(0, round(v_item.line_total * 100)::bigint - v_line_gst_paise)
       where seller_id is not distinct from
             case when v_item.seller_offer_id is null then null else v_offer_seller end;
    end if;
  end loop;

  -- Largest-remainder shares (stable sort_index order): coupon over eligible
  -- GST-exclusive bases (ineligible children get 0), coins over post-coupon
  -- payable. Shares sum EXACTLY to the parent amounts.
  select array_agg(sort_index order by sort_index),
         array_agg(gross_paise order by sort_index),
         array_agg(gst_paise order by sort_index),
         array_agg(coupon_base_paise order by sort_index)
    into v_child_sort, v_child_gross, v_child_gst, v_child_coupon_base
    from tmp_v2_children;

  v_coupon_shares := public.allocate_largest_remainder(v_coupon_discount_paise, v_child_coupon_base);

  update tmp_v2_children
     set payable_before_coins = gross_paise - v_coupon_shares[sort_index + 1];

  select array_agg(payable_before_coins order by sort_index)
    into v_child_payable_before_coins
    from tmp_v2_children;

  v_order_total_paise := round(p_grand_total * 100)::bigint;
  -- 0126: Coins are OPTIONAL on the split path too. A zero expected amount is
  -- the explicit opt-out and must not read (or depend on) the Coins balance at
  -- all, so zero-coin checkout works even when the Coins service is unavailable.
  v_coins_used_paise := 0;
  if p_expected_coins_used_paise > 0 then
    v_available_coins_paise := greatest(
      0,
      public.get_retailer_available_credit_paise(p_retailer_id)
    );
    if p_expected_coins_used_paise > least(v_available_coins_paise, v_order_total_paise) then
      raise exception 'COIN_BALANCE_CHANGED: the available coin balance changed after the quote.' using errcode = '40001';
    end if;
    v_coins_used_paise := p_expected_coins_used_paise;
  end if;

  v_coins_shares := public.allocate_largest_remainder(
    least(v_coins_used_paise, (select coalesce(sum(payable_before_coins), 0) from tmp_v2_children)),
    v_child_payable_before_coins
  );

  -- Persist children with immutable snapshots.
  for v_child in
    select * from tmp_v2_children order by sort_index
  loop
    insert into public.sub_orders (
      parent_order_id, seller_id, fulfilment_type, status, sort_index,
      gross_paise, gst_paise, coupon_share_paise, coins_share_paise, payable_paise,
      commission_basis
    ) values (
      v_order.id,
      v_child.seller_id,
      v_child.fulfilment_type,
      'pending',
      v_child.sort_index,
      v_child.gross_paise,
      v_child.gst_paise,
      v_coupon_shares[v_child.sort_index + 1],
      v_coins_shares[v_child.sort_index + 1],
      v_child.gross_paise - v_coupon_shares[v_child.sort_index + 1] - v_coins_shares[v_child.sort_index + 1],
      'undecided'
    ) returning * into v_sub;

    v_child_ids := array_append(v_child_ids, v_sub.id);
    v_child_coupon_total := v_child_coupon_total + v_coupon_shares[v_child.sort_index + 1];
    v_child_coins_total := v_child_coins_total + v_coins_shares[v_child.sort_index + 1];
    v_children_json := v_children_json || jsonb_build_array(jsonb_build_object(
      'id', v_sub.id,
      'sellerId', v_sub.seller_id,
      'fulfilmentType', v_sub.fulfilment_type,
      'sortIndex', v_sub.sort_index,
      'grossPaise', v_sub.gross_paise,
      'gstPaise', v_sub.gst_paise,
      'couponSharePaise', v_sub.coupon_share_paise,
      'coinsSharePaise', v_sub.coins_share_paise,
      'payablePaise', v_sub.payable_paise
    ));

    if v_sub.seller_id is null then
      v_maharani_child_id := v_sub.id;
    end if;
  end loop;

  if v_child_coupon_total <> v_coupon_discount_paise
     or v_child_coins_total <> v_coins_used_paise then
    raise exception 'ALLOCATION_MISMATCH: child shares must sum exactly to the parent amounts.' using errcode = '22023';
  end if;
  if exists (select 1 from public.sub_orders where parent_order_id = v_order.id and payable_paise < 0) then
    raise exception 'ALLOCATION_MISMATCH: a child cannot carry a negative payable.' using errcode = '22023';
  end if;

  -- Lines: route to children, with the source-aware 0054/0065 deduction
  -- trigger firing per line (atomic; any failure rolls back everything).
  for v_item in
    select r.pack_id, r.seller_offer_id, r.quantity, r.unit_price, r.gst_percent, r.line_total
      from jsonb_to_recordset(p_order_items) as r(
        pack_id uuid, seller_offer_id uuid, quantity integer, unit_price numeric,
        gst_percent numeric, line_total numeric
      )
     order by r.pack_id, r.seller_offer_id nulls first
  loop
    select pp.product_id, pp.units_per_case
      into v_product_id, v_units_per_case
      from public.product_packs pp
     where pp.id = v_item.pack_id;

    if v_item.seller_offer_id is null then
      insert into public.order_items (
        order_id, product_id, pack_id, quantity, quantity_unit,
        quantity_pieces, units_per_case, unit_price, gst_percent, line_total,
        sub_order_id, seller_offer_id, source_type, fulfilment_type
      ) values (
        v_order.id, v_product_id, v_item.pack_id, v_item.quantity, 'pieces',
        v_item.quantity, v_units_per_case, v_item.unit_price,
        v_item.gst_percent, v_item.line_total,
        v_maharani_child_id, null, 'maharani', 'maharani'
      );
    else
      select so.seller_id, so.fulfilment_type
        into v_offer_seller, v_offer_fulfilment
        from public.seller_offers so
       where so.id = v_item.seller_offer_id;

      insert into public.order_items (
        order_id, product_id, pack_id, quantity, quantity_unit,
        quantity_pieces, units_per_case, unit_price, gst_percent, line_total,
        sub_order_id, seller_offer_id, source_type, fulfilment_type
      ) values (
        v_order.id, v_product_id, v_item.pack_id, v_item.quantity, 'pieces',
        v_item.quantity, v_units_per_case, v_item.unit_price,
        v_item.gst_percent, v_item.line_total,
        (select id from public.sub_orders
          where parent_order_id = v_order.id and seller_id = v_offer_seller),
        v_item.seller_offer_id,
        'seller',
        v_offer_fulfilment
      );
    end if;
  end loop;

  if p_coupon_id is not null then
    if not public.redeem_coupon(
      p_coupon_id, p_retailer_id, v_order.id, p_coupon_discount
    ) then
      raise exception 'COUPON_INVALID: this coupon is no longer eligible.' using errcode = '23514';
    end if;
    delete from public.retailer_active_coupons rac
     where rac.retailer_id = p_retailer_id and rac.coupon_id = p_coupon_id;
  end if;

  -- Coins are the payment layer: one ORDER_DEBIT per child, keys scoped to the
  -- child ('order:<parent>:<child>') with reference_id = parent id so legacy
  -- order-level replay sums stay exact.
  if v_coins_used_paise > 0 then
    for v_child in
      select * from public.sub_orders where parent_order_id = v_order.id order by sort_index
    loop
      if v_coins_shares[v_child.sort_index + 1] > 0 then
        perform public.check_and_debit_retailer_wallet(
          p_retailer_id,
          v_order.id,
          v_coins_shares[v_child.sort_index + 1],
          'order:' || v_order.id::text || ':' || v_child.id::text,
          coalesce(p_collected_by, p_retailer_id),
          'Order ' || v_order.order_number || ' — ₹' || to_char(p_grand_total, 'FM999999990.00')
        );
      end if;
    end loop;
  end if;

  -- Only a real redemption records a balance. A zero-coin order records the
  -- amount used (0) and leaves the balance snapshot empty rather than reading
  -- an optional service to store a number nobody needs.
  v_coins_balance_after_paise := null;
  update public.orders
     set coins_used_paise = v_coins_used_paise
   where id = v_order.id;
  if v_coins_used_paise > 0 then
    v_coins_balance_after_paise := greatest(
      0,
      public.get_retailer_available_credit_paise(p_retailer_id)
    );
    update public.orders
       set coins_balance_after_paise = v_coins_balance_after_paise
     where id = v_order.id;
  end if;

  if p_request_key is not null then
    update public.orders
       set request_completed_at = now()
     where id = v_order.id;
  end if;

  if p_clear_cart_after_order then
    delete from public.cart_items ci where ci.retailer_id = p_retailer_id;
  end if;

  return jsonb_build_object(
    'id', v_order.id,
    'orderNumber', v_order.order_number,
    'status', v_order.status::text,
    'grandTotalPaise', v_order_total_paise,
    'coinsUsedPaise', v_coins_used_paise,
    'coinsBalanceAfterPaise', v_coins_balance_after_paise,
    'placedAt', v_order.placed_at,
    'replayed', false,
    'fulfilmentProfile', v_profile,
    'subOrders', v_children_json
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.marketplace_offer_quotes(p_offer_ids uuid[])
 RETURNS TABLE(offer_id uuid, seller_id uuid, seller_business_name text, seller_gstin text, product_id uuid, pack_id uuid, fulfilment_type text, unit_price_paise bigint, moq integer, stock_quantity integer, in_stock boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null
     or public.current_user_role() is distinct from 'retailer'
     or not exists (select 1 from public.retailers r where r.id = auth.uid() and r.status = 'active') then
    raise exception 'An active retailer session is required.' using errcode = '42501';
  end if;
  if coalesce(cardinality(p_offer_ids), 0) < 1 or cardinality(p_offer_ids) > 200
     or array_position(p_offer_ids, null) is not null then
    raise exception 'Request between 1 and 200 offer ids.' using errcode = '22023';
  end if;
  return query
  select so.id, s.id, s.business_name, s.gstin, so.product_id, pp.id,
         so.fulfilment_type, so.unit_price_paise, so.moq,
         case when so.fulfilment_type = 'seller' then so.stock_quantity else pp.stock_quantity end,
         case when so.fulfilment_type = 'seller' then coalesce(so.stock_quantity, 0) >= so.moq else pp.stock_quantity >= so.moq end
    from public.seller_offers so
    join public.sellers s on s.id = so.seller_id
    join public.product_packs pp on pp.id = so.pack_id and pp.product_id = so.product_id
   where so.id = any(p_offer_ids)
     and so.is_active and so.moderation_status = 'approved'
     and so.unit_price_paise >= coalesce(public.current_offer_floor_paise(so.pack_id), 0)
     and pp.is_active
     and public.product_is_sale_eligible(so.product_id)
     and public.seller_is_trade_eligible(so.seller_id)
   order by so.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.marketplace_offer_tiers(p_offer_ids uuid[])
 RETURNS TABLE(offer_id uuid, min_quantity integer, max_quantity integer, unit_price_paise bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required.' using errcode = '42501';
  end if;
  if coalesce(cardinality(p_offer_ids), 0) < 1 or cardinality(p_offer_ids) > 200
     or array_position(p_offer_ids, null) is not null then
    raise exception 'Request between 1 and 200 offer ids.' using errcode = '22023';
  end if;
  return query
  select sot.seller_offer_id, sot.min_quantity, sot.max_quantity, sot.unit_price_paise
    from public.seller_offer_tiers sot
    join public.seller_offers so on so.id = sot.seller_offer_id
   where sot.seller_offer_id = any(p_offer_ids) and sot.is_active
     and (public.is_admin_or_above()
          or public.is_active_seller_member(so.seller_id)
          or (public.current_user_role() = 'retailer' and public.is_active_account()
              and so.is_active and so.moderation_status = 'approved'
              and public.product_is_sale_eligible(so.product_id)
              and public.seller_is_trade_eligible(so.seller_id)))
   order by sot.seller_offer_id, sot.min_quantity;
end;
$function$;

CREATE OR REPLACE FUNCTION public.marketplace_offers_for_product(p_product_id uuid)
 RETURNS TABLE(offer_id uuid, seller_id uuid, seller_business_name text, seller_gstin text, pack_id uuid, pack_name text, fulfilment_type text, unit_price_paise bigint, moq integer, in_stock boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if auth.uid() is null
     or public.current_user_role() is distinct from 'retailer'
     or not exists (select 1 from public.retailers r where r.id = auth.uid() and r.status = 'active') then
    raise exception 'An active retailer session is required.' using errcode = '42501';
  end if;
  return query
  select so.id, s.id, s.business_name, s.gstin, pp.id, pp.pack_name,
         so.fulfilment_type, so.unit_price_paise, so.moq,
         case when so.fulfilment_type = 'seller' then coalesce(so.stock_quantity, 0) >= so.moq else pp.stock_quantity >= so.moq end
    from public.seller_offers so
    join public.sellers s on s.id = so.seller_id
    join public.product_packs pp on pp.id = so.pack_id and pp.product_id = so.product_id
   where so.product_id = p_product_id
     and so.is_active and so.moderation_status = 'approved'
     and so.unit_price_paise >= coalesce(public.current_offer_floor_paise(so.pack_id), 0)
     and pp.is_active
     and public.product_is_sale_eligible(so.product_id)
     and public.seller_is_trade_eligible(so.seller_id)
   order by so.unit_price_paise, s.business_name, so.id;
end;
$function$;

-- Report view ------------------------------------------------------------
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

-- RLS policies -----------------------------------------------------------
drop policy if exists "product_compliance_reviews_super_admin" on public.product_compliance_reviews;
create policy "product_compliance_reviews_super_admin"
on public.product_compliance_reviews for all to authenticated
using (public.is_authenticated_super_admin())
with check (public.is_authenticated_super_admin());

drop policy if exists "product_compliance_evidence_super_admin" on public.product_compliance_evidence;
create policy "product_compliance_evidence_super_admin"
on public.product_compliance_evidence for all to authenticated
using (public.is_authenticated_super_admin())
with check (public.is_authenticated_super_admin());

drop policy if exists "product_compliance_evidence_seller_own" on public.product_compliance_evidence;
create policy "product_compliance_evidence_seller_own"
on public.product_compliance_evidence for insert to authenticated
with check (
  seller_id is not null
  and uploaded_by = auth.uid()
  and public.is_member_of_seller(seller_id)
  and exists (
    select 1 from public.seller_offers so
    where so.seller_id = product_compliance_evidence.seller_id
      and so.product_id = product_compliance_evidence.product_id
  )
);

drop policy if exists "product_compliance_evidence_seller_own_read" on public.product_compliance_evidence;
create policy "product_compliance_evidence_seller_own_read"
on public.product_compliance_evidence for select to authenticated
using (seller_id is not null and public.is_member_of_seller(seller_id));

drop policy if exists "product_compliance_review_audit_super_admin" on public.product_compliance_review_audit;
create policy "product_compliance_review_audit_super_admin"
on public.product_compliance_review_audit for select to authenticated
using (public.is_authenticated_super_admin());

drop policy if exists "seller_compliance_reviews_super_admin" on public.seller_compliance_reviews;
create policy "seller_compliance_reviews_super_admin"
on public.seller_compliance_reviews for all to authenticated
using (public.is_authenticated_super_admin())
with check (public.is_authenticated_super_admin());

drop policy if exists "seller_compliance_reviews_seller_own_read" on public.seller_compliance_reviews;
create policy "seller_compliance_reviews_seller_own_read"
on public.seller_compliance_reviews for select to authenticated
using (public.is_member_of_seller(seller_id));

drop policy if exists "seller_compliance_evidence_super_admin" on public.seller_compliance_evidence;
create policy "seller_compliance_evidence_super_admin"
on public.seller_compliance_evidence for all to authenticated
using (public.is_authenticated_super_admin())
with check (public.is_authenticated_super_admin());

drop policy if exists "seller_compliance_evidence_seller_own" on public.seller_compliance_evidence;
create policy "seller_compliance_evidence_seller_own"
on public.seller_compliance_evidence for select to authenticated
using (public.is_member_of_seller(seller_id));

drop policy if exists "seller_compliance_evidence_seller_own_insert" on public.seller_compliance_evidence;
create policy "seller_compliance_evidence_seller_own_insert"
on public.seller_compliance_evidence for insert to authenticated
with check (public.is_member_of_seller(seller_id) and uploaded_by = auth.uid());

drop policy if exists "seller_compliance_review_audit_super_admin" on public.seller_compliance_review_audit;
create policy "seller_compliance_review_audit_super_admin"
on public.seller_compliance_review_audit for select to authenticated
using (public.is_authenticated_super_admin());

-- Indexes ----------------------------------------------------------------
create index if not exists idx_product_compliance_reviews_status
  on public.product_compliance_reviews (review_status, expires_at);

create index if not exists idx_product_compliance_evidence_product
  on public.product_compliance_evidence (product_id, seller_id, evidence_type);

create index if not exists idx_product_compliance_review_audit_review
  on public.product_compliance_review_audit (product_compliance_review_id, created_at desc);

create index if not exists idx_seller_compliance_reviews_status
  on public.seller_compliance_reviews (review_status, expires_at);

create index if not exists idx_seller_compliance_evidence_seller
  on public.seller_compliance_evidence (seller_id, evidence_type);

create index if not exists idx_seller_compliance_review_audit_review
  on public.seller_compliance_review_audit (seller_compliance_review_id, created_at desc);

-- Gate triggers ----------------------------------------------------------
create trigger trg_compliance_order_item
before insert on public.order_items
for each row execute function public.enforce_order_item_compliance();

create trigger trg_compliance_product_pack_change
before insert or update on public.product_packs
for each row execute function public.enforce_product_pack_compliance_change();

create trigger trg_0087_bump_product_revision_from_pack_change
after insert or update or delete on public.product_packs
for each row execute function public.bump_product_revision_from_pack_change();

create trigger trg_0087_bump_product_revision_from_brand_change
after update on public.brands
for each row execute function public.bump_product_revision_from_brand_change();

create trigger trg_0087_bump_product_revision_from_category_change
after update on public.categories
for each row execute function public.bump_product_revision_from_category_change();

create trigger trg_compliance_product_publication
before insert or update on public.products
for each row execute function public.enforce_product_compliance_publication();

create trigger trg_0087_enforce_product_regulatory_classification
before insert or update on public.products
for each row execute function public.enforce_product_regulatory_classification();

create trigger trg_0087_bump_product_compliance_revision
before update on public.products
for each row execute function public.bump_product_compliance_revision();

create trigger trg_0087_audit_product_compliance_revision_invalidation
after update on public.products
for each row execute function public.audit_product_compliance_revision_invalidation();

create trigger trg_compliance_seller_offer
before insert or update on public.seller_offers
for each row execute function public.enforce_seller_offer_compliance();

create trigger trg_compliance_seller_activation
before insert or update on public.sellers
for each row execute function public.enforce_seller_compliance_activation();

create trigger trg_compliance_seller_profile_change
before update on public.sellers
for each row execute function public.enforce_seller_compliance_profile_change();

create trigger trg_0087_bump_seller_compliance_revision
before update on public.sellers
for each row execute function public.bump_seller_compliance_revision();

create trigger trg_0087_audit_seller_compliance_revision_invalidation
after update on public.sellers
for each row execute function public.audit_seller_compliance_revision_invalidation();

create trigger trg_0087_enforce_product_compliance_evidence_storage_binding
before insert or update on public.product_compliance_evidence
for each row execute function public.enforce_product_compliance_evidence_storage_binding();

create trigger trg_0087_enforce_seller_compliance_evidence_storage_binding
before insert or update on public.seller_compliance_evidence
for each row execute function public.enforce_seller_compliance_evidence_storage_binding();

create trigger trg_0087_stamp_product_compliance_approval_revision
before insert or update on public.product_compliance_reviews
for each row execute function public.stamp_product_compliance_approval_revision();

create trigger trg_0087_stamp_seller_compliance_approval_revision
before insert or update on public.seller_compliance_reviews
for each row execute function public.stamp_seller_compliance_approval_revision();

create trigger trg_audit_product_compliance_review
after insert or update on public.product_compliance_reviews
for each row execute function public.audit_product_compliance_review();

create trigger trg_audit_seller_compliance_review
after insert or update on public.seller_compliance_reviews
for each row execute function public.audit_seller_compliance_review();

create trigger trg_enforce_product_compliance_review
before insert or update on public.product_compliance_reviews
for each row execute function public.enforce_product_compliance_review();

create trigger trg_enforce_seller_compliance_review
before insert or update on public.seller_compliance_reviews
for each row execute function public.enforce_seller_compliance_review();

commit;
