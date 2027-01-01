-- ============================================================
-- 097  Purchase form of the client (1 Jan 2027) and accounts that set themselves up
--
-- 1. Posting failed with "Chart of accounts is missing system account 1020": the standard accounts were created only when somebody
--    pressed "Seed Defaults". Now every company gets the missing ones here, and posting creates them by itself when they are missing
--    (_ensure_system_accounts). An account that exists is never changed. The list is the same as in src/actions/accounting.ts
--    (checked by src/lib/__tests__/purchase-line.test.ts).
-- 2. Purchase invoice items remember how they were typed: discount in percent or rupees, before or after GST, the amount the rate was
--    worked out from, and a round-off per item. The money columns stay what they were (taxable, GST), so posting, GST and reports
--    need no change: purchase_invoices.round_off = the items' round-offs + that of the whole invoice.
-- 3. Yearly document numbers (PI-, PO-, SO-, SQ-) take the year from the Indian date, not from the server's (UTC).
-- ============================================================

CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

-- ─── 1. Standard accounts ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public._ensure_system_accounts(p_tenant uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_org uuid; n integer;
BEGIN
  SELECT organisation_id INTO v_org FROM chart_of_accounts WHERE tenant_id = p_tenant AND is_system ORDER BY created_at LIMIT 1;
  IF v_org IS NULL THEN SELECT id INTO v_org FROM organisations WHERE tenant_id = p_tenant ORDER BY created_at, id LIMIT 1; END IF;
  IF v_org IS NULL THEN RETURN 0; END IF;
  INSERT INTO chart_of_accounts (tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type,
                                 opening_balance, opening_balance_type, is_system)
  SELECT p_tenant, v_org, a.code, a.name, a.type::account_type_enum, a.grp, a.ctrl IS NOT NULL, a.ctrl::control_account_type, 0, 'DR', true
    FROM (VALUES
      ('1001', 'Cash in Hand', 'ASSET', 'Current Assets', 'CASH'),
      ('1002', 'Bank Account', 'ASSET', 'Current Assets', 'BANK'),
      ('1003', 'Cheques in Hand', 'ASSET', 'Current Assets', NULL),
      ('1010', 'Sundry Debtors', 'ASSET', 'Current Assets', 'DEBTOR'),
      ('1020', 'Stock in Hand', 'ASSET', 'Current Assets', 'STOCK'),
      ('1025', 'Goods Delivered - Not Invoiced', 'ASSET', 'Current Assets', NULL),
      ('1030', 'Advance to Suppliers', 'ASSET', 'Current Assets', NULL),
      ('1040', 'Subsidy Receivable (Govt)', 'ASSET', 'Current Assets', NULL),
      ('1045', 'Scheme & Incentive Receivable', 'ASSET', 'Current Assets', NULL),
      ('1100', 'Fixed Assets', 'ASSET', 'Fixed Assets', NULL),
      ('2001', 'Sundry Creditors', 'LIABILITY', 'Current Liabilities', 'CREDITOR'),
      ('2005', 'Goods Received - Invoice Pending', 'LIABILITY', 'Current Liabilities', NULL),
      ('2010', 'GST Payable (CGST)', 'LIABILITY', 'Tax Liabilities', 'TAX'),
      ('2011', 'GST Payable (SGST)', 'LIABILITY', 'Tax Liabilities', 'TAX'),
      ('2012', 'GST Payable (IGST)', 'LIABILITY', 'Tax Liabilities', 'TAX'),
      ('2020', 'Advance from Customers', 'LIABILITY', 'Current Liabilities', NULL),
      ('2025', 'Unidentified Receipts', 'LIABILITY', 'Current Liabilities', NULL),
      ('2100', 'Capital Account', 'EQUITY', 'Equity', NULL),
      ('2110', 'Retained Earnings', 'EQUITY', 'Equity', NULL),
      ('3001', 'Sales — Fertilisers', 'INCOME', 'Direct Income', NULL),
      ('3002', 'Sales — Seeds', 'INCOME', 'Direct Income', NULL),
      ('3003', 'Sales — Pesticides', 'INCOME', 'Direct Income', NULL),
      ('3010', 'FMS Subsidy Income', 'INCOME', 'Direct Income', NULL),
      ('3020', 'Other Income', 'INCOME', 'Indirect Income', NULL),
      ('3025', 'Scheme & Incentive Income', 'INCOME', 'Indirect Income', NULL),
      ('4001', 'Purchase — Fertilisers', 'EXPENSE', 'Direct Expenses', NULL),
      ('4002', 'Purchase — Seeds', 'EXPENSE', 'Direct Expenses', NULL),
      ('4003', 'Purchase — Pesticides', 'EXPENSE', 'Direct Expenses', NULL),
      ('4010', 'Freight & Transport', 'EXPENSE', 'Direct Expenses', NULL),
      ('4020', 'Salaries & Wages', 'EXPENSE', 'Indirect Expenses', NULL),
      ('4030', 'Rent & Rates', 'EXPENSE', 'Indirect Expenses', NULL),
      ('4040', 'GST Input Credit (CGST)', 'ASSET', 'Tax Assets', 'TAX'),
      ('4041', 'GST Input Credit (SGST)', 'ASSET', 'Tax Assets', 'TAX'),
      ('4042', 'GST Input Credit (IGST)', 'ASSET', 'Tax Assets', 'TAX'),
      ('4050', 'Transit Loss / Stock Shortage', 'EXPENSE', 'Indirect Expenses', NULL),
      ('4060', 'Bank Charges', 'EXPENSE', 'Indirect Expenses', NULL)
    ) a(code, name, type, grp, ctrl)
  ON CONFLICT (tenant_id, account_code) DO NOTHING;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public._ensure_system_accounts(uuid) FROM PUBLIC, anon, authenticated;

-- VOLATILE now: it may create the missing accounts
CREATE OR REPLACE FUNCTION public._sys_account(p_tenant uuid, p_code text) RETURNS uuid LANGUAGE plpgsql VOLATILE AS $$
DECLARE v uuid;
BEGIN
  SELECT id INTO v FROM chart_of_accounts WHERE tenant_id = p_tenant AND account_code = p_code AND is_active;
  IF v IS NULL AND public._ensure_system_accounts(p_tenant) > 0 THEN
    SELECT id INTO v FROM chart_of_accounts WHERE tenant_id = p_tenant AND account_code = p_code AND is_active;
  END IF;
  IF v IS NULL THEN
    RAISE EXCEPTION 'Account % is missing or switched off. Switch it on in Accounting > Chart of Accounts.', p_code;
  END IF;
  RETURN v;
END $$;
REVOKE ALL ON FUNCTION public._sys_account(uuid, text) FROM PUBLIC, anon, authenticated;

SELECT _ensure_system_accounts(id) FROM tenants;

-- ─── 2. How a purchase item was typed ─────────────────────────
ALTER TABLE purchase_invoice_lines
  ADD COLUMN IF NOT EXISTS discount_type   text NOT NULL DEFAULT 'PERCENT'    CHECK (discount_type IN ('PERCENT', 'AMOUNT')),
  ADD COLUMN IF NOT EXISTS discount_basis  text NOT NULL DEFAULT 'BEFORE_TAX' CHECK (discount_basis IN ('BEFORE_TAX', 'AFTER_TAX')),
  ADD COLUMN IF NOT EXISTS discount_value  numeric(15,4),                     -- as typed: percent or rupees (NULL = discount_percent)
  ADD COLUMN IF NOT EXISTS entered_total   numeric(15,2),                     -- the amount the rate was worked out from, if one was typed
  ADD COLUMN IF NOT EXISTS total_basis     text NOT NULL DEFAULT 'AFTER_TAX'  CHECK (total_basis IN ('BEFORE_TAX', 'AFTER_TAX')),
  ADD COLUMN IF NOT EXISTS round_off       numeric(5,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS round_off_auto  boolean NOT NULL DEFAULT false;
ALTER TABLE purchase_invoices ADD COLUMN IF NOT EXISTS round_off_auto boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN purchase_invoices.round_off IS 'Round-offs of the items + of the whole invoice';

SELECT _patch_function('_entry_cfg(text)', $a$"other_charges","round_off","net_payable","narration"],
      "light":["supplier_invoice_no","supplier_invoice_date",$a$, $n$"other_charges","round_off","round_off_auto","net_payable","narration"],
      "light":["round_off_auto","supplier_invoice_no","supplier_invoice_date",$n$);
SELECT _patch_function('_entry_cfg(text)', $a$"received_qty","free_qty","unit_of_measure","unit_price","discount_percent",$a$,
  $n$"received_qty","free_qty","unit_of_measure","unit_price","discount_type","discount_basis","discount_value","entered_total","total_basis","round_off","round_off_auto","discount_percent",$n$);

-- ─── 3. The year of PI- / PO- / SO- / SQ- numbers is the Indian one ──
SELECT _patch_function('_next_year_number(text,text,text,uuid,uuid)', 'to_char(CURRENT_DATE, ''YYYY'')', 'to_char(ist_today(), ''YYYY'')');
DROP FUNCTION public._patch_function(regprocedure, text, text);
