-- ============================================================
-- Migration 077: receipt series, paper MR numbers, cheque diary, unidentified money, later allocation.
-- Invariants: GL 1003 = cheques received or deposited, not cleared; GL 2025 = money not identified;
-- debtors account = party statement; a bounced cheque opens its invoices again.
-- UUID prefix c7. Set-up: a sale of 630 to :CUS (as in e2e_accounting).
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-0000000c70a1'''
\set U  '''00000000-0000-0000-0000-0000000c70a2'''
\set O  '''00000000-0000-0000-0000-0000000c70a3'''
\set VW '''00000000-0000-0000-0000-0000000c70a4'''
\set L  '''00000000-0000-0000-0000-0000000c70c1'''
\set P  '''00000000-0000-0000-0000-0000000c70d1'''
\set SUP '''00000000-0000-0000-0000-0000000c70e1'''
\set CUS '''00000000-0000-0000-0000-0000000c70e2'''
\set PI '''00000000-0000-0000-0000-0000000c71a1'''
\set SI '''00000000-0000-0000-0000-0000000c72a1'''
\set SL '''00000000-0000-0000-0000-0000000c73a1'''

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
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-chq', 'E2E Cheques');
SELECT onboard_tenant(:T, 'E2E Cheques');
INSERT INTO auth.users(id, email) VALUES (:U, 'chq@e2e.test'), (:VW, 'chq-viewer@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Chq Admin'), (:VW, :T, 'Chq Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'E2E Cheques Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :VW, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Chq Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P, :T, :O, 'DAP 50kg', 'FERTILIZER', '3105', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization)
  VALUES (:SUP, :T, :O, 'Chq Supplier', 'SUPPLIER', NULL), (:CUS, :T, :O, 'Chq Retailer', 'CUSTOMER', 'RETAILER');
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'CHQ-LIC', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :CUS, :CUS, 'VERIFIED', 'ACTIVE');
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
VALUES ('00000000-0000-0000-0000-0000000c74a1', :T, :O, 'JV-CHQ-1', CURRENT_DATE, 'JOURNAL', 'Capital introduced', 'DRAFT', 5000, 5000);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000c74a1', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'1001',5000,0),(2,'2100',0,5000)) v(n,c,dr,cr);
SELECT rpc_post_journal_voucher(:T, '00000000-0000-0000-0000-0000000c74a1', :U);

-- 1. purchase 100 @ 10 + 5% = 1050
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI, :T, :O, 'PI-CHQ-1', CURRENT_DATE, :SUP, :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI, :T, 1, :P, '3105', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'CHQ-B1');
SELECT post_purchase_invoice(:PI);

-- 2. sale 40 @ 15 + 5% = 630
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI, :T, :O, 'SI-CHQ-1', CURRENT_DATE, 'CREDIT', :CUS, :L, 600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:SL, :SI, :T, 1, :P, '3105', (SELECT id FROM batch_register WHERE batch_number = 'CHQ-B1' AND tenant_id = :T),
   40, 'BAG', 15, 600, 5, 15, 15, 630);
SELECT post_sales_invoice(:SI);


-- helper: creates and posts a receipt as the signed-in user, returns its id
CREATE OR REPLACE FUNCTION pg_temp.rc(p_type text, p_purpose text, p_party uuid, p_mode text, p_amt numeric, p_date date,
  p_mr text DEFAULT NULL, p_chq text DEFAULT NULL, p_chq_date date DEFAULT NULL, p_bank text DEFAULT NULL, p_inv uuid DEFAULT NULL, p_alloc numeric DEFAULT NULL, p_post boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid; t uuid := public.get_tenant_id(); m uuid; k uuid;
BEGIN
  INSERT INTO payment_receipts(tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, mr_no, cheque_no, cheque_date, bank_name, status)
  VALUES (t, (SELECT id FROM organisations WHERE tenant_id = t), p_date, p_type::receipt_type_enum, p_purpose, p_party, p_mode::payment_mode_enum, p_amt, p_mr, p_chq, p_chq_date, p_bank, 'DRAFT') RETURNING id INTO v;
  IF p_inv IS NOT NULL THEN INSERT INTO receipt_allocations(tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount) VALUES (t, v, 'SALES_INVOICE', p_inv, p_alloc); END IF;
  SELECT id INTO m FROM chart_of_accounts WHERE tenant_id = t AND account_code = '1002';
  SELECT id INTO k FROM chart_of_accounts WHERE tenant_id = t AND account_code = CASE p_type WHEN 'RECEIPT' THEN '1010' ELSE '2001' END;
  IF p_post THEN PERFORM rpc_post_payment_receipt(t, v, auth.uid(), CASE p_type WHEN 'RECEIPT' THEN m ELSE k END, CASE p_type WHEN 'RECEIPT' THEN k ELSE m END); END IF;
  RETURN v;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.no_of(p uuid) RETURNS text LANGUAGE sql AS $$ SELECT receipt_no FROM payment_receipts WHERE id = p $$;
CREATE OR REPLACE FUNCTION pg_temp.is_true(l text, b boolean) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF b IS NOT TRUE THEN RAISE EXCEPTION 'FAIL [%]', l; END IF; RAISE NOTICE 'ok   %', l; END $$;
CREATE OR REPLACE FUNCTION pg_temp.agree(l text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  PERFORM t_eq(l || ': 1003 = live cheques', t_bal('1003'), (SELECT COALESCE(sum(amount), 0) FROM cheque_diary WHERE status IN ('RECEIVED', 'DEPOSITED')));
  PERFORM t_eq(l || ': 2025 = unidentified money', -t_bal('2025'),
    (SELECT COALESCE(sum(amount), 0) FROM payment_receipts WHERE receipt_purpose = 'UNIDENTIFIED' AND status = 'POSTED' AND party_id IS NULL));
  PERFORM t_eq(l || ': books balance', (SELECT sum(l2.debit_amount - l2.credit_amount) FROM journal_voucher_lines l2), 0);
END $$;

-- ── 1. numbers ──
SELECT pg_temp.rc('RECEIPT', 'INVOICE', :CUS, 'UPI', 100, CURRENT_DATE, ' mr 101 ', p_inv => :SI, p_alloc => 100) AS r1 \gset
SELECT pg_temp.rc('RECEIPT', 'INVOICE', :CUS, 'CASH', 30, CURRENT_DATE, 'MR101', p_inv => :SI, p_alloc => 30) AS r2 \gset
SELECT pg_temp.rc('RECEIPT', 'ADVANCE', :CUS, 'NEFT', 200, CURRENT_DATE, 'MR102') AS adv \gset
SELECT pg_temp.rc('PAYMENT', 'INVOICE', :SUP, 'NEFT', 50, CURRENT_DATE) AS pay \gset
SELECT pg_temp.is_true('receipt series AR-C', pg_temp.no_of(:'r1') = 'AR-C/' || fy_label(CURRENT_DATE) || '/00001' AND pg_temp.no_of(:'r2') LIKE 'AR-C/%/00002');
SELECT pg_temp.is_true('advance series AR-A', pg_temp.no_of(:'adv') LIKE 'AR-A/%/00001');
SELECT pg_temp.is_true('payment series PAY', pg_temp.no_of(:'pay') LIKE 'PAY/%/00001');
SELECT pg_temp.is_true('MR number tidied; two entries may share one MR of the same party and day', (SELECT mr_no = 'MR101' FROM payment_receipts WHERE id = :'r1'));
SELECT pg_temp.is_true('last year''s date takes last year''s series',
  pg_temp.no_of(pg_temp.rc('RECEIPT', 'ADVANCE', :CUS, 'CASH', 1, (CURRENT_DATE - interval '1 year')::date, 'MR101', p_post => false)) = 'AR-A/' || fy_label((CURRENT_DATE - interval '1 year')::date) || '/00001');
SELECT t_fails('MR of another day', format($q$SELECT pg_temp.rc('RECEIPT','INVOICE',%L,'CASH',5,%L,'mr101')$q$, :CUS, (SELECT CASE WHEN fy_label(CURRENT_DATE - 1) = fy_label(CURRENT_DATE) THEN CURRENT_DATE - 1 ELSE CURRENT_DATE + 1 END)), 'already used');
SELECT t_fails('typed number in the system series', format($q$INSERT INTO payment_receipts(tenant_id, organisation_id, receipt_no, receipt_date, receipt_type, party_id, payment_mode, amount, status) VALUES (%L,%L,'ar-c/26-27/00009',CURRENT_DATE,'RECEIPT',%L,'CASH',1,'DRAFT')$q$, :T, :O, :CUS), 'given by the system');
SELECT t_fails('receipt without a party', $q$SELECT pg_temp.rc('RECEIPT','INVOICE',NULL,'CASH',5,CURRENT_DATE)$q$, 'receipt_party_known');

-- ── 2. a draft is cancelled, not deleted or renumbered ──
SELECT pg_temp.rc('RECEIPT', 'INVOICE', :CUS, 'CASH', 7, CURRENT_DATE, 'MR103', p_inv => :SI, p_alloc => 7, p_post => false) AS d1 \gset
DELETE FROM payment_receipts WHERE id = :'d1';
SELECT t_eq('drafts cannot be deleted', (SELECT count(*) FROM payment_receipts WHERE id = :'d1'), 1);
SELECT t_fails('draft number cannot be changed', format('UPDATE payment_receipts SET receipt_no = ''X'' WHERE id = %L', :'d1'), 'cannot be changed');
UPDATE payment_receipts SET status = 'CANCELLED' WHERE id = :'d1';
SELECT t_eq('cancelled draft holds no invoice', (SELECT count(*) FROM receipt_allocations WHERE receipt_id = :'d1'), 0);
SELECT pg_temp.is_true('MR of a cancelled entry can be used again', pg_temp.rc('RECEIPT', 'ADVANCE', :CUS, 'CASH', 1, CURRENT_DATE - 1, 'MR103', p_post => false) IS NOT NULL
  OR fy_label(CURRENT_DATE - 1) <> fy_label(CURRENT_DATE));

-- ── 3. advance: untouched invoices until allocated ──
SELECT t_eq('invoice after 130 received', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 500);
SELECT t_fails('advance cannot settle invoices while posting', format($q$SELECT pg_temp.rc('RECEIPT','ADVANCE',%L,'CASH',5,CURRENT_DATE,NULL,NULL,NULL,NULL,%L,5)$q$, :CUS, :SI), 'is an advance');
SELECT t_eq('part of the advance set against the invoice', allocate_posted_receipt(:'adv', jsonb_build_array(jsonb_build_object('invoice_id', :SI, 'amount', 150))), 50);
SELECT t_eq('invoice after the advance', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 350);
SELECT t_fails('not more than the unused part', format($q$SELECT allocate_posted_receipt(%L, '[{"invoice_id":"%s","amount":51}]')$q$, :'adv', :SI), 'unused amount');
SELECT t_eq('no new ledger entry for it', t_bal('1010'), 630 - 130 - 200);

-- ── 4. cheque: in hand -> deposited -> cleared ──
SELECT t_fails('cheque number needed', format($q$SELECT pg_temp.rc('RECEIPT','INVOICE',%L,'CHEQUE',100,CURRENT_DATE)$q$, :CUS), '6-digit');
SELECT t_fails('stale cheque', format($q$SELECT pg_temp.rc('RECEIPT','INVOICE',%L,'CHEQUE',100,CURRENT_DATE,NULL,'000011',CURRENT_DATE - 100,'SBI')$q$, :CUS), 'older than 3 months');
SELECT t_fails('unidentified cheque', $q$SELECT pg_temp.rc('RECEIPT','UNIDENTIFIED',NULL,'CHEQUE',100,CURRENT_DATE,NULL,'000011',CURRENT_DATE,'SBI')$q$, 'choose the party');
SELECT t_bal('1002') AS bank0 \gset
SELECT pg_temp.rc('RECEIPT', 'INVOICE', :CUS, 'CHEQUE', 150, CURRENT_DATE - 5, NULL, '000012', CURRENT_DATE - 5, 'S.B.I', :SI, 150) AS c1 \gset
SELECT id AS q1 FROM cheque_diary WHERE receipt_id = :'c1' \gset
SELECT t_eq('cheque sits in 1003', t_bal('1003'), 150);
SELECT t_eq('bank untouched', t_bal('1002'), :bank0);
SELECT t_eq('checklist: cheque to deposit', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'CHEQUES_TO_DEPOSIT'), 1);
SELECT pg_temp.agree('cheque in hand');
SELECT t_fails('same cheque twice', format($q$SELECT pg_temp.rc('RECEIPT','INVOICE',%L,'CHEQUE',100,CURRENT_DATE,NULL,'000012',CURRENT_DATE,'SBI')$q$, :CUS), 'already entered');
SELECT id AS bank FROM chart_of_accounts WHERE account_code = '1002' \gset
SELECT id AS cash FROM chart_of_accounts WHERE account_code = '1001' \gset
SELECT t_fails('clear before deposit', format('SELECT clear_cheque(%L, CURRENT_DATE)', :'q1'), 'Only a deposited');
SELECT t_fails('deposit into cash', format('SELECT deposit_cheque(%L, %L, CURRENT_DATE)', :'q1', :'cash'), 'bank account');
SELECT t_fails('deposit before receipt', format('SELECT deposit_cheque(%L, %L, CURRENT_DATE - 6)', :'q1', :'bank'), 'deposit date');
SELECT status FROM deposit_cheque(:'q1', :'bank', CURRENT_DATE - 4, 'SLIP-1');
SELECT t_eq('checklist: cheque not cleared', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'CHEQUES_UNCLEARED'), 1);
SELECT t_fails('clear before the deposit date', format('SELECT clear_cheque(%L, CURRENT_DATE - 5)', :'q1'), 'clearing date');
SELECT status FROM clear_cheque(:'q1', CURRENT_DATE - 2);
SELECT t_eq('money in the bank', t_bal('1002'), :bank0 + 150);
SELECT t_eq('nothing left in 1003', t_bal('1003'), 0);
SELECT t_fails('cleared is final', format($q$SELECT return_cheque(%L, 'BOUNCE', CURRENT_DATE, 'Funds insufficient')$q$, :'q1'), 'Only a deposited');
SELECT pg_temp.agree('cleared');

-- ── 5. returned, presented again, bounced ──
SELECT t_bal('1010') AS debt0 \gset
SELECT t_eq('invoice before the second cheque', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 200);
SELECT pg_temp.rc('RECEIPT', 'INVOICE', :CUS, 'CHEQUE', 260, CURRENT_DATE - 5, 'MR110', '000013', CURRENT_DATE - 5, 'SBI', :SI, 200) AS c2 \gset
SELECT id AS q2 FROM cheque_diary WHERE receipt_id = :'c2' \gset
SELECT t_eq('invoice looks paid', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 0);
SELECT status FROM deposit_cheque(:'q2', :'bank', CURRENT_DATE - 4);
SELECT t_fails('reason needed', format($q$SELECT return_cheque(%L, 'BOUNCE', CURRENT_DATE, 'x')$q$, :'q2'), 'reason');
SELECT status FROM return_cheque(:'q2', 'REPRESENT', CURRENT_DATE - 3, 'Funds insufficient', 10, false);
SELECT t_eq('charge is our expense', t_bal('4060'), 10);
SELECT t_eq('invoice still settled while we try again', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 0);
SELECT t_fails('not before it came back', format('SELECT deposit_cheque(%L, %L, CURRENT_DATE - 4)', :'q2', :'bank'), 'deposit date');
SELECT pg_temp.agree('returned');
SELECT status FROM deposit_cheque(:'q2', :'bank', CURRENT_DATE - 2);
SELECT status FROM return_cheque(:'q2', 'BOUNCE', CURRENT_DATE - 1, 'Funds insufficient', 15, true);
SELECT t_eq('returned twice', (SELECT times_returned FROM cheque_diary WHERE id = :'q2'), 2);
SELECT t_eq('invoice open again', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 200);
SELECT t_eq('party owes the money again plus the charge', t_bal('1010'), :debt0 + 15);
SELECT t_eq('released invoice remembered', (SELECT (released_allocations->0->>'amount')::numeric FROM cheque_diary WHERE id = :'q2'), 200);
SELECT t_eq('bank less both charges', t_bal('1002'), :bank0 + 150 - 25);
SELECT t_eq('party statement agrees with debtors', (SELECT sum(l.debit_amount - l.credit_amount) FROM journal_voucher_lines l JOIN chart_of_accounts a ON a.id = l.account_id AND a.account_code = '1010' WHERE l.party_id = :CUS), t_bal('1010'));
SELECT t_fails('a bounced cheque settles nothing', format($q$SELECT allocate_posted_receipt(%L, '[{"invoice_id":"%s","amount":1}]')$q$, :'c2', :SI), 'did not bring any money');
SELECT pg_temp.agree('bounced');

-- ── 6. post-dated cheque, handed back ──
SELECT pg_temp.rc('RECEIPT', 'ADVANCE', :CUS, 'DD', 80, CURRENT_DATE, NULL, '000014', CURRENT_DATE + 20, 'PNB') AS c3 \gset
SELECT id AS q3 FROM cheque_diary WHERE receipt_id = :'c3' \gset
SELECT t_eq('post-dated one is not on the checklist', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'CHEQUES_TO_DEPOSIT'), 0);
SELECT t_fails('not before its date', format('SELECT deposit_cheque(%L, %L, CURRENT_DATE)', :'q3', :'bank'), 'post-dated');
SELECT status FROM return_cheque(:'q3', 'GIVE_BACK', CURRENT_DATE, 'Party paid cash instead');
SELECT t_eq('given back: debt as before', t_bal('1010'), :debt0 + 15);
SELECT pg_temp.agree('given back');

-- ── 7. unidentified money ──
SELECT pg_temp.rc('RECEIPT', 'UNIDENTIFIED', NULL, 'NEFT', 120, CURRENT_DATE - 3) AS u1 \gset
SELECT pg_temp.is_true('series AR-UN', pg_temp.no_of(:'u1') LIKE 'AR-UN/%/00001');
SELECT t_eq('waits in 2025', t_bal('2025'), -120);
SELECT t_eq('debtors untouched', t_bal('1010'), :debt0 + 15);
SELECT t_eq('on the checklist', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'RECEIPTS_UNIDENTIFIED'), 1);
SELECT pg_temp.agree('unidentified');
SELECT t_fails('identify first', format($q$SELECT allocate_posted_receipt(%L, '[{"invoice_id":"%s","amount":1}]')$q$, :'u1', :SI), 'Identify');
SELECT t_fails('proof needed', format($q$SELECT identify_receipt(%L, %L, CURRENT_DATE, 'phone')$q$, :'u1', :CUS), 'proof');
SELECT status FROM identify_receipt(:'u1', :CUS, CURRENT_DATE, 'UTR SBIN123 seen in party app');
SELECT t_eq('2025 empty', t_bal('2025'), 0);
SELECT t_eq('party credited', t_bal('1010'), :debt0 + 15 - 120);
SELECT t_eq('then set against the invoice', allocate_posted_receipt(:'u1', jsonb_build_array(jsonb_build_object('invoice_id', :SI, 'amount', 120))), 0);
SELECT t_fails('only once', format($q$SELECT identify_receipt(%L, %L, CURRENT_DATE, 'UTR SBIN123 seen')$q$, :'u1', :CUS), 'already identified');
SELECT t_eq('invoice left', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI), 80);
SELECT pg_temp.agree('identified');

-- ── 8. sales order link ──
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, status)
VALUES ('00000000-0000-0000-0000-0000000c7f01', :T, :O, 'SO-CHQ-1', CURRENT_DATE, :CUS, 'DRAFT');
SELECT link_receipt_order(:'adv', '00000000-0000-0000-0000-0000000c7f01');
SELECT pg_temp.is_true('advance linked to the order made later', (SELECT sales_order_id IS NOT NULL FROM payment_receipts WHERE id = :'adv'));
SELECT t_fails('not for a payment', format($q$SELECT link_receipt_order(%L, '00000000-0000-0000-0000-0000000c7f01')$q$, :'pay'), 'money received');

-- ── 9. reports and access ──
SELECT t_eq('day book: one row per voucher', (SELECT count(*) FROM vw_day_book), (SELECT count(*) FROM journal_vouchers WHERE status = 'POSTED'));
SELECT pg_temp.is_true('day book shows the receipt number of a bounce', EXISTS (SELECT 1 FROM vw_day_book WHERE reference_type = 'CHEQUE_BOUNCED' AND ref_no = pg_temp.no_of(:'c2')));
SELECT t_eq('trial balance tallies', (SELECT sum(l.debit_amount) - sum(l.credit_amount) FROM journal_voucher_lines l), 0);
-- ── the list, page by page (migration 093): counts and totals agree with the entries themselves ──
CREATE TEMP TABLE lst AS SELECT rpt_receipts() AS j;
SELECT t_eq('list: every entry', (SELECT (j->>'total')::int FROM lst), (SELECT count(*) FROM payment_receipts));
SELECT t_eq('list: posted ones', (SELECT (j->'counts'->>'POSTED')::int FROM lst), (SELECT count(*) FROM payment_receipts WHERE status = 'POSTED'));
SELECT t_eq('list: received, without bounced and returned cheques', (SELECT (j->'totals'->>'received')::numeric FROM lst),
  (SELECT sum(amount) FROM payment_receipts r WHERE status = 'POSTED' AND receipt_type = 'RECEIPT'
     AND NOT EXISTS (SELECT 1 FROM cheque_diary c WHERE c.receipt_id = r.id AND c.status IN ('BOUNCED', 'GIVEN_BACK'))));
SELECT t_eq('list: cheques not cleared', (SELECT (j->'totals'->>'uncleared')::numeric FROM lst), (SELECT COALESCE(sum(amount), 0) FROM cheque_diary WHERE status IN ('RECEIVED', 'DEPOSITED')));
SELECT t_eq('list: paid', (SELECT (j->'totals'->>'paid')::numeric FROM lst), (SELECT COALESCE(sum(amount), 0) FROM payment_receipts WHERE status = 'POSTED' AND receipt_type = 'PAYMENT'));
SELECT t_eq('list: a bounced cheque has nothing unused', (SELECT (x->>'unused')::numeric FROM lst, jsonb_array_elements(j->'rows') x WHERE x->>'id' = :'c2'), 0);
SELECT t_eq('list: the identified money is all used', (SELECT (x->>'unused')::numeric FROM lst, jsonb_array_elements(j->'rows') x WHERE x->>'id' = :'u1'), 0);
SELECT t_eq('list: the unused filter lists what its button counts', (SELECT (rpt_receipts(p_show => 'UNUSED')->>'total')::int), (SELECT (j->'counts'->>'UNUSED')::int FROM lst));
SELECT t_eq('list: unused adds up', (SELECT sum((x->>'unused')::numeric) FROM lst, jsonb_array_elements(j->'rows') x),
  (SELECT sum(r.amount - COALESCE((SELECT sum(allocated_amount) FROM receipt_allocations a WHERE a.receipt_id = r.id), 0)) FROM payment_receipts r
    WHERE status = 'POSTED' AND party_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM cheque_diary c WHERE c.receipt_id = r.id AND c.status IN ('BOUNCED', 'GIVEN_BACK'))));
SELECT t_eq('list: pages of two hold every entry once', (SELECT count(DISTINCT x->>'id') FROM lst, generate_series(1, ((j->>'total')::int + 1) / 2) g,
  LATERAL jsonb_array_elements(rpt_receipts(p_page => g, p_size => 2)->'rows') x), (SELECT count(*) FROM payment_receipts));
SELECT t_eq('list: a page too far is the last one', (rpt_receipts(p_page => 999, p_size => 2)->>'page')::int, (SELECT ((j->>'total')::int + 1) / 2 FROM lst));
SELECT t_eq('list: a % is only a %', (rpt_receipts(p_q => '%')->>'total')::int, 0);

SELECT t_fails('diary is not edited by hand', format($q$UPDATE cheque_diary SET status = 'CLEARED' WHERE id = %L$q$, :'q2'), 'permission denied');
SELECT set_config('request.jwt.claim.sub', :VW, false);
SELECT t_eq('viewer reads the diary', (SELECT count(*) FROM vw_cheque_diary), 3);
SELECT t_fails('viewer cannot deposit', format('SELECT deposit_cheque(%L, %L, CURRENT_DATE)', :'q3', :'bank'), 'permission');
RESET ROLE;
DROP FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text);
SELECT 'e2e_receipts: ALL PASSED' AS result;
