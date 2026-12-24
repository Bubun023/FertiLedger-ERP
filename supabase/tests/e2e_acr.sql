-- ============================================================
-- Migration 074: seasons, ACR limits per product per season, the check when a REAL farmer sale is posted
-- (WARN / BLOCK, admin exception used once), and the usage report (also per linked retailer).
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000e401'''
\set U   '''00000000-0000-0000-0000-00000000e402'''
\set O   '''00000000-0000-0000-0000-00000000e403'''
\set UF  '''00000000-0000-0000-0000-00000000e404'''
\set UV  '''00000000-0000-0000-0000-00000000e405'''
\set L   '''00000000-0000-0000-0000-00000000e411'''
\set P1  '''00000000-0000-0000-0000-00000000e421'''
\set P2  '''00000000-0000-0000-0000-00000000e422'''
\set P3  '''00000000-0000-0000-0000-00000000e423'''
\set B1  '''00000000-0000-0000-0000-00000000e431'''
\set B2  '''00000000-0000-0000-0000-00000000e432'''
\set B3  '''00000000-0000-0000-0000-00000000e433'''
\set F1  '''00000000-0000-0000-0000-00000000e441'''
\set F2  '''00000000-0000-0000-0000-00000000e442'''
\set F3  '''00000000-0000-0000-0000-00000000e443'''
\set F4  '''00000000-0000-0000-0000-00000000e444'''
\set R   '''00000000-0000-0000-0000-00000000e451'''

CREATE OR REPLACE FUNCTION public.t_eq(label text, got numeric, want numeric) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t_txt(label text, got text, want text) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t_fails(label text, stmt text, expect text) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: expected an error containing "%", but it succeeded', label, expect;
END $$;
-- a farmer sale ready to post (POS_RECORDED, no subsidy, no GST, cash)
CREATE OR REPLACE FUNCTION public.t_fs(n text, farmer uuid, product uuid, batch uuid, qty numeric, d date) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE v_id uuid := gen_random_uuid();
BEGIN
  INSERT INTO farmer_sales(id, tenant_id, organisation_id, sale_number, sale_date, farmer_id, farmer_name, sale_at_location,
     product_id, hsn_code, batch_id, qty_sold, unit_of_measure, selling_price_per_unit, subsidy_per_unit, gross_amount,
     total_subsidy_amount, farmer_payable_amount, gst_rate, gst_amount, net_amount, cash_received, credit_amount,
     subsidy_type, fms_dealer_id, pos_transaction_id, status)
  SELECT v_id, f.tenant_id, f.organisation_id, n, d, farmer, f.first_name || ' ' || f.last_name, '00000000-0000-0000-0000-00000000e411',
     product, '3102', batch, qty, 'BAG', 100, 0, qty * 100, 0, qty * 100, 0, 0, qty * 100, qty * 100, 0,
     'NONE', 'DLR-E4', 'POS-' || n, 'POS_RECORDED'
    FROM farmers f WHERE f.id = farmer;
  RETURN v_id;
END $$;
CREATE OR REPLACE FUNCTION public.t_sale(n text, farmer uuid, product uuid, batch uuid, qty numeric, d date) RETURNS uuid
LANGUAGE plpgsql AS $$ DECLARE id uuid := public.t_fs(n, farmer, product, batch, qty, d); BEGIN PERFORM post_farmer_sale(id); RETURN id; END $$;
CREATE OR REPLACE FUNCTION public.t_sid(n text) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM farmer_sales WHERE sale_number = n $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_fs(text,uuid,uuid,uuid,numeric,date), public.t_sale(text,uuid,uuid,uuid,numeric,date), public.t_sid(text) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'acr-1', 'ACR One');
SELECT onboard_tenant(:T, 'ACR One');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@acr.test'), (:UF, 'f@acr.test'), (:UV, 'v@acr.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Admin'), (:UF, :T, 'Compliance'), (:UV, :T, 'Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'ACR Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:UF::uuid, 'FMS_COMPLIANCE'), (:UV::uuid, 'VIEWER')) v(u, rn)
  JOIN roles r ON r.tenant_id = :T AND r.name = v.rn;
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Shop', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required) VALUES
  (:P1, :T, :O, 'Neem Urea', 'FERTILIZER', '3102', 'BAG', 0, true),
  (:P2, :T, :O, 'DAP', 'FERTILIZER', '3105', 'BAG', 0, true),
  (:P3, :T, :O, 'MOP', 'FERTILIZER', '3104', 'BAG', 0, true);
-- a non-LOA retailer; F1 is linked to it, F2 has no land, F3 has 3 acres, F4 independent
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, loa_applicable)
  VALUES (:R, :T, :O, 'Gram Krishi Store', 'CUSTOMER', true, false);
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, village, cultivated_area_acres, farmer_code, farmer_type, linked_retailer_id) VALUES
  (:F1, :T, :O, 'Ram', 'Kumar', 'Rampur', 2, 'F-1', 'LINKED', :R),
  (:F2, :T, :O, 'Mohan', 'Roy', 'Gopalpur', NULL, 'F-2', 'INDEPENDENT', NULL),
  (:F3, :T, :O, 'Sita', 'Das', 'Gopalpur', 3, 'F-3', 'INDEPENDENT', NULL),
  (:F4, :T, :O, 'Hari', 'Pal', 'Rampur', 1, 'F-4', 'INDEPENDENT', NULL);
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),('1040','Subsidy Receivable','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('4001','COGS Fert','EXPENSE')) v(c,n,t);
INSERT INTO batch_register(id, tenant_id, organisation_id, batch_number, product_id, location_id, opening_qty, current_qty,
   unit_of_measure, purchase_rate, landing_cost_per_unit, status) VALUES
  (:B1, :T, :O, 'U-1', :P1, :L, 500, 0, 'BAG', 80, 80, 'OPEN'),
  (:B2, :T, :O, 'D-1', :P2, :L, 500, 0, 'BAG', 80, 80, 'OPEN'),
  (:B3, :T, :O, 'M-1', :P3, :L, 500, 0, 'BAG', 80, 80, 'OPEN');
INSERT INTO stock_ledger(tenant_id, organisation_id, movement_type, product_id, batch_id, to_location_id, qty, unit_of_measure) VALUES
  (:T, :O, 'OPENING', :P1, :B1, :L, 500, 'BAG'), (:T, :O, 'OPENING', :P2, :B2, :L, 500, 'BAG'), (:T, :O, 'OPENING', :P3, :B3, :L, 500, 'BAG');

SET ROLE authenticated;

-- ── 1. seasons (FMS compliance maintains them) ──
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_txt('Kharif season saved', (SELECT season_type FROM save_agri_season(NULL, 'Kharif Test', 'KHARIF', CURRENT_DATE - 200, CURRENT_DATE - 61)), 'KHARIF');
SELECT t_txt('Rabi season saved', (SELECT season_type FROM save_agri_season(NULL, 'Rabi Test', 'RABI', CURRENT_DATE - 60, CURRENT_DATE + 60)), 'RABI');
SELECT id AS rabi FROM agri_seasons WHERE name = 'Rabi Test' \gset
SELECT t_fails('overlapping season refused', $$SELECT save_agri_season(NULL, 'Zaid Test', 'ZAID', CURRENT_DATE + 50, CURRENT_DATE + 120)$$, 'overlap');
SELECT t_fails('end before start refused', $$SELECT save_agri_season(NULL, 'Bad', 'ZAID', CURRENT_DATE + 100, CURRENT_DATE + 90)$$, 'end on or after');
SELECT t_fails('duplicate name refused', $$SELECT save_agri_season(NULL, 'rabi test', 'ZAID', CURRENT_DATE + 70, CURRENT_DATE + 120)$$, 'already exists');

-- ── 2. limits: urea 10 bags per farmer (BLOCK); DAP 2 bags per acre (WARN); MOP none ──
SELECT t_txt('urea limit saved', (SELECT enforcement FROM save_acr_limit(:P1, 'RABI', 10, NULL, 'BLOCK')), 'BLOCK');
SELECT t_txt('DAP limit saved', (SELECT enforcement FROM save_acr_limit(:P2, 'RABI', NULL, 2, 'WARN')), 'WARN');
SELECT t_txt('re-saving updates (one per product + season type)', (SELECT max_qty_per_farmer::text FROM save_acr_limit(:P1, 'RABI', 10, NULL, 'BLOCK', true, 'per district order')), '10.000');
SELECT t_fails('a limit needs a maximum', $$SELECT save_acr_limit('00000000-0000-0000-0000-00000000e423', 'RABI', NULL, NULL)$$, 'maximum per farmer');
SELECT t_fails('users cannot write limits directly', $$INSERT INTO acr_limits(tenant_id, organisation_id, product_id, season_type, max_qty_per_farmer) VALUES ('00000000-0000-0000-0000-00000000e401', '00000000-0000-0000-0000-00000000e403', '00000000-0000-0000-0000-00000000e423', 'RABI', 1)$$, 'permission denied');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot set limits', $$SELECT save_acr_limit('00000000-0000-0000-0000-00000000e423', 'RABI', 5, NULL)$$, 'permission');

-- ── 3. the check ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('no season on that date', acr_check(:F1, :P1, CURRENT_DATE + 100, 1)->>'status', 'NO_SEASON');
SELECT t_txt('no limit for MOP', acr_check(:F1, :P3, CURRENT_DATE, 1)->>'status', 'NO_LIMIT');
SELECT t_txt('within', acr_check(:F1, :P1, CURRENT_DATE, 10)->>'status', 'WITHIN');
SELECT t_txt('over', acr_check(:F1, :P1, CURRENT_DATE, 10.5)->>'status', 'OVER');
SELECT t_txt('per-acre limit = 2 x 3 acres', acr_check(:F3, :P2, CURRENT_DATE, 1)->>'limit', '6.000');
SELECT t_txt('per-acre limit without land', acr_check(:F2, :P2, CURRENT_DATE, 1)->>'status', 'NO_LAND');

-- ── 4. posting real sales ──
-- a Kharif purchase does not count in Rabi
SELECT t_sale('K1', :F1, :P1, :B1, 9, CURRENT_DATE - 100);
SELECT t_txt('Kharif sale had no limit (no Kharif limit set)', (SELECT (acr_snapshot->>'status') FROM farmer_sales WHERE sale_number = 'K1'), 'NO_LIMIT');
SELECT t_sale('R1', :F1, :P1, :B1, 6, CURRENT_DATE - 10);
SELECT t_eq('used in Rabi = 6 (Kharif not counted)', (acr_check(:F1, :P1, CURRENT_DATE, 0)->>'used')::numeric, 6);
SELECT t_txt('snapshot kept on the sale', (SELECT (acr_snapshot->>'status') || ' ' || (acr_snapshot->>'used') || '+' || (acr_snapshot->>'this_qty') || ' left ' || (acr_snapshot->>'remaining_after') FROM farmer_sales WHERE sale_number = 'R1'), 'WITHIN 0+6.000 left 4.000');
SELECT t_fs('R2', :F1, :P1, :B1, 5, CURRENT_DATE - 2);
SELECT t_fails('over a BLOCK limit is refused', $$SELECT post_farmer_sale(t_sid('R2'))$$, 'ACR limit');
SELECT t_txt('refused sale left unposted', (SELECT status::text FROM farmer_sales WHERE sale_number = 'R2'), 'POS_RECORDED');
SELECT t_eq('stock untouched by the refused sale', (SELECT current_qty FROM batch_register WHERE id = :B1), 485);

-- exception: admins only, written reason and approval reference, used once
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('compliance cannot approve an exception', $$SELECT approve_acr_override(t_sid('R2'), 'farmer has 3 acres more', 'DAO/12')$$, 'Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('reason too short', $$SELECT approve_acr_override(t_sid('R2'), 'ok', 'DAO/12')$$, '10 characters');
SELECT t_fails('approval reference needed', $$SELECT approve_acr_override(t_sid('R2'), 'extra land leased this season', ' ')$$, 'reference');
SELECT t_fails('a sale within its limit needs no exception', $$SELECT approve_acr_override(t_fs('R9', '00000000-0000-0000-0000-00000000e444', '00000000-0000-0000-0000-00000000e421', '00000000-0000-0000-0000-00000000e431', 1, CURRENT_DATE), 'farmer has more land now', 'DAO/1')$$, 'no approval is needed');
SELECT t_txt('exception recorded', (SELECT approval_ref FROM approve_acr_override(t_sid('R2'), 'extra land leased this season', 'DAO/12')), 'DAO/12');
SELECT post_farmer_sale(t_sid('R2'));
SELECT t_txt('sale posted with the exception', (SELECT status::text || ' ' || (acr_snapshot->>'status') || ' ' || ((acr_snapshot ? 'override_id')::text) FROM farmer_sales WHERE sale_number = 'R2'), 'POSTED OVER true');
SELECT t_eq('exception used', (SELECT count(*) FROM acr_overrides WHERE farmer_sale_id = t_sid('R2') AND used_at IS NOT NULL), 1);
SELECT t_fails('no second exception for a posted sale', $$SELECT approve_acr_override(t_sid('R2'), 'extra land leased this season', 'DAO/13')$$, 'already');
-- the next one is blocked again: an exception is for one sale only
SELECT t_fs('R3', :F1, :P1, :B1, 1, CURRENT_DATE - 1);
SELECT t_fails('next sale blocked again', $$SELECT post_farmer_sale(t_sid('R3'))$$, 'ACR limit');

-- WARN limits post, and the sale records what was found
SELECT t_sale('D1', :F2, :P2, :B2, 4, CURRENT_DATE - 5);
SELECT t_txt('no land, WARN: posted and flagged', (SELECT status::text || ' ' || (acr_snapshot->>'status') FROM farmer_sales WHERE sale_number = 'D1'), 'POSTED NO_LAND');
SELECT t_sale('D2', :F3, :P2, :B2, 7, CURRENT_DATE - 5);
SELECT t_txt('over a WARN limit: posted and flagged', (SELECT status::text || ' ' || (acr_snapshot->>'status') FROM farmer_sales WHERE sale_number = 'D2'), 'POSTED OVER');
SELECT t_sale('U4', :F4, :P1, :B1, 8, CURRENT_DATE - 3);
-- switching DAP to BLOCK: a per-acre limit cannot be checked for a farmer without land
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT save_acr_limit(:P2, 'RABI', NULL, 2, 'BLOCK');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fs('D3', :F2, :P2, :B2, 1, CURRENT_DATE);
SELECT t_fails('BLOCK + no land refused', $$SELECT post_farmer_sale(t_sid('D3'))$$, 'no cultivated area');

-- ── 5. usage report ──
SELECT t_txt('F1 urea: 11 of 10, over, one exception',
  (SELECT qty || '/' || limit_qty || ' ' || status || ' ' || overrides FROM rpt_acr_usage(:'rabi') WHERE farmer_code = 'F-1'), '11.000/10.000 OVER 1');
SELECT t_txt('F3 DAP over its per-acre limit',
  (SELECT qty || '/' || limit_qty || ' ' || basis || ' ' || status FROM rpt_acr_usage(:'rabi') WHERE farmer_code = 'F-3'), '7.000/6.000 PER_ACRE OVER');
SELECT t_txt('F2 DAP no land', (SELECT status FROM rpt_acr_usage(:'rabi') WHERE farmer_code = 'F-2'), 'NO_LAND');
SELECT t_txt('F4 urea near the limit (8 of 10)', (SELECT status || ' ' || used_pct FROM rpt_acr_usage(:'rabi') WHERE farmer_code = 'F-4'), 'NEAR 80.0');
SELECT t_txt('retailer filter: only its linked farmers', (SELECT string_agg(farmer_code || ':' || linked_retailer, ',') FROM rpt_acr_usage(:'rabi', :R)), 'F-1:Gram Krishi Store');
SELECT t_eq('MOP has no limit, so it is not in the report', (SELECT count(*) FROM rpt_acr_usage(:'rabi') WHERE product_name = 'MOP'), 0);

-- ── 6. a cancelled sale stops counting ──
SELECT cancel_farmer_sale(t_sid('R1'), 'wrong farmer selected at the counter');
SELECT t_eq('used drops to 5 after cancelling the 6-bag sale', (acr_check(:F1, :P1, CURRENT_DATE, 0)->>'used')::numeric, 5);
SELECT post_farmer_sale(t_sid('R3'));
SELECT t_txt('now within the limit again', (SELECT status::text || ' ' || (acr_snapshot->>'status') FROM farmer_sales WHERE sale_number = 'R3'), 'POSTED WITHIN');

RESET ROLE;
\echo 'e2e_acr: ALL PASSED'
