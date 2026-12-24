-- ============================================================
-- 073  GST document numbers: financial-year series, at most 16 characters, no duplicates
-- ------------------------------------------------------------
-- Problems fixed (generate_invoice_number / generate_cn_number from 024, generate_pr_number from 022):
--   * the "financial year" was the CALENDAR year: from 1 January the label jumped to the next year
--     (INV-2027-28-... for an invoice of FY 2026-27);
--   * INV-2026-27-00036 is 17 characters; GST rule 46(b) allows 16 (the GSTR-1 upload refuses longer numbers);
--   * the next number was COUNT(*)+1: two users saving at the same moment got the same number (and a deleted
--     draft made the next one collide); past 99999 lpad() cut the number down to 5 digits (duplicates again);
--   * debit notes (purchase returns) were numbered by calendar year (PR-2026-...).
--
-- New format  <PREFIX>/<FY>/<5 digits>  e.g. INV/26-27/00001, CM/26-27/00001, CN/26-27/00001, DN/26-27/00001
-- (at most 4 + 1 + 5 + 1 + 5 = 16 characters). The FY is that of the DOCUMENT DATE (April-March, as GST
-- defines it), so an invoice dated 31 March typed on 2 April still belongs to the old year's series.
-- Counters live in document_series and are taken with a row lock (UPDATE ... RETURNING), so they never repeat.
-- A new series continues after the documents already numbered in the same financial year (old or new
-- format), so the first INV/26-27 number follows the last INV-2026-27 one. Numbers already issued are untouched.
-- Internal documents (PO, PI, SO, SQ, FS, ...) keep their numbering.
-- ============================================================

-- ─── 1. financial year helpers (GST: April to March) ─────────
CREATE OR REPLACE FUNCTION public.fy_start(d date) RETURNS date
LANGUAGE sql IMMUTABLE AS $$
  SELECT make_date(CASE WHEN extract(month FROM d) >= 4 THEN extract(year FROM d)::int ELSE extract(year FROM d)::int - 1 END, 4, 1)
$$;
-- '26-27' for any date from 1 Apr 2026 to 31 Mar 2027
CREATE OR REPLACE FUNCTION public.fy_label(d date) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT to_char(extract(year FROM public.fy_start(d))::int % 100, 'FM00') || '-' ||
         to_char((extract(year FROM public.fy_start(d))::int + 1) % 100, 'FM00')
$$;

-- ─── 2. counters ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.document_series (
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id),
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  prefix          text NOT NULL CHECK (prefix ~ '^[A-Z]{2,4}$'),
  fy              text NOT NULL CHECK (fy ~ '^\d{2}-\d{2}$'),
  last_no         integer NOT NULL CHECK (last_no >= 0),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, organisation_id, prefix, fy)
);
ALTER TABLE public.document_series ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.document_series FROM anon, authenticated;
GRANT SELECT ON public.document_series TO authenticated;          -- read-only: only the numbering function writes
DROP POLICY IF EXISTS ds_tenant_read ON public.document_series;
CREATE POLICY ds_tenant_read ON public.document_series FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());
DROP TRIGGER IF EXISTS a_readonly_guard ON public.document_series;
CREATE TRIGGER a_readonly_guard BEFORE INSERT OR UPDATE OR DELETE ON public.document_series
  FOR EACH ROW EXECUTE FUNCTION public.trg_readonly_guard();

-- ─── 3. the numbering function (internal) ────────────────────
CREATE OR REPLACE FUNCTION public._next_doc_number(
  p_tenant uuid, p_org uuid, p_prefix text, p_date date,
  p_table text, p_num_col text, p_date_col text, p_old_prefix text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_date date := COALESCE(p_date, CURRENT_DATE);
  v_fy   text := public.fy_label(v_date);
  v_from date := public.fy_start(v_date);
  v_n    integer;
  v_seed integer;
BEGIN
  IF p_tenant IS NULL OR p_org IS NULL THEN RAISE EXCEPTION 'Document number: company not set'; END IF;
  IF p_prefix IS NULL OR p_prefix !~ '^[A-Z]{2,4}$' THEN RAISE EXCEPTION 'Document number: invalid prefix "%"', p_prefix; END IF;
  -- a signed-in user numbers documents of their own company only
  IF auth.uid() IS NOT NULL AND p_tenant IS DISTINCT FROM public.get_tenant_id() THEN
    RAISE EXCEPTION 'Document number: not your company';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM organisations WHERE id = p_org AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Document number: unknown organisation';
  END IF;

  UPDATE document_series SET last_no = last_no + 1, updated_at = now()
   WHERE tenant_id = p_tenant AND organisation_id = p_org AND prefix = p_prefix AND fy = v_fy
  RETURNING last_no INTO v_n;

  IF v_n IS NULL THEN
    -- first number of this series: carry on after the documents already numbered in this financial year
    EXECUTE format($q$
      SELECT COALESCE(max((substring(%1$I FROM '(\d{1,9})$'))::int), 0) FROM public.%2$I
       WHERE tenant_id = $1 AND organisation_id = $2
         AND (%1$I LIKE $3 OR (%1$I LIKE $4 AND %3$I >= $5 AND %3$I < ($5 + interval '1 year')::date))$q$,
      p_num_col, p_table, p_date_col)
      INTO v_seed USING p_tenant, p_org, p_prefix || '/' || v_fy || '/%', p_old_prefix || '-%', v_from;
    IF v_seed >= 99999 THEN v_seed := 0; END IF;   -- old numbers out of range: start the new series afresh
    INSERT INTO document_series(tenant_id, organisation_id, prefix, fy, last_no)
    VALUES (p_tenant, p_org, p_prefix, v_fy, v_seed + 1)
    ON CONFLICT (tenant_id, organisation_id, prefix, fy)
      DO UPDATE SET last_no = document_series.last_no + 1, updated_at = now()
    RETURNING last_no INTO v_n;
  END IF;

  IF v_n > 99999 THEN
    RAISE EXCEPTION 'The % series for FY % has reached 99999 documents; start another series', p_prefix, v_fy;
  END IF;
  RETURN p_prefix || '/' || v_fy || '/' || lpad(v_n::text, 5, '0');
END $$;
REVOKE ALL ON FUNCTION public._next_doc_number(uuid, uuid, text, date, text, text, text, text) FROM PUBLIC, anon, authenticated;

-- ─── 4. the public generators (signatures gain the document date) ──
DROP FUNCTION IF EXISTS public.generate_invoice_number(uuid, uuid, text);
CREATE OR REPLACE FUNCTION public.generate_invoice_number(
  p_tenant_id uuid, p_org_id uuid, p_prefix text DEFAULT 'INV', p_date date DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_prefix text := upper(btrim(COALESCE(p_prefix, 'INV')));
BEGIN
  IF v_prefix NOT IN ('INV', 'CM') THEN RAISE EXCEPTION 'Sales invoice series must be INV or CM, not %', v_prefix; END IF;
  RETURN public._next_doc_number(p_tenant_id, p_org_id, v_prefix, p_date, 'sales_invoices', 'invoice_number', 'invoice_date', v_prefix);
END $$;

DROP FUNCTION IF EXISTS public.generate_cn_number(uuid, uuid);
CREATE OR REPLACE FUNCTION public.generate_cn_number(p_tenant_id uuid, p_org_id uuid, p_date date DEFAULT NULL)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT public._next_doc_number(p_tenant_id, p_org_id, 'CN', p_date, 'credit_notes', 'credit_note_number', 'credit_note_date', 'CN')
$$;

-- debit notes we issue to suppliers (purchase returns): DN/<FY>/..., continuing after this year's PR-YYYY-... ones
DROP FUNCTION IF EXISTS public.generate_pr_number(uuid, uuid);
CREATE OR REPLACE FUNCTION public.generate_pr_number(p_tenant_id uuid, p_organisation_id uuid, p_date date DEFAULT NULL)
RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT public._next_doc_number(p_tenant_id, p_organisation_id, 'DN', p_date, 'purchase_returns', 'return_number', 'return_date', 'PR')
$$;

REVOKE ALL ON FUNCTION public.generate_invoice_number(uuid, uuid, text, date), public.generate_cn_number(uuid, uuid, date),
                       public.generate_pr_number(uuid, uuid, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.generate_invoice_number(uuid, uuid, text, date), public.generate_cn_number(uuid, uuid, date),
                          public.generate_pr_number(uuid, uuid, date) TO authenticated, service_role;
