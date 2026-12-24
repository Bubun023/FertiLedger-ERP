-- ============================================================
-- Migration 073: GST document numbers - financial-year series (April-March), <= 16 characters,
-- counters that never repeat, continuity with numbers already issued this year.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000d701'''
\set U   '''00000000-0000-0000-0000-00000000d702'''
\set O   '''00000000-0000-0000-0000-00000000d703'''
\set UV  '''00000000-0000-0000-0000-00000000d704'''
\set L   '''00000000-0000-0000-0000-00000000d705'''
\set T2  '''00000000-0000-0000-0000-00000000d711'''
\set O2  '''00000000-0000-0000-0000-00000000d713'''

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
GRANT EXECUTE ON FUNCTION public.t_txt(text,text,text), public.t_fails(text,text,text) TO authenticated;

-- ── financial year labels ──
SELECT t_txt('FY of 1 Apr 2026',  fy_label('2026-04-01'), '26-27');
SELECT t_txt('FY of 31 Dec 2026', fy_label('2026-12-31'), '26-27');
SELECT t_txt('FY of 1 Jan 2027',  fy_label('2027-01-01'), '26-27');
SELECT t_txt('FY of 31 Mar 2027', fy_label('2027-03-31'), '26-27');
SELECT t_txt('FY of 1 Apr 2027',  fy_label('2027-04-01'), '27-28');
SELECT t_txt('FY across a century', fy_label('2100-02-01'), '99-00');

-- ── setup: one company with invoices numbered the old way, and a second company ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'dn-1', 'Doc Numbers One'), (:T2, 'dn-2', 'Doc Numbers Two');
SELECT onboard_tenant(:T, 'Doc Numbers One');
SELECT onboard_tenant(:T2, 'Doc Numbers Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@dn.test'), (:UV, 'v@dn.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'DN Admin'), (:UV, :T, 'DN Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi DN Ltd'), (:O2, :T2, 'Other Co');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Godown', 'OWN');
-- old format: 36 invoices so far this year; a stray old-format number dated in the previous FY must not count for 26-27
INSERT INTO sales_invoices(tenant_id, organisation_id, invoice_number, invoice_date, from_location, customer_name, status) VALUES
  (:T, :O, 'INV-2026-27-00035', '2026-12-19', :L, 'A', 'DRAFT'),
  (:T, :O, 'INV-2026-27-00036', '2026-12-20', :L, 'B', 'DRAFT'),
  (:T, :O, 'INV-2026-27-00090', '2026-03-20', :L, 'C', 'DRAFT');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── tax invoices ──
SELECT t_txt('first new number continues after INV-2026-27-00036', generate_invoice_number(:T, :O, 'INV', '2026-12-25'), 'INV/26-27/00037');
SELECT t_txt('next number', generate_invoice_number(:T, :O, 'INV', '2026-12-26'), 'INV/26-27/00038');
SELECT t_txt('January stays in FY 26-27', generate_invoice_number(:T, :O, 'INV', '2027-01-05'), 'INV/26-27/00039');
SELECT t_txt('31 March stays in FY 26-27', generate_invoice_number(:T, :O, 'INV', '2027-03-31'), 'INV/26-27/00040');
SELECT t_txt('1 April starts FY 27-28 at 1', generate_invoice_number(:T, :O, 'INV', '2027-04-01'), 'INV/27-28/00001');
SELECT t_txt('a back-dated invoice joins its own year (continues after the old 00090)',
             generate_invoice_number(:T, :O, 'INV', '2026-03-31'), 'INV/25-26/00091');
SELECT t_txt('prefix is case-insensitive', generate_invoice_number(:T, :O, 'inv', '2026-12-27'), 'INV/26-27/00041');
SELECT t_txt('counter memos have their own series', generate_invoice_number(:T, :O, 'CM', '2026-12-27'), 'CM/26-27/00001');
SELECT t_txt('no date = today''s financial year',
             ((generate_invoice_number(:T, :O)) LIKE 'INV/' || fy_label(CURRENT_DATE) || '/%')::text, 'true');
SELECT t_txt('at most 16 characters', (length(generate_invoice_number(:T, :O, 'INV', '2026-12-28')) <= 16)::text, 'true');

-- ── credit notes and debit notes ──
SELECT t_txt('credit note', generate_cn_number(:T, :O, '2027-02-01'), 'CN/26-27/00001');
SELECT t_txt('credit note next', generate_cn_number(:T, :O, '2027-02-02'), 'CN/26-27/00002');
SELECT t_txt('debit note (purchase return)', generate_pr_number(:T, :O, '2027-02-01'), 'DN/26-27/00001');

-- ── guards ──
SELECT t_fails('unknown invoice series', $$SELECT generate_invoice_number('00000000-0000-0000-0000-00000000d701', '00000000-0000-0000-0000-00000000d703', 'XYZ')$$, 'must be INV or CM');
SELECT t_fails('another company''s numbers', $$SELECT generate_invoice_number('00000000-0000-0000-0000-00000000d711', '00000000-0000-0000-0000-00000000d713')$$, 'not your company');
SELECT t_fails('another company''s organisation', $$SELECT generate_invoice_number('00000000-0000-0000-0000-00000000d701', '00000000-0000-0000-0000-00000000d713')$$, 'unknown organisation');
SELECT t_fails('users cannot move a counter by hand', $$UPDATE document_series SET last_no = 1$$, 'permission denied');
SELECT t_fails('the internal function is not callable', $$SELECT _next_doc_number('00000000-0000-0000-0000-00000000d701', '00000000-0000-0000-0000-00000000d703', 'ZZ', NULL, 'sales_invoices', 'invoice_number', 'invoice_date', 'ZZ')$$, 'permission denied');
SELECT t_txt('users can read their counters', (SELECT count(*)::text FROM document_series), '6');

SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot take numbers', $$SELECT generate_invoice_number('00000000-0000-0000-0000-00000000d701', '00000000-0000-0000-0000-00000000d703')$$, 'read-only');

-- ── a full series stops instead of repeating ──
SELECT set_config('request.jwt.claim.sub', :U, false);
RESET ROLE;
UPDATE document_series SET last_no = 99999 WHERE tenant_id = :T AND prefix = 'CM';
SET ROLE authenticated;
SELECT t_fails('series full at 99999', $$SELECT generate_invoice_number('00000000-0000-0000-0000-00000000d701', '00000000-0000-0000-0000-00000000d703', 'CM', '2026-12-30')$$, 'reached 99999');
RESET ROLE;
SELECT t_txt('the full series was not moved', (SELECT last_no::text FROM document_series WHERE tenant_id = :T AND prefix = 'CM'), '99999');

\echo 'e2e_doc_numbers: ALL PASSED'
