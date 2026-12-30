-- ============================================================
-- Migration 072: stock location per line, reservation against sales orders, order lines updated by invoicing,
-- counter memo rules, MFMS DD number.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000c301'''
\set U   '''00000000-0000-0000-0000-00000000c302'''
\set O   '''00000000-0000-0000-0000-00000000c303'''
\set US  '''00000000-0000-0000-0000-00000000c304'''
\set UV  '''00000000-0000-0000-0000-00000000c305'''
\set G   '''00000000-0000-0000-0000-00000000c311'''
\set K   '''00000000-0000-0000-0000-00000000c312'''
\set D   '''00000000-0000-0000-0000-00000000c313'''
\set X   '''00000000-0000-0000-0000-00000000c314'''
\set P   '''00000000-0000-0000-0000-00000000c321'''
\set F   '''00000000-0000-0000-0000-00000000c322'''
\set Q   '''00000000-0000-0000-0000-00000000c323'''
\set SUP '''00000000-0000-0000-0000-00000000c331'''
\set C   '''00000000-0000-0000-0000-00000000c332'''
\set C2  '''00000000-0000-0000-0000-00000000c333'''
\set S1  '''00000000-0000-0000-0000-00000000c341'''
\set S2  '''00000000-0000-0000-0000-00000000c342'''
\set S3  '''00000000-0000-0000-0000-00000000c343'''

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
  BEGIN
    EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: expected an error containing "%", but it succeeded', label, expect;
END $$;
-- stock of a product at a location
CREATE OR REPLACE FUNCTION public.t_stock(p uuid, l uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE product_id = p AND location_id = l $$;
-- a DRAFT invoice (header only); lines are added with t_line; totals follow the lines (GST 0)
CREATE OR REPLACE FUNCTION public.t_inv(num text, cust uuid, loc uuid, so uuid DEFAULT NULL, sale text DEFAULT 'CREDIT',
                                        counter boolean DEFAULT false, gstin text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $$ DECLARE v uuid; BEGIN
  INSERT INTO sales_invoices(tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, customer_name, customer_gstin,
                             from_location, so_id, is_counter_memo, taxable_amount, net_receivable, status)
  VALUES (public.get_tenant_id(), '00000000-0000-0000-0000-00000000c303', num, CURRENT_DATE, sale::sale_type_enum, cust,
          CASE WHEN cust IS NULL THEN 'Walk-in' END, gstin, loc, so, counter, 0, 0, 'DRAFT') RETURNING id INTO v;
  RETURN v;
END $$;
CREATE OR REPLACE FUNCTION public.t_line(inv uuid, prod uuid, qty numeric, loc uuid DEFAULT NULL, so_line uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$ DECLARE n int; b uuid; BEGIN
  SELECT COALESCE(max(line_no), 0) + 1 INTO n FROM sales_invoice_lines WHERE invoice_id = inv;
  -- the batch held at the line's location (each purchase brought one batch)
  SELECT sb.batch_id INTO b FROM stock_balance sb
   WHERE sb.product_id = prod AND sb.location_id = COALESCE(loc, (SELECT from_location FROM sales_invoices WHERE id = inv))
   ORDER BY sb.balance_qty DESC LIMIT 1;
  IF b IS NULL THEN SELECT id INTO b FROM batch_register WHERE product_id = prod LIMIT 1; END IF;
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
                                  taxable_amount, gst_rate, line_total, location_id, so_line_id)
  VALUES (inv, public.get_tenant_id(), n, prod, '3808', b, qty, 'NOS', 10, qty * 10, 0, qty * 10, loc, so_line);
  UPDATE sales_invoices SET taxable_amount = taxable_amount + qty * 10, gross_amount = gross_amount + qty * 10,
                            net_receivable = net_receivable + qty * 10 WHERE id = inv;
END $$;
-- an order line id
CREATE OR REPLACE FUNCTION public.t_sol(so uuid, n int) RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT id FROM sales_order_lines WHERE so_id = so AND line_no = n $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_stock(uuid,uuid), public.t_inv(text,uuid,uuid,uuid,text,boolean,text), public.t_line(uuid,uuid,numeric,uuid,uuid),
  public.t_sol(uuid,int) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'so-1', 'Sale Orders One');
SELECT onboard_tenant(:T, 'Sale Orders One');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@so.test'), (:US, 's@so.test'), (:UV, 'v@so.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'SO Admin'), (:US, :T, 'SO Sales'), (:UV, :T, 'SO Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi SO Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, is_retail_counter) VALUES
  (:G, :T, :O, 'Wholesale Godown', 'OWN', false), (:K, :T, :O, 'Retail Counter', 'OWN', true);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES
  (:D, :T, :O, 'CF Depot', 'CF_DEPOT'), (:X, :T, :O, 'Damaged Store', 'DAMAGED');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, units_per_case) VALUES
  (:P, :T, :O, 'Chlorpyriphos 1L', 'PESTICIDE', '3808', 'NOS', 0, 20),
  (:Q, :T, :O, 'Mancozeb 500g', 'PESTICIDE', '3808', 'NOS', 0, NULL),
  (:F, :T, :O, 'Urea 45kg', 'FERTILIZER', '3102', 'BAG', 0, NULL);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, fert_authorization) VALUES
  (:SUP, :T, :O, 'Supplier Co', 'SUPPLIER', false, NULL),
  (:C, :T, :O, 'Krishi Bhandar', 'CUSTOMER', true, 'RETAILER'),
  (:C2, :T, :O, 'Other Buyer', 'CUSTOMER', true, NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'T-LIC-SO', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :C, :C, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'sales_orders', true, true, true), (:T, :US, 'sales_invoices', true, false, false);   -- 084
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- stock: 100 P + 50 F + 40 Q at the godown, 30 P at the counter (cost 5, no GST)
DO $$
DECLARE r record; v uuid;
BEGIN
  FOR r IN SELECT * FROM (VALUES ('PI-SO-1', '00000000-0000-0000-0000-00000000c311'::uuid, '00000000-0000-0000-0000-00000000c321'::uuid, 100, 'PB1'),
                                 ('PI-SO-2', '00000000-0000-0000-0000-00000000c312'::uuid, '00000000-0000-0000-0000-00000000c321'::uuid, 30, 'PB2'),
                                 ('PI-SO-3', '00000000-0000-0000-0000-00000000c311'::uuid, '00000000-0000-0000-0000-00000000c322'::uuid, 50, 'FB1'),
                                 ('PI-SO-4', '00000000-0000-0000-0000-00000000c311'::uuid, '00000000-0000-0000-0000-00000000c323'::uuid, 40, 'QB1')) t(num, loc, prod, qty, batch)
  LOOP
    INSERT INTO purchase_invoices(tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
                                  gross_amount, taxable_amount, net_payable, status)
    VALUES (public.get_tenant_id(), '00000000-0000-0000-0000-00000000c303', r.num, CURRENT_DATE, '00000000-0000-0000-0000-00000000c331',
            r.loc, r.qty * 5, r.qty * 5, r.qty * 5, 'DRAFT') RETURNING id INTO v;
    INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
                                       taxable_amount, gst_rate, line_total, batch_number)
    VALUES (v, public.get_tenant_id(), 1, r.prod, '3808', r.qty, 'NOS', 5, r.qty * 5, 0, r.qty * 5, r.batch);
    PERFORM post_purchase_invoice(v);
  END LOOP;
END $$;
SELECT t_eq('godown stock P', t_stock(:P, :G), 100);
SELECT t_eq('counter stock P', t_stock(:P, :K), 30);

-- ── 1. stock location per line (case / loose) ──
SELECT set_config('t.i1', t_inv('SI-SO-1', :C2, :G)::text, false);
SELECT t_line(current_setting('t.i1')::uuid, :P, 40);           -- 2 cases from the godown (header location)
SELECT t_line(current_setting('t.i1')::uuid, :P, 7, :K);         -- 7 loose from the counter
SELECT post_sales_invoice(current_setting('t.i1')::uuid);
SELECT t_eq('cases left the godown', t_stock(:P, :G), 60);
SELECT t_eq('loose left the counter', t_stock(:P, :K), 23);
SELECT t_eq('two ledger rows, one per location', (SELECT count(DISTINCT from_location_id) FROM stock_ledger
                                                    WHERE source_document_id = current_setting('t.i1')::uuid), 2);

SELECT set_config('t.i2', t_inv('SI-SO-2', :C2, :G)::text, false);
SELECT t_line(current_setting('t.i2')::uuid, :P, 1, :X);
SELECT t_fails('no sale from a damaged store', format('SELECT post_sales_invoice(%L)', current_setting('t.i2')), 'cannot be sold from');
SELECT set_config('t.i3', t_inv('SI-SO-3', :C2, :G)::text, false);
SELECT t_line(current_setting('t.i3')::uuid, :P, 1, :D);
SELECT t_fails('a C&F line needs its own invoice', format('SELECT post_sales_invoice(%L)', current_setting('t.i3')), 'separate invoice');
SELECT set_config('t.i4', t_inv('SI-SO-4', :C2, :D)::text, false);
SELECT t_line(current_setting('t.i4')::uuid, :P, 1, :G);
SELECT t_fails('a C&F dispatch takes every line from the depot', format('SELECT post_sales_invoice(%L)', current_setting('t.i4')), 'every line from the depot');
SELECT set_config('t.i5', t_inv('SI-SO-5', :C2, :G)::text, false);
SELECT t_line(current_setting('t.i5')::uuid, :P, 24, :K);
SELECT t_fails('stock is checked at the line''s location', format('SELECT post_sales_invoice(%L)', current_setting('t.i5')), 'Insufficient stock');

-- ── 2. orders and reservation (sales user) ──
SELECT set_config('request.jwt.claim.sub', :US, false);
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, customer_id, from_location, status)
  VALUES (:S1, :T, :O, 'SO-1', :C, :G, 'DRAFT'), (:S2, :T, :O, 'SO-2', :C2, :G, 'DRAFT'), (:S3, :T, :O, 'SO-3', :C2, :G, 'DRAFT');
INSERT INTO sales_order_lines(so_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, location_id) VALUES
  (:S1, :T, 1, :P, 50, 'NOS', 10, NULL), (:S1, :T, 2, :P, 10, 'NOS', 10, :K),
  (:S2, :T, 1, :P, 20, 'NOS', 10, NULL),
  (:S3, :T, 1, :Q, 15, 'NOS', 10, NULL);
SELECT t_fails('a new order cannot start confirmed',
  format('INSERT INTO sales_orders(tenant_id, organisation_id, order_number, status) VALUES (%L, %L, %L, %L)', :T, :O, 'SO-X', 'CONFIRMED'), 'starts as DRAFT');
SELECT t_fails('reserved qty cannot be typed in',
  format('UPDATE sales_order_lines SET reserved_qty = 5 WHERE so_id = %L', :S1), 'kept by the system');
SELECT t_fails('status cannot be set to CONFIRMED directly',
  format('UPDATE sales_orders SET status = %L WHERE id = %L', 'CONFIRMED', :S1), 'confirm_sales_order');

SELECT t_txt('SO-1 fully reserved', (confirm_sales_order(:S1)) ->> 'fully_reserved', 'true');
SELECT t_eq('SO-1 line 1 reserved at the godown', (SELECT reserved_qty FROM sales_order_lines WHERE id = t_sol(:S1, 1)), 50);
SELECT t_eq('SO-1 line 2 reserved at the counter', (SELECT reserved_qty FROM sales_order_lines WHERE id = t_sol(:S1, 2)), 10);
SELECT t_eq('available at the godown', (SELECT available_qty FROM vw_stock_available WHERE product_id = :P AND location_id = :G), 10);
SELECT t_fails('lines of a confirmed order are fixed',
  format('UPDATE sales_order_lines SET ordered_qty = 70 WHERE id = %L', t_sol(:S1, 1)), 'only while the order is DRAFT');

SELECT set_config('t.r2', confirm_sales_order(:S2)::text, false);
SELECT t_txt('SO-2 only partly reserved', current_setting('t.r2')::jsonb ->> 'fully_reserved', 'false');
SELECT t_eq('SO-2 short by 10', (current_setting('t.r2')::jsonb -> 'lines' -> 0 ->> 'short')::numeric, 10);
SELECT t_eq('nothing left to sell freely at the godown', (SELECT available_qty FROM vw_stock_available WHERE product_id = :P AND location_id = :G), 0);
SELECT t_eq('re-reserving changes nothing', (reserve_sales_order(:S2) -> 'lines' -> 0 ->> 'reserved')::numeric, 10);

-- a sale outside the orders cannot eat reserved stock
SELECT set_config('t.i6', t_inv('SI-SO-6', :C2, :G)::text, false);
SELECT t_line(current_setting('t.i6')::uuid, :P, 5);
SELECT t_fails('reserved stock is held for the orders', format('SELECT post_sales_invoice(%L)', current_setting('t.i6')), 'reserved for sales orders');
SELECT t_eq('refused sale left the stock alone', t_stock(:P, :G), 60);
SELECT t_txt('refused invoice still DRAFT', (SELECT status::text FROM sales_invoices WHERE id = current_setting('t.i6')::uuid), 'DRAFT');
-- unreserved stock at the counter can still be sold (23 on hand, 10 reserved)
SELECT set_config('t.i7', t_inv('SI-SO-7', :C2, :K)::text, false);
SELECT t_line(current_setting('t.i7')::uuid, :P, 13);
SELECT post_sales_invoice(current_setting('t.i7')::uuid);
SELECT t_eq('free counter stock sold', t_stock(:P, :K), 10);

-- ── 3. invoicing against the order ──
SELECT set_config('t.i8', t_inv('SI-SO-8', :C, :G, :S1)::text, false);
SELECT t_line(current_setting('t.i8')::uuid, :P, 30, NULL, t_sol(:S1, 1));
SELECT post_sales_invoice(current_setting('t.i8')::uuid);
SELECT t_eq('order line invoiced', (SELECT invoiced_qty FROM sales_order_lines WHERE id = t_sol(:S1, 1)), 30);
SELECT t_eq('reservation used up by the invoice', (SELECT reserved_qty FROM sales_order_lines WHERE id = t_sol(:S1, 1)), 20);
SELECT t_txt('order partly invoiced', (SELECT status::text FROM sales_orders WHERE id = :S1), 'PARTIALLY_INVOICED');
SELECT t_eq('godown stock after order invoice', t_stock(:P, :G), 30);

SELECT set_config('t.i9', t_inv('SI-SO-9', :C, :G, :S1)::text, false);
SELECT t_line(current_setting('t.i9')::uuid, :P, 25, NULL, t_sol(:S1, 1));
SELECT t_fails('cannot invoice more than pending', format('SELECT post_sales_invoice(%L)', current_setting('t.i9')), 'still pending');
SELECT set_config('t.i10', t_inv('SI-SO-10', :C, :G, :S1)::text, false);
SELECT t_line(current_setting('t.i10')::uuid, :Q, 1, NULL, t_sol(:S1, 1));
SELECT t_fails('order line product must match', format('SELECT post_sales_invoice(%L)', current_setting('t.i10')), 'different product');
SELECT set_config('t.i11', t_inv('SI-SO-11', :C2, :G, :S1)::text, false);
SELECT t_line(current_setting('t.i11')::uuid, :P, 1, NULL, t_sol(:S1, 1));
SELECT t_fails('invoice must be for the order''s customer', format('SELECT post_sales_invoice(%L)', current_setting('t.i11')), 'different customer');
SELECT set_config('t.i12', t_inv('SI-SO-12', :C2, :G, :S2)::text, false);
SELECT t_line(current_setting('t.i12')::uuid, :P, 1, NULL, t_sol(:S1, 1));
SELECT t_fails('order line of another order', format('SELECT post_sales_invoice(%L)', current_setting('t.i12')), 'another sales order');

-- releasing / cancelling frees stock
SELECT release_sales_order_reservation(:S2);
SELECT t_eq('released', (SELECT reserved_qty FROM sales_order_lines WHERE id = t_sol(:S2, 1)), 0);
SELECT t_eq('released stock is free again', (SELECT available_qty FROM vw_stock_available WHERE product_id = :P AND location_id = :G), 10);
SELECT reserve_sales_order(:S2);
UPDATE sales_orders SET status = 'CANCELLED' WHERE id = :S2;
SELECT t_eq('cancelling frees the reservation', (SELECT reserved_qty FROM sales_order_lines WHERE id = t_sol(:S2, 1)), 0);
SELECT t_fails('a cancelled order cannot come back', format('UPDATE sales_orders SET status = %L WHERE id = %L', 'CLOSED', :S2), 'cannot change');
SELECT t_fails('a partly invoiced order is closed, not cancelled', format('UPDATE sales_orders SET status = %L WHERE id = %L', 'CANCELLED', :S1), 'close it instead');
UPDATE sales_orders SET status = 'CLOSED' WHERE id = :S1;
SELECT t_eq('closing frees the rest', (SELECT COALESCE(SUM(reserved_qty), 0) FROM sales_order_lines WHERE so_id = :S1), 0);
SELECT set_config('t.i13', t_inv('SI-SO-13', :C, :G, :S1)::text, false);
SELECT t_line(current_setting('t.i13')::uuid, :P, 1, NULL, t_sol(:S1, 1));
SELECT t_fails('a closed order cannot be invoiced', format('SELECT post_sales_invoice(%L)', current_setting('t.i13')), 'cannot be invoiced');

-- fully invoiced
SELECT confirm_sales_order(:S3);
SELECT set_config('t.i14', t_inv('SI-SO-14', :C2, :G, :S3)::text, false);
SELECT t_line(current_setting('t.i14')::uuid, :Q, 15, NULL, t_sol(:S3, 1));
SELECT post_sales_invoice(current_setting('t.i14')::uuid);
SELECT t_txt('order fully invoiced', (SELECT status::text FROM sales_orders WHERE id = :S3), 'FULLY_INVOICED');
SELECT t_eq('nothing reserved on a fully invoiced order', (SELECT reserved_qty FROM sales_order_lines WHERE so_id = :S3), 0);

-- ── 4. retail counter memo ──
SELECT set_config('t.m1', t_inv('CM-SO-1', NULL, :K, NULL, 'CREDIT', true)::text, false);
SELECT t_line(current_setting('t.m1')::uuid, :P, 1);
SELECT t_fails('a counter memo is a cash sale', format('SELECT post_sales_invoice(%L)', current_setting('t.m1')), 'cash sale');
SELECT set_config('t.m2', t_inv('CM-SO-2', NULL, :K, NULL, 'CASH', true, '19AAACM1234B1Z5')::text, false);
SELECT t_line(current_setting('t.m2')::uuid, :P, 1);
SELECT t_fails('a GSTIN buyer gets a tax invoice', format('SELECT post_sales_invoice(%L)', current_setting('t.m2')), 'tax invoice');
SELECT set_config('t.m3', t_inv('CM-SO-3', NULL, :G, NULL, 'CASH', true)::text, false);
SELECT t_line(current_setting('t.m3')::uuid, :F, 1);
SELECT t_fails('no fertilizer on a counter memo', format('SELECT post_sales_invoice(%L)', current_setting('t.m3')), 'Farmer Sales');
SELECT set_config('t.m4', t_inv('CM-SO-4', NULL, :G, NULL, 'CASH', true)::text, false);
SELECT t_line(current_setting('t.m4')::uuid, :Q, 3);
SELECT post_sales_invoice(current_setting('t.m4')::uuid);
SELECT t_txt('counter memo posted', (SELECT status::text FROM sales_invoices WHERE id = current_setting('t.m4')::uuid), 'POSTED');
SELECT t_eq('counter memo paid in cash', (SELECT amount_received FROM sales_invoices WHERE id = current_setting('t.m4')::uuid), 30);

-- ── 5. MFMS DD number ──
SELECT set_config('t.f1', t_inv('SI-SO-F1', :C, :G)::text, false);
SELECT t_line(current_setting('t.f1')::uuid, :F, 10);
SELECT post_sales_invoice(current_setting('t.f1')::uuid);
SELECT t_eq('fertilizer invoice waits for its DD number', (SELECT count(*) FROM vw_mfms_dd_pending WHERE id = current_setting('t.f1')::uuid), 1);
SELECT t_eq('pesticide invoices are not listed', (SELECT count(*) FROM vw_mfms_dd_pending), 1);
SELECT t_fails('DD number format', format('SELECT set_invoice_mfms_dd(%L, %L)', current_setting('t.f1'), 'x!'), '4-30 letters');
SELECT set_invoice_mfms_dd(current_setting('t.f1')::uuid, ' dd-778899 ');
SELECT t_txt('DD number stored on the posted invoice', (SELECT mfms_dd_number FROM sales_invoices WHERE id = current_setting('t.f1')::uuid), 'DD-778899');
SELECT t_eq('no longer pending', (SELECT count(*) FROM vw_mfms_dd_pending), 0);
SELECT t_fails('changing it needs a reason', format('SELECT set_invoice_mfms_dd(%L, %L)', current_setting('t.f1'), 'DD-111'), 'reason');
SELECT set_invoice_mfms_dd(current_setting('t.f1')::uuid, 'DD-111111', 'typing mistake');
SELECT t_eq('change kept in the history', (SELECT jsonb_array_length(mfms_dd_history) FROM sales_invoices WHERE id = current_setting('t.f1')::uuid), 1);
SELECT t_fails('a DD number belongs to one invoice',
  format('SELECT set_invoice_mfms_dd(%L, %L)', current_setting('t.i7'), 'dd-111111'), 'already on another invoice');
UPDATE sales_invoices SET mfms_dd_number = 'DD-9' WHERE id = current_setting('t.f1')::uuid;   -- RLS: posted rows are not updatable
SELECT t_txt('posted invoice still cannot be edited directly', (SELECT mfms_dd_number FROM sales_invoices WHERE id = current_setting('t.f1')::uuid), 'DD-111111');

-- ── the list, page by page (migration 095): counts and totals agree with the orders themselves ──
CREATE TEMP TABLE lst AS SELECT rpt_sales_orders() AS j;
SELECT t_eq('list: every order', (SELECT (j->>'total')::int FROM lst), (SELECT count(*) FROM sales_orders WHERE is_active));
SELECT t_eq('list: ' || s.status || ' orders', (SELECT (j->'counts'->>s.status)::int FROM lst), s.n) FROM (SELECT status::text, count(*) AS n FROM sales_orders WHERE is_active GROUP BY 1) s;
SELECT t_eq('list: value', (SELECT (j->'totals'->>'value')::numeric FROM lst), (SELECT sum(total_amount) FROM sales_orders WHERE is_active AND status <> 'CANCELLED'));
SELECT t_eq('list: still to invoice', (SELECT (j->'totals'->>'to_invoice')::numeric FROM lst),
  (SELECT COALESCE(sum(round(l.pending_qty * l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100), 2)), 0) FROM sales_order_lines l
     JOIN sales_orders o ON o.id = l.so_id AND o.is_active AND o.status IN ('CONFIRMED', 'PARTIALLY_INVOICED') WHERE NOT l.is_closed));
SELECT t_eq('list: ' || s || ' lists what its button counts', (rpt_sales_orders(p_show => s)->>'total')::int, (SELECT (j->'counts'->>s)::int FROM lst)) FROM unnest(ARRAY['OPEN', 'SHORT']) s;
SELECT t_eq('list: the items travel along', (SELECT sum(jsonb_array_length(x->'lines')) FROM lst, jsonb_array_elements(j->'rows') x),
  (SELECT count(*) FROM sales_order_lines l JOIN sales_orders o ON o.id = l.so_id AND o.is_active));
SELECT t_eq('list: pages of two hold every order once', (SELECT count(DISTINCT x->>'id') FROM lst, generate_series(1, ((j->>'total')::int + 1) / 2) g,
  LATERAL jsonb_array_elements(rpt_sales_orders(p_page => g, p_size => 2)->'rows') x), (SELECT count(*) FROM sales_orders WHERE is_active));
SELECT t_eq('list: a % is only a %', (rpt_sales_orders(p_q => '%')->>'total')::int, 0);
INSERT INTO sales_quotations(tenant_id, organisation_id, quotation_number, customer_name, quotation_date, valid_until, status, total_amount)
  SELECT :T, :O, 'SQ-L' || g, 'Quote Buyer', ist_today() - 5, CASE g WHEN 1 THEN ist_today() - 1 WHEN 2 THEN ist_today() END, CASE g WHEN 4 THEN 'ACCEPTED' ELSE 'DRAFT' END::quotation_status, 100 * g
    FROM generate_series(1, 4) g;
SELECT t_txt('quotations: total, lapsed, value, still valid', (SELECT concat_ws(' ', j->>'total', j->'counts'->>'LAPSED', j->'counts'->>'DRAFT', j->'totals'->>'value', j->'totals'->>'waiting')
  FROM (SELECT rpt_sales_quotations(p_q => 'quote buyer') AS j) q), '4 1 3 1000.00 500.00');
SELECT t_txt('quotations: the lapsed one', (SELECT rpt_sales_quotations(p_show => 'LAPSED')->'rows'->0->>'quotation_number'), 'SQ-L1');
SELECT t_eq('quotations: one on each page', (SELECT count(DISTINCT x->>'id') FROM generate_series(1, 4) g, LATERAL jsonb_array_elements(rpt_sales_quotations(p_q => 'sq-l', p_page => g, p_size => 1)->'rows') x), 4);
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
SELECT t_eq('a stranger sees nothing', (rpt_sales_orders()->>'total')::int + (rpt_sales_quotations()->>'total')::int, 0);

-- ── 6. viewer ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('viewer cannot reserve', format('SELECT reserve_sales_order(%L)', :S3), 'permission');
SELECT t_fails('viewer cannot set a DD number', format('SELECT set_invoice_mfms_dd(%L, %L)', current_setting('t.i7'), 'DD-5555'), 'permission');

RESET ROLE;
SELECT t_txt('the DD number edit did not happen', (SELECT mfms_dd_number FROM sales_invoices WHERE invoice_number = 'SI-SO-F1'), 'DD-111111');
\echo 'e2e_sale_orders: ALL PASSED'
