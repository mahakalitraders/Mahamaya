-- ============================================================================
-- 0137: Disclose the information collected by the website and app in Terms.
--
-- Owner-requested content update. This migration edits only the known Terms
-- DRAFT (version 1.0 with owner_review_pending). It does not publish the page,
-- change a published snapshot, change a legal approval, or mark the business
-- profile/GST registration as verified. Those remain separate controlled acts.
--
-- The section is additive and idempotent. If the draft or its review state has
-- changed, or the section already exists, no content is overwritten.
--
-- Rollback: supabase/rollbacks/0137_disclose_collected_information_in_terms.down.sql
-- ============================================================================

begin;

do $migration$
declare
  v_page_id uuid;
begin
  if to_regclass('public.site_pages') is null
     or to_regclass('public.site_page_sections') is null
     or to_regclass('public.site_page_admin_notes') is null then
    raise exception '0137 requires the website content tables from 0104/0105.';
  end if;

  select p.id into v_page_id
    from public.site_pages p
    join public.site_page_admin_notes n on n.page_id = p.id
   where p.slug = 'terms'
     and p.status = 'draft'
     and p.version = '1.0'
     and n.review_status = 'owner_review_pending'
   limit 1;

  if v_page_id is null then
    raise notice '0137: no eligible Terms draft found; no content changed.';
    return;
  end if;

  if exists (
    select 1 from public.site_page_sections
     where page_id = v_page_id
       and heading = 'Information we collect'
  ) then
    raise notice '0137: data-collection disclosure already exists; no duplicate added.';
    return;
  end if;

  insert into public.site_page_sections (
    page_id, heading, body, bullets, sort_order
  ) values (
    v_page_id,
    'Information we collect',
    array[
      'Depending on how you use the website or app, we collect the details you provide when you create an account or place an order, including your name, mobile number, email, shop or business details, billing and delivery addresses, and GSTIN if you choose to provide it.',
      'We also record order and purchase history, delivery status, Cash on Delivery collection and payment status, Coins and loyalty records, support, return, grievance, policy-acceptance and account/privacy-request records, and account, login, security and device-related information needed to operate and protect the service. If you choose to save an AI shopping preference, we store that preference.',
      'We use these records to provide and secure the service, fulfil orders, handle support and disputes, maintain accounting, tax and legal records, and prevent fraud or misuse. See the [Privacy Policy](/legal/privacy) for retention, sharing and your rights. Do not send passwords, OTPs or unnecessary sensitive information through customer support.'
    ]::text[],
    array[
      'Vercel Web Analytics page-visit usage data.',
      'Banner impression and click events with a salted session hash, placement, surface and device class; the banner event does not store an IP address or raw user ID.',
      'Information needed for accounting, tax, fraud prevention, dispute handling and legal compliance.'
    ]::text[],
    45
  );
end;
$migration$;

commit;
