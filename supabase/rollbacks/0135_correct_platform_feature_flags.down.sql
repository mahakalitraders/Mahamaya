-- ============================================================================
-- Rollback for 0135: restore the two corrected platform-feature flags to
-- their 0020 seed state (not implemented, no route). `gst_invoice` was
-- not touched by 0135 and needs no rollback.
-- ============================================================================

update public.platform_features
   set is_implemented = false,
       route = null,
       updated_at = now()
 where key = 'wallet_credit';

update public.platform_features
   set is_implemented = false,
       route = null,
       updated_at = now()
 where key = 'analytics';
