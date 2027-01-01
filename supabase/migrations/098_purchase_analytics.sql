-- ============================================================
-- 098  Purchase analytics
--
-- 1. parties.supplier_kind: COMPANY (makes or imports the goods) or WHOLESALER (another wholesaler we buy from). Asked on the party
--    form of a supplier. NULL = not marked: a supplier with a wholesale fertilizer authorization then counts as a wholesaler.
--    It is only for reports, so marking it does not send an approved party back to "waiting for approval".
-- 2. rpt_purchase_analytics: POSTED purchase invoices by supplier or product and month: bills, quantity (also in tonnes), value before
--    and with GST. Freight, round-offs and debit notes are not in it (debit notes of the period are given apart).
--    Its value agrees with vw_gst_purchase_register (PURCHASE_INVOICE rows); checked in e2e_purchase_form.sql.
-- 3. post_purchase_return: everything on a bill can be sent back even when the bill was rounded down or is a reverse-charge bill
--    (the amount payable is then below the value of the goods with GST, and the debit note was refused).
-- ============================================================

DO $$
DECLARE d text := pg_get_functiondef('public.post_purchase_return(uuid)'::regprocedure); a text := '> inv.net_payable + 0.01 THEN'; n text;
BEGIN
  IF d LIKE '%GREATEST(inv.net_payable%' THEN RETURN; END IF;
  n := replace(d, a, '> GREATEST(inv.net_payable, inv.taxable_amount + inv.cgst_amount + inv.sgst_amount + inv.igst_amount) + 0.05 THEN');
  IF n = d THEN RAISE EXCEPTION 'post_purchase_return has changed'; END IF;
  EXECUTE n;
END $$;

ALTER TABLE parties ADD COLUMN IF NOT EXISTS supplier_kind text CHECK (supplier_kind IN ('COMPANY', 'WHOLESALER'));
COMMENT ON COLUMN parties.supplier_kind IS 'Supplier is a COMPANY or another WHOLESALER; NULL = not marked (reports only)';

DO $$
DECLARE d text := pg_get_functiondef('public.trg_party_approval()'::regprocedure); a text := '''website'', ''is_active'']'; n text;
BEGIN
  IF d LIKE '%supplier_kind%' THEN RETURN; END IF;
  n := replace(d, a, '''website'', ''is_active'', ''supplier_kind'']');
  IF n = d THEN RAISE EXCEPTION 'trg_party_approval has changed'; END IF;
  EXECUTE n;
END $$;

/** Quantity in tonnes, or NULL when the unit cannot be weighed (bottles, packets without a pack size in kg). */
CREATE OR REPLACE FUNCTION public._in_tonnes(p_qty numeric, p_uom text, p_pack numeric, p_pack_uom text) RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN upper(btrim(p_uom)) IN ('MT', 'TO', 'TONNE', 'TON') THEN p_qty
    WHEN upper(btrim(p_uom)) IN ('KG', 'KGS') THEN p_qty / 1000
    WHEN upper(btrim(p_uom)) IN ('QTL', 'QUINTAL') THEN p_qty / 10
    WHEN p_pack > 0 AND upper(btrim(p_pack_uom)) IN ('KG', 'KGS') THEN p_qty * p_pack / 1000
  END $$;
REVOKE ALL ON FUNCTION public._in_tonnes(numeric, text, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._in_tonnes(numeric, text, numeric, text) TO authenticated;

/** p_by SUPPLIER or PRODUCT; p_kind COMPANY / WHOLESALER / UNMARKED; p_supplier / p_product narrow it to one. */
CREATE OR REPLACE FUNCTION public.rpt_purchase_analytics(p_from date, p_to date, p_by text DEFAULT 'SUPPLIER', p_kind text DEFAULT NULL,
  p_category text DEFAULT NULL, p_supplier uuid DEFAULT NULL, p_product uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org, public.get_tenant_id() AS tenant),
  supp AS MATERIALIZED (
    SELECT p.id, p.name, p.code, COALESCE(p.supplier_kind, CASE WHEN p.fert_authorization::text IN ('WHOLESALER', 'WHOLESALE_RETAIL') THEN 'WHOLESALER' ELSE 'UNMARKED' END) AS kind
      FROM arg JOIN parties p ON p.tenant_id = arg.tenant),
  prod AS MATERIALIZED (
    SELECT p.id, p.name, p.product_code AS code, p.category::text AS category, p.unit_of_measure AS uom, p.pack_size, p.pack_uom
      FROM arg JOIN products p ON p.tenant_id = arg.tenant),
  item AS MATERIALIZED (
    SELECT i.id AS bill, to_char(i.invoice_date, 'YYYY-MM') AS month, s.id AS supplier, g.id AS product,
           CASE WHEN p_by = 'PRODUCT' THEN g.id ELSE s.id END AS key,
           l.received_qty + COALESCE(l.free_qty, 0) AS qty,
           _in_tonnes(l.received_qty + COALESCE(l.free_qty, 0), COALESCE(g.uom, l.unit_of_measure), g.pack_size, g.pack_uom) AS tonnes,
           l.taxable_amount AS value, l.taxable_amount + COALESCE(l.cgst_amount, 0) + COALESCE(l.sgst_amount, 0) + COALESCE(l.igst_amount, 0) AS gross
      FROM arg JOIN purchase_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.status = 'POSTED'
                                       AND i.invoice_date BETWEEN p_from AND p_to
      JOIN purchase_invoice_lines l ON l.invoice_id = i.id
      JOIN supp s ON s.id = i.supplier_id JOIN prod g ON g.id = l.product_id
     WHERE (p_kind IS NULL OR s.kind = p_kind) AND (p_category IS NULL OR g.category = p_category)
       AND (p_supplier IS NULL OR s.id = p_supplier) AND (p_product IS NULL OR g.id = p_product)),
  cell AS (
    SELECT key, month, count(DISTINCT bill) AS bills, sum(qty) AS qty, sum(tonnes) AS tonnes, sum(value) AS value, sum(gross) AS gross FROM item GROUP BY 1, 2),
  per_month AS (      -- one bill with two products is one bill here
    SELECT month, count(DISTINCT bill) AS bills, sum(tonnes) AS tonnes, sum(value) AS value, sum(gross) AS gross FROM item GROUP BY 1),
  rowset AS (
    SELECT c.key, sum(c.value) AS value, jsonb_object_agg(c.month, jsonb_build_object('bills', c.bills, 'qty', c.qty, 'tonnes', round(c.tonnes, 3), 'value', c.value, 'gross', c.gross)) AS months
      FROM cell c GROUP BY 1)
  SELECT jsonb_build_object(
    'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.key, 'name', COALESCE(g.name, s.name), 'code', COALESCE(g.code, s.code), 'kind', s.kind,
                               'category', g.category, 'unit', g.uom, 'months', r.months) ORDER BY r.value DESC, COALESCE(g.name, s.name), r.key)
                        FROM rowset r LEFT JOIN supp s ON p_by <> 'PRODUCT' AND s.id = r.key LEFT JOIN prod g ON p_by = 'PRODUCT' AND g.id = r.key), '[]'::jsonb),
    'totals', COALESCE((SELECT jsonb_object_agg(m.month, jsonb_build_object('bills', m.bills, 'tonnes', round(m.tonnes, 3), 'value', m.value, 'gross', m.gross)) FROM per_month m), '{}'::jsonb),
    'not_weighed', COALESCE((SELECT jsonb_agg(x.name ORDER BY x.name) FROM (SELECT DISTINCT g.name FROM item t JOIN prod g ON g.id = t.product WHERE t.tonnes IS NULL) x), '[]'::jsonb),
    'unmarked', (SELECT count(DISTINCT t.supplier) FROM item t JOIN supp s ON s.id = t.supplier WHERE s.kind = 'UNMARKED'),
    'drafts', (SELECT count(*) FROM arg JOIN purchase_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.status = 'DRAFT'
                AND i.is_active AND i.invoice_date BETWEEN p_from AND p_to),
    'debit_notes', (SELECT COALESCE(sum(d.taxable_amount), 0) FROM arg JOIN purchase_returns d ON d.tenant_id = arg.tenant AND d.organisation_id = arg.org
                AND d.status = 'POSTED' AND d.return_date BETWEEN p_from AND p_to))
$$;
REVOKE ALL ON FUNCTION public.rpt_purchase_analytics(date, date, text, text, text, uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_purchase_analytics(date, date, text, text, text, uuid, uuid) TO authenticated;
