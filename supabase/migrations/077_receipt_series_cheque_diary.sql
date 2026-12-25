-- ============================================================
-- Migration 077: receipt number series, paper MR number, cheque diary, unidentified money
--
-- 1. Receipts are numbered by the system from the document date's financial year:
--      AR-C/26-27/00001   money received against invoices
--      AR-A/26-27/00001   advance (nothing is settled until it is set against invoices later)
--      AR-UN/26-27/00001  money in the bank whose owner is not known yet
--      PAY/26-27/00001    payments made
--    The number of the paper money receipt is kept in mr_no (searchable, one paper MR = one party and date).
-- 2. Cheques / demand drafts received go to "Cheques in Hand" (1003) when posted, not to the bank. The cheque diary
--    follows each one: RECEIVED -> DEPOSITED -> CLEARED (DR bank / CR 1003), or returned by the bank: back to RECEIVED to
--    be presented again, or BOUNCED; GIVEN_BACK = handed back undeposited. Bounced / given back: the party owes the money
--    again and the invoices it had settled are open again.
-- 3. Unidentified money is a liability (2025) until identify_receipt() books it to the party.
-- 4. allocate_posted_receipt: sets the unused part of a posted receipt / payment against invoices.
-- 5. Morning checklist: cheques to deposit, cheques not cleared, unidentified money.
-- ============================================================

-- ─── 1. ledger accounts ───────────────────────────────────────
INSERT INTO chart_of_accounts (tenant_id, organisation_id, account_code, account_name, account_type, account_group,
                               is_control_account, opening_balance, opening_balance_type, is_system)
SELECT d.tenant_id, d.organisation_id, n.code, n.name, n.typ::account_type_enum, n.grp, false, 0, n.side::account_balance_type, true
  FROM chart_of_accounts d
 CROSS JOIN (VALUES ('1003', 'Cheques in Hand',       'ASSET',     'Current Assets',      'DR'),
                    ('2025', 'Unidentified Receipts', 'LIABILITY', 'Current Liabilities', 'CR'),
                    ('4060', 'Bank Charges',          'EXPENSE',   'Indirect Expenses',   'DR')) AS n(code, name, typ, grp, side)
 WHERE d.account_code = '1010'
   AND NOT EXISTS (SELECT 1 FROM chart_of_accounts x WHERE x.tenant_id = d.tenant_id AND x.account_code = n.code);

-- ─── 2. receipt columns and numbering ─────────────────────────
ALTER TABLE public.document_series DROP CONSTRAINT IF EXISTS document_series_prefix_check;
ALTER TABLE public.document_series ADD CONSTRAINT document_series_prefix_check CHECK (prefix ~ '^[A-Z]{2,4}(-[A-Z]{1,2})?$');
DO $$
DECLARE v_def text := pg_get_functiondef('public._next_doc_number(uuid,uuid,text,date,text,text,text,text)'::regprocedure);
BEGIN
  IF position('^[A-Z]{2,4}(-[A-Z]{1,2})?$' IN v_def) > 0 THEN RETURN; END IF;
  IF position('^[A-Z]{2,4}$' IN v_def) = 0 THEN RAISE EXCEPTION '077: _next_doc_number has changed; apply migration 073 first'; END IF;
  EXECUTE replace(v_def, '^[A-Z]{2,4}$', '^[A-Z]{2,4}(-[A-Z]{1,2})?$');
END $$;

ALTER TABLE public.payment_receipts
  ADD COLUMN IF NOT EXISTS receipt_purpose text NOT NULL DEFAULT 'INVOICE' CHECK (receipt_purpose IN ('INVOICE', 'ADVANCE', 'UNIDENTIFIED')),
  ADD COLUMN IF NOT EXISTS mr_no           text,
  ADD COLUMN IF NOT EXISTS bank_branch     text,
  ADD COLUMN IF NOT EXISTS sales_order_id  uuid REFERENCES public.sales_orders(id),
  ADD COLUMN IF NOT EXISTS identified_at   date,
  ADD COLUMN IF NOT EXISTS identified_by   uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS identified_note text;
ALTER TABLE public.payment_receipts ALTER COLUMN party_id DROP NOT NULL;
ALTER TABLE public.payment_receipts DROP CONSTRAINT IF EXISTS receipt_party_known;
ALTER TABLE public.payment_receipts ADD CONSTRAINT receipt_party_known CHECK (party_id IS NOT NULL OR receipt_purpose = 'UNIDENTIFIED');
-- each organisation has its own series, so the number is unique inside the organisation
ALTER TABLE public.payment_receipts DROP CONSTRAINT IF EXISTS uq_receipt_no_tenant;
ALTER TABLE public.payment_receipts DROP CONSTRAINT IF EXISTS uq_receipt_no_org;
ALTER TABLE public.payment_receipts ADD CONSTRAINT uq_receipt_no_org UNIQUE (tenant_id, organisation_id, receipt_no);
CREATE INDEX IF NOT EXISTS idx_receipts_mr ON public.payment_receipts (tenant_id, organisation_id, upper(mr_no)) WHERE mr_no IS NOT NULL;

CREATE OR REPLACE FUNCTION public.trg_receipt_rules()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_prefix text;
  v_other  text;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    -- only drafts are edited by users; the posting functions change posted receipts
    IF OLD.status::text <> 'DRAFT' OR NEW.status::text NOT IN ('DRAFT', 'CANCELLED') THEN RETURN NEW; END IF;
    IF NEW.receipt_no IS DISTINCT FROM OLD.receipt_no OR NEW.receipt_type IS DISTINCT FROM OLD.receipt_type
       OR NEW.receipt_purpose IS DISTINCT FROM OLD.receipt_purpose
       OR public.fy_label(NEW.receipt_date) <> public.fy_label(OLD.receipt_date) THEN
      RAISE EXCEPTION 'Receipt %: number, type and financial year cannot be changed; cancel it and enter a new one', OLD.receipt_no;
    END IF;
    IF NEW.status::text = 'CANCELLED' THEN
      DELETE FROM receipt_allocations WHERE receipt_id = NEW.id;
      RETURN NEW;
    END IF;
  END IF;
  NEW.identified_at := NULL; NEW.identified_by := NULL; NEW.identified_note := NULL; NEW.journal_voucher_id := NULL;

  NEW.mr_no       := NULLIF(upper(regexp_replace(COALESCE(NEW.mr_no, ''), '\s+', '', 'g')), '');
  NEW.cheque_no   := NULLIF(regexp_replace(COALESCE(NEW.cheque_no, ''), '\s+', '', 'g'), '');
  NEW.bank_name   := NULLIF(btrim(COALESCE(NEW.bank_name, '')), '');
  NEW.bank_branch := NULLIF(btrim(COALESCE(NEW.bank_branch, '')), '');

  IF NEW.receipt_purpose = 'UNIDENTIFIED' THEN
    IF NEW.receipt_type::text <> 'RECEIPT' THEN RAISE EXCEPTION 'Only money received can be unidentified'; END IF;
    IF NEW.payment_mode::text IN ('CHEQUE', 'DD') THEN RAISE EXCEPTION 'A cheque names its account holder: choose the party'; END IF;
    IF NEW.party_id IS NOT NULL THEN RAISE EXCEPTION 'Unidentified money has no party; choose invoice payment or advance instead'; END IF;
  END IF;
  IF NEW.party_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM parties WHERE id = NEW.party_id AND tenant_id = NEW.tenant_id) THEN
    RAISE EXCEPTION 'Party not found';
  END IF;
  IF NEW.sales_order_id IS NOT NULL THEN PERFORM public._check_receipt_order(NEW.tenant_id, NEW.organisation_id, NEW.receipt_type::text, NEW.party_id, NEW.sales_order_id); END IF;

  -- one paper MR belongs to one party and one day (it may cover cash + UPI, i.e. more than one entry)
  IF NEW.mr_no IS NOT NULL AND NEW.receipt_type::text = 'RECEIPT' THEN
    PERFORM pg_advisory_xact_lock(hashtext('mr:' || NEW.organisation_id || NEW.mr_no));
    SELECT r.receipt_no INTO v_other FROM payment_receipts r
     WHERE r.tenant_id = NEW.tenant_id AND r.organisation_id = NEW.organisation_id AND r.id <> NEW.id
       AND upper(r.mr_no) = NEW.mr_no AND r.receipt_type::text = 'RECEIPT' AND r.status::text <> 'CANCELLED'
       AND r.receipt_date >= public.fy_start(NEW.receipt_date) AND r.receipt_date < (public.fy_start(NEW.receipt_date) + interval '1 year')::date
       AND (r.party_id IS DISTINCT FROM NEW.party_id OR r.receipt_date <> NEW.receipt_date)
     LIMIT 1;
    IF v_other IS NOT NULL THEN
      RAISE EXCEPTION 'Paper MR % is already used on % for another party or date', NEW.mr_no, v_other;
    END IF;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_prefix := CASE WHEN NEW.receipt_type::text = 'PAYMENT' THEN 'PAY'
                     WHEN NEW.receipt_purpose = 'ADVANCE' THEN 'AR-A'
                     WHEN NEW.receipt_purpose = 'UNIDENTIFIED' THEN 'AR-UN' ELSE 'AR-C' END;
    IF NULLIF(btrim(COALESCE(NEW.receipt_no, '')), '') IS NULL THEN
      NEW.receipt_no := public._next_doc_number(NEW.tenant_id, NEW.organisation_id, v_prefix, NEW.receipt_date,
                                                'payment_receipts', 'receipt_no', 'receipt_date', v_prefix);
    ELSIF upper(NEW.receipt_no) ~ '^(AR-(C|A|UN)|PAY)/' THEN
      RAISE EXCEPTION 'Receipt numbers % are given by the system; leave the number empty', v_prefix;
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public._check_receipt_order(p_tenant uuid, p_org uuid, p_type text, p_party uuid, p_order uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE so sales_orders%ROWTYPE;
BEGIN
  IF p_type <> 'RECEIPT' THEN RAISE EXCEPTION 'Only money received can be linked to a sales order'; END IF;
  SELECT * INTO so FROM sales_orders WHERE id = p_order AND tenant_id = p_tenant AND organisation_id = p_org;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sales order not found'; END IF;
  IF so.customer_id IS DISTINCT FROM p_party THEN RAISE EXCEPTION 'Order % belongs to another party', so.order_number; END IF;
  IF so.status::text = 'CANCELLED' THEN RAISE EXCEPTION 'Order % is cancelled', so.order_number; END IF;
END $$;
REVOKE ALL ON FUNCTION public._check_receipt_order(uuid, uuid, text, uuid, uuid), public.trg_receipt_rules() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS c_receipt_rules ON public.payment_receipts;
CREATE TRIGGER c_receipt_rules BEFORE INSERT OR UPDATE ON public.payment_receipts
  FOR EACH ROW EXECUTE FUNCTION public.trg_receipt_rules();

-- a number once given stays on file: drafts are cancelled, not deleted
DROP POLICY IF EXISTS pr_delete ON public.payment_receipts;

-- ─── 3. cheque diary ──────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.cheque_diary (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            uuid NOT NULL REFERENCES public.tenants(id),
  organisation_id      uuid NOT NULL REFERENCES public.organisations(id),
  receipt_id           uuid NOT NULL UNIQUE REFERENCES public.payment_receipts(id),
  party_id             uuid NOT NULL REFERENCES public.parties(id),
  cheque_no            text NOT NULL,
  cheque_date          date NOT NULL,
  bank_name            text NOT NULL,
  bank_branch          text,
  amount               numeric(18,2) NOT NULL CHECK (amount > 0),
  status               text NOT NULL DEFAULT 'RECEIVED' CHECK (status IN ('RECEIVED', 'DEPOSITED', 'CLEARED', 'BOUNCED', 'GIVEN_BACK')),
  received_date        date NOT NULL,
  deposit_account_id   uuid REFERENCES public.chart_of_accounts(id),
  deposit_date         date,
  deposit_ref          text,
  cleared_date         date,
  closed_date          date,
  close_reason         text,
  times_returned       integer NOT NULL DEFAULT 0,
  last_return_date     date,
  bank_charges         numeric(18,2) NOT NULL DEFAULT 0,
  released_allocations jsonb NOT NULL DEFAULT '[]'::jsonb,
  history              jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_by           uuid REFERENCES auth.users(id),
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_cheque_open ON public.cheque_diary (tenant_id, organisation_id, status);
ALTER TABLE public.cheque_diary ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.cheque_diary FROM anon, authenticated;
GRANT SELECT ON public.cheque_diary TO authenticated;             -- only the functions below write it
DROP POLICY IF EXISTS cd_tenant_read ON public.cheque_diary;
CREATE POLICY cd_tenant_read ON public.cheque_diary FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());

-- a cheque may be presented for 3 months from its date
CREATE OR REPLACE FUNCTION public.cheque_valid_until(p_cheque_date date) RETURNS date LANGUAGE sql IMMUTABLE AS $$
  SELECT (p_cheque_date + interval '3 months')::date $$;
GRANT EXECUTE ON FUNCTION public.cheque_valid_until(date) TO authenticated;

CREATE OR REPLACE FUNCTION public._check_cheque(r public.payment_receipts)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_other text;
BEGIN
  IF COALESCE(r.cheque_no, '') !~ '^\d{6}$' THEN RAISE EXCEPTION 'Enter the 6-digit cheque / DD number'; END IF;
  IF r.cheque_date IS NULL THEN RAISE EXCEPTION 'Enter the date written on the cheque / DD'; END IF;
  IF r.bank_name IS NULL THEN RAISE EXCEPTION 'Enter the bank the cheque / DD is drawn on'; END IF;
  IF public.cheque_valid_until(r.cheque_date) < r.receipt_date THEN
    RAISE EXCEPTION 'Cheque % is dated % - older than 3 months, the bank will not take it', r.cheque_no, to_char(r.cheque_date, 'DD-MM-YYYY');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('chq:' || r.organisation_id || r.cheque_no));
  SELECT p.receipt_no INTO v_other FROM cheque_diary c JOIN payment_receipts p ON p.id = c.receipt_id
   WHERE c.tenant_id = r.tenant_id AND c.organisation_id = r.organisation_id AND c.party_id = r.party_id AND c.cheque_no = r.cheque_no
     AND upper(regexp_replace(c.bank_name, '\W', '', 'g')) = upper(regexp_replace(r.bank_name, '\W', '', 'g'))
     AND c.status IN ('RECEIVED', 'DEPOSITED', 'CLEARED') LIMIT 1;
  IF v_other IS NOT NULL THEN RAISE EXCEPTION 'Cheque % of % is already entered on %', r.cheque_no, r.bank_name, v_other; END IF;
END $$;
REVOKE ALL ON FUNCTION public._check_cheque(public.payment_receipts) FROM PUBLIC, anon, authenticated;

-- ─── 4. posting (as in 067, plus cheques, unidentified money and advances) ──
CREATE OR REPLACE FUNCTION rpc_post_payment_receipt(
  p_tenant_id       UUID,
  p_receipt_id      UUID,
  p_user_id         UUID,
  p_debit_account   UUID,
  p_credit_account  UUID
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_receipt    payment_receipts%ROWTYPE;
  v_jv_id      UUID;
  v_voucher_no TEXT;
  v_alloc_sum  NUMERIC(18,2);
  a            RECORD;
  v_outstanding NUMERIC(18,2);
  v_inv_party  UUID;
  v_inv_status TEXT;
  v_cash_acct  UUID;
  v_party_acct UUID;
  v_cheque     BOOLEAN;
  v_unknown    BOOLEAN;
  v_narration  TEXT;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  IF p_tenant_id IS DISTINCT FROM public.get_tenant_id()
     OR p_user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_receipt
    FROM payment_receipts
   WHERE id = p_receipt_id AND tenant_id = p_tenant_id AND status = 'DRAFT'
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Receipt not found or not in DRAFT status';
  END IF;
  IF v_receipt.amount IS NULL OR v_receipt.amount <= 0 THEN
    RAISE EXCEPTION 'Receipt amount must be positive';
  END IF;

  v_cheque  := v_receipt.receipt_type::text = 'RECEIPT' AND v_receipt.payment_mode::text IN ('CHEQUE', 'DD');
  v_unknown := v_receipt.receipt_purpose = 'UNIDENTIFIED';
  IF v_receipt.party_id IS NULL AND NOT v_unknown THEN RAISE EXCEPTION 'Choose the party of receipt %', v_receipt.receipt_no; END IF;

  -- (077) a cheque is not money yet: it waits in Cheques in Hand until the bank clears it
  IF v_cheque THEN
    PERFORM public._check_cheque(v_receipt);
    p_debit_account := public._sys_account(p_tenant_id, '1003');
  END IF;
  -- (077) money whose owner is not known waits in Unidentified Receipts
  IF v_unknown THEN p_credit_account := public._sys_account(p_tenant_id, '2025'); END IF;

  IF p_debit_account = p_credit_account THEN
    RAISE EXCEPTION 'Debit and credit accounts must differ';
  END IF;
  IF (SELECT COUNT(*) FROM chart_of_accounts
       WHERE id IN (p_debit_account, p_credit_account)
         AND tenant_id = p_tenant_id AND organisation_id = v_receipt.organisation_id) <> 2 THEN
    RAISE EXCEPTION 'Accounts must belong to this organisation';
  END IF;

  -- a receipt debits cash/bank and credits the party; a payment the other way round
  IF v_receipt.receipt_type::text = 'RECEIPT' THEN
    v_cash_acct := p_debit_account;  v_party_acct := p_credit_account;
  ELSE
    v_cash_acct := p_credit_account; v_party_acct := p_debit_account;
  END IF;
  IF NOT v_cheque AND NOT EXISTS (SELECT 1 FROM chart_of_accounts WHERE id = v_cash_acct
                   AND (control_type::text IN ('BANK', 'CASH') OR account_code IN ('1001', '1002'))) THEN
    RAISE EXCEPTION 'The money side of a receipt / payment must be a cash or bank account';
  END IF;
  IF NOT v_unknown AND NOT EXISTS (SELECT 1 FROM chart_of_accounts WHERE id = v_party_acct
                   AND (control_type::text IN ('DEBTOR', 'CREDITOR') OR account_code IN ('1010', '2001'))) THEN
    RAISE EXCEPTION 'The party side of a receipt / payment must be the debtors or creditors account';
  END IF;

  SELECT COALESCE(SUM(allocated_amount), 0) INTO v_alloc_sum
    FROM receipt_allocations WHERE receipt_id = p_receipt_id AND tenant_id = p_tenant_id;
  IF v_alloc_sum > v_receipt.amount THEN
    RAISE EXCEPTION 'Allocated amount (%) exceeds receipt amount (%)', v_alloc_sum, v_receipt.amount;
  END IF;

  IF v_alloc_sum > 0 AND v_receipt.receipt_purpose <> 'INVOICE' THEN
    RAISE EXCEPTION 'Receipt % is an advance: post it first, then set it against invoices when they are made', v_receipt.receipt_no;
  END IF;

  FOR a IN
    SELECT * FROM receipt_allocations WHERE receipt_id = p_receipt_id AND tenant_id = p_tenant_id
  LOOP
    IF a.invoice_type = 'SALES_INVOICE' AND v_receipt.receipt_type = 'RECEIPT' THEN
      SELECT customer_id, status::text, outstanding_amount
        INTO v_inv_party, v_inv_status, v_outstanding
        FROM sales_invoices
       WHERE id = a.invoice_id AND tenant_id = p_tenant_id AND organisation_id = v_receipt.organisation_id
       FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Allocated sales invoice not found'; END IF;
      IF v_inv_status <> 'POSTED' THEN RAISE EXCEPTION 'Can only allocate to POSTED invoices'; END IF;
      IF v_inv_party IS DISTINCT FROM v_receipt.party_id THEN
        RAISE EXCEPTION 'Allocated invoice belongs to a different party';
      END IF;
      IF a.allocated_amount > v_outstanding THEN
        RAISE EXCEPTION 'Allocation (%) exceeds invoice outstanding (%)', a.allocated_amount, v_outstanding;
      END IF;
      UPDATE sales_invoices SET amount_received = amount_received + a.allocated_amount WHERE id = a.invoice_id;

    ELSIF a.invoice_type = 'PURCHASE_INVOICE' AND v_receipt.receipt_type = 'PAYMENT' THEN
      SELECT supplier_id, status::text, outstanding_amount
        INTO v_inv_party, v_inv_status, v_outstanding
        FROM purchase_invoices
       WHERE id = a.invoice_id AND tenant_id = p_tenant_id AND organisation_id = v_receipt.organisation_id
       FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Allocated purchase invoice not found'; END IF;
      IF v_inv_status <> 'POSTED' THEN RAISE EXCEPTION 'Can only allocate to POSTED invoices'; END IF;
      IF v_inv_party IS DISTINCT FROM v_receipt.party_id THEN
        RAISE EXCEPTION 'Allocated invoice belongs to a different party';
      END IF;
      IF a.allocated_amount > v_outstanding THEN
        RAISE EXCEPTION 'Allocation (%) exceeds invoice outstanding (%)', a.allocated_amount, v_outstanding;
      END IF;
      UPDATE purchase_invoices SET amount_paid = amount_paid + a.allocated_amount WHERE id = a.invoice_id;

    ELSE
      RAISE EXCEPTION 'Allocation type % does not match a % document', a.invoice_type, v_receipt.receipt_type;
    END IF;
  END LOOP;

  v_voucher_no := CASE v_receipt.receipt_type
    WHEN 'RECEIPT' THEN 'RV-' || TO_CHAR(v_receipt.receipt_date, 'YYYY') || '-' || LPAD(NEXTVAL('receipt_jv_seq')::TEXT, 5, '0')
    ELSE                 'PV-' || TO_CHAR(v_receipt.receipt_date, 'YYYY') || '-' || LPAD(NEXTVAL('receipt_jv_seq')::TEXT, 5, '0')
  END;

  v_narration := concat_ws(' - ', NULLIF(btrim(COALESCE(v_receipt.narration, '')), ''),
    CASE WHEN v_receipt.mr_no IS NOT NULL THEN 'MR ' || v_receipt.mr_no END,
    CASE WHEN v_cheque THEN initcap(v_receipt.payment_mode::text) || ' ' || v_receipt.cheque_no || ', ' || v_receipt.bank_name END,
    CASE WHEN v_unknown THEN 'payer not known yet' END);

  INSERT INTO journal_vouchers (
    tenant_id, organisation_id, branch_id, voucher_no, voucher_date,
    voucher_type, reference_type, reference_id, narration, status,
    total_debit, total_credit, posted_at, posted_by, created_by, updated_by
  ) VALUES (
    p_tenant_id, v_receipt.organisation_id, v_receipt.branch_id, v_voucher_no, v_receipt.receipt_date,
    CASE v_receipt.receipt_type WHEN 'RECEIPT' THEN 'RECEIPT'::voucher_type_enum ELSE 'PAYMENT'::voucher_type_enum END,
    'PAYMENT_RECEIPT', p_receipt_id, v_narration, 'POSTED',
    v_receipt.amount, v_receipt.amount, NOW(), p_user_id, p_user_id, p_user_id
  ) RETURNING id INTO v_jv_id;

  INSERT INTO journal_voucher_lines
    (tenant_id, voucher_id, line_no, account_id, party_id, debit_amount, credit_amount, narration)
  VALUES
    (p_tenant_id, v_jv_id, 1, p_debit_account,  v_receipt.party_id, v_receipt.amount, 0, v_narration),
    (p_tenant_id, v_jv_id, 2, p_credit_account, v_receipt.party_id, 0, v_receipt.amount, v_narration);

  UPDATE payment_receipts SET
    status = 'POSTED', journal_voucher_id = v_jv_id, updated_by = p_user_id
  WHERE id = p_receipt_id AND tenant_id = p_tenant_id;

  IF v_cheque THEN
    INSERT INTO cheque_diary (tenant_id, organisation_id, receipt_id, party_id, cheque_no, cheque_date, bank_name, bank_branch,
                              amount, received_date, created_by)
    VALUES (p_tenant_id, v_receipt.organisation_id, p_receipt_id, v_receipt.party_id, v_receipt.cheque_no, v_receipt.cheque_date,
            v_receipt.bank_name, v_receipt.bank_branch, v_receipt.amount, v_receipt.receipt_date, p_user_id);
  END IF;

  RETURN v_jv_id;
END;
$$;

-- ─── 5. cheque movements ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public._cheque_for_update(p_id uuid)
RETURNS cheque_diary LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c cheque_diary%ROWTYPE;
BEGIN
  SELECT * INTO c FROM cheque_diary WHERE id = p_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cheque not found'; END IF;
  RETURN c;
END $$;
REVOKE ALL ON FUNCTION public._cheque_for_update(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.deposit_cheque(p_id uuid, p_account uuid, p_date date, p_ref text DEFAULT NULL)
RETURNS cheque_diary LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c     cheque_diary%ROWTYPE;
  v_acc text;
BEGIN
  PERFORM public.require_permission('accounting', 'create');
  c := public._cheque_for_update(p_id);
  IF c.status NOT IN ('RECEIVED', 'DEPOSITED') THEN RAISE EXCEPTION 'Cheque % is already %', c.cheque_no, lower(replace(c.status, '_', ' ')); END IF;
  SELECT account_name INTO v_acc FROM chart_of_accounts
   WHERE id = p_account AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id AND is_active
     AND (control_type::text = 'BANK' OR account_code = '1002');
  IF v_acc IS NULL THEN RAISE EXCEPTION 'Choose the bank account the cheque is deposited in'; END IF;
  IF p_date IS NULL OR p_date > public.ist_today() OR p_date < GREATEST(c.received_date, COALESCE(c.last_return_date, c.received_date)) THEN
    RAISE EXCEPTION 'The deposit date must be between the day the cheque was in hand (%) and today',
      to_char(GREATEST(c.received_date, COALESCE(c.last_return_date, c.received_date)), 'DD-MM-YYYY');
  END IF;
  IF p_date < c.cheque_date THEN RAISE EXCEPTION 'Cheque % is post-dated: it can be deposited from %', c.cheque_no, to_char(c.cheque_date, 'DD-MM-YYYY'); END IF;
  IF p_date > public.cheque_valid_until(c.cheque_date) THEN
    RAISE EXCEPTION 'Cheque % expired on % (3 months from its date): hand it back and take a new one', c.cheque_no, to_char(public.cheque_valid_until(c.cheque_date), 'DD-MM-YYYY');
  END IF;
  -- depositing again while DEPOSITED corrects the bank, date or slip number
  UPDATE cheque_diary SET status = 'DEPOSITED', deposit_account_id = p_account, deposit_date = p_date,
         deposit_ref = NULLIF(btrim(COALESCE(p_ref, '')), ''), updated_at = now(),
         history = history || jsonb_build_array(jsonb_build_object('event', CASE WHEN c.status = 'DEPOSITED' THEN 'DEPOSIT_CORRECTED' ELSE 'DEPOSITED' END,
                     'date', p_date, 'bank', v_acc, 'ref', p_ref, 'by', auth.uid(), 'at', now()))
   WHERE id = p_id RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public.clear_cheque(p_id uuid, p_date date)
RETURNS cheque_diary LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c    cheque_diary%ROWTYPE;
  r    payment_receipts%ROWTYPE;
  v_jv uuid;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  c := public._cheque_for_update(p_id);
  IF c.status <> 'DEPOSITED' THEN RAISE EXCEPTION 'Only a deposited cheque can be cleared; cheque % is %', c.cheque_no, lower(replace(c.status, '_', ' ')); END IF;
  IF p_date IS NULL OR p_date < c.deposit_date OR p_date > public.ist_today() THEN
    RAISE EXCEPTION 'The clearing date must be between the deposit date (%) and today', to_char(c.deposit_date, 'DD-MM-YYYY');
  END IF;
  SELECT * INTO r FROM payment_receipts WHERE id = c.receipt_id;
  v_jv := public._create_posted_jv(c.tenant_id, c.organisation_id, r.branch_id, p_date, 'CONTRA', 'CHEQUE_CLEARED', c.receipt_id,
    'Cheque ' || c.cheque_no || ', ' || c.bank_name || ' cleared',
    jsonb_build_array(
      jsonb_build_object('code', (SELECT account_code FROM chart_of_accounts WHERE id = c.deposit_account_id), 'debit', c.amount, 'party', c.party_id),
      jsonb_build_object('code', '1003', 'credit', c.amount, 'party', c.party_id)));
  UPDATE cheque_diary SET status = 'CLEARED', cleared_date = p_date, updated_at = now(),
         history = history || jsonb_build_array(jsonb_build_object('event', 'CLEARED', 'date', p_date, 'voucher', v_jv, 'by', auth.uid(), 'at', now()))
   WHERE id = p_id RETURNING * INTO c;
  RETURN c;
END $$;

-- p_action: REPRESENT (bank returned it, we will deposit it again), BOUNCE (final), GIVE_BACK (undeposited cheque handed back)
CREATE OR REPLACE FUNCTION public.return_cheque(p_id uuid, p_action text, p_date date, p_reason text,
                                                p_charges numeric DEFAULT 0, p_charge_party boolean DEFAULT false)
RETURNS cheque_diary LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c          cheque_diary%ROWTYPE;
  r          payment_receipts%ROWTYPE;
  v_reason   text := btrim(COALESCE(p_reason, ''));
  v_charges  numeric(18,2) := round(COALESCE(p_charges, 0), 2);
  v_bank     text;
  v_party_ac text;
  v_released jsonb := '[]'::jsonb;
  v_event    text;
  a          record;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  c := public._cheque_for_update(p_id);
  IF p_action NOT IN ('REPRESENT', 'BOUNCE', 'GIVE_BACK') OR p_action IS NULL THEN RAISE EXCEPTION 'Unknown cheque action'; END IF;
  IF p_action = 'GIVE_BACK' AND c.status <> 'RECEIVED' THEN RAISE EXCEPTION 'Only a cheque still in hand can be given back'; END IF;
  IF p_action <> 'GIVE_BACK' AND c.status <> 'DEPOSITED' THEN RAISE EXCEPTION 'Only a deposited cheque can be returned by the bank'; END IF;
  IF length(v_reason) < 5 THEN RAISE EXCEPTION 'Give the reason (as on the bank''s return memo)'; END IF;
  IF p_date IS NULL OR p_date > public.ist_today()
     OR p_date < (CASE WHEN p_action = 'GIVE_BACK' THEN GREATEST(c.received_date, COALESCE(c.last_return_date, c.received_date)) ELSE c.deposit_date END) THEN
    RAISE EXCEPTION 'The return date must be between the day the cheque was % and today', CASE WHEN p_action = 'GIVE_BACK' THEN 'in hand' ELSE 'deposited' END;
  END IF;
  IF v_charges < 0 OR (v_charges > 0 AND p_action = 'GIVE_BACK') THEN RAISE EXCEPTION 'Bank charges do not apply here'; END IF;

  SELECT * INTO r FROM payment_receipts WHERE id = c.receipt_id FOR UPDATE;
  SELECT x.account_code INTO v_party_ac FROM journal_voucher_lines l JOIN chart_of_accounts x ON x.id = l.account_id
   WHERE l.voucher_id = r.journal_voucher_id AND l.credit_amount > 0;
  SELECT account_code INTO v_bank FROM chart_of_accounts WHERE id = c.deposit_account_id;

  IF p_action <> 'REPRESENT' THEN
    PERFORM public._create_posted_jv(c.tenant_id, c.organisation_id, r.branch_id, p_date, 'JOURNAL', 'CHEQUE_BOUNCED', c.receipt_id,
      'Cheque ' || c.cheque_no || ', ' || c.bank_name || CASE p_action WHEN 'BOUNCE' THEN ' bounced: ' ELSE ' given back: ' END || v_reason,
      jsonb_build_array(jsonb_build_object('code', v_party_ac, 'debit', c.amount, 'party', c.party_id),
                        jsonb_build_object('code', '1003', 'credit', c.amount, 'party', c.party_id)));
    -- the invoices it had settled are open again
    FOR a IN SELECT * FROM receipt_allocations WHERE receipt_id = c.receipt_id FOR UPDATE LOOP
      UPDATE sales_invoices SET amount_received = amount_received - a.allocated_amount WHERE id = a.invoice_id AND tenant_id = c.tenant_id;
      v_released := v_released || jsonb_build_array(jsonb_build_object('invoice_id', a.invoice_id, 'amount', a.allocated_amount,
                      'invoice_number', (SELECT invoice_number FROM sales_invoices WHERE id = a.invoice_id)));
    END LOOP;
    DELETE FROM receipt_allocations WHERE receipt_id = c.receipt_id;
  END IF;

  IF v_charges > 0 THEN
    PERFORM public._create_posted_jv(c.tenant_id, c.organisation_id, r.branch_id, p_date, 'JOURNAL', 'CHEQUE_CHARGES', c.receipt_id,
      'Bank charges on returned cheque ' || c.cheque_no,
      jsonb_build_array(
        CASE WHEN p_charge_party THEN jsonb_build_object('code', v_party_ac, 'debit', v_charges, 'party', c.party_id)
             ELSE jsonb_build_object('code', '4060', 'debit', v_charges) END,
        jsonb_build_object('code', v_bank, 'credit', v_charges)));
  END IF;

  v_event := CASE p_action WHEN 'REPRESENT' THEN 'RETURNED' WHEN 'BOUNCE' THEN 'BOUNCED' ELSE 'GIVEN_BACK' END;
  UPDATE cheque_diary SET
    status           = CASE p_action WHEN 'REPRESENT' THEN 'RECEIVED' WHEN 'BOUNCE' THEN 'BOUNCED' ELSE 'GIVEN_BACK' END,
    times_returned   = times_returned + CASE WHEN p_action = 'GIVE_BACK' THEN 0 ELSE 1 END,
    last_return_date = CASE WHEN p_action = 'GIVE_BACK' THEN last_return_date ELSE p_date END,
    closed_date      = CASE WHEN p_action = 'REPRESENT' THEN NULL ELSE p_date END,
    close_reason     = v_reason,
    bank_charges     = bank_charges + v_charges,
    deposit_account_id = CASE WHEN p_action = 'REPRESENT' THEN NULL ELSE deposit_account_id END,
    deposit_date       = CASE WHEN p_action = 'REPRESENT' THEN NULL ELSE deposit_date END,
    deposit_ref        = CASE WHEN p_action = 'REPRESENT' THEN NULL ELSE deposit_ref END,
    released_allocations = CASE WHEN p_action = 'REPRESENT' THEN released_allocations ELSE v_released END,
    updated_at = now(),
    history = history || jsonb_build_array(jsonb_build_object('event', v_event, 'date', p_date, 'reason', v_reason, 'charges', v_charges,
                'charged_to_party', p_charge_party, 'by', auth.uid(), 'at', now()))
   WHERE id = p_id RETURNING * INTO c;
  RETURN c;
END $$;

DROP VIEW IF EXISTS public.vw_cheque_diary;
CREATE VIEW public.vw_cheque_diary WITH (security_invoker = true) AS
SELECT c.*, r.receipt_no, r.mr_no, r.receipt_purpose, COALESCE(p.display_name, p.name) AS party_name, p.phone AS party_phone,
       a.account_name AS deposit_account_name, public.cheque_valid_until(c.cheque_date) AS valid_until
  FROM cheque_diary c
  JOIN payment_receipts r ON r.id = c.receipt_id
  JOIN parties p ON p.id = c.party_id
  LEFT JOIN chart_of_accounts a ON a.id = c.deposit_account_id;
GRANT SELECT ON public.vw_cheque_diary TO authenticated;

-- ─── 6. unidentified money, later allocation, order link ──────
CREATE OR REPLACE FUNCTION public.identify_receipt(p_receipt uuid, p_party uuid, p_date date, p_note text)
RETURNS payment_receipts LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r payment_receipts%ROWTYPE;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  SELECT * INTO r FROM payment_receipts WHERE id = p_receipt AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  IF r.receipt_purpose <> 'UNIDENTIFIED' OR r.status::text <> 'POSTED' THEN RAISE EXCEPTION 'Receipt % is not a posted unidentified receipt', r.receipt_no; END IF;
  IF r.party_id IS NOT NULL THEN RAISE EXCEPTION 'Receipt % is already identified', r.receipt_no; END IF;
  IF NOT EXISTS (SELECT 1 FROM parties WHERE id = p_party AND tenant_id = r.tenant_id AND is_active) THEN RAISE EXCEPTION 'Choose the party who paid'; END IF;
  IF p_date IS NULL OR p_date < r.receipt_date OR p_date > public.ist_today() THEN
    RAISE EXCEPTION 'The date must be between the receipt date (%) and today', to_char(r.receipt_date, 'DD-MM-YYYY');
  END IF;
  IF length(btrim(COALESCE(p_note, ''))) < 10 THEN RAISE EXCEPTION 'Write the proof seen (UTR, deposit slip, name in the bank statement): at least 10 characters'; END IF;
  PERFORM public._create_posted_jv(r.tenant_id, r.organisation_id, r.branch_id, p_date, 'JOURNAL', 'RECEIPT_IDENTIFIED', r.id,
    'Receipt ' || r.receipt_no || ' identified: ' || btrim(p_note),
    jsonb_build_array(jsonb_build_object('code', '2025', 'debit', r.amount), jsonb_build_object('code', '1010', 'credit', r.amount, 'party', p_party)));
  UPDATE payment_receipts SET party_id = p_party, identified_at = p_date, identified_by = auth.uid(), identified_note = btrim(p_note), updated_by = auth.uid()
   WHERE id = r.id RETURNING * INTO r;
  RETURN r;
END $$;

-- Sets the unused part of a posted receipt / payment against posted invoices of the same party (no ledger entry: the
-- party was credited when it was posted). p_rows = [{"invoice_id": uuid, "amount": n}, ...], added to what is there.
CREATE OR REPLACE FUNCTION public.allocate_posted_receipt(p_receipt uuid, p_rows jsonb)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r       payment_receipts%ROWTYPE;
  x       record;
  v_free  numeric(18,2);
  v_in    boolean;
  v_party uuid; v_stat text; v_out numeric; v_no text;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  SELECT * INTO r FROM payment_receipts WHERE id = p_receipt AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND OR r.status::text <> 'POSTED' THEN RAISE EXCEPTION 'Posted receipt not found'; END IF;
  IF r.party_id IS NULL THEN RAISE EXCEPTION 'Identify who paid % first', r.receipt_no; END IF;
  IF EXISTS (SELECT 1 FROM cheque_diary WHERE receipt_id = r.id AND status IN ('BOUNCED', 'GIVEN_BACK')) THEN
    RAISE EXCEPTION 'The cheque of % did not bring any money', r.receipt_no;
  END IF;
  v_in := r.receipt_type::text = 'RECEIPT';
  SELECT r.amount - COALESCE(SUM(allocated_amount), 0) INTO v_free FROM receipt_allocations WHERE receipt_id = r.id;
  FOR x IN SELECT (e->>'invoice_id')::uuid AS id, round((e->>'amount')::numeric, 2) AS amt FROM jsonb_array_elements(COALESCE(p_rows, '[]'::jsonb)) e LOOP
    IF x.amt IS NULL OR x.amt <= 0 THEN RAISE EXCEPTION 'Amounts must be more than zero'; END IF;
    IF v_in THEN
      SELECT customer_id, status::text, outstanding_amount, invoice_number INTO v_party, v_stat, v_out, v_no
        FROM sales_invoices WHERE id = x.id AND tenant_id = r.tenant_id AND organisation_id = r.organisation_id FOR UPDATE;
    ELSE
      SELECT supplier_id, status::text, outstanding_amount, invoice_number INTO v_party, v_stat, v_out, v_no
        FROM purchase_invoices WHERE id = x.id AND tenant_id = r.tenant_id AND organisation_id = r.organisation_id FOR UPDATE;
    END IF;
    IF NOT FOUND OR v_stat <> 'POSTED' OR v_party IS DISTINCT FROM r.party_id THEN RAISE EXCEPTION 'One of the invoices is not an open invoice of this party'; END IF;
    IF x.amt > v_out THEN RAISE EXCEPTION 'Invoice %: % is more than the % outstanding', v_no, x.amt, v_out; END IF;
    v_free := v_free - x.amt;
    IF v_free < 0 THEN RAISE EXCEPTION 'More than the unused amount of %', r.receipt_no; END IF;
    INSERT INTO receipt_allocations (tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount)
    VALUES (r.tenant_id, r.id, CASE WHEN v_in THEN 'SALES_INVOICE' ELSE 'PURCHASE_INVOICE' END, x.id, x.amt);
    IF v_in THEN UPDATE sales_invoices SET amount_received = amount_received + x.amt WHERE id = x.id;
    ELSE UPDATE purchase_invoices SET amount_paid = amount_paid + x.amt WHERE id = x.id; END IF;
  END LOOP;
  RETURN v_free;
END $$;

-- The order usually comes after the advance: link (or unlink) it at any time
CREATE OR REPLACE FUNCTION public.link_receipt_order(p_receipt uuid, p_order uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r payment_receipts%ROWTYPE;
BEGIN
  PERFORM public.require_permission('accounting', 'create');
  SELECT * INTO r FROM payment_receipts WHERE id = p_receipt AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND OR r.status::text = 'CANCELLED' THEN RAISE EXCEPTION 'Receipt not found'; END IF;
  IF p_order IS NOT NULL THEN PERFORM public._check_receipt_order(r.tenant_id, r.organisation_id, r.receipt_type::text, r.party_id, p_order); END IF;
  UPDATE payment_receipts SET sales_order_id = p_order, updated_by = auth.uid() WHERE id = r.id;
END $$;

REVOKE ALL ON FUNCTION public.deposit_cheque(uuid, uuid, date, text), public.clear_cheque(uuid, date),
  public.return_cheque(uuid, text, date, text, numeric, boolean), public.identify_receipt(uuid, uuid, date, text),
  public.allocate_posted_receipt(uuid, jsonb), public.link_receipt_order(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.deposit_cheque(uuid, uuid, date, text), public.clear_cheque(uuid, date),
  public.return_cheque(uuid, text, date, text, numeric, boolean), public.identify_receipt(uuid, uuid, date, text),
  public.allocate_posted_receipt(uuid, jsonb), public.link_receipt_order(uuid, uuid) TO authenticated;

-- ─── 7. Day Book: cheque and identification vouchers carry the receipt number ──
DROP VIEW IF EXISTS vw_day_book;
CREATE VIEW vw_day_book WITH (security_invoker = true) AS
SELECT
  jv.tenant_id, jv.organisation_id,
  jv.voucher_date AS txn_date,
  COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, dn.return_number, jv.voucher_no) AS ref_no,
  CASE
    WHEN jv.reference_type = 'SALES_INVOICE'    THEN 'SALE_INVOICE'
    WHEN jv.reference_type = 'PURCHASE_INVOICE' THEN 'PURCHASE_INVOICE'
    WHEN jv.reference_type = 'PAYMENT_RECEIPT'  THEN CASE WHEN pr.receipt_type::text = 'PAYMENT' THEN 'PAYMENT' ELSE 'RECEIPT' END
    WHEN jv.reference_type = 'CREDIT_NOTE'      THEN 'CREDIT_NOTE'
    WHEN jv.reference_type = 'PURCHASE_RETURN'  THEN 'DEBIT_NOTE'
    WHEN jv.reference_type IN ('FARMER_SALE')   THEN 'FARMER_SALE'
    WHEN jv.reference_type IS NULL              THEN 'JOURNAL'
    ELSE 'SYSTEM'
  END AS doc_type,
  concat_ws(' - ',
    NULLIF(btrim(COALESCE(jv.narration, '')), ''),
    COALESCE(ps.name, pp.name, pr_p.name, pc.name, pd.name),
    CASE WHEN jv.voucher_no IS DISTINCT FROM COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, dn.return_number, jv.voucher_no)
         THEN 'voucher ' || jv.voucher_no END
  ) AS description,
  jv.total_debit  AS debit_amount,
  jv.total_credit AS credit_amount,
  jv.voucher_no,
  jv.voucher_type::text AS voucher_type,
  jv.reference_type,
  jv.id AS voucher_id
FROM journal_vouchers jv
LEFT JOIN sales_invoices    si ON jv.reference_type = 'SALES_INVOICE'    AND si.id = jv.reference_id
LEFT JOIN parties           ps ON ps.id = si.customer_id
LEFT JOIN purchase_invoices pi ON jv.reference_type = 'PURCHASE_INVOICE' AND pi.id = jv.reference_id
LEFT JOIN parties           pp ON pp.id = pi.supplier_id
LEFT JOIN payment_receipts  pr ON jv.reference_type IN ('PAYMENT_RECEIPT', 'RECEIPT_IDENTIFIED', 'CHEQUE_CLEARED', 'CHEQUE_BOUNCED', 'CHEQUE_CHARGES')
                                AND pr.id = jv.reference_id
LEFT JOIN parties         pr_p ON pr_p.id = pr.party_id
LEFT JOIN credit_notes      cn ON jv.reference_type = 'CREDIT_NOTE'      AND cn.id = jv.reference_id
LEFT JOIN parties           pc ON pc.id = cn.customer_id
LEFT JOIN purchase_returns  dn ON jv.reference_type = 'PURCHASE_RETURN'  AND dn.id = jv.reference_id
LEFT JOIN parties           pd ON pd.id = dn.supplier_id
WHERE jv.status = 'POSTED';
GRANT SELECT ON vw_day_book TO authenticated;

-- ─── 8. morning checklist ─────────────────────────────────────
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure);
  v_at  text := 'UNION ALL SELECT ''BANK_UNMATCHED''';
BEGIN
  IF position('CHEQUES_TO_DEPOSIT' IN v_def) > 0 THEN RETURN; END IF;
  IF position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '077: rpt_daily_checklist has changed; apply migration 075 first'; END IF;
  EXECUTE replace(v_def, v_at, $x$UNION ALL SELECT 'CHEQUES_TO_DEPOSIT', count(*), min(cheque_date) FROM cheque_diary
             WHERE organisation_id = (SELECT id FROM org) AND status = 'RECEIVED' AND cheque_date <= public.ist_today()
  UNION ALL SELECT 'CHEQUES_UNCLEARED', count(*), min(deposit_date) FROM cheque_diary
             WHERE organisation_id = (SELECT id FROM org) AND status = 'DEPOSITED' AND deposit_date < public.ist_today()
  UNION ALL SELECT 'RECEIPTS_UNIDENTIFIED', count(*), min(receipt_date) FROM payment_receipts
             WHERE organisation_id = (SELECT id FROM org) AND receipt_purpose = 'UNIDENTIFIED' AND status::text = 'POSTED' AND party_id IS NULL
  $x$ || v_at);
END $$;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
