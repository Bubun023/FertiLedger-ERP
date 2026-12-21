-- ============================================================
-- Company scheme settlements end-to-end test (requires migrations 001-065)
-- Story: fertilizer company S runs a Rs 5/bag rebate on product P1 and a 2% turnover incentive on everything.
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-00000000bb01'''
\set U  '''00000000-0000-0000-0000-00000000bb02'''
\set O  '''00000000-0000-0000-0000-00000000bb03'''
\set UA '''00000000-0000-0000-0000-00000000bb04'''
\set US '''00000000-0000-0000-0000-00000000bb05'''
\set UV '''00000000-0000-0000-0000-00000000bb06'''
\set T2 '''00000000-0000-0000-0000-00000000bb11'''
\set U2 '''00000000-0000-0000-0000-00000000bb12'''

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
-- debit - credit on an account (posted vouchers of the caller's tenant)
CREATE OR REPLACE FUNCTION public.t_bal(code text) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE v.status = 'POSTED' AND a.account_code = code $$;
CREATE OR REPLACE FUNCTION public.t_party_bal(code text, party uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE v.status = 'POSTED' AND a.account_code = code AND l.party_id = party $$;
CREATE OR REPLACE FUNCTION public.t_pi(no text, supp uuid, prod uuid, qty numeric, rate numeric, dt date, do_post boolean DEFAULT true) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid(); tx numeric := qty * rate; g numeric := round(qty * rate * 0.025, 2);
BEGIN
  INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
     gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
  VALUES (id, '00000000-0000-0000-0000-00000000bb01', '00000000-0000-0000-0000-00000000bb03', no, dt, supp,
     '00000000-0000-0000-0000-00000000bbc1', tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, free_qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (id, '00000000-0000-0000-0000-00000000bb01', 1, prod, '3102', qty, 5, 'BAG', rate, tx, 5, g, g, tx + 2 * g);
  IF do_post THEN PERFORM post_purchase_invoice(id); END IF;
  RETURN id;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_bal(text), public.t_party_bal(text,uuid), public.t_pi(text,uuid,uuid,numeric,numeric,date,boolean) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'scheme-1', 'Scheme One'), (:T2, 'scheme-2', 'Scheme Two');
SELECT onboard_tenant(:T, 'Scheme One'); SELECT onboard_tenant(:T2, 'Scheme Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@scheme.test'), (:UA, 'acc@scheme.test'), (:US, 'sm@scheme.test'),
  (:UV, 'v@scheme.test'), (:U2, 'o@scheme.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Admin'), (:UA, :T, 'Accountant'), (:US, :T, 'Sales Mgr'),
  (:UV, :T, 'Viewer'), (:U2, :T2, 'Other Admin');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Scheme Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u, r.id, :O FROM roles r, (VALUES (:U::uuid, 'SUPER_ADMIN'), (:UA::uuid, 'ACCOUNTANT'), (:US::uuid, 'SALES_MANAGER'),
                                                (:UV::uuid, 'VIEWER')) v(u, rn)
   WHERE r.tenant_id = :T AND r.name = v.rn;
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type)
  VALUES ('00000000-0000-0000-0000-00000000bbc1', :T, :O, 'Main Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required) VALUES
  ('00000000-0000-0000-0000-00000000bba1', :T, :O, 'DAP', 'FERTILIZER', '3105', 'BAG', 5, false),
  ('00000000-0000-0000-0000-00000000bba2', :T, :O, 'MOP', 'FERTILIZER', '3104', 'BAG', 5, false);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type) VALUES
  ('00000000-0000-0000-0000-00000000bbe1', :T, :O, 'Fert Co S', 'SUPPLIER'),
  ('00000000-0000-0000-0000-00000000bbe2', :T, :O, 'Other Co Z', 'SUPPLIER');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('1045','Scheme Receivable','ASSET'),('2001','Creditors','LIABILITY'),
 ('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3025','Scheme Income','INCOME'),('4001','COGS Fert','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- purchases: S sells 100 DAP @200 and 50 MOP @100 in the window, 30 DAP before it; a draft and another supplier don't count
SELECT t_pi('PI-1', '00000000-0000-0000-0000-00000000bbe1', '00000000-0000-0000-0000-00000000bba1', 100, 200, CURRENT_DATE - 10);
SELECT t_pi('PI-2', '00000000-0000-0000-0000-00000000bbe1', '00000000-0000-0000-0000-00000000bba2', 50, 100, CURRENT_DATE - 9);
SELECT t_pi('PI-3', '00000000-0000-0000-0000-00000000bbe1', '00000000-0000-0000-0000-00000000bba1', 30, 200, CURRENT_DATE - 60);
SELECT t_pi('PI-4', '00000000-0000-0000-0000-00000000bbe1', '00000000-0000-0000-0000-00000000bba1', 999, 200, CURRENT_DATE - 8, false);
SELECT t_pi('PI-5', '00000000-0000-0000-0000-00000000bbe2', '00000000-0000-0000-0000-00000000bba1', 40, 200, CURRENT_DATE - 8);
RESET ROLE;
-- a posted return of 10 DAP to S inside the window
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
                             return_reason, taxable_amount, total_amount, status)
SELECT '00000000-0000-0000-0000-00000000bbf1', :T, :O, 'PR-1', CURRENT_DATE - 5, id, '00000000-0000-0000-0000-00000000bbe1',
       'Torn bags', 2000, 2100, 'POSTED' FROM purchase_invoices WHERE invoice_number = 'PI-1' AND tenant_id = :T;
INSERT INTO purchase_return_lines(return_id, tenant_id, product_id, return_qty, unit_of_measure, unit_price, taxable_amount)
VALUES ('00000000-0000-0000-0000-00000000bbf1', :T, '00000000-0000-0000-0000-00000000bba1', 10, 'BAG', 200, 2000);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('creditors before schemes', t_party_bal('2001', '00000000-0000-0000-0000-00000000bbe1'), -(21000 + 5250 + 6300));

-- 1. SCHEMES -----------------------------------------------------------------------------------
SELECT t_fails('a viewer cannot create a scheme', $$SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000bb06', false),
  save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'X', 'X', 'REBATE', 'PER_UNIT', 1, 0, CURRENT_DATE, CURRENT_DATE, NULL, NULL, NULL)$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('a rate is needed', $$SELECT save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'R1', 'Rebate', 'REBATE', 'PER_UNIT', 0, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, NULL, NULL, NULL)$$, 'rate');
SELECT t_fails('a fixed scheme needs an amount', $$SELECT save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'F1', 'Fixed', 'OTHER', 'FIXED', 0, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, NULL, NULL, NULL)$$, 'fixed amount');
SELECT t_fails('claim-by cannot be before the scheme ends', $$SELECT save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'R1', 'Rebate', 'REBATE', 'PER_UNIT', 5, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, CURRENT_DATE, NULL, NULL)$$, 'last claim date');
SELECT t_fails('users cannot write schemes directly', $$INSERT INTO company_schemes(tenant_id, organisation_id, supplier_id, scheme_code, name, scheme_type, basis, period_from, period_to)
  VALUES ('00000000-0000-0000-0000-00000000bb01','00000000-0000-0000-0000-00000000bb03','00000000-0000-0000-0000-00000000bbe1','Z','Z','OTHER','FIXED',CURRENT_DATE,CURRENT_DATE)$$, 'permission denied');
-- sales manager has accounting.create: may set up schemes and draft claims
SELECT id AS sch_a FROM save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', ' rebate-dap ', 'DAP rebate Rs 5/bag', 'REBATE', 'PER_UNIT', 5, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, CURRENT_DATE + 60, 'Kharif', ARRAY['00000000-0000-0000-0000-00000000bba1']::uuid[]) \gset
SELECT id AS sch_b FROM save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'TOI-2', 'Turnover incentive 2%', 'TURNOVER_INCENTIVE', 'PERCENT_OF_VALUE', 2, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, NULL, NULL, NULL) \gset
SELECT t_txt('scheme code normalised', (SELECT scheme_code FROM company_schemes WHERE id = :'sch_a'), 'REBATE-DAP');
SELECT t_eq('scheme product list', (SELECT count(*) FROM company_scheme_products WHERE scheme_id = :'sch_a'), 1);
SELECT t_fails('scheme codes are unique', $$SELECT save_company_scheme(NULL, '00000000-0000-0000-0000-00000000bbe1', 'REBATE-DAP', 'dup', 'REBATE', 'PER_UNIT', 5, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, NULL, NULL, NULL)$$, 'company_schemes_code_unique');

-- 2. ENTITLEMENT -------------------------------------------------------------------------------
-- DAP: 100 bought (free units ignored) - 10 returned = 90 bags x 5 = 450
SELECT t_eq('rebate qty', (SELECT basis_qty FROM calc_scheme_entitlement(:'sch_a', CURRENT_DATE - 30, CURRENT_DATE)), 90);
SELECT t_eq('rebate amount', (SELECT computed_amount FROM calc_scheme_entitlement(:'sch_a', CURRENT_DATE - 30, CURRENT_DATE)), 450);
SELECT t_eq('rebate invoice count', (SELECT invoice_count FROM calc_scheme_entitlement(:'sch_a', CURRENT_DATE - 30, CURRENT_DATE)), 1);
-- all products: 20000 + 5000 - 2000 = 23000 x 2% = 460
SELECT t_eq('turnover value', (SELECT basis_value FROM calc_scheme_entitlement(:'sch_b', CURRENT_DATE - 30, CURRENT_DATE)), 23000);
SELECT t_eq('turnover amount', (SELECT computed_amount FROM calc_scheme_entitlement(:'sch_b', CURRENT_DATE - 30, CURRENT_DATE)), 460);
SELECT t_eq('claim window clipped to the scheme period', (SELECT basis_qty FROM calc_scheme_entitlement(:'sch_a', CURRENT_DATE - 90, CURRENT_DATE)), 90);

-- 3. CLAIMS ------------------------------------------------------------------------------------
SELECT t_fails('unknown scheme', $$SELECT create_scheme_claim('00000000-0000-0000-0000-00000000bb01'::uuid, CURRENT_DATE, CURRENT_DATE, CURRENT_DATE)$$, 'not found');
SELECT t_fails('claim period must lie inside the scheme period', format($$SELECT create_scheme_claim(%L, CURRENT_DATE - 40, CURRENT_DATE, CURRENT_DATE)$$, :'sch_a'), 'inside the scheme period');
SELECT t_fails('a different amount needs a remark', format($$SELECT create_scheme_claim(%L, CURRENT_DATE - 30, CURRENT_DATE, CURRENT_DATE, 500)$$, :'sch_a'), 'remark');
SELECT t_fails('claim date not in the future', format($$SELECT create_scheme_claim(%L, CURRENT_DATE - 30, CURRENT_DATE, CURRENT_DATE + 1)$$, :'sch_a'), 'future');
SELECT t_fails('nothing to claim in an empty window', format($$SELECT create_scheme_claim(%L, CURRENT_DATE + 1, CURRENT_DATE + 5, CURRENT_DATE)$$, :'sch_a'), 'Nothing to claim');
SELECT id AS cl_a, claim_no AS cl_a_no FROM create_scheme_claim(:'sch_a', CURRENT_DATE - 30, CURRENT_DATE, CURRENT_DATE) \gset
SELECT t_eq('claim defaults to the computed amount', (SELECT claimed_amount FROM scheme_claims WHERE id = :'cl_a'), 450);
SELECT t_txt('claim is a draft', (SELECT status FROM scheme_claims WHERE id = :'cl_a'), 'DRAFT');
SELECT t_fails('overlapping claim refused', format($$SELECT create_scheme_claim(%L, CURRENT_DATE - 5, CURRENT_DATE, CURRENT_DATE)$$, :'sch_a'), 'already covers');
SELECT t_eq('nothing is booked for a claim', (SELECT count(*) FROM journal_vouchers WHERE reference_type = 'SCHEME_CLAIM'), 0);
SELECT t_fails('users cannot edit claims directly', format($$UPDATE scheme_claims SET claimed_amount = 9999 WHERE id = %L$$, :'cl_a'), 'permission denied');
SELECT submit_scheme_claim(:'cl_a', 'S/REB/101');
SELECT t_txt('claim submitted', (SELECT status FROM scheme_claims WHERE id = :'cl_a'), 'SUBMITTED');
SELECT t_fails('submitted claims cannot be cancelled', format($$SELECT cancel_scheme_claim(%L)$$, :'cl_a'), 'rejected instead');
SELECT t_fails('scheme terms locked once a claim is submitted', format($$SELECT save_company_scheme(%L, '00000000-0000-0000-0000-00000000bbe1', 'REBATE-DAP', 'DAP rebate', 'REBATE', 'PER_UNIT', 6, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, CURRENT_DATE + 60, NULL, ARRAY['00000000-0000-0000-0000-00000000bba1']::uuid[])$$, :'sch_a'), 'can no longer change');
SELECT t_eq('renaming is still allowed', (SELECT count(*) FROM save_company_scheme(:'sch_a', '00000000-0000-0000-0000-00000000bbe1', 'REBATE-DAP', 'DAP rebate (Kharif)', 'REBATE', 'PER_UNIT', 5, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, CURRENT_DATE + 60, NULL, ARRAY['00000000-0000-0000-0000-00000000bba1']::uuid[])), 1);
SELECT t_fails('a sales manager cannot accept (books income)', format($$SELECT accept_scheme_claim(%L, 450, CURRENT_DATE, 'ACC-1')$$, :'cl_a'), 'permission');

-- 4. ACCEPT ------------------------------------------------------------------------------------
SELECT set_config('request.jwt.claim.sub', :UA, false);
SELECT t_fails('cannot accept more than claimed', format($$SELECT accept_scheme_claim(%L, 451, CURRENT_DATE, 'ACC-1')$$, :'cl_a'), 'cannot exceed');
SELECT t_fails('acceptance not before the claim date', format($$SELECT accept_scheme_claim(%L, 400, CURRENT_DATE - 1, 'ACC-1')$$, :'cl_a'), 'Acceptance date');
SELECT accept_scheme_claim(:'cl_a', 400, CURRENT_DATE, 'S/ACC/77');
SELECT t_txt('claim accepted', (SELECT status FROM scheme_claims WHERE id = :'cl_a'), 'ACCEPTED');
SELECT t_eq('receivable booked against the supplier', t_party_bal('1045', '00000000-0000-0000-0000-00000000bbe1'), 400);
SELECT t_eq('income booked', -t_bal('3025'), 400);
SELECT t_eq('register shows short-accepted', (SELECT short_accepted FROM vw_scheme_claim_register WHERE id = :'cl_a'), 50);
SELECT t_fails('cannot accept twice', format($$SELECT accept_scheme_claim(%L, 400, CURRENT_DATE, 'x')$$, :'cl_a'), 'Only a submitted');

-- 5. SETTLEMENTS -------------------------------------------------------------------------------
SELECT t_fails('credit note needs its number', format($$SELECT record_scheme_settlement(%L, 'CREDIT_NOTE', CURRENT_DATE, 100)$$, :'cl_a'), 'credit note number');
SELECT t_fails('GST only on a GST credit note', format($$SELECT record_scheme_settlement(%L, 'CREDIT_NOTE', CURRENT_DATE, 100, 5, 5, 0, 'CN-1')$$, :'cl_a'), 'GST credit note');
SELECT t_fails('GST credit note needs GST', format($$SELECT record_scheme_settlement(%L, 'GST_CREDIT_NOTE', CURRENT_DATE, 100, 0, 0, 0, 'CN-1')$$, :'cl_a'), 'GST amounts');
SELECT t_fails('CGST = SGST', format($$SELECT record_scheme_settlement(%L, 'GST_CREDIT_NOTE', CURRENT_DATE, 100, 2, 3, 0, 'CN-1')$$, :'cl_a'), 'equal');
SELECT t_fails('IGST or CGST+SGST', format($$SELECT record_scheme_settlement(%L, 'GST_CREDIT_NOTE', CURRENT_DATE, 100, 2, 2, 4, 'CN-1')$$, :'cl_a'), 'not both');
SELECT t_fails('cannot settle more than due', format($$SELECT record_scheme_settlement(%L, 'BANK_RECEIPT', CURRENT_DATE, 400.01)$$, :'cl_a'), 'exceeds');
SELECT t_fails('bank receipt must hit a bank/cash account', format($$SELECT record_scheme_settlement(%L, 'BANK_RECEIPT', CURRENT_DATE, 10, 0, 0, 0, NULL,
  (SELECT id FROM chart_of_accounts WHERE account_code = '1045'))$$, :'cl_a'), 'bank or cash');
-- GST credit note: 200 value + 5 + 5 GST
SELECT record_scheme_settlement(:'cl_a', 'GST_CREDIT_NOTE', CURRENT_DATE, 200, 5, 5, 0, 'CN-501');
SELECT t_txt('partly settled', (SELECT status FROM scheme_claims WHERE id = :'cl_a'), 'PARTLY_SETTLED');
SELECT t_eq('creditors reduced by value + GST', t_party_bal('2001', '00000000-0000-0000-0000-00000000bbe1'), -(21000 + 5250 + 6300) + 210);
SELECT t_eq('ITC CGST reversed', t_bal('4040'), (500 + 125 + 150 + 200) - 5);
SELECT t_eq('receivable down to 200', t_party_bal('1045', '00000000-0000-0000-0000-00000000bbe1'), 200);
SELECT t_fails('a credit note number is used once per supplier', format($$SELECT record_scheme_settlement(%L, 'CREDIT_NOTE', CURRENT_DATE, 10, 0, 0, 0, 'cn-501')$$, :'cl_a'), 'already recorded');
-- financial credit note 50 (no GST) and 100 by bank
SELECT record_scheme_settlement(:'cl_a', 'CREDIT_NOTE', CURRENT_DATE, 50, 0, 0, 0, 'FCN-9');
SELECT record_scheme_settlement(:'cl_a', 'BANK_RECEIPT', CURRENT_DATE, 100, 0, 0, 0, 'NEFT 123');
SELECT t_eq('bank received', t_bal('1002'), 100);
SELECT t_eq('outstanding 50', (SELECT outstanding_amount FROM vw_scheme_claim_register WHERE id = :'cl_a'), 50);
SELECT t_eq('settlements recorded', (SELECT count(*) FROM scheme_settlements WHERE claim_id = :'cl_a'), 3);

-- 6. WRITE-OFF ---------------------------------------------------------------------------------
SELECT t_fails('accountant cannot write off', format($$SELECT write_off_scheme_balance(%L, 'Company will not pay the rest')$$, :'cl_a'), 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('write-off needs a reason', format($$SELECT write_off_scheme_balance(%L, 'short')$$, :'cl_a'), '10 characters');
SELECT write_off_scheme_balance(:'cl_a', 'Company deducted for late claim');
SELECT t_txt('claim closed', (SELECT status FROM scheme_claims WHERE id = :'cl_a'), 'CLOSED');
SELECT t_eq('income reduced by the write-off', -t_bal('3025'), 350);
SELECT t_eq('receivable cleared', t_party_bal('1045', '00000000-0000-0000-0000-00000000bbe1'), 0);
SELECT t_fails('nothing more to settle', format($$SELECT record_scheme_settlement(%L, 'BANK_RECEIPT', CURRENT_DATE, 1)$$, :'cl_a'), 'accepted claim');

-- 7. SECOND SCHEME: reject, re-claim, full settle ---------------------------------------------
SELECT id AS cl_b FROM create_scheme_claim(:'sch_b', CURRENT_DATE - 30, CURRENT_DATE - 6, CURRENT_DATE) \gset
SELECT t_eq('turnover claim up to day -6 excludes the return', (SELECT claimed_amount FROM scheme_claims WHERE id = :'cl_b'), 500);
SELECT submit_scheme_claim(:'cl_b', NULL);
SELECT t_fails('rejection needs a reason', format($$SELECT reject_scheme_claim(%L, '')$$, :'cl_b'), 'reason');
SELECT reject_scheme_claim(:'cl_b', 'Target not met');
SELECT t_txt('rejected', (SELECT status FROM scheme_claims WHERE id = :'cl_b'), 'REJECTED');
SELECT id AS cl_c FROM create_scheme_claim(:'sch_b', CURRENT_DATE - 30, CURRENT_DATE, CURRENT_DATE, 450, 'As per company statement') \gset
SELECT t_eq('a rejected claim frees the period', (SELECT claimed_amount FROM scheme_claims WHERE id = :'cl_c'), 450);
SELECT submit_scheme_claim(:'cl_c', NULL);
SELECT t_fails('accept needs the company reference', format($$SELECT accept_scheme_claim(%L, 450, CURRENT_DATE, ' ')$$, :'cl_c'), 'reference');
SELECT accept_scheme_claim(:'cl_c', 450, CURRENT_DATE, 'TOI/2026/5');
SELECT record_scheme_settlement(:'cl_c', 'BANK_RECEIPT', CURRENT_DATE, 450, 0, 0, 0, NULL,
  (SELECT id FROM chart_of_accounts WHERE account_code = '1001'));
SELECT t_txt('fully settled', (SELECT status FROM scheme_claims WHERE id = :'cl_c'), 'SETTLED');
SELECT t_eq('cash received', t_bal('1001'), 450);
SELECT id AS cl_d FROM create_scheme_claim(:'sch_a', CURRENT_DATE + 1, CURRENT_DATE + 2, CURRENT_DATE, 10, 'manual') \gset
SELECT t_fails('scheme closed: no new claims', format($$SELECT set_company_scheme_status(%L, 'CLOSED'), create_scheme_claim(%L, CURRENT_DATE + 3, CURRENT_DATE + 4, CURRENT_DATE, 5, 'later')$$, :'sch_a', :'sch_a'), 'closed');
SELECT cancel_scheme_claim(:'cl_d');
SELECT t_txt('draft cancelled', (SELECT status FROM scheme_claims WHERE id = :'cl_d'), 'CANCELLED');

-- 8. INVARIANT + TENANCY -----------------------------------------------------------------------
SELECT t_eq('GL 1045 == outstanding on all claims', t_bal('1045'),
  (SELECT COALESCE(SUM(outstanding_amount), 0) FROM vw_scheme_claim_register));
SELECT t_eq('journals balance', (SELECT SUM(l.debit_amount - l.credit_amount) FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id
  WHERE v.reference_type = 'SCHEME_CLAIM'), 0);
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_eq('viewer can read the register', (SELECT count(*) FROM vw_scheme_claim_register), 4);
SELECT t_fails('viewer cannot settle', format($$SELECT record_scheme_settlement(%L, 'BANK_RECEIPT', CURRENT_DATE, 1)$$, :'cl_c'), 'permission');
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other company sees no schemes', (SELECT count(*) FROM company_schemes), 0);
SELECT t_eq('other company sees no claims', (SELECT count(*) FROM vw_scheme_claim_register), 0);
SELECT t_fails('other company cannot touch a claim', format($$SELECT submit_scheme_claim(%L)$$, :'cl_c'), 'not found');
SELECT t_fails('other company cannot compute entitlement', format($$SELECT * FROM calc_scheme_entitlement(%L, CURRENT_DATE - 30, CURRENT_DATE)$$, :'sch_b'), 'not found');

RESET ROLE;
\echo 'e2e_schemes: ALL CHECKS PASSED'
