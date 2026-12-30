-- ============================================================
-- Purchase returns / debit notes (migration 069) and the interstate check on sales invoices.
--   DN-1 goods back to an intrastate supplier: stock out of the invoice's batch at batch cost, ITC (CGST/SGST)
--        reversed, supplier ledger and invoice outstanding reduced.
--   DN-2 value-only debit note on an interstate invoice: no stock movement, IGST ITC reversed, COGS reduced.
--   Caps and guards: qty bought, stock at the location, GST heads, invoice value, dates, drafts only, permission.
--   Books: GSTR-3B ITC = ITC ledger; GL 1020 = stock sub-ledger; supplier statement = invoice outstanding.
--   Sales supply type: the Interstate tick must agree with the GST heads and with place of supply vs company state.
-- UUID prefix bf.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-0000000bf0a1'''
\set U   '''00000000-0000-0000-0000-0000000bf0a2'''
\set O   '''00000000-0000-0000-0000-0000000bf0a3'''
\set US  '''00000000-0000-0000-0000-0000000bf0a4'''
\set L   '''00000000-0000-0000-0000-0000000bf0c1'''
\set L2  '''00000000-0000-0000-0000-0000000bf0c2'''
\set P1  '''00000000-0000-0000-0000-0000000bf0d1'''
\set P2  '''00000000-0000-0000-0000-0000000bf0d2'''
\set S1  '''00000000-0000-0000-0000-0000000bf0e1'''
\set S2  '''00000000-0000-0000-0000-0000000bf0e2'''
\set C1  '''00000000-0000-0000-0000-0000000bf0e3'''
\set C2  '''00000000-0000-0000-0000-0000000bf0e4'''
\set PIA '''00000000-0000-0000-0000-0000000bf1a1'''
\set PIB '''00000000-0000-0000-0000-0000000bf1a2'''
\set DN1 '''00000000-0000-0000-0000-0000000bf2a1'''
\set DN2 '''00000000-0000-0000-0000-0000000bf2a2'''
\set DNX '''00000000-0000-0000-0000-0000000bf2a9'''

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
-- debit-minus-credit balance of an account (all time), optionally for one party
CREATE OR REPLACE FUNCTION public.t_bal(code text, party uuid DEFAULT NULL) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l
    JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id()
     AND (party IS NULL OR l.party_id = party)
$$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text,uuid) TO authenticated;

-- ── setup (superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-dn', 'E2E Debit Notes');
SELECT onboard_tenant(:T, 'E2E Debit Notes');
INSERT INTO auth.users(id, email) VALUES (:U, 'dn@e2e.test'), (:US, 'dn-sales@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'DN Admin'), (:US, :T, 'DN Sales');
INSERT INTO organisations(id, tenant_id, legal_name, gstin) VALUES (:O, :T, 'E2E DN Agro', '19AAACE5555F1Z5');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES
  (:L, :T, :O, 'DN Godown', 'OWN'), (:L2, :T, :O, 'DN Second Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P1, :T, :O, 'DN Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5, true),
         (:P2, :T, :O, 'DN Wheat seed', 'SEED', '1001', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, gstin) VALUES
  (:S1, :T, :O, 'DN Local Supplier',  'SUPPLIER', '19AAACL7777A1Z1'),
  (:S2, :T, :O, 'DN Punjab Supplier', 'SUPPLIER', '03AAACP8888B1Z2'),
  (:C1, :T, :O, 'DN Local Customer',  'CUSTOMER', '19AAACR9999C1Z3'),
  (:C2, :T, :O, 'DN Bihar Customer',  'CUSTOMER', '10AAACB1212D1Z4');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),
 ('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── purchases ──
-- PI-A intrastate: 100 x 10 = 1000, CGST 25 + SGST 25 = 1050
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PIA, :T, :O, 'PI-DN-A', 'LS/1', CURRENT_DATE - 5, :S1, '19AAACL7777A1Z1', :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000bf3a1', :PIA, :T, 1, :P1, '3102', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'DN-UREA-1');
SELECT post_purchase_invoice(:PIA);
-- PI-B interstate: 50 x 20 = 1000, IGST 50 = 1050
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, igst_amount, net_payable, is_interstate, status)
VALUES (:PIB, :T, :O, 'PI-DN-B', 'PS/9', CURRENT_DATE - 5, :S2, '03AAACP8888B1Z2', :L, 1000, 1000, 50, 1050, true, 'DRAFT');
INSERT INTO purchase_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, igst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000bf3a2', :PIB, :T, 1, :P2, '1001', 50, 'BAG', 20, 1000, 5, 50, 1050, 'DN-WHEAT-1');
SELECT post_purchase_invoice(:PIB);

-- ── DN-1: 10 bags back to S1 (10 x 10 = 100 + 2.5 + 2.5) ──
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_from_location, return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES (:DN1, :T, :O, 'PR-DN-1', CURRENT_DATE, :PIA, :S1, :L, 'Torn bags', 'DAMAGED', true, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, hsn_code, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, gst_amount, cgst_amount, sgst_amount, line_total)
VALUES (:DN1, :T, '00000000-0000-0000-0000-0000000bf3a1', :P1, '3102', 10, 'BAG', 10, 100, 5, 5, 2.5, 2.5, 105);

-- a salesman cannot post it
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('sales manager cannot post a debit note', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2a1')$q$, 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);

SELECT post_purchase_return(:DN1);
SELECT t_eq('DN-1 posted', (SELECT (status = 'POSTED')::int FROM purchase_returns WHERE id = :DN1), 1);
SELECT t_eq('batch is down to 90', (SELECT current_qty FROM batch_register WHERE batch_number = 'DN-UREA-1' AND tenant_id = :T), 90);
SELECT t_eq('stock ledger: 10 returned to supplier', (SELECT SUM(qty) FROM stock_ledger WHERE source_document_id = :DN1 AND movement_type = 'RETURN_TO_SUPPLIER'), 10);
SELECT t_eq('line stamped with the batch it came from', (SELECT count(*) FROM purchase_return_lines rl JOIN batch_register b ON b.id = rl.batch_id
   WHERE rl.return_id = :DN1 AND b.batch_number = 'DN-UREA-1'), 1);
SELECT t_eq('GL stock 1020 = 2000 bought - 100 returned', t_bal('1020'), 1900);
SELECT t_eq('ITC CGST 4040 = 25 - 2.5', t_bal('4040'), 22.5);
SELECT t_eq('ITC SGST 4041 = 25 - 2.5', t_bal('4041'), 22.5);
SELECT t_eq('supplier S1 owed 1050 - 105', -t_bal('2001', :S1), 945);
SELECT t_eq('PI-A outstanding = supplier balance', (SELECT outstanding_amount FROM purchase_invoices WHERE id = :PIA), 945);
UPDATE purchase_returns SET return_reason = 'x' WHERE id = :DN1;
SELECT t_eq('posted debit note cannot be edited', (SELECT (return_reason = 'Torn bags')::int FROM purchase_returns WHERE id = :DN1), 1);

-- ── DN-2: value only on PI-B, Rs 2/bag rate difference on 50 bags = 100 + IGST 5 ──
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_reason, return_type, goods_returned, taxable_amount, igst_amount, total_amount, status)
VALUES (:DN2, :T, :O, 'PR-DN-2', CURRENT_DATE, :PIB, :S2, 'Billed above agreed rate', 'RATE_DIFFERENCE', false, 100, 5, 105, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, hsn_code, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, gst_amount, igst_amount, line_total)
VALUES (:DN2, :T, '00000000-0000-0000-0000-0000000bf3a2', :P2, '1001', 50, 'BAG', 2, 100, 5, 5, 5, 105);
SELECT post_purchase_return(:DN2);
SELECT t_eq('value debit note moves no stock', (SELECT count(*) FROM stock_ledger WHERE source_document_id = :DN2), 0);
SELECT t_eq('wheat batch still 50', (SELECT current_qty FROM batch_register WHERE batch_number = 'DN-WHEAT-1' AND tenant_id = :T), 50);
SELECT t_eq('COGS seeds reduced by 100', t_bal('4002'), -100);
SELECT t_eq('ITC IGST 4042 = 50 - 5', t_bal('4042'), 45);
SELECT t_eq('supplier S2 owed 1050 - 105', -t_bal('2001', :S2), 945);

-- ── DN-3: reverse-charge invoice (we owe the GST, not the supplier): value debit note 100 + 2.5 + 2.5 ──
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, is_reverse_charge, status)
VALUES ('00000000-0000-0000-0000-0000000bf1a3', :T, :O, 'PI-DN-C', 'RC/1', CURRENT_DATE - 5, :S1, :L, 400, 400, 10, 10, 400, true, 'DRAFT');
INSERT INTO purchase_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000bf3a3', '00000000-0000-0000-0000-0000000bf1a3', :T, 1, :P2, '1001', 20, 'BAG', 20, 400, 5, 10, 10, 420, 'DN-WHEAT-RC');
SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000bf1a3');
SELECT t_eq('RCM: supplier S1 now owed 945 + 400', -t_bal('2001', :S1), 1345);
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, is_reverse_charge, status)
VALUES ('00000000-0000-0000-0000-0000000bf1a4', :T, :O, 'PI-DN-D', CURRENT_DATE, :S1, :L, 400, 400, 10, 10, 420, true, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf1a4', :T, 1, :P2, '1001', 20, 'BAG', 20, 400, 5, 10, 10, 420);
SELECT t_fails('RCM invoice whose payable includes the GST is refused', $q$SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000bf1a4')$q$, 'must exclude the GST');
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES ('00000000-0000-0000-0000-0000000bf2a3', :T, :O, 'PR-DN-3', CURRENT_DATE, '00000000-0000-0000-0000-0000000bf1a3', :S1,
   'Rate difference', 'RATE_DIFFERENCE', false, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf2a3', :T, '00000000-0000-0000-0000-0000000bf3a3', :P2, 20, 'BAG', 5, 100, 5, 2.5, 2.5, 105);
SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2a3');
SELECT t_eq('RCM: supplier only loses the value (1345 - 100)', -t_bal('2001', :S1), 1245);
SELECT t_eq('RCM: CGST payable 10 - 2.5', -t_bal('2010'), 7.5);
SELECT t_eq('RCM: ITC CGST 25 - 2.5 + 10 - 2.5', t_bal('4040'), 30);

-- ── guards ──
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_from_location, return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES (:DNX, :T, :O, 'PR-DN-X', CURRENT_DATE, :PIA, :S1, :L, 'Too many', 'EXCESS', true, 190, 4.75, 4.75, 199.5, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, hsn_code, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, gst_amount, cgst_amount, sgst_amount, line_total)
VALUES (:DNX, :T, '00000000-0000-0000-0000-0000000bf3a1', :P1, '3102', 95, 'BAG', 2, 190, 5, 9.5, 4.75, 4.75, 199.5);
SELECT t_fails('cannot return more than was bought (10 + 95 > 100)', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2a9')$q$, 'only 100 were bought on the invoice and 10 already returned');
UPDATE purchase_returns SET status = 'CANCELLED', cancelled_at = now() WHERE id = :DNX;
SELECT t_eq('draft cancelled', (SELECT (status = 'CANCELLED')::int FROM purchase_returns WHERE id = :DNX), 1);

-- stock must be at the chosen location
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_from_location, return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES ('00000000-0000-0000-0000-0000000bf2b1', :T, :O, 'PR-DN-Y', CURRENT_DATE, :PIA, :S1, :L2, 'Wrong godown', 'QUALITY', true, 50, 1.25, 1.25, 52.5, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf2b1', :T, '00000000-0000-0000-0000-0000000bf3a1', :P1, 5, 'BAG', 10, 50, 5, 1.25, 1.25, 52.5);
SELECT t_fails('stock must be at the return location', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2b1')$q$, 'Insufficient stock');

-- CGST/SGST on an interstate invoice
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES ('00000000-0000-0000-0000-0000000bf2b2', :T, :O, 'PR-DN-Z', CURRENT_DATE, :PIB, :S2, 'Wrong heads', 'RATE_DIFFERENCE', false, 20, 0.5, 0.5, 21, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf2b2', :T, '00000000-0000-0000-0000-0000000bf3a2', :P2, 10, 'BAG', 2, 20, 5, 0.5, 0.5, 21);
SELECT t_fails('interstate invoice: IGST only', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2b2')$q$, 'only carry IGST');

-- value cap: 1050 invoice, 105 already debited
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_reason, return_type, goods_returned, taxable_amount, igst_amount, total_amount, status)
VALUES ('00000000-0000-0000-0000-0000000bf2b3', :T, :O, 'PR-DN-W', CURRENT_DATE, :PIB, :S2, 'Too much', 'RATE_DIFFERENCE', false, 950, 47.5, 997.5, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, igst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf2b3', :T, '00000000-0000-0000-0000-0000000bf3a2', :P2, 50, 'BAG', 19, 950, 5, 47.5, 997.5);
SELECT t_fails('debit notes cannot exceed the invoice value', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2b3')$q$, 'exceed the invoice value');

-- dated before the invoice
UPDATE purchase_returns SET return_date = CURRENT_DATE - 30 WHERE id = '00000000-0000-0000-0000-0000000bf2b1';
SELECT t_fails('not dated before the invoice', $q$SELECT post_purchase_return('00000000-0000-0000-0000-0000000bf2b1')$q$, 'before its invoice');

-- users cannot create a posted one, or write posting columns
SELECT t_fails('cannot insert a POSTED debit note', $q$INSERT INTO purchase_returns(tenant_id, organisation_id, return_number, original_invoice_id, supplier_id, return_reason, status)
  VALUES ('00000000-0000-0000-0000-0000000bf0a1','00000000-0000-0000-0000-0000000bf0a3','PR-HACK','00000000-0000-0000-0000-0000000bf1a1','00000000-0000-0000-0000-0000000bf0e1','x','POSTED')$q$, 'row-level security');
SELECT t_fails('users cannot change amounts on a draft directly', $q$UPDATE purchase_returns SET taxable_amount = 1 WHERE id = '00000000-0000-0000-0000-0000000bf2b1'$q$, 'permission denied');

-- ── books agree ──
SELECT to_char(CURRENT_DATE, 'MMYYYY') AS per \gset
SELECT t_eq('purchase register: three debit notes', (SELECT count(*) FROM vw_gst_purchase_register WHERE organisation_id = :O AND doc_type = 'DEBIT_NOTE'), 3);
SELECT t_eq('3B ITC CGST = ledger 4040', (SELECT SUM(itc_cgst) FROM vw_gstr3b_summary WHERE organisation_id = :O), t_bal('4040'));
SELECT t_eq('3B ITC IGST = ledger 4042', (SELECT SUM(itc_igst) FROM vw_gstr3b_summary WHERE organisation_id = :O), t_bal('4042'));
SELECT t_eq('3B shows the reversal', (SELECT itc_reversed_igst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 5);
SELECT t_eq('GL 1020 = stock sub-ledger (units x batch cost)', t_bal('1020'),
  (SELECT SUM(current_qty * landing_cost_per_unit) FROM batch_register WHERE tenant_id = :T));
SELECT t_eq('supplier statements = invoice outstanding', -t_bal('2001'),
  (SELECT SUM(outstanding_amount) FROM purchase_invoices WHERE tenant_id = :T AND status = 'POSTED'));
SELECT t_eq('3B ITC CGST = 4040 with RCM too', (SELECT SUM(itc_cgst) FROM vw_gstr3b_summary WHERE organisation_id = :O), 30);
-- the list, page by page (migration 096): counts and totals agree with the invoices themselves
CREATE TEMP TABLE lst AS SELECT rpt_purchase_invoices() AS j;
SELECT t_eq('list: every invoice', (SELECT (j->>'total')::int FROM lst), (SELECT count(*) FROM purchase_invoices WHERE organisation_id = :O AND is_active));
SELECT t_eq('list: posted ones', (SELECT (j->'counts'->>'POSTED')::int FROM lst), (SELECT count(*) FROM purchase_invoices WHERE organisation_id = :O AND is_active AND status = 'POSTED'));
SELECT t_eq('list: outstanding = supplier ledger', (SELECT (j->'totals'->>'outstanding')::numeric FROM lst), -t_bal('2001'));
SELECT t_eq('list: overdue', (SELECT (j->'totals'->>'overdue')::numeric FROM lst),
  (SELECT COALESCE(sum(outstanding_amount), 0) FROM purchase_invoices WHERE organisation_id = :O AND status = 'POSTED' AND due_date < ist_today()));
SELECT t_eq('list: ' || s || ' lists what its button counts', (rpt_purchase_invoices(p_show => s)->>'total')::int, (SELECT (j->'counts'->>s)::int FROM lst)) FROM unnest(ARRAY['UNPAID', 'OVERDUE']) s;
SELECT t_eq('list: pages of one hold every invoice once', (SELECT count(DISTINCT x->>'id') FROM lst, generate_series(1, (j->>'total')::int) g,
  LATERAL jsonb_array_elements(rpt_purchase_invoices(p_page => g, p_size => 1)->'rows') x), (SELECT (j->>'total')::int FROM lst));
SELECT t_eq('list: a % is only a %', (rpt_purchase_invoices(p_q => '%')->>'total')::int, 0);
SELECT t_eq('day book labels debit notes', (SELECT count(*) FROM vw_day_book WHERE organisation_id = :O AND doc_type = 'DEBIT_NOTE'), 3);
SELECT t_eq('returnable view: 10 returned on PI-A line', (SELECT returned_qty FROM vw_purchase_returnable_lines WHERE invoice_line_id = '00000000-0000-0000-0000-0000000bf3a1'), 10);

-- ── sales supply type (company is in state 19) ──
-- marked interstate, but the buyer is in state 19: refused
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id, customer_gstin,
   from_location, is_interstate, gross_amount, taxable_amount, igst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000bf4a1', :T, :O, 'SI-DN-1', CURRENT_DATE, 'CREDIT', 'B2B', :C1, '19AAACR9999C1Z3', :L, true,
   200, 200, 10, 210, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, igst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf4a1', :T, 1, :P2, '1001', (SELECT id FROM batch_register WHERE batch_number = 'DN-WHEAT-1' AND tenant_id = :T),
   5, 'BAG', 40, 200, 5, 10, 210);
SELECT t_fails('local buyer marked interstate is refused', $q$SELECT post_sales_invoice('00000000-0000-0000-0000-0000000bf4a1')$q$, 'so this is an intrastate');

-- marked intrastate but carrying IGST: refused
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id,
   from_location, is_interstate, gross_amount, taxable_amount, igst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000bf4a2', :T, :O, 'SI-DN-2', CURRENT_DATE, 'CASH', 'B2C_SMALL', NULL, :L, false,
   200, 200, 10, 210, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, igst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf4a2', :T, 1, :P2, '1001', (SELECT id FROM batch_register WHERE batch_number = 'DN-WHEAT-1' AND tenant_id = :T),
   5, 'BAG', 40, 200, 5, 10, 210);
SELECT t_fails('intrastate invoice with IGST is refused', $q$SELECT post_sales_invoice('00000000-0000-0000-0000-0000000bf4a2')$q$, 'marked intrastate but carries IGST');

-- Bihar buyer (GSTIN state 10), marked interstate with IGST: posts
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id, customer_gstin,
   from_location, is_interstate, gross_amount, taxable_amount, igst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000bf4a3', :T, :O, 'SI-DN-3', CURRENT_DATE, 'CREDIT', 'B2B', :C2, '10AAACB1212D1Z4', :L, true,
   200, 200, 10, 210, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, igst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000bf4a3', :T, 1, :P2, '1001', (SELECT id FROM batch_register WHERE batch_number = 'DN-WHEAT-1' AND tenant_id = :T),
   5, 'BAG', 40, 200, 5, 10, 210);
SELECT post_sales_invoice('00000000-0000-0000-0000-0000000bf4a3');
SELECT t_eq('interstate sale to another state posts', (SELECT (status = 'POSTED')::int FROM sales_invoices WHERE invoice_number = 'SI-DN-3'), 1);
SELECT t_eq('company state comes from the GSTIN', (SELECT (company_state_code(:O) = '19')::int), 1);

RESET ROLE;
DROP FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal(text,uuid);
\echo E2E DEBIT NOTES PASSED
