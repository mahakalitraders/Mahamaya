-- Rollback for 0137_disclose_collected_information_in_terms.sql.
-- Removes only the exact section written by 0137 while Terms remains an
-- eligible draft. It never changes a published snapshot or a policy approval.

begin;

do $rollback$
declare
  v_page_id uuid;
begin
  select p.id into v_page_id
    from public.site_pages p
    join public.site_page_admin_notes n on n.page_id = p.id
   where p.slug = 'terms'
     and p.status = 'draft'
     and p.version = '1.0'
     and n.review_status = 'owner_review_pending'
   limit 1;

  if v_page_id is null then
    return;
  end if;

  delete from public.site_page_sections
   where page_id = v_page_id
     and heading = 'Information we collect'
     and sort_order = 45
     and body = array[
       'Depending on how you use the website or app, we collect the details you provide when you create an account or place an order, including your name, mobile number, email, shop or business details, billing and delivery addresses, and GSTIN if you choose to provide it.',
       'We also record order and purchase history, delivery status, Cash on Delivery collection and payment status, Coins and loyalty records, support, return, grievance, policy-acceptance and account/privacy-request records, and account, login, security and device-related information needed to operate and protect the service. If you choose to save an AI shopping preference, we store that preference.',
       'We use these records to provide and secure the service, fulfil orders, handle support and disputes, maintain accounting, tax and legal records, and prevent fraud or misuse. See the [Privacy Policy](/legal/privacy) for retention, sharing and your rights. Do not send passwords, OTPs or unnecessary sensitive information through customer support.'
     ]::text[]
     and bullets = array[
       'Vercel Web Analytics page-visit usage data.',
       'Banner impression and click events with a salted session hash, placement, surface and device class; the banner event does not store an IP address or raw user ID.',
       'Information needed for accounting, tax, fraud prevention, dispute handling and legal compliance.'
     ]::text[];
end;
$rollback$;

commit;
