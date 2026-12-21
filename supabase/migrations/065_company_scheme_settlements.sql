-- ============================================================
-- 065: Settlements - company scheme claims (rebates, scheme discounts, turnover incentives, freight claims)
--
-- The fertilizer company (a supplier) runs schemes that pay the dealer back: a rebate per bag, a % of purchase
-- value, a fixed incentive, a freight subsidy. This module tracks each one from entitlement to money received.
--
--   company_schemes           the scheme: supplier, type, basis (PER_UNIT / PERCENT_OF_VALUE / FIXED), rate,
--                             period, last claim date, optional product list (empty = all products of the supplier)
--   scheme_claims             a claim for a period: entitlement worked out from POSTED purchase invoices of that
--                             supplier (less POSTED purchase returns), the amount claimed, the company's reference
--                             DRAFT -> SUBMITTED -> ACCEPTED -> PARTLY_SETTLED -> SETTLED / CLOSED (balance written off)
--                             or REJECTED / CANCELLED
--   scheme_settlements        how the company paid: CREDIT_NOTE (financial credit note, no GST), GST_CREDIT_NOTE
--                             (credit note with GST: the input tax credit is reversed) or BANK_RECEIPT
--
-- Accounting ("post money, register the rest"): nothing is booked while a claim is only a claim.
--   accept   DR 1045 Scheme & Incentive Receivable (party = supplier) / CR 3025 Scheme & Incentive Income
--   CREDIT_NOTE      DR 2001 Creditors (supplier) / CR 1045
--   GST_CREDIT_NOTE  DR 2001 (value + GST) / CR 1045 (value) / CR 4040-4042 Input credit (GST reversed)
--   BANK_RECEIPT     DR bank or cash account / CR 1045
--   write-off (admin)  DR 3025 / CR 1045
-- Invariant (tested): GL 1045 == sum of accepted - settled - written off over all claims.
-- All tables are read-only to users; every change goes through the functions below.
-- ============================================================

-- ── 1. System accounts ────────────────────────────────────────
INSERT INTO chart_of_accounts (tenant_id, organisation_id, account_code, account_name, account_type, account_group,
                               is_control_account, opening_balance, opening_balance_type, is_system)
SELECT d.tenant_id, d.organisation_id, '1045', 'Scheme & Incentive Receivable', 'ASSET', 'Current Assets', false, 0, 'DR', true
  FROM chart_of_accounts d
 WHERE d.account_code = '1010'
   AND NOT EXISTS (SELECT 1 FROM chart_of_accounts x WHERE x.tenant_id = d.tenant_id AND x.account_code = '1045');

INSERT INTO chart_of_accounts (tenant_id, organisation_id, account_code, account_name, account_type, account_group,
                               is_control_account, opening_balance, opening_balance_type, is_system)
SELECT d.tenant_id, d.organisation_id, '3025', 'Scheme & Incentive Income', 'INCOME', 'Indirect Income', false, 0, 'CR', true
  FROM chart_of_accounts d
 WHERE d.account_code = '1010'
   AND NOT EXISTS (SELECT 1 FROM chart_of_accounts x WHERE x.tenant_id = d.tenant_id AND x.account_code = '3025');

-- ── 2. Tables ─────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS company_schemes (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid NOT NULL REFERENCES organisations(id),
  supplier_id     uuid NOT NULL REFERENCES parties(id),
  scheme_code     text NOT NULL CHECK (length(btrim(scheme_code)) > 0),
  name            text NOT NULL CHECK (length(btrim(name)) > 0),
  scheme_type     text NOT NULL CHECK (scheme_type IN ('REBATE', 'SCHEME_DISCOUNT', 'TURNOVER_INCENTIVE', 'FREIGHT', 'OTHER')),
  basis           text NOT NULL CHECK (basis IN ('PER_UNIT', 'PERCENT_OF_VALUE', 'FIXED')),
  rate            numeric(12,4) NOT NULL DEFAULT 0 CHECK (rate >= 0),
  fixed_amount    numeric(15,2) NOT NULL DEFAULT 0 CHECK (fixed_amount >= 0),
  period_from     date NOT NULL,
  period_to       date NOT NULL CHECK (period_to >= period_from),
  claim_by        date,
  notes           text,
  status          text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'CLOSED')),
  created_by      uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_by      uuid REFERENCES auth.users(id),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT company_schemes_code_unique UNIQUE (tenant_id, organisation_id, scheme_code)
);
CREATE INDEX IF NOT EXISTS idx_company_schemes_supplier ON company_schemes(supplier_id);

CREATE TABLE IF NOT EXISTS company_scheme_products (
  scheme_id   uuid NOT NULL REFERENCES company_schemes(id) ON DELETE CASCADE,
  tenant_id   uuid NOT NULL REFERENCES tenants(id),
  product_id  uuid NOT NULL REFERENCES products(id),
  PRIMARY KEY (scheme_id, product_id)
);

CREATE SEQUENCE IF NOT EXISTS scheme_claim_seq;

CREATE TABLE IF NOT EXISTS scheme_claims (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           uuid NOT NULL REFERENCES tenants(id),
  organisation_id     uuid NOT NULL REFERENCES organisations(id),
  scheme_id           uuid NOT NULL REFERENCES company_schemes(id),
  supplier_id         uuid NOT NULL REFERENCES parties(id),
  claim_no            text NOT NULL,
  claim_date          date NOT NULL,
  period_from         date NOT NULL,
  period_to           date NOT NULL CHECK (period_to >= period_from),
  basis_qty           numeric(15,3) NOT NULL DEFAULT 0,
  basis_value         numeric(15,2) NOT NULL DEFAULT 0,
  invoice_count       integer NOT NULL DEFAULT 0,
  computed_amount     numeric(15,2) NOT NULL DEFAULT 0,
  claimed_amount      numeric(15,2) NOT NULL CHECK (claimed_amount > 0),
  remarks             text,
  status              text NOT NULL DEFAULT 'DRAFT'
                      CHECK (status IN ('DRAFT', 'SUBMITTED', 'ACCEPTED', 'PARTLY_SETTLED', 'SETTLED', 'CLOSED', 'REJECTED', 'CANCELLED')),
  submitted_at        timestamptz,
  submitted_by        uuid REFERENCES auth.users(id),
  company_ref         text,
  accepted_amount     numeric(15,2) NOT NULL DEFAULT 0,
  accepted_date       date,
  accepted_by         uuid REFERENCES auth.users(id),
  accept_jv_id        uuid REFERENCES journal_vouchers(id),
  settled_amount      numeric(15,2) NOT NULL DEFAULT 0,
  written_off_amount  numeric(15,2) NOT NULL DEFAULT 0,
  write_off_jv_id     uuid REFERENCES journal_vouchers(id),
  write_off_reason    text,
  rejection_reason    text,
  created_by          uuid REFERENCES auth.users(id),
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT scheme_claims_no_unique UNIQUE (tenant_id, claim_no),
  CONSTRAINT scheme_claims_balance CHECK (settled_amount + written_off_amount <= accepted_amount)
);
CREATE INDEX IF NOT EXISTS idx_scheme_claims_scheme ON scheme_claims(scheme_id, period_from, period_to);
CREATE INDEX IF NOT EXISTS idx_scheme_claims_supplier ON scheme_claims(supplier_id);

CREATE TABLE IF NOT EXISTS scheme_settlements (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES tenants(id),
  organisation_id   uuid NOT NULL REFERENCES organisations(id),
  claim_id          uuid NOT NULL REFERENCES scheme_claims(id),
  mode              text NOT NULL CHECK (mode IN ('CREDIT_NOTE', 'GST_CREDIT_NOTE', 'BANK_RECEIPT')),
  settlement_date   date NOT NULL,
  amount            numeric(15,2) NOT NULL CHECK (amount > 0),
  cgst_amount       numeric(15,2) NOT NULL DEFAULT 0,
  sgst_amount       numeric(15,2) NOT NULL DEFAULT 0,
  igst_amount       numeric(15,2) NOT NULL DEFAULT 0,
  document_ref      text,
  bank_account_id   uuid REFERENCES chart_of_accounts(id),
  journal_voucher_id uuid REFERENCES journal_vouchers(id),
  created_by        uuid REFERENCES auth.users(id),
  created_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_scheme_settlements_claim ON scheme_settlements(claim_id);

ALTER TABLE company_schemes          ENABLE ROW LEVEL SECURITY;
ALTER TABLE company_scheme_products  ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheme_claims            ENABLE ROW LEVEL SECURITY;
ALTER TABLE scheme_settlements       ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cs_select  ON company_schemes;
DROP POLICY IF EXISTS csp_select ON company_scheme_products;
DROP POLICY IF EXISTS scl_select ON scheme_claims;
DROP POLICY IF EXISTS sst_select ON scheme_settlements;
CREATE POLICY cs_select  ON company_schemes         FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY csp_select ON company_scheme_products FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY scl_select ON scheme_claims           FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY sst_select ON scheme_settlements      FOR SELECT USING (tenant_id = public.get_tenant_id());
REVOKE ALL ON company_schemes, company_scheme_products, scheme_claims, scheme_settlements FROM anon, authenticated;
GRANT SELECT ON company_schemes, company_scheme_products, scheme_claims, scheme_settlements TO authenticated;

-- outstanding per claim (security invoker: RLS applies)
CREATE OR REPLACE VIEW vw_scheme_claim_register WITH (security_invoker = true) AS
SELECT c.id, c.organisation_id, c.claim_no, c.claim_date, c.period_from, c.period_to, c.status,
       c.scheme_id, s.scheme_code, s.name AS scheme_name, s.scheme_type, s.basis, s.claim_by,
       c.supplier_id, p.name AS supplier_name,
       c.basis_qty, c.basis_value, c.invoice_count, c.computed_amount, c.claimed_amount, c.company_ref,
       c.accepted_amount, c.accepted_date, c.settled_amount, c.written_off_amount,
       (c.accepted_amount - c.settled_amount - c.written_off_amount)::numeric(15,2) AS outstanding_amount,
       (c.claimed_amount - c.accepted_amount)::numeric(15,2) AS short_accepted,
       CASE WHEN c.status = 'SUBMITTED' THEN (CURRENT_DATE - c.submitted_at::date) END AS days_pending,
       c.remarks, c.rejection_reason, c.write_off_reason
  FROM scheme_claims c
  JOIN company_schemes s ON s.id = c.scheme_id
  JOIN parties p ON p.id = c.supplier_id;
GRANT SELECT ON vw_scheme_claim_register TO authenticated;

-- ── 3. Schemes ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.save_company_scheme(
  p_id uuid, p_supplier_id uuid, p_scheme_code text, p_name text, p_scheme_type text, p_basis text,
  p_rate numeric, p_fixed_amount numeric, p_period_from date, p_period_to date, p_claim_by date,
  p_notes text, p_product_ids uuid[]
) RETURNS company_schemes
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  v_org    uuid;
  s        company_schemes%ROWTYPE;
  v_bad    int;
BEGIN
  PERFORM public.require_permission('accounting', 'create');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT organisation_id INTO v_org FROM parties WHERE id = p_supplier_id AND tenant_id = v_tenant;
  IF v_org IS NULL THEN RAISE EXCEPTION 'Supplier not found'; END IF;
  IF p_basis NOT IN ('PER_UNIT', 'PERCENT_OF_VALUE', 'FIXED') THEN RAISE EXCEPTION 'Unknown basis %', p_basis; END IF;
  IF p_basis = 'FIXED' AND COALESCE(p_fixed_amount, 0) <= 0 THEN RAISE EXCEPTION 'A fixed scheme needs the fixed amount'; END IF;
  IF p_basis <> 'FIXED' AND COALESCE(p_rate, 0) <= 0 THEN RAISE EXCEPTION 'Enter the scheme rate'; END IF;
  IF p_basis = 'PERCENT_OF_VALUE' AND p_rate > 100 THEN RAISE EXCEPTION 'A percentage rate cannot exceed 100'; END IF;
  IF p_period_from IS NULL OR p_period_to IS NULL OR p_period_to < p_period_from THEN
    RAISE EXCEPTION 'Enter a valid scheme period';
  END IF;
  IF p_claim_by IS NOT NULL AND p_claim_by < p_period_to THEN RAISE EXCEPTION 'The last claim date cannot be before the scheme ends'; END IF;
  SELECT count(*) INTO v_bad FROM unnest(COALESCE(p_product_ids, '{}')) pid
   WHERE NOT EXISTS (SELECT 1 FROM products WHERE id = pid AND tenant_id = v_tenant);
  IF v_bad > 0 THEN RAISE EXCEPTION 'Unknown product in the scheme product list'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO company_schemes (tenant_id, organisation_id, supplier_id, scheme_code, name, scheme_type, basis, rate, fixed_amount,
                                 period_from, period_to, claim_by, notes, created_by, updated_by)
    VALUES (v_tenant, v_org, p_supplier_id, upper(btrim(p_scheme_code)), btrim(p_name), p_scheme_type, p_basis,
            CASE WHEN p_basis = 'FIXED' THEN 0 ELSE p_rate END, CASE WHEN p_basis = 'FIXED' THEN p_fixed_amount ELSE 0 END,
            p_period_from, p_period_to, p_claim_by, NULLIF(btrim(p_notes), ''), auth.uid(), auth.uid())
    RETURNING * INTO s;
  ELSE
    SELECT * INTO s FROM company_schemes WHERE id = p_id AND tenant_id = v_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Scheme not found'; END IF;
    IF EXISTS (SELECT 1 FROM scheme_claims WHERE scheme_id = p_id AND status NOT IN ('DRAFT', 'CANCELLED'))
       AND (s.supplier_id <> p_supplier_id OR s.basis <> p_basis OR s.rate <> CASE WHEN p_basis = 'FIXED' THEN 0 ELSE p_rate END
            OR s.fixed_amount <> CASE WHEN p_basis = 'FIXED' THEN p_fixed_amount ELSE 0 END
            OR s.period_from <> p_period_from OR s.period_to <> p_period_to) THEN
      RAISE EXCEPTION 'Claims have been submitted under this scheme: supplier, basis, rate and period can no longer change';
    END IF;
    UPDATE company_schemes SET supplier_id = p_supplier_id, organisation_id = v_org, scheme_code = upper(btrim(p_scheme_code)),
           name = btrim(p_name), scheme_type = p_scheme_type, basis = p_basis,
           rate = CASE WHEN p_basis = 'FIXED' THEN 0 ELSE p_rate END,
           fixed_amount = CASE WHEN p_basis = 'FIXED' THEN p_fixed_amount ELSE 0 END,
           period_from = p_period_from, period_to = p_period_to, claim_by = p_claim_by, notes = NULLIF(btrim(p_notes), ''),
           updated_by = auth.uid(), updated_at = now()
     WHERE id = p_id RETURNING * INTO s;
    DELETE FROM company_scheme_products WHERE scheme_id = p_id;
  END IF;
  INSERT INTO company_scheme_products (scheme_id, tenant_id, product_id)
  SELECT DISTINCT s.id, v_tenant, pid FROM unnest(COALESCE(p_product_ids, '{}')) pid;
  RETURN s;
END $$;

CREATE OR REPLACE FUNCTION public.set_company_scheme_status(p_id uuid, p_status text)
RETURNS company_schemes LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s company_schemes%ROWTYPE;
BEGIN
  IF NOT public.has_permission('accounting', 'create') THEN RAISE EXCEPTION 'You do not have permission to change schemes'; END IF;
  IF p_status NOT IN ('ACTIVE', 'CLOSED') THEN RAISE EXCEPTION 'Status must be ACTIVE or CLOSED'; END IF;
  UPDATE company_schemes SET status = p_status, updated_by = auth.uid(), updated_at = now()
   WHERE id = p_id AND tenant_id = public.get_tenant_id() RETURNING * INTO s;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  RETURN s;
END $$;

-- ── 4. Entitlement ────────────────────────────────────────────
-- Purchases of the scheme products from the scheme supplier, POSTED, invoice date inside both the claim period and
-- the scheme period, less POSTED purchase returns dated in the same window. Free units do not count.
CREATE OR REPLACE FUNCTION public.calc_scheme_entitlement(p_scheme_id uuid, p_from date, p_to date)
RETURNS TABLE(basis_qty numeric, basis_value numeric, invoice_count integer, computed_amount numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  s        company_schemes%ROWTYPE;
  v_from   date;
  v_to     date;
  v_all    boolean;
BEGIN
  SELECT * INTO s FROM company_schemes WHERE id = p_scheme_id AND tenant_id = v_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  v_from := GREATEST(p_from, s.period_from);
  v_to   := LEAST(p_to, s.period_to);
  v_all  := NOT EXISTS (SELECT 1 FROM company_scheme_products WHERE scheme_id = s.id);

  SELECT COALESCE(SUM(l.received_qty), 0), COALESCE(SUM(l.taxable_amount), 0), COUNT(DISTINCT pi.id)::int
    INTO basis_qty, basis_value, invoice_count
    FROM purchase_invoices pi
    JOIN purchase_invoice_lines l ON l.invoice_id = pi.id
   WHERE pi.tenant_id = v_tenant AND pi.status = 'POSTED' AND pi.supplier_id = s.supplier_id
     AND pi.invoice_date BETWEEN v_from AND v_to
     AND (v_all OR l.product_id IN (SELECT product_id FROM company_scheme_products WHERE scheme_id = s.id));

  SELECT basis_qty - COALESCE(SUM(rl.return_qty), 0), basis_value - COALESCE(SUM(rl.taxable_amount), 0)
    INTO basis_qty, basis_value
    FROM purchase_returns r
    JOIN purchase_return_lines rl ON rl.return_id = r.id
   WHERE r.tenant_id = v_tenant AND r.status = 'POSTED' AND r.supplier_id = s.supplier_id
     AND r.return_date BETWEEN v_from AND v_to
     AND (v_all OR rl.product_id IN (SELECT product_id FROM company_scheme_products WHERE scheme_id = s.id));

  basis_qty   := GREATEST(basis_qty, 0);
  basis_value := GREATEST(basis_value, 0);
  computed_amount := round(CASE s.basis
                       WHEN 'PER_UNIT' THEN basis_qty * s.rate
                       WHEN 'PERCENT_OF_VALUE' THEN basis_value * s.rate / 100
                       ELSE s.fixed_amount END, 2);
  RETURN NEXT;
END $$;

-- ── 5. Claims ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.create_scheme_claim(
  p_scheme_id uuid, p_period_from date, p_period_to date, p_claim_date date,
  p_claimed_amount numeric DEFAULT NULL, p_remarks text DEFAULT NULL
) RETURNS scheme_claims
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  s        company_schemes%ROWTYPE;
  e        record;
  v_amt    numeric(15,2);
  c        scheme_claims%ROWTYPE;
BEGIN
  PERFORM public.require_permission('accounting', 'create');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT * INTO s FROM company_schemes WHERE id = p_scheme_id AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scheme not found'; END IF;
  IF s.status <> 'ACTIVE' THEN RAISE EXCEPTION 'Scheme % is closed', s.scheme_code; END IF;
  IF p_period_from IS NULL OR p_period_to IS NULL OR p_period_to < p_period_from THEN RAISE EXCEPTION 'Enter a valid claim period'; END IF;
  IF p_period_from < s.period_from OR p_period_to > s.period_to THEN
    RAISE EXCEPTION 'The claim period must lie inside the scheme period (% to %)', s.period_from, s.period_to;
  END IF;
  IF p_claim_date IS NULL OR p_claim_date > CURRENT_DATE THEN RAISE EXCEPTION 'Claim date cannot be in the future'; END IF;
  IF EXISTS (SELECT 1 FROM scheme_claims WHERE scheme_id = s.id AND status NOT IN ('REJECTED', 'CANCELLED')
                AND period_from <= p_period_to AND period_to >= p_period_from) THEN
    RAISE EXCEPTION 'Another claim under this scheme already covers part of that period';
  END IF;

  SELECT * INTO e FROM public.calc_scheme_entitlement(s.id, p_period_from, p_period_to);
  v_amt := COALESCE(p_claimed_amount, e.computed_amount);
  IF v_amt IS NULL OR v_amt <= 0 THEN RAISE EXCEPTION 'Nothing to claim: no qualifying purchases in the period'; END IF;
  IF round(v_amt, 2) <> v_amt THEN RAISE EXCEPTION 'Amount cannot have more than 2 decimals'; END IF;
  IF v_amt <> e.computed_amount AND length(btrim(COALESCE(p_remarks, ''))) < 5 THEN
    RAISE EXCEPTION 'The claimed amount differs from the computed entitlement (%): give a remark', e.computed_amount;
  END IF;

  INSERT INTO scheme_claims (tenant_id, organisation_id, scheme_id, supplier_id, claim_no, claim_date, period_from, period_to,
                             basis_qty, basis_value, invoice_count, computed_amount, claimed_amount, remarks, created_by)
  VALUES (v_tenant, s.organisation_id, s.id, s.supplier_id, 'SCL-' || lpad(nextval('scheme_claim_seq')::text, 5, '0'),
          p_claim_date, p_period_from, p_period_to, e.basis_qty, e.basis_value, e.invoice_count, e.computed_amount, v_amt,
          NULLIF(btrim(p_remarks), ''), auth.uid())
  RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public._scheme_claim_for_update(p_claim_id uuid)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c scheme_claims%ROWTYPE;
BEGIN
  SELECT * INTO c FROM scheme_claims WHERE id = p_claim_id AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Scheme claim not found'; END IF;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public.submit_scheme_claim(p_claim_id uuid, p_company_ref text DEFAULT NULL)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c scheme_claims%ROWTYPE;
BEGIN
  PERFORM public.require_permission('accounting', 'create');
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status <> 'DRAFT' THEN RAISE EXCEPTION 'Only a draft claim can be submitted (status: %)', c.status; END IF;
  UPDATE scheme_claims SET status = 'SUBMITTED', submitted_at = now(), submitted_by = auth.uid(),
         company_ref = COALESCE(NULLIF(btrim(p_company_ref), ''), company_ref), updated_at = now()
   WHERE id = c.id RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public.cancel_scheme_claim(p_claim_id uuid)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c scheme_claims%ROWTYPE;
BEGIN
  IF NOT public.has_permission('accounting', 'create') THEN RAISE EXCEPTION 'You do not have permission to cancel scheme claims'; END IF;
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status <> 'DRAFT' THEN RAISE EXCEPTION 'Only a draft claim can be cancelled; a submitted claim is rejected instead'; END IF;
  UPDATE scheme_claims SET status = 'CANCELLED', updated_at = now() WHERE id = c.id RETURNING * INTO c;
  RETURN c;
END $$;

-- the company accepts (all or part of) the claim: income is booked now
CREATE OR REPLACE FUNCTION public.accept_scheme_claim(p_claim_id uuid, p_accepted_amount numeric, p_date date, p_company_ref text)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c    scheme_claims%ROWTYPE;
  v_jv uuid;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status <> 'SUBMITTED' THEN RAISE EXCEPTION 'Only a submitted claim can be accepted (status: %)', c.status; END IF;
  IF p_accepted_amount IS NULL OR p_accepted_amount <= 0 THEN RAISE EXCEPTION 'Accepted amount must be positive'; END IF;
  IF round(p_accepted_amount, 2) <> p_accepted_amount THEN RAISE EXCEPTION 'Amount cannot have more than 2 decimals'; END IF;
  IF p_accepted_amount > c.claimed_amount THEN
    RAISE EXCEPTION 'Accepted amount (%) cannot exceed the amount claimed (%)', p_accepted_amount, c.claimed_amount;
  END IF;
  IF p_date IS NULL OR p_date > CURRENT_DATE OR p_date < c.claim_date THEN
    RAISE EXCEPTION 'Acceptance date must be between the claim date and today';
  END IF;
  IF length(btrim(COALESCE(p_company_ref, c.company_ref, ''))) = 0 THEN
    RAISE EXCEPTION 'Enter the company''s acceptance reference (letter / statement no.)';
  END IF;

  v_jv := public._create_posted_jv(c.tenant_id, c.organisation_id, NULL, p_date, 'JOURNAL', 'SCHEME_CLAIM', c.id,
            'Scheme claim accepted - ' || c.claim_no || ' (' || COALESCE(NULLIF(btrim(p_company_ref), ''), c.company_ref) || ')',
            jsonb_build_array(jsonb_build_object('code', '1045', 'debit', p_accepted_amount, 'party', c.supplier_id),
                              jsonb_build_object('code', '3025', 'credit', p_accepted_amount)));
  UPDATE scheme_claims SET status = 'ACCEPTED', accepted_amount = p_accepted_amount, accepted_date = p_date,
         accepted_by = auth.uid(), accept_jv_id = v_jv,
         company_ref = COALESCE(NULLIF(btrim(p_company_ref), ''), company_ref), updated_at = now()
   WHERE id = c.id RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public.reject_scheme_claim(p_claim_id uuid, p_reason text)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c scheme_claims%ROWTYPE;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status <> 'SUBMITTED' THEN RAISE EXCEPTION 'Only a submitted claim can be rejected (status: %)', c.status; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give the reason the company rejected the claim'; END IF;
  UPDATE scheme_claims SET status = 'REJECTED', rejection_reason = btrim(p_reason), updated_at = now()
   WHERE id = c.id RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public._scheme_claim_status(c scheme_claims)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN c.settled_amount + c.written_off_amount < c.accepted_amount THEN
                CASE WHEN c.settled_amount + c.written_off_amount > 0 THEN 'PARTLY_SETTLED' ELSE 'ACCEPTED' END
              WHEN c.written_off_amount > 0 THEN 'CLOSED'
              ELSE 'SETTLED' END
$$;

-- ── 6. Settlement ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.record_scheme_settlement(
  p_claim_id uuid, p_mode text, p_date date, p_amount numeric,
  p_cgst numeric DEFAULT 0, p_sgst numeric DEFAULT 0, p_igst numeric DEFAULT 0,
  p_document_ref text DEFAULT NULL, p_account_id uuid DEFAULT NULL
) RETURNS scheme_settlements
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c       scheme_claims%ROWTYPE;
  st      scheme_settlements%ROWTYPE;
  v_cg    numeric(15,2) := COALESCE(p_cgst, 0);
  v_sg    numeric(15,2) := COALESCE(p_sgst, 0);
  v_ig    numeric(15,2) := COALESCE(p_igst, 0);
  v_open  numeric(15,2);
  v_code  text;
  v_acct  uuid;
  v_ref   text := NULLIF(btrim(p_document_ref), '');
  v_lines jsonb;
  v_jv    uuid;
  v_label text;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status NOT IN ('ACCEPTED', 'PARTLY_SETTLED') THEN
    RAISE EXCEPTION 'Settlements can only be recorded against an accepted claim (status: %)', c.status;
  END IF;
  IF p_mode NOT IN ('CREDIT_NOTE', 'GST_CREDIT_NOTE', 'BANK_RECEIPT') THEN RAISE EXCEPTION 'Unknown settlement mode %', p_mode; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Amount must be positive'; END IF;
  IF round(p_amount, 2) <> p_amount OR round(v_cg, 2) <> v_cg OR round(v_sg, 2) <> v_sg OR round(v_ig, 2) <> v_ig THEN
    RAISE EXCEPTION 'Amounts cannot have more than 2 decimals';
  END IF;
  v_open := c.accepted_amount - c.settled_amount - c.written_off_amount;
  IF p_amount > v_open THEN
    RAISE EXCEPTION 'Settlement (%) exceeds the amount still due on this claim (%)', p_amount, v_open;
  END IF;
  IF p_date IS NULL OR p_date > CURRENT_DATE OR p_date < c.accepted_date THEN
    RAISE EXCEPTION 'Settlement date must be between the acceptance date and today';
  END IF;

  IF p_mode = 'GST_CREDIT_NOTE' THEN
    IF v_cg < 0 OR v_sg < 0 OR v_ig < 0 OR v_cg + v_sg + v_ig = 0 THEN RAISE EXCEPTION 'A GST credit note needs its GST amounts'; END IF;
    IF v_ig > 0 AND (v_cg > 0 OR v_sg > 0) THEN RAISE EXCEPTION 'Enter either IGST or CGST + SGST, not both'; END IF;
    IF v_ig = 0 AND v_cg <> v_sg THEN RAISE EXCEPTION 'CGST and SGST must be equal'; END IF;
  ELSIF v_cg <> 0 OR v_sg <> 0 OR v_ig <> 0 THEN
    RAISE EXCEPTION 'GST can only be entered on a GST credit note';
  END IF;

  IF p_mode IN ('CREDIT_NOTE', 'GST_CREDIT_NOTE') THEN
    IF v_ref IS NULL THEN RAISE EXCEPTION 'Enter the company''s credit note number'; END IF;
    IF EXISTS (SELECT 1 FROM scheme_settlements ss JOIN scheme_claims x ON x.id = ss.claim_id
                WHERE ss.tenant_id = c.tenant_id AND x.supplier_id = c.supplier_id AND ss.mode <> 'BANK_RECEIPT'
                  AND upper(ss.document_ref) = upper(v_ref)) THEN
      RAISE EXCEPTION 'Credit note % from this supplier is already recorded', v_ref;
    END IF;
    v_label := CASE p_mode WHEN 'CREDIT_NOTE' THEN 'Credit note ' ELSE 'GST credit note ' END || v_ref;
    v_lines := jsonb_build_array(
      jsonb_build_object('code', '2001', 'debit', p_amount + v_cg + v_sg + v_ig, 'party', c.supplier_id),
      jsonb_build_object('code', '1045', 'credit', p_amount, 'party', c.supplier_id),
      jsonb_build_object('code', '4040', 'credit', v_cg),
      jsonb_build_object('code', '4041', 'credit', v_sg),
      jsonb_build_object('code', '4042', 'credit', v_ig));
  ELSE
    v_acct := COALESCE(p_account_id, public._sys_account(c.tenant_id, '1002'));
    SELECT account_code INTO v_code FROM chart_of_accounts
     WHERE id = v_acct AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id
       AND account_type = 'ASSET' AND is_active
       AND account_code NOT IN ('1010', '1020', '1030', '1040', '1045', '4040', '4041', '4042');
    IF v_code IS NULL THEN RAISE EXCEPTION 'Choose an active bank or cash account'; END IF;
    v_label := 'Received' || COALESCE(' (' || v_ref || ')', '');
    v_lines := jsonb_build_array(
      jsonb_build_object('code', v_code, 'debit', p_amount),
      jsonb_build_object('code', '1045', 'credit', p_amount, 'party', c.supplier_id));
  END IF;

  v_jv := public._create_posted_jv(c.tenant_id, c.organisation_id, NULL, p_date,
            CASE WHEN p_mode = 'BANK_RECEIPT' THEN 'RECEIPT' ELSE 'JOURNAL' END::voucher_type_enum,
            'SCHEME_CLAIM', c.id, 'Scheme settlement ' || c.claim_no || ' - ' || v_label, v_lines);

  INSERT INTO scheme_settlements (tenant_id, organisation_id, claim_id, mode, settlement_date, amount, cgst_amount, sgst_amount,
                                  igst_amount, document_ref, bank_account_id, journal_voucher_id, created_by)
  VALUES (c.tenant_id, c.organisation_id, c.id, p_mode, p_date, p_amount, v_cg, v_sg, v_ig, v_ref, v_acct, v_jv, auth.uid())
  RETURNING * INTO st;

  UPDATE scheme_claims SET settled_amount = settled_amount + p_amount, updated_at = now() WHERE id = c.id RETURNING * INTO c;
  UPDATE scheme_claims SET status = public._scheme_claim_status(c) WHERE id = c.id;
  RETURN st;
END $$;

-- the company will not pay the rest: admin writes it off (income reversed)
CREATE OR REPLACE FUNCTION public.write_off_scheme_balance(p_claim_id uuid, p_reason text, p_date date DEFAULT CURRENT_DATE)
RETURNS scheme_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c      scheme_claims%ROWTYPE;
  v_open numeric(15,2);
  v_jv   uuid;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can write off a scheme balance';
  END IF;
  c := public._scheme_claim_for_update(p_claim_id);
  IF c.status NOT IN ('ACCEPTED', 'PARTLY_SETTLED') THEN RAISE EXCEPTION 'Nothing to write off (status: %)', c.status; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give a reason of at least 10 characters'; END IF;
  IF p_date IS NULL OR p_date > CURRENT_DATE OR p_date < c.accepted_date THEN
    RAISE EXCEPTION 'Write-off date must be between the acceptance date and today';
  END IF;
  v_open := c.accepted_amount - c.settled_amount - c.written_off_amount;
  v_jv := public._create_posted_jv(c.tenant_id, c.organisation_id, NULL, p_date, 'JOURNAL', 'SCHEME_CLAIM', c.id,
            'Scheme balance written off - ' || c.claim_no || ': ' || btrim(p_reason),
            jsonb_build_array(jsonb_build_object('code', '3025', 'debit', v_open),
                              jsonb_build_object('code', '1045', 'credit', v_open, 'party', c.supplier_id)));
  UPDATE scheme_claims SET written_off_amount = written_off_amount + v_open, write_off_jv_id = v_jv,
         write_off_reason = btrim(p_reason), updated_at = now()
   WHERE id = c.id RETURNING * INTO c;
  UPDATE scheme_claims SET status = public._scheme_claim_status(c) WHERE id = c.id RETURNING * INTO c;
  RETURN c;
END $$;

-- ── 7. Grants ─────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public._scheme_claim_for_update(uuid), public._scheme_claim_status(scheme_claims)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION
  public.save_company_scheme(uuid, uuid, text, text, text, text, numeric, numeric, date, date, date, text, uuid[]),
  public.set_company_scheme_status(uuid, text), public.calc_scheme_entitlement(uuid, date, date),
  public.create_scheme_claim(uuid, date, date, date, numeric, text), public.submit_scheme_claim(uuid, text),
  public.cancel_scheme_claim(uuid), public.accept_scheme_claim(uuid, numeric, date, text), public.reject_scheme_claim(uuid, text),
  public.record_scheme_settlement(uuid, text, date, numeric, numeric, numeric, numeric, text, uuid),
  public.write_off_scheme_balance(uuid, text, date)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.save_company_scheme(uuid, uuid, text, text, text, text, numeric, numeric, date, date, date, text, uuid[]),
  public.set_company_scheme_status(uuid, text), public.calc_scheme_entitlement(uuid, date, date),
  public.create_scheme_claim(uuid, date, date, date, numeric, text), public.submit_scheme_claim(uuid, text),
  public.cancel_scheme_claim(uuid), public.accept_scheme_claim(uuid, numeric, date, text), public.reject_scheme_claim(uuid, text),
  public.record_scheme_settlement(uuid, text, date, numeric, numeric, numeric, numeric, text, uuid),
  public.write_off_scheme_balance(uuid, text, date)
TO authenticated;

SELECT public.attach_readonly_guard();
