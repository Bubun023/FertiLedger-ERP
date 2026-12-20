-- ============================================================
-- Phase F: anomaly reports, agri dashboard, subsidy claim-period lock (requires migrations 001-063)
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-0000000b9001'''
\set U  '''00000000-0000-0000-0000-0000000b9002'''
\set O  '''00000000-0000-0000-0000-0000000b9003'''
\set UF '''00000000-0000-0000-0000-0000000b9004'''
\set UV '''00000000-0000-0000-0000-0000000b9005'''
\set T2 '''00000000-0000-0000-0000-0000000b9101'''
\set U2 '''00000000-0000-0000-0000-0000000b9102'''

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
-- create a farmer sale (status POS_RECORDED); 5% GST on what the farmer pays, paid in cash
CREATE OR REPLACE FUNCTION public.t_fs(n text, farmer uuid, product uuid, batch uuid, qty numeric, d date,
                                      price numeric, subsidy numeric) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_id uuid := gen_random_uuid(); pay numeric := qty * (price - subsidy); gst numeric := round(qty * (price - subsidy) * 0.05, 2);
BEGIN
  INSERT INTO farmer_sales(id, tenant_id, organisation_id, sale_number, sale_date, farmer_id, farmer_name, farmer_village, sale_at_location,
     product_id, hsn_code, batch_id, qty_sold, unit_of_measure, selling_price_per_unit, subsidy_per_unit, gross_amount,
     total_subsidy_amount, farmer_payable_amount, gst_rate, gst_amount, net_amount, cash_received, credit_amount,
     subsidy_type, fms_dealer_id, pos_transaction_id, status, season)
  SELECT v_id, '00000000-0000-0000-0000-0000000b9001', '00000000-0000-0000-0000-0000000b9003', n, d, farmer,
     f.first_name || ' ' || f.last_name, f.village, '00000000-0000-0000-0000-0000000b9c01',
     product, '3102', batch, qty, 'BAG', price, subsidy, qty * price,
     qty * subsidy, pay, 5, gst, pay + gst, pay + gst, 0,
     CASE WHEN subsidy > 0 THEN 'NEEM_COATED_UREA' ELSE 'NONE' END::subsidy_type_enum, 'DLR-9', 'POS-' || n, 'POS_RECORDED', 'RABI-2026'
    FROM farmers f WHERE f.id = farmer;
  RETURN v_id;
END $$;
CREATE OR REPLACE FUNCTION public.t_sale(n text, farmer uuid, product uuid, batch uuid, qty numeric, d date,
                                        price numeric, subsidy numeric) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE id uuid := public.t_fs(n, farmer, product, batch, qty, d, price, subsidy);
BEGIN PERFORM post_farmer_sale(id); RETURN id; END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_fs(text,uuid,uuid,uuid,numeric,date,numeric,numeric), public.t_sale(text,uuid,uuid,uuid,numeric,date,numeric,numeric) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'anom-1', 'Anom One'), (:T2, 'anom-2', 'Anom Two');
SELECT onboard_tenant(:T, 'Anom One'); SELECT onboard_tenant(:T2, 'Anom Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@anom.test'), (:UF, 'f@anom.test'), (:UV, 'v@anom.test'), (:U2, 'o@anom.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Admin'), (:UF, :T, 'Compliance'), (:UV, :T, 'Viewer'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Anom Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:UF::uuid, 'FMS_COMPLIANCE'), (:UV::uuid, 'VIEWER')) v(u, rn)
  JOIN roles r ON r.tenant_id = :T AND r.name = v.rn;
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type)
  VALUES ('00000000-0000-0000-0000-0000000b9c01', :T, :O, 'Shop', 'OWN');
-- P1 urea: MRP 300 (tax-inclusive), default thresholds; P2 DAP: own limits 2 bags/acre and 5 bags in a period
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required, mrp, fertilizer_ext)
  VALUES ('00000000-0000-0000-0000-0000000b9d01', :T, :O, 'Neem Urea', 'FERTILIZER', '3102', 'BAG', 5, true, 300, '{}'),
         ('00000000-0000-0000-0000-0000000b9d02', :T, :O, 'DAP', 'FERTILIZER', '3105', 'BAG', 5, true, 1400,
          '{"max_qty_per_acre": "2", "high_qty_threshold": "5"}');
-- F1/F2: same person registered twice (name spelt differently); F3 shares F1's mobile and F2's KCC; F4 has no land
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, father_spouse_name, village, block_name, district,
                    cultivated_area_acres, phone, alt_phone, kisan_credit_card_ref, primary_crop, farmer_code)
  VALUES ('00000000-0000-0000-0000-0000000b9f01', :T, :O, 'Ram', 'Kumar', 'Shyam Lal', 'Rampur', 'Block A', 'Nadia', 2, '9000000001', NULL, NULL, 'Paddy', 'F-1'),
         ('00000000-0000-0000-0000-0000000b9f02', :T, :O, 'RAM ', ' kumar', 'shyam  lal', 'RAMPUR', 'Block A', 'Nadia', 2, '9000000002', NULL, 'KCC-77', 'Paddy', 'F-2'),
         ('00000000-0000-0000-0000-0000000b9f03', :T, :O, 'Sita', 'Das', 'Hari Das', 'Gopalpur', 'Block B', 'Nadia', 3, '9000000003', '9000000001', 'kcc 77', 'Jute', 'F-3'),
         ('00000000-0000-0000-0000-0000000b9f04', :T, :O, 'Mohan', 'Roy', NULL, 'Gopalpur', 'Block B', 'Nadia', NULL, '9000000004', NULL, NULL, NULL, 'F-4');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),('1040','Subsidy Receivable','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('4001','COGS Fert','EXPENSE')) v(c,n,t);
INSERT INTO batch_register(id, tenant_id, organisation_id, batch_number, product_id, location_id, opening_qty, current_qty,
   unit_of_measure, purchase_rate, landing_cost_per_unit, status)
VALUES ('00000000-0000-0000-0000-0000000b9b01', :T, :O, 'U-1', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9c01', 500, 0, 'BAG', 200, 200, 'OPEN'),
       ('00000000-0000-0000-0000-0000000b9b02', :T, :O, 'D-1', '00000000-0000-0000-0000-0000000b9d02', '00000000-0000-0000-0000-0000000b9c01', 100, 0, 'BAG', 1000, 1000, 'OPEN');
INSERT INTO stock_ledger(tenant_id, organisation_id, movement_type, product_id, batch_id, to_location_id, qty, unit_of_measure)
VALUES (:T, :O, 'OPENING', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', '00000000-0000-0000-0000-0000000b9c01', 500, 'BAG'),
       (:T, :O, 'OPENING', '00000000-0000-0000-0000-0000000b9d02', '00000000-0000-0000-0000-0000000b9b02', '00000000-0000-0000-0000-0000000b9c01', 100, 'BAG');
-- a posted tax invoice line priced above MRP: 300 less 0% discount + 5% GST = 315 > 300 (and one priced fine)
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, customer_name, status, posted_at, posted_by, taxable_amount, net_receivable)
  VALUES ('00000000-0000-0000-0000-0000000b9a01', :T, :O, 'SI-AN-1', CURRENT_DATE - 2, 'Walk-in', 'POSTED', now(), :U, 3000, 3150);
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, qty, unit_of_measure, unit_price, gst_rate, discount_percent)
  VALUES ('00000000-0000-0000-0000-0000000b9a01', :T, 1, '00000000-0000-0000-0000-0000000b9d01', '3102', 10, 'BAG', 300, 5, 0),
         ('00000000-0000-0000-0000-0000000b9a01', :T, 2, '00000000-0000-0000-0000-0000000b9d01', '3102', 10, 'BAG', 300, 5, 10);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- sales: F1 buys 3 urea bags four times in 16 days (12 bags on 2 acres = 6/acre > 5, and a frequent buyer)
SELECT t_sale('A1', '00000000-0000-0000-0000-0000000b9f01', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 3, CURRENT_DATE - 20, 280, 0);
SELECT t_sale('A2', '00000000-0000-0000-0000-0000000b9f01', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 3, CURRENT_DATE - 15, 280, 0);
SELECT t_sale('A3', '00000000-0000-0000-0000-0000000b9f01', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 3, CURRENT_DATE - 10, 280, 0);
SELECT t_sale('A4', '00000000-0000-0000-0000-0000000b9f01', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 3, CURRENT_DATE - 5,  280, 0);
-- F2 buys 6 DAP (3/acre > own limit 2; above own high-qty threshold 5)
SELECT t_sale('B1', '00000000-0000-0000-0000-0000000b9f02', '00000000-0000-0000-0000-0000000b9d02', '00000000-0000-0000-0000-0000000b9b02', 6, CURRENT_DATE - 8, 1300, 0);
-- F3 pays 320 + 5% GST = 336 for a bag with MRP 300; subsidised (subsidy 100) in the claim period => farmer pays 220 + GST, below MRP
SELECT t_sale('C1', '00000000-0000-0000-0000-0000000b9f03', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 1, CURRENT_DATE - 6, 320, 0);
SELECT t_sale('C2', '00000000-0000-0000-0000-0000000b9f03', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 2, CURRENT_DATE - 4, 320, 100);
-- F4: no land recorded
SELECT t_sale('D1', '00000000-0000-0000-0000-0000000b9f04', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 2, CURRENT_DATE - 3, 280, 0);
-- a draft sale never counts
SELECT t_fs('Z1', '00000000-0000-0000-0000-0000000b9f04', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 90, CURRENT_DATE - 3, 280, 0);

\set R 'CURRENT_DATE - 60, CURRENT_DATE'
-- 1. QUANTITY PER ACRE ---------------------------------------------------------------------
SELECT t_txt('F1 urea above 5/acre', (SELECT flag || ' ' || qty_per_acre || ' ' || limit_per_acre FROM rpt_qty_per_acre(:R) WHERE farmer_code = 'F-1'), 'ABOVE_LIMIT 6.00 5');
SELECT t_txt('F2 DAP above product limit 2/acre', (SELECT flag || ' ' || qty_per_acre || ' ' || limit_per_acre FROM rpt_qty_per_acre(:R) WHERE farmer_code = 'F-2'), 'ABOVE_LIMIT 3.00 2');
SELECT t_txt('F3 within limit', (SELECT flag FROM rpt_qty_per_acre(:R) WHERE farmer_code = 'F-3'), 'OK');
SELECT t_txt('F4 has no land recorded', (SELECT flag || ' ' || qty FROM rpt_qty_per_acre(:R) WHERE farmer_code = 'F-4'), 'NO_LAND_RECORDED 2.000');
SELECT t_eq('a narrower period sees fewer sales', (SELECT qty FROM rpt_qty_per_acre(CURRENT_DATE - 12, CURRENT_DATE) WHERE farmer_code = 'F-1'), 6);

-- 2. ABOVE MRP ----------------------------------------------------------------------------
SELECT t_eq('two sales above MRP (one farmer sale, one invoice line)', (SELECT count(*) FROM rpt_above_mrp(:R)), 2);
SELECT t_txt('farmer sale C1 336 vs 300', (SELECT price_incl_tax || '/' || mrp || '/' || excess_total FROM rpt_above_mrp(:R) WHERE source = 'FARMER_SALE'), '336.00/300/36.00');
SELECT t_txt('invoice line without discount flagged', (SELECT document_no || ' ' || excess_total FROM rpt_above_mrp(:R) WHERE source = 'TAX_INVOICE'), 'SI-AN-1 150.00');
SELECT t_eq('subsidised sale compares what the farmer pays', (SELECT count(*) FROM rpt_above_mrp(:R) WHERE document_no = 'C2'), 0);

-- 3. HIGH QUANTITY ------------------------------------------------------------------------
SELECT t_txt('F2 above own product threshold', (SELECT farmer_code || ' ' || qty || '>' || threshold FROM rpt_high_quantity(:R)), 'F-2 6.000>5');

-- 4. FREQUENT BUYERS ----------------------------------------------------------------------
SELECT t_txt('F1: 4 purchases inside 30 days', (SELECT farmer_code || ' ' || max_in_window || '/' || window_days FROM rpt_frequent_buyers(:R)), 'F-1 4/30');

-- 5. DUPLICATE FARMERS --------------------------------------------------------------------
SELECT t_eq('F1 + F2 same name, father and village', (SELECT farmers FROM rpt_duplicate_farmers() WHERE match_type = 'SAME_NAME_FATHER_VILLAGE'), 2);
SELECT t_eq('F1 + F3 share a mobile', (SELECT farmers FROM rpt_duplicate_farmers() WHERE match_type = 'SHARED_MOBILE'), 2);
SELECT t_eq('F2 + F3 same KCC (spacing/case ignored)', (SELECT farmers FROM rpt_duplicate_farmers() WHERE match_type = 'SAME_KCC'), 2);
SELECT t_eq('three duplicate groups in all', (SELECT count(*) FROM rpt_duplicate_farmers()), 3);
SELECT t_txt('codes and names line up', (SELECT array_to_string(farmer_codes, ',') || ' ' || array_to_string(farmer_names, ',')
   FROM rpt_duplicate_farmers() WHERE match_type = 'SHARED_MOBILE'), 'F-1,F-3 Ram Kumar,Sita Das');

-- 6. BREAKDOWNS ---------------------------------------------------------------------------
SELECT t_eq('Rampur village: 4 sales (village as written on the sale)', (SELECT sales FROM rpt_farmer_sales_breakdown(:R, 'VILLAGE') WHERE dimension_value = 'Rampur'), 4);
SELECT t_eq('Block B: 2 farmers', (SELECT farmers FROM rpt_farmer_sales_breakdown(:R, 'BLOCK') WHERE dimension_value = 'Block B'), 2);
SELECT t_eq('DAP qty by product', (SELECT qty FROM rpt_farmer_sales_breakdown(:R, 'PRODUCT') WHERE dimension_value = 'DAP'), 6);
SELECT t_eq('no crop for F4 shows as not recorded', (SELECT sales FROM rpt_farmer_sales_breakdown(:R, 'CROP') WHERE dimension_value = '(not recorded)'), 1);
SELECT t_fails('unknown breakdown rejected', $$SELECT * FROM rpt_farmer_sales_breakdown(CURRENT_DATE, CURRENT_DATE, 'COLOUR')$$, 'Unknown breakdown');
SELECT t_txt('invoice sales by buyer category', (SELECT buyer_category || ' ' || gst_registered || ' ' || invoices FROM rpt_sales_by_buyer_category(:R)), 'UNCLASSIFIED false 1');

-- 7. THRESHOLDS ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('compliance user cannot change thresholds', $$SELECT set_anomaly_settings(7, 100, 4, 30)$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('zero threshold rejected', $$SELECT set_anomaly_settings(0, 100, 4, 30)$$, 'above zero');
SELECT t_fails('frequent count below 2 rejected', $$SELECT set_anomaly_settings(5, 100, 1, 30)$$, 'at least 2');
SELECT set_anomaly_settings(7, 10, 5, 30);
SELECT t_eq('F1 now within 7/acre', (SELECT count(*) FROM rpt_qty_per_acre(:R) WHERE farmer_code = 'F-1' AND flag = 'ABOVE_LIMIT'), 0);
SELECT t_eq('F1 above high qty 10', (SELECT count(*) FROM rpt_high_quantity(:R) WHERE farmer_code = 'F-1'), 1);
SELECT t_eq('nobody buys 5 times in 30 days', (SELECT count(*) FROM rpt_frequent_buyers(:R)), 0);
SELECT set_anomaly_settings(5, 100, 4, 30);
SELECT t_eq('settings restored', (anomaly_settings()->>'frequent_count')::int, 4);

-- 8. DASHBOARD ----------------------------------------------------------------------------
SELECT t_eq('dashboard: 8 posted farmer sales', (rpt_agri_dashboard(:R)->'farmer_sales'->>'sales')::int, 8);
SELECT t_eq('dashboard: unclaimed subsidy 200', (rpt_agri_dashboard(:R)->'subsidy'->>'unclaimed')::numeric, 200);
SELECT t_eq('dashboard: own stock left 500-17 + 100-6', (rpt_agri_dashboard(:R)->'stock'->>'own_qty')::numeric, 577);
SELECT t_eq('dashboard: above-MRP count', (rpt_agri_dashboard(:R)->'anomalies'->>'above_mrp')::int, 2);
SELECT t_eq('dashboard: qty per acre count', (rpt_agri_dashboard(:R)->'anomalies'->>'qty_per_acre')::int, 2);
SELECT t_eq('dashboard: duplicates', (rpt_agri_dashboard(:R)->'anomalies'->>'duplicates')::int, 3);

-- 9. SUBSIDY CLAIM-PERIOD LOCK ------------------------------------------------------------
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('viewer cannot close a claim period', $$SELECT close_subsidy_period('NEEM_COATED_UREA', CURRENT_DATE - 30, CURRENT_DATE - 1, NULL)$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('period that has not ended cannot be closed', $$SELECT close_subsidy_period('NEEM_COATED_UREA', CURRENT_DATE - 30, CURRENT_DATE + 1, NULL)$$, 'once it has ended');
SELECT t_fails('bad period rejected', $$SELECT close_subsidy_period('NEEM_COATED_UREA', CURRENT_DATE - 1, CURRENT_DATE - 30, NULL)$$, 'valid claim period');
SELECT t_fails('unknown subsidy type rejected', $$SELECT close_subsidy_period('NONE', CURRENT_DATE - 30, CURRENT_DATE - 1, NULL)$$, 'Unknown subsidy type');
SELECT close_subsidy_period('NEEM_COATED_UREA', CURRENT_DATE - 30, CURRENT_DATE - 1, 'Neem urea claim filed');
SELECT t_fails('overlapping closure rejected', $$SELECT close_subsidy_period(NULL, CURRENT_DATE - 10, CURRENT_DATE - 2, NULL)$$, 'overlaps');
SELECT close_subsidy_period('NBS_FERTILIZER', CURRENT_DATE - 30, CURRENT_DATE - 1, NULL);
SELECT t_eq('two closures recorded', (SELECT count(*) FROM subsidy_period_closures WHERE status = 'CLOSED'), 2);
SELECT t_fails('closures cannot be edited directly', $$UPDATE subsidy_period_closures SET status = 'REOPENED'$$, 'permission denied');

SELECT set_config('request.jwt.claim.sub', :U, false);
-- a new subsidised sale dated in the closed period cannot be posted
SELECT t_fs('L1', '00000000-0000-0000-0000-0000000b9f03', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 1, CURRENT_DATE - 2, 300, 100);
SELECT t_fails('late subsidised sale blocked', $$SELECT post_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'L1'))$$, 'claim period');
SELECT t_eq('blocked sale stays unposted', (SELECT count(*) FROM farmer_sales WHERE sale_number = 'L1' AND status = 'POS_RECORDED'), 1);
-- unsubsidised sales in the period, and subsidised sales after it, are not affected
SELECT t_sale('L2', '00000000-0000-0000-0000-0000000b9f03', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 1, CURRENT_DATE - 2, 280, 0);
SELECT t_sale('L3', '00000000-0000-0000-0000-0000000b9f03', '00000000-0000-0000-0000-0000000b9d01', '00000000-0000-0000-0000-0000000b9b01', 1, CURRENT_DATE, 300, 100);
SELECT t_eq('L2 and L3 posted', (SELECT count(*) FROM farmer_sales WHERE sale_number IN ('L2', 'L3') AND status = 'POSTED'), 2);
-- cancelling a posted subsidised sale of the closed period is blocked too
SELECT t_fails('cancelling C2 blocked', $$SELECT cancel_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'C2'), 'wrong farmer')$$, 'claim period');

-- late-adjustment approval
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('compliance cannot approve late adjustments', $$SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L1'), 'POST', 'PoS slip found late', 'DAO/12')$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('short reason rejected', $$SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L1'), 'POST', 'late', 'DAO/12')$$, 'at least 10');
SELECT t_fails('approval ref required', $$SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L1'), 'POST', 'PoS slip found late', ' ')$$, 'written approval');
SELECT t_fails('sale outside a closed period needs no approval', $$SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L3'), 'CANCEL', 'PoS slip found late', 'DAO/12')$$, 'no approval is needed');
SELECT t_fails('unsubsidised sale needs no approval', $$SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L2'), 'CANCEL', 'PoS slip found late', 'DAO/12')$$, 'no approval is needed');
SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'L1'), 'POST', 'PoS slip found late', 'DAO/12');
SELECT t_fails('a POST approval does not allow cancelling', $$SELECT cancel_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'C2'), 'wrong farmer')$$, 'claim period');
SELECT post_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'L1'));
SELECT t_eq('late sale posted with approval', (SELECT count(*) FROM farmer_sales WHERE sale_number = 'L1' AND status = 'POSTED'), 1);
SELECT t_eq('approval used once', (SELECT count(*) FROM subsidy_late_adjustments WHERE used_at IS NOT NULL), 1);
SELECT approve_subsidy_late_adjustment((SELECT id FROM farmer_sales WHERE sale_number = 'C2'), 'CANCEL', 'Sold to the wrong farmer', 'DAO/13');
SELECT cancel_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'C2'), 'wrong farmer');
SELECT t_eq('C2 cancelled with approval', (SELECT count(*) FROM farmer_sales WHERE sale_number = 'C2' AND status = 'CANCELLED'), 1);
SELECT t_fails('late adjustments cannot be inserted directly', $$INSERT INTO subsidy_late_adjustments(tenant_id, organisation_id, farmer_sale_id, closure_id, action, reason, approval_ref)
   SELECT tenant_id, organisation_id, id, (SELECT id FROM subsidy_period_closures LIMIT 1), 'POST', 'xxxxxxxxxxxx', 'x' FROM farmer_sales LIMIT 1$$, 'permission denied');

-- reopen
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('compliance cannot reopen', $$SELECT reopen_subsidy_period((SELECT id FROM subsidy_period_closures WHERE subsidy_type = 'NEEM_COATED_UREA'), 'claim was returned by the department')$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('reopen needs a reason', $$SELECT reopen_subsidy_period((SELECT id FROM subsidy_period_closures WHERE subsidy_type = 'NEEM_COATED_UREA'), 'no')$$, 'at least 10');
SELECT reopen_subsidy_period((SELECT id FROM subsidy_period_closures WHERE subsidy_type = 'NEEM_COATED_UREA'), 'claim was returned by the department');
SELECT t_fails('cannot reopen twice', $$SELECT reopen_subsidy_period((SELECT id FROM subsidy_period_closures WHERE subsidy_type = 'NEEM_COATED_UREA'), 'claim was returned again')$$, 'not found');
SELECT cancel_farmer_sale((SELECT id FROM farmer_sales WHERE sale_number = 'L1'), 'duplicate entry');
SELECT t_eq('after reopening, cancelling needs no approval', (SELECT count(*) FROM farmer_sales WHERE sale_number = 'L1' AND status = 'CANCELLED'), 1);

-- 10. ISOLATION ---------------------------------------------------------------------------
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other company sees no qty-per-acre rows', (SELECT count(*) FROM rpt_qty_per_acre(:R)), 0);
SELECT t_eq('other company sees no duplicates', (SELECT count(*) FROM rpt_duplicate_farmers()), 0);
SELECT t_eq('other company sees no closures', (SELECT count(*) FROM subsidy_period_closures), 0);
SELECT t_eq('other company dashboard is empty', (rpt_agri_dashboard(:R)->'farmer_sales'->>'sales')::int, 0);
SELECT t_fails('other company cannot approve our sale', $$SELECT approve_subsidy_late_adjustment('00000000-0000-0000-0000-0000000b9f01', 'POST', 'xxxxxxxxxxxx', 'x')$$, 'not found');

RESET ROLE;
\echo E2E PASSED
