-- ============================================================================
-- 0135: Correct two stale platform-feature flags (0020 seed leftovers).
--
-- The 0020 seed marked `wallet_credit`, `analytics` and `gst_invoice` as
-- "Not Implemented". Two of those have since shipped for real:
--
--   * wallet_credit — retailers carry credit_limit / outstanding_balance,
--     the coin wallet + ledger are live, salesman collections record
--     cash/UPI/bank/cheque receipts against balances, and the command
--     center computes per-retailer credit positions (over-limit alerts).
--     Retailer surface: /retailer/account/ledger.
--
--   * analytics — the admin dashboard (KPIs, channel-failure signals,
--     banner performance, inventory/compliance signals) at
--     /admin/dashboard, backed by /admin/reports.
--
-- `gst_invoice` deliberately STAYS not-implemented: tax-invoice issuance
-- is fail-closed by policy (lib/retailer/tax-invoice-readiness.ts) until
-- verified per-seller issuer particulars and CA-confirmed tax mappings
-- are recorded. Rendering code exists but must not publish a statutory
-- invoice before that gate opens.
--
-- Idempotent: only rows still flagged not-implemented are updated.
-- ============================================================================

update public.platform_features
   set is_implemented = true,
       route = '/retailer/account/ledger',
       updated_at = now()
 where key = 'wallet_credit'
   and not is_implemented;

update public.platform_features
   set is_implemented = true,
       route = '/admin/dashboard',
       updated_at = now()
 where key = 'analytics'
   and not is_implemented;
