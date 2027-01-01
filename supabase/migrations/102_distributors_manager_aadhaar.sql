-- ============================================================
-- Migration 102: two answers of the client (2027-01-01).
--   1. The MANAGER may see full Aadhaar / PAN numbers and identity copies, like CO-1 and DO-1: with a written purpose, and every look
--      is in the KYC access log (062, 064).
--   2. Sale to another distributor is authorised. parties.is_distributor marks a distributor of another area. It is always a wholesaler
--      for the licence check (057, 090): fertilizer goes out only on a valid, verified WHOLESALE licence. Changing the mark sends an
--      approved party back to approval unless an admin does it.
--   3. rpt_distributor_trade: what really went to and came from other distributors, per party and product.
--      rpt_sales_by_buyer_category shows distributors apart from wholesalers.
-- Needs 089, 090 and 098. Safe to run twice.
-- ============================================================

-- ─── 1. Manager ───────────────────────────────────────────────
DO $$
DECLARE d text := pg_get_functiondef('public._add_staff_roles(uuid)'::regprocedure);
  a text := '(''MANAGER'', ''farmer_kyc'', ''read,create,update''),'; n text := a || ' (''MANAGER'', ''farmer_kyc_sensitive'', ''read''),';
BEGIN
  IF position(n IN d) > 0 THEN RETURN; END IF;
  IF position(a IN d) = 0 THEN RAISE EXCEPTION '_add_staff_roles has changed'; END IF;
  EXECUTE replace(d, a, n);
END $$;
INSERT INTO role_permissions (role_id, permission_id)
SELECT r.id, p.id FROM roles r JOIN permissions p ON p.module = 'farmer_kyc_sensitive' AND p.action = 'read'
 WHERE r.name = 'MANAGER' AND r.is_system ON CONFLICT DO NOTHING;

-- ─── 2. Distributors ──────────────────────────────────────────
ALTER TABLE parties ADD COLUMN IF NOT EXISTS is_distributor boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN parties.is_distributor IS 'Distributor of another area we sell to; needs a wholesale licence for fertilizer';
ALTER TABLE parties DROP CONSTRAINT IF EXISTS parties_distributor_is_wholesaler;
ALTER TABLE parties ADD CONSTRAINT parties_distributor_is_wholesaler
  CHECK (NOT is_distributor OR COALESCE(fert_authorization::text IN ('WHOLESALER', 'WHOLESALE_RETAIL'), false));

CREATE OR REPLACE FUNCTION public.rpt_sales_by_buyer_category(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, buyer_category text, gst_registered boolean, under_override boolean,
              invoices bigint, buyers bigint, taxable numeric, total numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT si.organisation_id, CASE WHEN pa.is_distributor THEN 'DISTRIBUTOR' ELSE COALESCE(pa.fert_authorization::text, 'UNCLASSIFIED') END,
         NULLIF(btrim(COALESCE(si.customer_gstin, pa.gstin, '')), '') IS NOT NULL,
         EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id),
         count(*), count(DISTINCT si.customer_id), sum(si.taxable_amount), sum(si.net_receivable)
    FROM sales_invoices si LEFT JOIN parties pa ON pa.id = si.customer_id
   WHERE si.status = 'POSTED' AND si.invoice_date BETWEEN p_from AND p_to
   GROUP BY 1, 2, 3, 4
$$;

-- ─── 3. Report ────────────────────────────────────────────────
/** Parties: distributors, and suppliers marked as another wholesaler (098). Quantities are paid + free units; returned goods are taken
 *  off (credit / debit notes of the period), values are before GST. `waiting` = delivered on challan and not invoiced yet, today. */
CREATE OR REPLACE FUNCTION public.rpt_distributor_trade(p_from date, p_to date)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org, public.get_tenant_id() AS tenant),
  who AS MATERIALIZED (
    SELECT p.* FROM arg JOIN parties p ON p.tenant_id = arg.tenant AND (p.is_distributor OR p.supplier_kind = 'WHOLESALER')),
  moved AS (
    SELECT i.customer_id AS party, l.product_id AS product, l.qty + COALESCE(l.free_qty, 0) AS sold, l.taxable_amount AS sold_value,
           0::numeric AS bought, 0::numeric AS bought_value, 0::numeric AS waiting
      FROM arg JOIN sales_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.status::text = 'POSTED' AND i.invoice_date BETWEEN p_from AND p_to
      JOIN sales_invoice_lines l ON l.invoice_id = i.id
    UNION ALL
    SELECT COALESCE(c.customer_id, i.customer_id), l.product_id, CASE WHEN c.goods_returned THEN -l.return_qty ELSE 0 END, -l.taxable_amount, 0, 0, 0
      FROM arg JOIN credit_notes c ON c.tenant_id = arg.tenant AND c.organisation_id = arg.org AND c.status = 'POSTED' AND c.credit_note_date BETWEEN p_from AND p_to
      JOIN sales_invoices i ON i.id = c.original_invoice_id JOIN credit_note_lines l ON l.credit_note_id = c.id
    UNION ALL
    SELECT i.supplier_id, l.product_id, 0, 0, l.received_qty + COALESCE(l.free_qty, 0), l.taxable_amount, 0
      FROM arg JOIN purchase_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.status::text = 'POSTED' AND i.invoice_date BETWEEN p_from AND p_to
      JOIN purchase_invoice_lines l ON l.invoice_id = i.id
    UNION ALL
    SELECT d.supplier_id, l.product_id, 0, 0, CASE WHEN d.goods_returned THEN -l.return_qty ELSE 0 END, -l.taxable_amount, 0
      FROM arg JOIN purchase_returns d ON d.tenant_id = arg.tenant AND d.organisation_id = arg.org AND d.status = 'POSTED' AND d.return_date BETWEEN p_from AND p_to
      JOIN purchase_return_lines l ON l.return_id = d.id
    UNION ALL
    SELECT c.party_id, l.product_id, 0, 0, 0, 0, l.pending_qty
      FROM arg JOIN sale_challans c ON c.tenant_id = arg.tenant AND c.organisation_id = arg.org AND c.status = 'POSTED'
      JOIN vw_sale_challan_lines l ON l.challan_id = c.id WHERE l.pending_qty > 0),
  per AS (
    SELECT m.party, m.product, sum(m.sold) AS sold, sum(m.sold_value) AS sold_value, sum(m.bought) AS bought, sum(m.bought_value) AS bought_value, sum(m.waiting) AS waiting
      FROM moved m JOIN who w ON w.id = m.party GROUP BY 1, 2)
  SELECT jsonb_build_object(
    'rows', COALESCE((SELECT jsonb_agg(jsonb_build_object('party_id', x.party, 'product_id', x.product, 'product', g.name, 'code', g.product_code, 'category', g.category,
        'unit', g.unit_of_measure, 'sold', x.sold, 'sold_tonnes', round(_in_tonnes(x.sold, g.unit_of_measure, g.pack_size, g.pack_uom), 3), 'sold_value', x.sold_value,
        'bought', x.bought, 'bought_tonnes', round(_in_tonnes(x.bought, g.unit_of_measure, g.pack_size, g.pack_uom), 3), 'bought_value', x.bought_value, 'waiting', x.waiting)
        ORDER BY g.name, x.product) FROM per x JOIN products g ON g.id = x.product), '[]'::jsonb),
    'parties', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'name', COALESCE(w.display_name, w.name), 'gstin', w.gstin, 'district', w.district,
        'is_distributor', w.is_distributor, 'licence', l.licence_number, 'valid_to', l.valid_to, 'verified', l.verification_status = 'VERIFIED') ORDER BY COALESCE(w.display_name, w.name), w.id)
        FROM who w LEFT JOIN LATERAL (
          SELECT c.licence_number, c.valid_to, c.verification_status FROM licences c
           WHERE (c.party_id = w.id OR c.entity_id = w.id) AND c.is_active AND c.licence_type::text IN ('FERTILIZER_WHOLESALE', 'FERTILIZER')
             AND (c.loa_level IS NULL OR c.loa_level IN ('WHOLESALE', 'BOTH'))
           ORDER BY c.valid_to DESC NULLS LAST, c.id LIMIT 1) l ON true
       WHERE w.is_active OR w.id IN (SELECT party FROM per)), '[]'::jsonb))
$$;
REVOKE ALL ON FUNCTION public.rpt_distributor_trade(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_distributor_trade(date, date) TO authenticated;
