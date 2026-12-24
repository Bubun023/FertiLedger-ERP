-- ============================================================
-- 070 Inventory integrity (found by supabase/tests/e2e_inventory.sql)
--   1. A batch on hold (QUARANTINE / RECALLED / EXPIRED) could not be sold, but it could still be
--      dispatched by a stock transfer to an ordinary godown or a C&F depot, and swapped out by a stock
--      journal into a fresh OPEN batch - both ways round the hold. Now such a batch can only be
--      transferred to a QUARANTINE / DAMAGED / EXPIRED location, and cannot go out on a stock journal.
--      (Write-offs by stock adjustment and returns to the supplier by debit note stay allowed.)
--   2. Stock is valued at a per-unit cost kept to 4 decimals, but every posting books round(qty x cost, 2), so
--      paise-level differences build up between Stock in Hand (GL 1020) and the stock valuation report
--      (12 single-bag sales of a batch costing 8.3333 leave Rs 0.04 behind). post_stock_rounding books that
--      difference (loss DR 4050 / gain CR 3020) - only if it is small (<= Rs 50); anything bigger is a real error
--      to investigate, not rounding.
-- Safe to run more than once.
-- ============================================================

-- ─── 1a. transfers ──
DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.rpc_dispatch_stock_transfer(uuid,uuid,uuid)'::regprocedure);
  IF def LIKE '%HELD_BATCH_TRANSFER_RULE%' THEN RETURN; END IF;
  newdef := replace(def,
    '  -- availability per product+batch (summed across lines), serialised per product',
    '  -- HELD_BATCH_TRANSFER_RULE: stock on hold may only move to a quarantine / damaged / expired location
  SELECT bb.batch_number || '' is '' || bb.status::text INTO b.batch_number
    FROM stock_transfer_items it JOIN batch_register bb ON bb.id = it.source_batch_id
   WHERE it.transfer_id = p_transfer_id AND bb.status::text IN (''QUARANTINE'', ''RECALLED'', ''EXPIRED'')
   LIMIT 1;
  IF FOUND AND (SELECT location_type::text FROM locations WHERE id = t.destination_location_id)
               NOT IN (''QUARANTINE'', ''DAMAGED'', ''EXPIRED'') THEN
    RAISE EXCEPTION ''Batch %: stock on hold can only be moved to a quarantine, damaged or expired location (release the batch first)'', b.batch_number;
  END IF;

  -- availability per product+batch (summed across lines), serialised per product');
  IF newdef = def THEN RAISE EXCEPTION 'Could not patch the held-batch rule in rpc_dispatch_stock_transfer'; END IF;
  EXECUTE newdef;
END $$;

-- ─── 1b. stock journals ──
DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_stock_journal(uuid,date,uuid,text,jsonb,jsonb,uuid,uuid)'::regprocedure);
  IF def LIKE '%HELD_BATCH_JOURNAL_RULE%' THEN RETURN; END IF;
  newdef := replace(def,
    '    IF NOT FOUND THEN RAISE EXCEPTION ''An outgoing batch was not found''; END IF;',
    '    IF NOT FOUND THEN RAISE EXCEPTION ''An outgoing batch was not found''; END IF;
    -- HELD_BATCH_JOURNAL_RULE: a batch on hold cannot be swapped into fresh stock
    IF b.status::text IN (''QUARANTINE'', ''RECALLED'', ''EXPIRED'') THEN
      RAISE EXCEPTION ''Batch % is % and cannot go out on a stock journal (release the batch first)'', b.batch_number, b.status;
    END IF;');
  IF newdef = def THEN RAISE EXCEPTION 'Could not patch the held-batch rule in post_stock_journal'; END IF;
  EXECUTE newdef;
END $$;

-- ─── 2. stock rounding difference ──
CREATE OR REPLACE FUNCTION public.post_stock_rounding(p_organisation_id uuid, p_as_of date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  v_gl     numeric;
  v_sub    numeric;
  v_diff   numeric;
  v_jv     uuid;
  c_limit  CONSTANT numeric := 50;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT EXISTS (SELECT 1 FROM organisations WHERE id = p_organisation_id AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Organisation not found';
  END IF;
  IF p_as_of IS NULL OR p_as_of > CURRENT_DATE THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  PERFORM public.assert_period_not_locked(v_tenant, p_organisation_id, p_as_of);
  PERFORM pg_advisory_xact_lock(hashtextextended('stock_rounding:' || v_tenant::text, 0));

  SELECT COALESCE(SUM(balance), 0) INTO v_gl FROM public.rpt_account_balances(p_as_of) WHERE account_code = '1020';
  SELECT COALESCE(SUM(value), 0) + COALESCE(public.rpt_stock_in_transit(p_as_of), 0) INTO v_sub FROM public.rpt_stock_valuation(p_as_of);
  v_diff := round(v_gl - v_sub, 2);

  IF v_diff = 0 THEN RAISE EXCEPTION 'Stock already ties to the books on %: nothing to adjust', to_char(p_as_of, 'DD-MM-YYYY'); END IF;
  IF abs(v_diff) > c_limit THEN
    RAISE EXCEPTION 'The difference of % is too large to be rounding (limit %). Find the cause first: look for manual journals on Stock in Hand or unaccounted stock movements.', v_diff, c_limit;
  END IF;

  v_jv := public._create_posted_jv(v_tenant, p_organisation_id, NULL, p_as_of, 'JOURNAL', 'STOCK_ROUNDING', NULL,
            'Stock valuation rounding difference as on ' || to_char(p_as_of, 'DD-MM-YYYY'),
            CASE WHEN v_diff > 0
                 THEN jsonb_build_array(jsonb_build_object('code', '4050', 'debit', v_diff), jsonb_build_object('code', '1020', 'credit', v_diff))
                 ELSE jsonb_build_array(jsonb_build_object('code', '1020', 'debit', -v_diff), jsonb_build_object('code', '3020', 'credit', -v_diff)) END);
  RETURN jsonb_build_object('voucher_id', v_jv, 'amount', v_diff);
END $$;
REVOKE ALL ON FUNCTION public.post_stock_rounding(uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_stock_rounding(uuid, date) TO authenticated;
