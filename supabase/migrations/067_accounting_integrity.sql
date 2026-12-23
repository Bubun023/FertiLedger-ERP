-- ============================================================
-- 067: accounting integrity fixes found by the full-cycle accounting test (e2e_accounting.sql)
--
-- 1. Day Book listed every sale, purchase and receipt TWICE: once as the document and once as the journal voucher
--    the posting engine (038) creates for it. It is now one row per POSTED voucher, labelled by what it came from
--    (sale invoice, purchase invoice, receipt / payment, credit note, farmer sale, ...), with the document number.
-- 2. A manual journal on a debtor / creditor control account (1010 / 2001) could be posted with no party, so the
--    party statements stopped adding up to the control account and the amount was invisible on every party ledger.
--    Such lines now need the party.
-- 3. rpc_post_payment_receipt accepted ANY two accounts of the organisation (a receipt could credit Sales).
--    The cash side must now be a cash / bank account and the party side a debtor / creditor control account.
-- 4. Bank accounts (Bank > Bank Accounts) were never linked to a ledger account, so they did not appear in the
--    receipt / payment screen and had no book balance. Each bank account now gets its own ledger account
--    (ASSET, control BANK) - created by create_bank_ledger_account() for new accounts and back-filled here for
--    existing ones - and vw_bank_account_balance shows the book balance next to the statement balance.
-- 5. vw_bank_account_balance had no "id" column, but the Bank Statements / Reconciliation / Bank Accounts screens
--    use account.id: choosing an account sent an empty id, so importing a statement failed ("Bank account not found").
-- ============================================================

-- ── 1. Day Book: one row per posted voucher ──
DROP VIEW IF EXISTS vw_day_book;
CREATE VIEW vw_day_book WITH (security_invoker = true) AS
SELECT
  jv.tenant_id, jv.organisation_id,
  jv.voucher_date AS txn_date,
  COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, jv.voucher_no) AS ref_no,
  CASE
    WHEN jv.reference_type = 'SALES_INVOICE'    THEN 'SALE_INVOICE'
    WHEN jv.reference_type = 'PURCHASE_INVOICE' THEN 'PURCHASE_INVOICE'
    WHEN jv.reference_type = 'PAYMENT_RECEIPT'  THEN CASE WHEN pr.receipt_type::text = 'PAYMENT' THEN 'PAYMENT' ELSE 'RECEIPT' END
    WHEN jv.reference_type = 'CREDIT_NOTE'      THEN 'CREDIT_NOTE'
    WHEN jv.reference_type IN ('FARMER_SALE')   THEN 'FARMER_SALE'
    WHEN jv.reference_type IS NULL              THEN 'JOURNAL'
    ELSE 'SYSTEM'
  END AS doc_type,
  concat_ws(' - ',
    NULLIF(btrim(COALESCE(jv.narration, '')), ''),
    COALESCE(ps.name, pp.name, pr_p.name, pc.name),
    CASE WHEN jv.voucher_no IS DISTINCT FROM COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, jv.voucher_no)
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
LEFT JOIN payment_receipts  pr ON jv.reference_type = 'PAYMENT_RECEIPT'  AND pr.id = jv.reference_id
LEFT JOIN parties         pr_p ON pr_p.id = pr.party_id
LEFT JOIN credit_notes      cn ON jv.reference_type = 'CREDIT_NOTE'      AND cn.id = jv.reference_id
LEFT JOIN parties           pc ON pc.id = cn.customer_id
WHERE jv.status = 'POSTED';
GRANT SELECT ON vw_day_book TO authenticated;

-- ── 2. manual journal posting: control-account lines need the party ──
CREATE OR REPLACE FUNCTION rpc_post_journal_voucher(
  p_tenant_id   UUID,
  p_voucher_id  UUID,
  p_user_id     UUID
) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_debit   NUMERIC(18,2);
  v_credit  NUMERIC(18,2);
  v_lines   INT;
  v_org     UUID;
  v_acct    TEXT;
BEGIN
  PERFORM public.require_permission('accounting', 'post');
  IF p_tenant_id IS DISTINCT FROM public.get_tenant_id()
     OR p_user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT organisation_id INTO v_org
    FROM journal_vouchers
   WHERE id = p_voucher_id AND tenant_id = p_tenant_id AND status = 'DRAFT'
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Voucher not found or not in DRAFT status';
  END IF;

  IF EXISTS (
    SELECT 1 FROM journal_voucher_lines l
    LEFT JOIN chart_of_accounts a
      ON a.id = l.account_id AND a.tenant_id = p_tenant_id AND a.organisation_id = v_org
    WHERE l.voucher_id = p_voucher_id AND a.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Voucher references an account outside this organisation';
  END IF;

  IF EXISTS (
    SELECT 1 FROM journal_voucher_lines
    WHERE voucher_id = p_voucher_id
      AND (debit_amount < 0 OR credit_amount < 0
           OR (debit_amount > 0 AND credit_amount > 0)
           OR (debit_amount = 0 AND credit_amount = 0))
  ) THEN
    RAISE EXCEPTION 'Each voucher line must have exactly one positive debit or credit amount';
  END IF;

  -- debtor / creditor control accounts carry the party, or the party ledgers stop adding up to the control account
  SELECT a.account_code || ' ' || a.account_name INTO v_acct
    FROM journal_voucher_lines l JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE l.voucher_id = p_voucher_id AND l.party_id IS NULL
     AND (a.control_type::text IN ('DEBTOR', 'CREDITOR') OR a.account_code IN ('1010', '2001'))
   LIMIT 1;
  IF v_acct IS NOT NULL THEN
    RAISE EXCEPTION 'Choose the party for the line on % (customer / supplier accounts need the party)', v_acct;
  END IF;
  IF EXISTS (SELECT 1 FROM journal_voucher_lines l LEFT JOIN parties p ON p.id = l.party_id AND p.tenant_id = p_tenant_id
              WHERE l.voucher_id = p_voucher_id AND l.party_id IS NOT NULL AND p.id IS NULL) THEN
    RAISE EXCEPTION 'Voucher references a party outside this company';
  END IF;

  SELECT COALESCE(SUM(debit_amount), 0), COALESCE(SUM(credit_amount), 0), COUNT(*)
    INTO v_debit, v_credit, v_lines
    FROM journal_voucher_lines
   WHERE voucher_id = p_voucher_id AND tenant_id = p_tenant_id;

  IF v_lines < 2 THEN RAISE EXCEPTION 'A voucher needs at least two lines'; END IF;
  IF v_debit <> v_credit OR v_debit = 0 THEN
    RAISE EXCEPTION 'Voucher does not balance: Debit=% Credit=%', v_debit, v_credit;
  END IF;

  UPDATE journal_vouchers SET
    status = 'POSTED', total_debit = v_debit, total_credit = v_credit,
    posted_at = NOW(), posted_by = p_user_id, updated_by = p_user_id
  WHERE id = p_voucher_id AND tenant_id = p_tenant_id;
END;
$$;

-- ── 3. receipts / payments: only cash-bank against a debtor / creditor account ──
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
  IF NOT EXISTS (SELECT 1 FROM chart_of_accounts WHERE id = v_cash_acct
                   AND (control_type::text IN ('BANK', 'CASH') OR account_code IN ('1001', '1002'))) THEN
    RAISE EXCEPTION 'The money side of a receipt / payment must be a cash or bank account';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM chart_of_accounts WHERE id = v_party_acct
                   AND (control_type::text IN ('DEBTOR', 'CREDITOR') OR account_code IN ('1010', '2001'))) THEN
    RAISE EXCEPTION 'The party side of a receipt / payment must be the debtors or creditors account';
  END IF;

  SELECT COALESCE(SUM(allocated_amount), 0) INTO v_alloc_sum
    FROM receipt_allocations WHERE receipt_id = p_receipt_id AND tenant_id = p_tenant_id;
  IF v_alloc_sum > v_receipt.amount THEN
    RAISE EXCEPTION 'Allocated amount (%) exceeds receipt amount (%)', v_alloc_sum, v_receipt.amount;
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

  INSERT INTO journal_vouchers (
    tenant_id, organisation_id, branch_id, voucher_no, voucher_date,
    voucher_type, reference_type, reference_id, narration, status,
    total_debit, total_credit, posted_at, posted_by, created_by, updated_by
  ) VALUES (
    p_tenant_id, v_receipt.organisation_id, v_receipt.branch_id, v_voucher_no, v_receipt.receipt_date,
    CASE v_receipt.receipt_type WHEN 'RECEIPT' THEN 'RECEIPT'::voucher_type_enum ELSE 'PAYMENT'::voucher_type_enum END,
    'PAYMENT_RECEIPT', p_receipt_id, COALESCE(v_receipt.narration, ''), 'POSTED',
    v_receipt.amount, v_receipt.amount, NOW(), p_user_id, p_user_id, p_user_id
  ) RETURNING id INTO v_jv_id;

  INSERT INTO journal_voucher_lines
    (tenant_id, voucher_id, line_no, account_id, party_id, debit_amount, credit_amount, narration)
  VALUES
    (p_tenant_id, v_jv_id, 1, p_debit_account,  v_receipt.party_id, v_receipt.amount, 0, v_receipt.narration),
    (p_tenant_id, v_jv_id, 2, p_credit_account, v_receipt.party_id, 0, v_receipt.amount, v_receipt.narration);

  UPDATE payment_receipts SET
    status = 'POSTED', journal_voucher_id = v_jv_id, updated_by = p_user_id
  WHERE id = p_receipt_id AND tenant_id = p_tenant_id;

  RETURN v_jv_id;
END;
$$;

-- ── 4. bank accounts get their own ledger account ──
-- Internal: creates (or reuses) the ASSET / BANK ledger account of a bank account and links it. Codes are
-- "1002-01", "1002-02", ... under the bank group. Opening balances are NOT put on the ledger account (that would
-- be one-sided); the bank's opening book balance is entered through Admin > Data Import like every other account.
CREATE OR REPLACE FUNCTION public._link_bank_ledger_account(p_bank_account_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b bank_accounts%ROWTYPE; v_id uuid; v_seq int; v_code text;
BEGIN
  SELECT * INTO b FROM bank_accounts WHERE id = p_bank_account_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Bank account not found'; END IF;
  IF b.gl_account_id IS NOT NULL THEN RETURN b.gl_account_id; END IF;

  SELECT COALESCE(MAX(NULLIF(regexp_replace(account_code, '^1002-', ''), account_code)::int), 0) + 1 INTO v_seq
    FROM chart_of_accounts
   WHERE tenant_id = b.tenant_id AND account_code ~ '^1002-[0-9]+$';   -- codes are unique per tenant
  v_code := '1002-' || lpad(v_seq::text, 2, '0');

  INSERT INTO chart_of_accounts (tenant_id, organisation_id, branch_id, account_code, account_name, account_type, account_group,
                                 parent_account_id, is_control_account, control_type, opening_balance, opening_balance_type)
  VALUES (b.tenant_id, b.organisation_id, b.branch_id, v_code,
          left(b.bank_name || ' - ' || b.account_name || ' (' || right(b.account_no, 4) || ')', 200),
          'ASSET', 'Bank Accounts',
          (SELECT id FROM chart_of_accounts WHERE tenant_id = b.tenant_id AND organisation_id = b.organisation_id AND account_code = '1002' LIMIT 1),
          true, 'BANK', 0, 'DR')
  RETURNING id INTO v_id;

  UPDATE bank_accounts SET gl_account_id = v_id WHERE id = b.id;
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public._link_bank_ledger_account(uuid) FROM PUBLIC, anon, authenticated;

-- Called by the app right after a bank account is created (only for a bank account of the caller's company).
CREATE OR REPLACE FUNCTION public.create_bank_ledger_account(p_bank_account_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.has_permission('accounting', 'create') AND NOT public.has_permission('bank', 'create') THEN
    RAISE EXCEPTION 'Your role cannot add bank accounts' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM bank_accounts WHERE id = p_bank_account_id AND tenant_id = public.get_tenant_id()) THEN
    RAISE EXCEPTION 'Bank account not found';
  END IF;
  RETURN public._link_bank_ledger_account(p_bank_account_id);
END $$;
REVOKE ALL ON FUNCTION public.create_bank_ledger_account(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_bank_ledger_account(uuid) TO authenticated;

-- users must not point a bank account at a ledger account of their choosing
REVOKE INSERT, UPDATE ON bank_accounts FROM authenticated;
GRANT INSERT (id, tenant_id, organisation_id, branch_id, account_name, account_no, bank_name, branch_name, ifsc_code,
              account_type, currency, opening_balance, opening_date, is_active, notes) ON bank_accounts TO authenticated;
GRANT UPDATE (account_name, bank_name, branch_name, ifsc_code, account_type, is_active, notes, updated_at) ON bank_accounts TO authenticated;

-- back-fill existing bank accounts
DO $$ DECLARE r record; BEGIN
  FOR r IN SELECT id FROM bank_accounts WHERE gl_account_id IS NULL ORDER BY created_at LOOP
    PERFORM public._link_bank_ledger_account(r.id);
  END LOOP;
END $$;

-- book balance (posted ledger) next to the statement balance
DROP VIEW IF EXISTS vw_bank_account_balance;
CREATE VIEW vw_bank_account_balance WITH (security_invoker = true) AS
SELECT
  ba.id,                                   -- the screens use .id (it was missing, so statement import / matching got no account)
  ba.id               AS bank_account_id,
  ba.tenant_id,
  ba.organisation_id,
  ba.account_name,
  ba.account_no,
  ba.bank_name,
  ba.branch_name,
  ba.ifsc_code,
  ba.account_type,
  ba.currency,
  ba.opening_balance,
  ba.opening_date,
  ba.is_active,
  COALESCE(st.net, 0) + ba.opening_balance AS current_balance,
  COALESCE(st.lines, 0)                    AS total_stmt_lines,
  COALESCE(st.unmatched, 0)                AS unmatched_count,
  st.last_date                             AS last_stmt_date,
  ba.gl_account_id,
  coa.account_code                         AS gl_account_code,
  COALESCE(bk.balance, 0)                  AS book_balance
FROM bank_accounts ba
LEFT JOIN chart_of_accounts coa ON coa.id = ba.gl_account_id
LEFT JOIN LATERAL (
  SELECT SUM(CASE WHEN sl.txn_type = 'CREDIT' THEN sl.amount ELSE -sl.amount END) AS net,
         COUNT(*) AS lines, COUNT(*) FILTER (WHERE sl.recon_status = 'UNMATCHED') AS unmatched, MAX(sl.value_date) AS last_date
    FROM bank_statement_lines sl WHERE sl.bank_account_id = ba.id
) st ON true
LEFT JOIN LATERAL (
  SELECT SUM(l.debit_amount - l.credit_amount) AS balance
    FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
   WHERE l.account_id = ba.gl_account_id
) bk ON true;
GRANT SELECT ON vw_bank_account_balance TO authenticated;
