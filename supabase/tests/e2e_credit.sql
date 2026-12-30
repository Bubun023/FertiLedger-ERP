-- ============================================================
-- Migrations 078 + 087: over the credit limit = warned and recorded; cash-only customers need an approval. UUID prefix c8.
-- Set-up: a credit sale of 630 to :CUS already posted (no limit set, so not checked).
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-0000000c80a1'''
\set U  '''00000000-0000-0000-0000-0000000c80a2'''
\set O  '''00000000-0000-0000-0000-0000000c80a3'''
\set VW '''00000000-0000-0000-0000-0000000c80a4'''
\set L  '''00000000-0000-0000-0000-0000000c80c1'''
\set P  '''00000000-0000-0000-0000-0000000c80d1'''
\set SUP '''00000000-0000-0000-0000-0000000c80e1'''
\set CUS '''00000000-0000-0000-0000-0000000c80e2'''
\set PI '''00000000-0000-0000-0000-0000000c81a1'''
\set SI '''00000000-0000-0000-0000-0000000c82a1'''
\set SL '''00000000-0000-0000-0000-0000000c83a1'''

CREATE OR REPLACE FUNCTION public.t_eq(label text, got numeric, want numeric) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t_fails(label text, stmt text, expect text) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  BEGIN
    EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: expected an error containing "%", but it succeeded', label, expect;
END $$;
-- signed balance (Dr +) of an account in the posted books
CREATE OR REPLACE FUNCTION public.t_bal(code text) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l
    JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id()
$$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text) TO authenticated;

-- ── setup (superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-crd', 'E2E Credit');
SELECT onboard_tenant(:T, 'E2E Credit');
INSERT INTO auth.users(id, email) VALUES (:U, 'crd@e2e.test'), (:VW, 'crd-viewer@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Crd Admin'), (:VW, :T, 'Crd Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'E2E Credit Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :VW, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Crd Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P, :T, :O, 'DAP 50kg', 'FERTILIZER', '3105', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization)
  VALUES (:SUP, :T, :O, 'Crd Supplier', 'SUPPLIER', NULL), (:CUS, :T, :O, 'Crd Retailer', 'CUSTOMER', 'RETAILER');
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'CRD-LIC', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :CUS, :CUS, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),
 ('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('1003','Cheques in Hand','ASSET',NULL),('2025','Unidentified Receipts','LIABILITY',NULL),('4060','Bank Charges','EXPENSE',NULL),('4030','Rent','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- capital brought in: 5000 cash (manual journal, posted through rpc_post_journal_voucher)
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000c84a1', :T, :O, 'JV-CRD-1', CURRENT_DATE, 'JOURNAL', 'Capital introduced', 'DRAFT', 5000, 5000);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000c84a1', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'1001',5000,0),(2,'2100',0,5000)) v(n,c,dr,cr);
SELECT rpc_post_journal_voucher(:T, '00000000-0000-0000-0000-0000000c84a1', :U);

-- 1. purchase 100 @ 10 + 5% = 1050
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI, :T, :O, 'PI-CRD-1', CURRENT_DATE, :SUP, :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI, :T, 1, :P, '3105', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'CRD-B1');
SELECT post_purchase_invoice(:PI);

-- 2. sale 40 @ 15 + 5% = 630
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI, :T, :O, 'SI-CRD-1', CURRENT_DATE, 'CREDIT', :CUS, :L, 600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:SL, :SI, :T, 1, :P, '3105', (SELECT id FROM batch_register WHERE batch_number = 'CRD-B1' AND tenant_id = :T),
   40, 'BAG', 15, 600, 5, 15, 15, 630);
SELECT post_sales_invoice(:SI);



CREATE OR REPLACE FUNCTION pg_temp.inv(p_no text, p_qty numeric, p_type text, p_party uuid) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid(); t uuid := get_tenant_id(); tx numeric := p_qty * 15; g numeric := round(p_qty * 15 * 0.025, 2);
BEGIN
  INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, customer_name, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
  VALUES (v, t, (SELECT id FROM organisations WHERE tenant_id = t), p_no, CURRENT_DATE, p_type::sale_type_enum, p_party, 'X', (SELECT id FROM locations WHERE tenant_id = t LIMIT 1), tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  SELECT v, t, 1, b.product_id, '3105', b.id, p_qty, 'BAG', 15, tx, 5, g, g, tx + 2 * g FROM batch_register b WHERE b.tenant_id = t LIMIT 1;
  RETURN v;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.is_true(l text, b boolean) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF b IS NOT TRUE THEN RAISE EXCEPTION 'FAIL [%]', l; END IF; RAISE NOTICE 'ok   %', l; END $$;

SELECT pg_temp.is_true('no limit set: not checked', (SELECT status = 'NO_LIMIT' AND available IS NULL AND used = 630 FROM rpt_credit_positions(:CUS)));

-- ── limit 800: 630 owed, 170 free ──
UPDATE parties SET credit_limit = 800 WHERE id = :CUS;
SELECT t_eq('available = 800 - 630', (SELECT available FROM rpt_credit_positions(:CUS)), 170);
SELECT pg_temp.inv('CR-1', 10, 'CREDIT', :CUS) AS i1 \gset
SELECT pg_temp.inv('CR-2', 2, 'CREDIT', :CUS) AS i2 \gset
SELECT status FROM post_sales_invoice(:'i1');
SELECT t_eq('157.50 fits', (SELECT available FROM rpt_credit_positions(:CUS)), 12.5);
SELECT pg_temp.is_true('near the limit', (SELECT status = 'NEAR' FROM rpt_credit_positions(:CUS)));
SELECT t_eq('used = debtors ledger', (SELECT used FROM rpt_credit_positions(:CUS)), t_bal('1010'));
SELECT t_eq('nobody is over', (SELECT count(*) FROM rpt_credit_excess()), 0);
SELECT t_eq('a limit is no reason to wait', (SELECT count(*) FROM rpt_credit_holds()), 0);
SELECT t_fails('no approval for a limit', format($q$SELECT approve_credit_override(%L, 'Owner agreed by phone')$q$, :'i2'), 'only warned');
SELECT status FROM post_sales_invoice(:'i2');
SELECT t_eq('31.50 more is posted', t_bal('1010'), 819);
SELECT pg_temp.is_true('and recorded', (SELECT dues_before = 787.5 AND dues_after = 819 AND extra_credit = 19 AND credit_limit = 800 AND posted_by_name = 'Crd Admin' AND NOT cash_only
  FROM rpt_credit_excess_sales(CURRENT_DATE, CURRENT_DATE)));
SELECT pg_temp.is_true('extra credit in use', (SELECT over_by = 19 AND over_since = CURRENT_DATE AND sales_over = 1 AND sales_extra = 19 AND used = 819 FROM rpt_credit_excess()));
SELECT t_eq('yesterday nobody was over', (SELECT count(*) FROM rpt_credit_excess(CURRENT_DATE - 1)), 0);
SELECT t_fails('record by hand', format($q$DELETE FROM credit_excess WHERE invoice_id = %L$q$, :'i2'), 'permission denied');

-- ── cash sale is not checked; a credit sale needs a party ──
SELECT status FROM post_sales_invoice(pg_temp.inv('CR-3', 1, 'CASH', :CUS));
SELECT pg_temp.inv('CR-4', 1, 'CREDIT', NULL) AS i4 \gset
RESET ROLE;   -- the fertilizer licence rule would answer first, so ask the credit rule itself
SELECT t_fails('credit sale to a walk-in customer', format('SELECT require_credit_limit(%L)', :'i4'), 'needs a customer');
SET ROLE authenticated;

-- ── approval ──
UPDATE parties SET credit_cash_only = true WHERE id = :CUS;
SELECT pg_temp.inv('CR-2B', 1, 'CREDIT', :CUS) AS i2b \gset
SELECT t_fails('cash only is blocked', format('SELECT post_sales_invoice(%L)', :'i2b'), 'cash-only');
SELECT t_eq('nothing was booked', t_bal('1010'), 819);
SELECT t_eq('waiting list', (SELECT over_by FROM rpt_credit_holds() WHERE invoice_id = :'i2b'), 834.76);
SELECT t_eq('on the checklist', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'CREDIT_HOLDS'), 1);
SELECT t_fails('reason needed', format($q$SELECT approve_credit_override(%L, 'ok')$q$, :'i2b'), 'reason');
SELECT approved_dues FROM approve_credit_override(:'i2b', 'Owner agreed by phone');
SELECT t_eq('off the waiting list', (SELECT count(*) FROM rpt_credit_holds()), 0);
RESET ROLE;
UPDATE sales_invoices SET net_receivable = 16.76 WHERE id = :'i2b';
SET ROLE authenticated;
SELECT t_fails('a bigger invoice needs a new approval', format('SELECT post_sales_invoice(%L)', :'i2b'), 'Credit limit: ');
RESET ROLE;
UPDATE sales_invoices SET net_receivable = 15.76 WHERE id = :'i2b';
SET ROLE authenticated;
SELECT status FROM post_sales_invoice(:'i2b');
SELECT t_eq('posted on the approval', t_bal('1010'), 834.76);
SELECT pg_temp.is_true('recorded with the approval', (SELECT cash_only AND extra_credit = 15.76 AND approval_reason = 'Owner agreed by phone' AND approved_by_name = 'Crd Admin'
  FROM rpt_credit_excess_sales(CURRENT_DATE, CURRENT_DATE) WHERE invoice_id = :'i2b'));
SELECT t_fails('approval by hand', format($q$UPDATE credit_approvals SET approved_dues = 1e6 WHERE invoice_id = %L$q$, :'i2b'), 'permission denied');
UPDATE parties SET credit_cash_only = false WHERE id = :CUS;
SELECT pg_temp.is_true('shown as over', (SELECT status = 'OVER' AND available = -34.76 FROM rpt_credit_positions(:CUS)));

-- ── a cheque frees the limit only when it is cleared ──
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, cheque_no, cheque_date, bank_name, status)
VALUES ('00000000-0000-0000-0000-0000000c8a01', :T, :O, CURRENT_DATE, 'RECEIPT', 'ADVANCE', :CUS, 'CHEQUE', 500, '000021', CURRENT_DATE, 'SBI', 'DRAFT');
SELECT rpc_post_payment_receipt(:T, '00000000-0000-0000-0000-0000000c8a01', :U, (SELECT id FROM chart_of_accounts WHERE account_code = '1002'), (SELECT id FROM chart_of_accounts WHERE account_code = '1010'));
SELECT t_eq('ledger is lower', t_bal('1010'), 334.76);
SELECT t_eq('credit used is not', (SELECT used FROM rpt_credit_positions(:CUS)), 834.76);
SELECT pg_temp.inv('CR-5', 2, 'CREDIT', :CUS) AS i5 \gset
SELECT t_eq('report: the cheque does not count yet', (SELECT used FROM rpt_credit_excess()), 834.76);
UPDATE parties SET credit_cash_only = true WHERE id = :CUS;
SELECT t_fails('uncleared cheque named', format('SELECT post_sales_invoice(%L)', :'i5'), 'cheques not cleared');
UPDATE parties SET credit_cash_only = false WHERE id = :CUS;
SELECT status FROM deposit_cheque((SELECT id FROM cheque_diary), (SELECT id FROM chart_of_accounts WHERE account_code = '1002'), CURRENT_DATE);
SELECT status FROM clear_cheque((SELECT id FROM cheque_diary), CURRENT_DATE);
SELECT t_eq('cleared: nobody is over', (SELECT count(*) FROM rpt_credit_excess()), 0);
SELECT t_fails('approval not needed now', format($q$SELECT approve_credit_override(%L, 'Owner agreed by phone')$q$, :'i5'), 'within the credit limit');
SELECT status FROM post_sales_invoice(:'i5');

-- ── cash only: buys only against money paid in advance ──
UPDATE parties SET credit_cash_only = true WHERE id = :CUS;
SELECT pg_temp.inv('CR-6', 1, 'CREDIT', :CUS) AS i6 \gset
SELECT t_fails('cash only', format('SELECT post_sales_invoice(%L)', :'i6'), 'cash-only');
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, status)
VALUES ('00000000-0000-0000-0000-0000000c8a02', :T, :O, CURRENT_DATE, 'RECEIPT', 'ADVANCE', :CUS, 'NEFT', 400, 'DRAFT');
SELECT rpc_post_payment_receipt(:T, '00000000-0000-0000-0000-0000000c8a02', :U, (SELECT id FROM chart_of_accounts WHERE account_code = '1002'), (SELECT id FROM chart_of_accounts WHERE account_code = '1010'));
SELECT status FROM post_sales_invoice(:'i6');

-- ── since when: 30 days ago over, 20 days ago inside, over again 10 days ago ──
UPDATE parties SET credit_cash_only = false, credit_limit = 100 WHERE id = :CUS;
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, credit_limit) VALUES ('00000000-0000-0000-0000-0000000c80e3', :T, :O, 'Crd Second', 'CUSTOMER', 100);
CREATE OR REPLACE FUNCTION pg_temp.jv(p_id uuid, p_days int, p_amt numeric) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t uuid := get_tenant_id(); BEGIN
  INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
  VALUES (p_id, t, (SELECT id FROM organisations WHERE tenant_id = t), 'JV-CS-' || p_days, CURRENT_DATE - p_days, 'JOURNAL', 'Dues', 'DRAFT', abs(p_amt), abs(p_amt));
  INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount, party_id)
  SELECT t, p_id, n, (SELECT id FROM chart_of_accounts WHERE tenant_id = t AND account_code = c), GREATEST(a, 0), GREATEST(-a, 0), p
    FROM (VALUES (1, '1010', p_amt, '00000000-0000-0000-0000-0000000c80e3'::uuid), (2, '1001', -p_amt, NULL)) v(n, c, a, p);
  PERFORM rpc_post_journal_voucher(t, p_id, auth.uid());
END $$;
SELECT pg_temp.jv('00000000-0000-0000-0000-0000000c8b01', 30, 150), pg_temp.jv('00000000-0000-0000-0000-0000000c8b02', 20, -60),
       pg_temp.jv('00000000-0000-0000-0000-0000000c8b03', 10, 50), pg_temp.jv('00000000-0000-0000-0000-0000000c8b04', 5, 5);
SELECT pg_temp.is_true('over since', (SELECT over_since = CURRENT_DATE - 10 AND over_by = 45 AND days_over BETWEEN 10 AND 11 AND sales_over = 0 FROM rpt_credit_excess() WHERE party_name LIKE 'Crd Second%'));
SELECT pg_temp.is_true('as of an earlier day', (SELECT over_since = CURRENT_DATE - 30 AND over_by = 50 AND days_over = 5 FROM rpt_credit_excess(CURRENT_DATE - 25) WHERE party_name LIKE 'Crd Second%'));
SELECT t_eq('in between: inside', (SELECT count(*) FROM rpt_credit_excess(CURRENT_DATE - 15) WHERE party_name LIKE 'Crd Second%'), 0);
SELECT pg_temp.is_true('the report agrees with the positions', NOT EXISTS (SELECT 1 FROM rpt_credit_excess() e FULL JOIN (SELECT * FROM rpt_credit_positions() WHERE status = 'OVER') p USING (party_id)
  WHERE e.used IS DISTINCT FROM p.used OR e.over_by IS DISTINCT FROM -p.available));
UPDATE parties SET credit_cash_only = true WHERE id = :CUS;

-- ── who may approve ──
SELECT pg_temp.inv('CR-7', 5, 'CREDIT', :CUS) AS i7 \gset
-- ── the invoice list, page by page (migration 094): counts and totals agree with the invoices themselves ──
CREATE TEMP TABLE lst AS SELECT rpt_sales_invoices() AS j;
SELECT t_eq('list: every invoice', (SELECT (j->>'total')::int FROM lst), (SELECT count(*) FROM sales_invoices WHERE is_active));
SELECT t_eq('list: posted ones', (SELECT (j->'counts'->>'POSTED')::int FROM lst), (SELECT count(*) FROM sales_invoices WHERE is_active AND status = 'POSTED'));
SELECT t_eq('list: posted value', (SELECT (j->'totals'->>'posted')::numeric FROM lst), (SELECT sum(net_receivable) FROM sales_invoices WHERE is_active AND status = 'POSTED'));
SELECT t_eq('list: outstanding', (SELECT (j->'totals'->>'outstanding')::numeric FROM lst), (SELECT sum(outstanding_amount) FROM sales_invoices WHERE is_active AND status = 'POSTED'));
SELECT t_eq('list: something is outstanding', ((SELECT (j->'totals'->>'outstanding')::numeric FROM lst) > 0)::int, 1);
SELECT t_eq('list: overdue', (SELECT (j->'totals'->>'overdue')::numeric FROM lst),
  (SELECT COALESCE(sum(outstanding_amount), 0) FROM sales_invoices WHERE is_active AND status = 'POSTED' AND due_date < ist_today()));
SELECT t_eq('list: ' || s || ' lists what its button counts', (rpt_sales_invoices(p_show => s)->>'total')::int, (SELECT (j->'counts'->>s)::int FROM lst))
  FROM unnest(ARRAY['UNPAID', 'OVERDUE', 'COUNTER']) s;
SELECT t_eq('list: a draft owes nothing yet', (SELECT COALESCE(sum((x->>'outstanding')::numeric), 0) FROM jsonb_array_elements(rpt_sales_invoices(p_status => 'DRAFT')->'rows') x), 0);
SELECT t_eq('list: pages of two hold every invoice once', (SELECT count(DISTINCT x->>'id') FROM lst, generate_series(1, ((j->>'total')::int + 1) / 2) g,
  LATERAL jsonb_array_elements(rpt_sales_invoices(p_page => g, p_size => 2)->'rows') x), (SELECT count(*) FROM sales_invoices WHERE is_active));
SELECT t_eq('list: a page too far is the last one', (rpt_sales_invoices(p_page => 999, p_size => 2)->>'page')::int, (SELECT ((j->>'total')::int + 1) / 2 FROM lst));
SELECT t_eq('list: a % is only a %', (rpt_sales_invoices(p_q => '%')->>'total')::int, 0);

SELECT set_config('request.jwt.claim.sub', :VW, false);
SELECT t_fails('viewer cannot approve', format($q$SELECT approve_credit_override(%L, 'Owner agreed by phone')$q$, :'i7'), 'Only a Super Admin');
SELECT t_eq('viewer sees the waiting list', (SELECT count(*) FROM rpt_credit_holds() WHERE invoice_id = :'i7'), 1);
RESET ROLE;
-- another company sees nothing
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000dead', false);
SET ROLE authenticated;
SELECT t_eq('stranger sees no positions', (SELECT count(*) FROM rpt_credit_positions(:CUS)), 0);
SELECT t_eq('stranger sees no invoices', (rpt_sales_invoices()->>'total')::int, 0);
SELECT t_eq('stranger sees no extra credit', (SELECT count(*) FROM rpt_credit_excess()) + (SELECT count(*) FROM rpt_credit_excess_sales('2000-01-01', '2100-01-01')), 0);
RESET ROLE;
DROP FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text);
SELECT 'e2e_credit: ALL PASSED' AS result;
