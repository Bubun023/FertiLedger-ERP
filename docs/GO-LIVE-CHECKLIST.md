# FertiLedger ERP: go-live checklist

Work through this in order. Each step says where to do it and how to tell it worked.
Pick the **start date** first, ideally the 1st of a month. The **cut-off date** is the day before it.
All opening balances are counted as at the end of the cut-off date.

---

## A. Before the start date (one-time setup)

### 1. Hosting and security
- [ ] **Vercel:** these environment variables are set for Production:
  - `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SECRET_KEY`
  - `KYC_ENCRYPTION_KEY`
  
  The latest deployment ran after all of them were added.
- [ ] **KYC key backup:** a copy of `KYC_ENCRYPTION_KEY` is kept outside Vercel (password manager, or a sealed note in the office safe). If it is lost, the stored Aadhaar/PAN numbers and KYC documents can never be read again.
- [ ] **Supabase, Authentication, Sign In / Providers:** "Allow new users to sign up" is **off**. Users only join by invitation.
- [ ] **Supabase, Authentication, URL Configuration:** *Site URL* is the live address (for example `https://fertiledger.vercel.app`). The same address with `/**` is under *Redirect URLs*.
- [ ] **Supabase plan:** Pro, so the project is never paused and has daily backups.
- [ ] **All migrations up to 075 applied, on the project the site uses.** In the app, open **Administration, System Check** as an admin: every line should say *Installed*. The page also shows the id of the Supabase project the live site is connected to; it must be the same id as in the address bar of the SQL Editor where you run the migrations.

### 2. Company details
- [ ] **Admin, Settings:** fill in name, GSTIN, PAN, state, **state code** (two digits, the first two of the GSTIN), address, FMS licence no., invoice prefix, FY start month (4 = April). Save.
  - The state code is what decides CGST+SGST or IGST on every sales invoice. Saving now also copies it to the company record.
  - Check in the SQL Editor that the company record has it:
    ```sql
    SELECT legal_name, gstin, state_code FROM organisations;
    ```
- [ ] **E-invoicing:** not needed (turnover is below ₹5 crore). **E-way bills** are still required for goods above ₹50,000 in one consignment. Generate them on the e-way bill portal and type the number into the challan or transfer.

### 3. Chart of accounts and banks
- [ ] **Accounting, Chart of Accounts:** click **Seed Defaults** once. This creates the system accounts that posting needs (1001 Cash, 1010 Debtors, 1020 Stock, 2001 Creditors, GST accounts, 4050, 1045/3025 and others). Add any extra expense or income accounts you use.
- [ ] **Bank, Accounts:** add each bank account. Each one gets its own ledger account (1002-01, 1002-02 and so on).

### 4. Locations
- [ ] **Master Data, Locations:** add every godown, shop, C&F depot and the damaged/expired stock locations.
  - **Location code = the warehouse code used on the iFMS portal**, otherwise iFMS stock files will not match.
  - For a C&F depot: type CF_DEPOT and choose the C&F agent as custodian. Create the agent as a party first.

### 5. Master data (Admin, Import: download each template, fill it, upload)
Upload in this order: **parties, products, farmers**. Bad rows are listed with their line numbers; fix them and upload just those rows again.
- [ ] **Parties:** customers, suppliers, C&F agents. For fertilizer buyers fill:
  - **Fertilizer authorization** (WHOLESALER / RETAILER)
  - **district**
  - **GSTIN or state code**: the state decides interstate vs intrastate on invoices.
- [ ] **Licences** (Master Data, Licences): for every fertilizer buyer, an ACTIVE licence of the right type (retail / wholesale), valid dates, covering the category and their district. Mark it **VERIFIED**. Without this, fertilizer sales to them are blocked or put on hold.
- [ ] **Products:**
  - HSN, GST rate, unit, pack size, MRP.
  - For fertilizers: FMS product code (as on the portal), grade, and the *subsidised* tick.
- [ ] **Farmers** (if you do FMS sales). Aadhaar/PAN can be added later from the farmer screen, with the farmer's consent recorded.

### 6. Opening balances (Admin, Import, opening section, all dated the cut-off date)
This is all-or-nothing: if any row is wrong, nothing is saved, so fix and re-upload.
- [ ] **Opening stock:** product, location, batch no., expiry, qty, cost per unit. Use a physical count taken on the cut-off date.
- [ ] **Party balances:** what each customer owes you (+) and what you owe each supplier, as per your old books / statements.
- [ ] **Other ledger balances:** cash, each bank (as per the bank statement), loans, GST credit carried forward, advances and so on. Stock, debtors, creditors and capital are not entered here; capital is worked out automatically.
- [ ] **Check:**
  - **Accounting, Trial Balance** tallies.
  - **Reports, Balance Sheet** matches your old books on the cut-off date.
  - **Reports, Stock Valuation** shows "Difference ₹0".
  - **Accounting, AR / AP** totals match your old debtors and creditors lists.

### 7. Lock the past
- [ ] **Admin, Periods:** lock every month up to and including the cut-off month, so nobody can post into the old period by mistake. A locked month can be reopened by an admin, with a reason.

### 8. Users
- [ ] **Admin, Users:** invite each person with the right role:
  - SUPER_ADMIN / BRANCH_ADMIN: owner, manager
  - ACCOUNTANT: accounts, purchases, posting
  - SALES_MANAGER: billing
  - STOCK_MANAGER: godown
  - FMS_COMPLIANCE: farmer sales, subsidy
  - VIEWER: read only
- [ ] Copy each invite link and send it on WhatsApp or by email (automatic emails come later, once you have a domain). Links expire after 7 days.
- [ ] Each person logs in once and checks they see only what they should.

---

## B. Day one

- [ ] **One of each, for real:** a purchase invoice (post it), a sales invoice (post it), a farmer sale (if used), a receipt from a customer, a payment to a supplier.
- [ ] **End of day checks:**
  - **Inventory, Ledger** and **Reports, Stock Valuation**: stock went down and up as expected, and the difference is ₹0.
  - **Accounting, Trial Balance** tallies.
  - **Reports, Day Book** shows each document once.
  - **GST, Sales Register / Purchase Register** show today's invoices with the right CGST/SGST or IGST.
- [ ] Anything wrong: do **not** edit posted documents (they are locked). Correct with a credit note, debit note, stock adjustment or journal.

## C. Every month

- [ ] **Bank, Reconciliation:** import the bank statement and match it.
- [ ] **GST:**
  - GSTR-1 and GSTR-3B screens give the figures to file.
  - Compare purchases with GSTR-2B before claiming ITC.
- [ ] **FMS:**
  - Upload the portal file (FMS, Import) and resolve differences (FMS, Reconciliation).
  - Raise subsidy claims (FMS, Subsidy) and close the claim period.
- [ ] **Agri, Reconciliation:**
  - Record physical counts.
  - Upload the iFMS dealer stock report.
  - Run the reconciliation and resolve each difference with a note.
- [ ] **C&F:** monthly statement against the agent's stock (C&F, Monthly).
- [ ] **Stock Valuation:** if it shows a small difference (paise to a few rupees, from unit costs rounded to paise), click **Book rounding difference**. Anything above ₹50 is a real error to find, not rounding.
- [ ] **Admin, Periods:** lock the month once returns are filed.

## D. Keep safe

- Backups: Supabase Pro takes daily backups. Download one occasionally (Database, Backups) and keep it offline.
- Keys: never share `SUPABASE_SECRET_KEY` or `KYC_ENCRYPTION_KEY`, and never paste them into chats or emails.
- People leaving: remove their role in Admin, Users the same day.
