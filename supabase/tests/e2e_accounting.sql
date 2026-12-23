-- ============================================================
-- Accounting end to end: purchase -> sale -> part receipt -> supplier payment -> manual journal,
-- then every accounting report must agree with every other one:
--   trial balance tallies (both views), balance sheet balances, P&L = income - expenses,
--   party statements = ageing outstanding = control account, account ledger = trial balance,
--   day book lists each voucher once; plus the guards on manual journals / receipts / accounts.
-- UUID prefix bd.
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-0000000bd0a1'''
\set U  '''00000000-0000-0000-0000-0000000bd0a2'''
\set O  '''00000000-0000-0000-0000-0000000bd0a3'''
\set VW '''00000000-0000-0000-0000-0000000bd0a4'''
\set L  '''00000000-0000-0000-0000-0000000bd0c1'''
\set P  '''00000000-0000-0000-0000-0000000bd0d1'''
\set SUP '''00000000-0000-0000-0000-0000000bd0e1'''
\set CUS '''00000000-0000-0000-0000-0000000bd0e2'''
\set PI '''00000000-0000-0000-0000-0000000bd1a1'''
\set SI '''00000000-0000-0000-0000-0000000bd2a1'''
\set SL '''00000000-0000-0000-0000-0000000bd3a1'''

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
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-acct', 'E2E Accounting');
SELECT onboard_tenant(:T, 'E2E Accounting');
INSERT INTO auth.users(id, email) VALUES (:U, 'acct@e2e.test'), (:VW, 'acct-viewer@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Acct Admin'), (:VW, :T, 'Acct Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'E2E Accounting Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :VW, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Acct Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P, :T, :O, 'DAP 50kg', 'FERTILIZER', '3105', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization)
  VALUES (:SUP, :T, :O, 'Acct Supplier', 'SUPPLIER', NULL), (:CUS, :T, :O, 'Acct Retailer', 'CUSTOMER', 'RETAILER');
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'ACCT-LIC', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :CUS, :CUS, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),
 ('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('4030','Rent','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- capital brought in: 5000 cash (manual journal, posted through rpc_post_journal_voucher)
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000bd4a1', :T, :O, 'JV-ACCT-1', CURRENT_DATE, 'JOURNAL', 'Capital introduced', 'DRAFT', 5000, 5000);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000bd4a1', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'1001',5000,0),(2,'2100',0,5000)) v(n,c,dr,cr);
SELECT rpc_post_journal_voucher(:T, '00000000-0000-0000-0000-0000000bd4a1', :U);

-- 1. purchase 100 @ 10 + 5% = 1050
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI, :T, :O, 'PI-ACCT-1', CURRENT_DATE, :SUP, :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI, :T, 1, :P, '3105', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'ACCT-B1');
SELECT post_purchase_invoice(:PI);

-- 2. sale 40 @ 15 + 5% = 630
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI, :T, :O, 'SI-ACCT-1', CURRENT_DATE, 'CREDIT', :CUS, :L, 600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:SL, :SI, :T, 1, :P, '3105', (SELECT id FROM batch_register WHERE batch_number = 'ACCT-B1' AND tenant_id = :T),
   40, 'BAG', 15, 600, 5, 15, 15, 630);
SELECT post_sales_invoice(:SI);

-- 3. part receipt 500 into bank against the sale
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_no, receipt_date, receipt_type, party_id, payment_mode, amount, status)
VALUES ('00000000-0000-0000-0000-0000000bd5a1', :T, :O, 'RC-ACCT-1', CURRENT_DATE, 'RECEIPT', :CUS, 'NEFT', 500, 'DRAFT');
INSERT INTO receipt_allocations(tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount)
VALUES (:T, '00000000-0000-0000-0000-0000000bd5a1', 'SALES_INVOICE', :SI, 500);
SELECT rpc_post_payment_receipt(:T, '00000000-0000-0000-0000-0000000bd5a1', :U,
  (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1002'),
  (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1010'));

-- 4. pay the supplier 1050 in cash
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_no, receipt_date, receipt_type, party_id, payment_mode, amount, status)
VALUES ('00000000-0000-0000-0000-0000000bd5a2', :T, :O, 'PV-ACCT-1', CURRENT_DATE, 'PAYMENT', :SUP, 'CASH', 1050, 'DRAFT');
INSERT INTO receipt_allocations(tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount)
VALUES (:T, '00000000-0000-0000-0000-0000000bd5a2', 'PURCHASE_INVOICE', :PI, 1050);
SELECT rpc_post_payment_receipt(:T, '00000000-0000-0000-0000-0000000bd5a2', :U,
  (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '2001'),
  (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1001'));

-- 5. rent 50 paid in cash (manual journal)
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000bd4a2', :T, :O, 'JV-ACCT-2', CURRENT_DATE, 'PAYMENT', 'Godown rent', 'DRAFT', 50, 50);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000bd4a2', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'4030',50,0),(2,'1001',0,50)) v(n,c,dr,cr);
SELECT rpc_post_journal_voucher(:T, '00000000-0000-0000-0000-0000000bd4a2', :U);

-- ── the account balances the cycle must produce ──
SELECT t_eq('cash = 5000 - 1050 - 50', t_bal('1001'), 3900);
SELECT t_eq('bank = receipt 500', t_bal('1002'), 500);
SELECT t_eq('debtors = 630 - 500', t_bal('1010'), 130);
SELECT t_eq('stock = 60 x 10', t_bal('1020'), 600);
SELECT t_eq('creditors settled', t_bal('2001'), 0);
SELECT t_eq('sales', t_bal('3001'), -600);
SELECT t_eq('cogs = 40 x 10', t_bal('4001'), 400);
SELECT t_eq('GST payable net of ITC (CGST)', t_bal('2010') + t_bal('4040'), 10);   -- output 15 cr, input 25 dr => net 10 Dr (refundable)

-- ── trial balance tallies (screen view and the full view) ──
SELECT t_eq('trial balance Dr = Cr', (SELECT SUM(period_debit) - SUM(period_credit) FROM vw_trial_balance WHERE tenant_id = :T), 0);
SELECT t_eq('full trial balance nets to 0', (SELECT SUM(net_balance) FROM vw_trial_balance_full WHERE tenant_id = :T), 0);

-- ── balance sheet balances, P&L = income - expenses ──
SELECT t_eq('balance sheet: all signed balances net to 0', (SELECT SUM(balance) FROM rpt_account_balances(CURRENT_DATE)), 0);
SELECT t_eq('P&L profit = 600 - 400 - 50',
  (SELECT SUM(CASE WHEN account_type = 'INCOME' THEN net_amount ELSE -net_amount END) FROM vw_pl_summary WHERE organisation_id = :O), 150);

-- ── receivables: party statement = ageing = control account ──
SELECT t_eq('customer statement closing', (SELECT running_balance FROM rpt_party_statement(:CUS, CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), 130);
SELECT t_eq('AR ageing outstanding', (SELECT SUM(outstanding) FROM vw_ageing_receivables WHERE organisation_id = :O), 130);
SELECT t_eq('supplier statement closing', (SELECT COALESCE((SELECT running_balance FROM rpt_party_statement(:SUP, CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), 0)), 0);
SELECT t_eq('AP ageing outstanding', (SELECT COALESCE(SUM(outstanding), 0) FROM vw_ageing_payables WHERE organisation_id = :O), 0);
SELECT t_eq('debtors ledger closing = trial balance',
  (SELECT running_balance FROM rpt_account_ledger((SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1010'), CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), 130);

-- ── day book: each transaction once ──
SELECT t_eq('day book: the sale appears once',
  (SELECT COUNT(*) FROM vw_day_book WHERE organisation_id = :O AND (ref_no = 'SI-ACCT-1' OR description ILIKE '%SI-ACCT-1%')), 1);
SELECT t_eq('day book: the receipt appears once',
  (SELECT COUNT(*) FROM vw_day_book WHERE organisation_id = :O AND (ref_no = 'RC-ACCT-1' OR description ILIKE '%RC-ACCT-1%')), 1);
SELECT t_eq('day book: one row per posted voucher',
  (SELECT COUNT(*) FROM vw_day_book WHERE organisation_id = :O), (SELECT COUNT(*) FROM journal_vouchers WHERE organisation_id = :O AND status = 'POSTED'));

-- ── guards ──
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000bd4b1', :T, :O, 'JV-ACCT-BAD', CURRENT_DATE, 'JOURNAL', 'DRAFT', 10, 9);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000bd4b1', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'4030',10,0),(2,'1001',0,9)) v(n,c,dr,cr);
SELECT t_fails('unbalanced journal refused',
  $$SELECT rpc_post_journal_voucher('00000000-0000-0000-0000-0000000bd0a1', '00000000-0000-0000-0000-0000000bd4b1', '00000000-0000-0000-0000-0000000bd0a2')$$, 'does not balance');
UPDATE journal_voucher_lines SET debit_amount = 1 WHERE voucher_id = '00000000-0000-0000-0000-0000000bd4a2' AND line_no = 1;   -- RLS: 0 rows, no error
DELETE FROM journal_voucher_lines WHERE voucher_id = '00000000-0000-0000-0000-0000000bd4a2';
SELECT t_eq('posted journal untouched', t_bal('4030'), 50);
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000bd4b2', :T, :O, 'JV-ACCT-NOPARTY', CURRENT_DATE, 'JOURNAL', 'DRAFT', 20, 20);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000bd4b2', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr
  FROM (VALUES (1,'1010',20,0),(2,'3020',0,20)) v(n,c,dr,cr);
SELECT t_fails('manual journal on debtors needs the party',
  $$SELECT rpc_post_journal_voucher('00000000-0000-0000-0000-0000000bd0a1', '00000000-0000-0000-0000-0000000bd4b2', '00000000-0000-0000-0000-0000000bd0a2')$$, 'party');
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_no, receipt_date, receipt_type, party_id, payment_mode, amount, status)
VALUES ('00000000-0000-0000-0000-0000000bd5b1', :T, :O, 'RC-ACCT-ODD', CURRENT_DATE, 'RECEIPT', :CUS, 'CASH', 10, 'DRAFT');
SELECT t_fails('receipt cannot be booked to a sales account',
  $$SELECT rpc_post_payment_receipt('00000000-0000-0000-0000-0000000bd0a1', '00000000-0000-0000-0000-0000000bd5b1', '00000000-0000-0000-0000-0000000bd0a2',
    (SELECT id FROM chart_of_accounts WHERE tenant_id = '00000000-0000-0000-0000-0000000bd0a1' AND account_code = '1001'),
    (SELECT id FROM chart_of_accounts WHERE tenant_id = '00000000-0000-0000-0000-0000000bd0a1' AND account_code = '3001'))$$, 'debtors or creditors');
SELECT t_fails('receipt money side must be cash or bank',
  $$SELECT rpc_post_payment_receipt('00000000-0000-0000-0000-0000000bd0a1', '00000000-0000-0000-0000-0000000bd5b1', '00000000-0000-0000-0000-0000000bd0a2',
    (SELECT id FROM chart_of_accounts WHERE tenant_id = '00000000-0000-0000-0000-0000000bd0a1' AND account_code = '4030'),
    (SELECT id FROM chart_of_accounts WHERE tenant_id = '00000000-0000-0000-0000-0000000bd0a1' AND account_code = '1010'))$$, 'cash or bank');

-- ── bank accounts get their own ledger account, usable for receipts, with a book balance ──
INSERT INTO bank_accounts(id, tenant_id, organisation_id, account_name, account_no, bank_name, account_type, opening_balance, opening_date)
VALUES ('00000000-0000-0000-0000-0000000bd6a1', :T, :O, 'Current A/c', '001122334455', 'State Bank', 'CURRENT', 0, CURRENT_DATE);
SELECT t_fails('user cannot pick the ledger account of a bank account',
  $$UPDATE bank_accounts SET gl_account_id = (SELECT id FROM chart_of_accounts WHERE account_code = '3001' AND tenant_id = '00000000-0000-0000-0000-0000000bd0a1') WHERE id = '00000000-0000-0000-0000-0000000bd6a1'$$, 'permission denied');
SELECT create_bank_ledger_account('00000000-0000-0000-0000-0000000bd6a1');
SELECT t_eq('bank ledger account created as BANK',
  (SELECT COUNT(*) FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1002-01' AND control_type = 'BANK' AND account_type = 'ASSET'), 1);
SELECT t_eq('calling it again reuses the same account',
  (SELECT (create_bank_ledger_account('00000000-0000-0000-0000-0000000bd6a1') = gl_account_id)::int FROM bank_accounts WHERE id = '00000000-0000-0000-0000-0000000bd6a1'), 1);
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_no, receipt_date, receipt_type, party_id, payment_mode, amount, status, bank_account_id)
VALUES ('00000000-0000-0000-0000-0000000bd5a3', :T, :O, 'RC-ACCT-2', CURRENT_DATE, 'RECEIPT', :CUS, 'NEFT', 100, 'DRAFT',
        (SELECT gl_account_id FROM bank_accounts WHERE id = '00000000-0000-0000-0000-0000000bd6a1'));
SELECT rpc_post_payment_receipt(:T, '00000000-0000-0000-0000-0000000bd5a3', :U,
  (SELECT gl_account_id FROM bank_accounts WHERE id = '00000000-0000-0000-0000-0000000bd6a1'),
  (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1010'));
SELECT t_eq('bank book balance shows the receipt', (SELECT book_balance FROM vw_bank_account_balance WHERE bank_account_id = '00000000-0000-0000-0000-0000000bd6a1'), 100);
SELECT t_eq('customer now owes 30 (advance not allocated reduces the ledger)', (SELECT running_balance FROM rpt_party_statement(:CUS, CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), 30);
SELECT t_eq('trial balance still tallies', (SELECT SUM(period_debit) - SUM(period_credit) FROM vw_trial_balance WHERE tenant_id = :T), 0);

-- a manual journal on debtors WITH the party posts and shows on that party's statement
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
VALUES ('00000000-0000-0000-0000-0000000bd4a3', :T, :O, 'JV-ACCT-3', CURRENT_DATE, 'JOURNAL', 'Freight recovered from retailer', 'DRAFT', 20, 20);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, party_id, debit_amount, credit_amount)
SELECT :T, '00000000-0000-0000-0000-0000000bd4a3', n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), pty, dr, cr
  FROM (VALUES (1,'1010',:CUS::uuid,20,0),(2,'3020',NULL::uuid,0,20)) v(n,c,pty,dr,cr);
SELECT rpc_post_journal_voucher(:T, '00000000-0000-0000-0000-0000000bd4a3', :U);
SELECT t_eq('party statement includes the journal', (SELECT running_balance FROM rpt_party_statement(:CUS, CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), 50);
SELECT t_eq('debtors control = sum of party statements', t_bal('1010'), 50);

-- a viewer cannot post anything
SELECT set_config('request.jwt.claim.sub', :VW, false);
SELECT t_fails('viewer cannot post a journal', $$SELECT rpc_post_journal_voucher('00000000-0000-0000-0000-0000000bd0a1', gen_random_uuid(), '00000000-0000-0000-0000-0000000bd0a4')$$, 'permission');

RESET ROLE;
DROP FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text);
\echo E2E ACCOUNTING PASSED
