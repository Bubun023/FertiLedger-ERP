-- ============================================================
-- Batch register lock-down end-to-end test (requires migrations 001-066)
-- Nobody writes batch_register / stock_ledger directly; dates, codes and status change only through the functions.
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-00000000bc01'''
\set U  '''00000000-0000-0000-0000-00000000bc02'''
\set O  '''00000000-0000-0000-0000-00000000bc03'''
\set US '''00000000-0000-0000-0000-00000000bc04'''
\set UA '''00000000-0000-0000-0000-00000000bc05'''
\set T2 '''00000000-0000-0000-0000-00000000bc11'''
\set U2 '''00000000-0000-0000-0000-00000000bc12'''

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
CREATE OR REPLACE FUNCTION public.t_bal(code text) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE v.status = 'POSTED' AND a.account_code = code $$;
CREATE OR REPLACE FUNCTION public.t_stock_value() RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(sb.balance_qty * COALESCE(b.landing_cost_per_unit, b.purchase_rate, 0)), 0)
    FROM stock_balance sb JOIN batch_register b ON b.id = sb.batch_id $$;
-- a credit sale of qty from a batch at price (5% GST)
CREATE OR REPLACE FUNCTION public.t_sale(no text, bat uuid, qty numeric, price numeric) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid(); tx numeric := qty * price; g numeric := round(qty * price * 0.025, 2);
BEGIN
  INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
     gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
  VALUES (id, '00000000-0000-0000-0000-00000000bc01', '00000000-0000-0000-0000-00000000bc03', no, CURRENT_DATE, 'CREDIT',
     '00000000-0000-0000-0000-00000000bce2', '00000000-0000-0000-0000-00000000bcc1', tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (id, '00000000-0000-0000-0000-00000000bc01', 1, '00000000-0000-0000-0000-00000000bca1', '1209', bat, qty, 'KG', price, tx, 5, g, g, tx + 2 * g);
  PERFORM post_sales_invoice(id);
  RETURN id;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_bal(text), public.t_stock_value(), public.t_sale(text,uuid,numeric,numeric) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'batch-1', 'Batch One'), (:T2, 'batch-2', 'Batch Two');
SELECT onboard_tenant(:T, 'Batch One'); SELECT onboard_tenant(:T2, 'Batch Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@batch.test'), (:US, 's@batch.test'), (:UA, 'acc@batch.test'), (:U2, 'o@batch.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Admin'), (:US, :T, 'Stock'), (:UA, :T, 'Accountant'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Batch Agro');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u, r.id, :O FROM roles r, (VALUES (:U::uuid, 'SUPER_ADMIN'), (:US::uuid, 'STOCK_MANAGER'), (:UA::uuid, 'ACCOUNTANT')) v(u, rn)
   WHERE r.tenant_id = :T AND r.name = v.rn;
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type)
  VALUES ('00000000-0000-0000-0000-00000000bcc1', :T, :O, 'Main Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required) VALUES
  ('00000000-0000-0000-0000-00000000bca1', :T, :O, 'Paddy seed', 'SEED', '1209', 'KG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type) VALUES
  ('00000000-0000-0000-0000-00000000bce1', :T, :O, 'Seed Co', 'SUPPLIER'),
  ('00000000-0000-0000-0000-00000000bce2', :T, :O, 'Dealer', 'CUSTOMER');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),('2001','Creditors','LIABILITY'),
 ('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- posting still creates the batch: 100 kg @ 50, batch S-1, expiry in a year
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES ('00000000-0000-0000-0000-00000000bcd1', :T, :O, 'PI-1', CURRENT_DATE, '00000000-0000-0000-0000-00000000bce1',
   '00000000-0000-0000-0000-00000000bcc1', 5000, 5000, 125, 125, 5250, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_number, manufacture_date, expiry_date,
   received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-00000000bcd1', :T, 1, '00000000-0000-0000-0000-00000000bca1', '1209', 'S-1', CURRENT_DATE - 30,
   CURRENT_DATE + 365, 100, 'KG', 50, 5000, 5, 125, 125, 5250);
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000bcd1');
SELECT id AS bat FROM batch_register WHERE batch_number = 'S-1' \gset
SELECT t_eq('posting created the batch with its qty', (SELECT current_qty FROM batch_register WHERE id = :'bat'), 100);
SELECT t_eq('stock value == GL 1020 after purchase', t_stock_value(), t_bal('1020'));

-- 1. NO DIRECT WRITES, not even for an admin -------------------------------------------------
SELECT t_fails('admin cannot revalue a batch directly', format($$UPDATE batch_register SET landing_cost_per_unit = 1 WHERE id = %L$$, :'bat'), 'permission denied');
SELECT t_fails('admin cannot change a batch qty directly', format($$UPDATE batch_register SET current_qty = 1 WHERE id = %L$$, :'bat'), 'permission denied');
SELECT t_fails('admin cannot release a batch directly', format($$UPDATE batch_register SET status = 'OPEN' WHERE id = %L$$, :'bat'), 'permission denied');
SELECT t_fails('admin cannot create a batch directly', $$INSERT INTO batch_register(tenant_id, organisation_id, batch_number, product_id, location_id, opening_qty, current_qty, unit_of_measure)
  VALUES ('00000000-0000-0000-0000-00000000bc01','00000000-0000-0000-0000-00000000bc03','X','00000000-0000-0000-0000-00000000bca1','00000000-0000-0000-0000-00000000bcc1',5,5,'KG')$$, 'permission denied');
SELECT t_fails('admin cannot write the stock ledger directly', format($$INSERT INTO stock_ledger(tenant_id, organisation_id, movement_type, movement_date, product_id, batch_id, to_location_id, qty, unit_of_measure)
  VALUES ('00000000-0000-0000-0000-00000000bc01','00000000-0000-0000-0000-00000000bc03','OPENING',CURRENT_DATE,'00000000-0000-0000-0000-00000000bca1',%L,'00000000-0000-0000-0000-00000000bcc1',5,'KG')$$, :'bat'), 'permission denied');
SELECT t_fails('stock ledger rows cannot be deleted', $$DELETE FROM stock_ledger$$, 'permission denied');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('stock manager cannot revalue a batch directly', format($$UPDATE batch_register SET landing_cost_per_unit = 1 WHERE id = %L$$, :'bat'), 'permission denied');
SELECT t_eq('batch cost untouched', (SELECT landing_cost_per_unit FROM batch_register WHERE id = :'bat'), 50);

-- 2. update_batch_details ---------------------------------------------------------------------
SELECT t_fails('changing dates needs a reason', format($$SELECT update_batch_details(%L, CURRENT_DATE - 30, CURRENT_DATE + 200)$$, :'bat'), 'reason');
SELECT t_fails('expiry not before manufacture', format($$SELECT update_batch_details(%L, CURRENT_DATE - 30, CURRENT_DATE - 31, NULL, NULL, 'typo on invoice')$$, :'bat'), 'before the manufacture');
SELECT t_fails('manufacture not in the future', format($$SELECT update_batch_details(%L, CURRENT_DATE + 1, CURRENT_DATE + 200, NULL, NULL, 'typo on invoice')$$, :'bat'), 'future');
SELECT update_batch_details(:'bat', CURRENT_DATE - 30, CURRENT_DATE + 200, 'IFMS-77', 'POS-1', 'Expiry as printed on bag');
SELECT t_txt('expiry corrected', (SELECT expiry_date::text FROM batch_register WHERE id = :'bat'), (CURRENT_DATE + 200)::text);
SELECT t_txt('fms code set', (SELECT fms_batch_code FROM batch_register WHERE id = :'bat'), 'IFMS-77');
SELECT update_batch_details(:'bat', CURRENT_DATE - 30, CURRENT_DATE + 200, NULL, '', NULL);
SELECT t_txt('NULL keeps the fms code', (SELECT fms_batch_code FROM batch_register WHERE id = :'bat'), 'IFMS-77');
SELECT t_txt('empty clears the pos ref', (SELECT COALESCE(pos_batch_ref, '<null>') FROM batch_register WHERE id = :'bat'), '<null>');
SELECT t_eq('details never touch qty or cost', (SELECT current_qty * 1000 + landing_cost_per_unit FROM batch_register WHERE id = :'bat'), 100050);

-- 3. set_batch_status --------------------------------------------------------------------------
SELECT t_fails('status needs a reason', format($$SELECT set_batch_status(%L, 'QUARANTINE', '')$$, :'bat'), 'reason');
SELECT t_fails('CLOSED is automatic only', format($$SELECT set_batch_status(%L, 'CLOSED', 'all sold out')$$, :'bat'), 'CLOSED is set automatically');
SELECT t_fails('already open', format($$SELECT set_batch_status(%L, 'OPEN', 'just checking')$$, :'bat'), 'already OPEN');
SELECT set_batch_status(:'bat', 'QUARANTINE', 'Germination test pending');
SELECT t_txt('quarantined', (SELECT status::text FROM batch_register WHERE id = :'bat'), 'QUARANTINE');
SELECT t_eq('quarantine moves no stock', (SELECT count(*) FROM stock_ledger WHERE batch_id = :'bat'), 1);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('a quarantined batch cannot be sold', format($$SELECT t_sale('SI-1', %L, 10, 80)$$, :'bat'), 'cannot be sold');
SELECT set_config('request.jwt.claim.sub', :UA, false);
SELECT t_fails('an accountant cannot change batch status', format($$SELECT set_batch_status(%L, 'OPEN', 'Test passed')$$, :'bat'), 'permission');
SELECT t_fails('an accountant cannot change batch dates', format($$SELECT update_batch_details(%L, NULL, NULL, NULL, NULL, 'whatever')$$, :'bat'), 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT set_batch_status(:'bat', 'OPEN', 'Germination test passed 92%');
SELECT t_txt('released', (SELECT status::text FROM batch_register WHERE id = :'bat'), 'OPEN');
SELECT t_txt('release recorded', (SELECT (released_date = CURRENT_DATE)::text FROM batch_register WHERE id = :'bat'), 'true');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_sale('SI-2', :'bat', 10, 80);
SELECT t_eq('posting still moves the batch qty', (SELECT current_qty FROM batch_register WHERE id = :'bat'), 90);
SELECT t_eq('stock value == GL 1020 after sale', t_stock_value(), t_bal('1020'));

-- an expired batch cannot be released
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT update_batch_details(:'bat', CURRENT_DATE - 30, CURRENT_DATE - 1, NULL, NULL, 'Bag shows earlier expiry');
SELECT set_batch_status(:'bat', 'EXPIRED', 'Past expiry date');
SELECT t_fails('an expired batch cannot be released', format($$SELECT set_batch_status(%L, 'OPEN', 'Need to sell it')$$, :'bat'), 'cannot be released');
SELECT set_batch_status(:'bat', 'RECALLED', 'Company recall notice 12/26');
SELECT t_txt('recalled, reason kept', (SELECT quarantine_reason FROM batch_register WHERE id = :'bat'), 'RECALLED: Company recall notice 12/26');

-- 4. TENANCY -----------------------------------------------------------------------------------
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_fails('other company cannot change the batch', format($$SELECT set_batch_status(%L, 'QUARANTINE', 'not mine at all')$$, :'bat'), 'not found');
SELECT t_fails('other company cannot edit the batch', format($$SELECT update_batch_details(%L, NULL, NULL, NULL, NULL, 'not mine at all')$$, :'bat'), 'not found');
SELECT t_eq('other company sees no batches', (SELECT count(*) FROM batch_register), 0);

RESET ROLE;
\echo 'e2e_batch_lock: ALL CHECKS PASSED'
