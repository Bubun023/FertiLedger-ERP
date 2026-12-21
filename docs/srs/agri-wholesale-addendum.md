# SRS Addendum: FertiLedger ERP (Agricultural Inputs Wholesale)

> Written for: the FertiLedger engineering team and the product owner, before database work on these modules starts.
>
> Status: requirements received 2026-12-19, with a gap analysis against the codebase at commit `9666499`.
> Legal points (Aadhaar, DPDP, iFMS/PoS rules) need review by the company's compliance advisor before build.

---

## Part 1: Requirements (as received)

The application should be designed as an Agricultural Inputs Wholesale ERP, not merely a general sales-and-accounting application.

The current government terminology is generally Integrated Fertilizer Management System (iFMS). The Department of Fertilizers describes iFMS as covering dealer registration, stock availability, fertilizer movement and access to MIS and DBT reports. Subsidised fertilizer sales are also tracked through retailer PoS transactions, with purchase details communicated to buyers.

### 1. Agriculture statutory ledger and iFMS reconciliation

A separate module named **Agriculture & Fertilizer Compliance** should maintain a statutory fertilizer ledger containing:

- Company/manufacturer
- Fertilizer name and grade
- Subsidised/non-subsidised classification
- Pack size and UOM
- Batch or lot number
- Opening quantity
- Company purchases
- Receipt at own warehouse
- Receipt at C&F warehouse
- Transfers between locations
- Sale to wholesale dealer
- Sale to retailer
- Sale to farmer/end consumer
- Sales returns
- Purchase returns
- Damaged, shortage and expired quantity
- Closing book stock
- Physical stock
- iFMS stock
- Difference and reconciliation status

**Four-way reconciliation.** For fertilizer items, compare:
1. ERP physical and custody stock
2. Accounting inventory value
3. GST purchase and sales registers
4. iFMS/PoS stock and transaction reports

Formula, location-wise and product-wise:
`Opening stock + receipts + transfers inward − transfers outward − sales − approved losses/returns = closing stock`

The software should identify: ERP receipt missing from iFMS; iFMS receipt missing from ERP; PoS sale missing from ERP invoice; ERP fertilizer sale missing from PoS; quantity mismatch; product/grade mismatch; dealer-ID mismatch; retailer-ID mismatch; warehouse mismatch; opening or closing stock mismatch; subsidy quantity mismatch; GST quantity versus iFMS quantity difference.

The system **must not automatically alter stock** to make reports match. Every difference appears in an **Agriculture Reconciliation Exception Register**.

### 2. C&F warehouse stock

Stock ownership, physical location, stock custodian, accounting ownership and availability for sale are separate.

Location types: Own warehouse; Branch warehouse; Company C&F warehouse (owned by wholesaler, held by C&F); Company depot; In transit; Customer delivery location; Damaged/quarantine location.

Workflow: Company Purchase Invoice → C&F Receipt Confirmation → C&F Stock Ledger → Withdrawal/Delivery Order → Transfer or Direct Dispatch. The wholesaler must not be forced to create a false receipt at their own warehouse.

Purchase accounting: Dr Inventory – C&F Location; Dr Input GST where eligible; Cr Supplier/Company Payable.

Withdrawal from C&F: stock withdrawal request → select C&F location, product, grade, batch, quantity → company delivery order/reference → C&F approval → gate pass → transporter and vehicle → final destination (own warehouse, branch, licensed dealer, retailer, farmer where legally permitted, approved consignee).

Direct delivery from C&F to customer: bill-from and supplier = wholesaler; dispatch-from = C&F warehouse; bill-to = purchasing party; ship-to = actual receiver; stock deducted at C&F; receivable = billed customer; delivery proof = actual recipient; e-way bill = actual movement. **No artificial inward and outward movement through the wholesaler's own warehouse.**

Monthly C&F confirmation: ERP-owned stock at C&F; C&F statement quantity; iFMS quantity; batch-wise differences; goods awaiting acknowledgement; pending withdrawal requests; dispatched but not delivered; C&F handling and storage charges; shortage/damage claims.

### 3. Invoice return and fresh invoice

A posted invoice must never be deleted or given a new date because a party could not sell the fertilizer or complete its subsidy process.

A credit note may be issued against the original invoice for a genuine return or adjustment, and must keep the original invoice reference.

Controlled workflow: Return Request → Compliance Verification → Goods/Custody Verification → Credit Note → iFMS/PoS Adjustment → Fresh Sales Order → Fresh Invoice.

- **Return request** records: original invoice and date; product and quantity; batch; reason; party request letter; subsidy/PoS status; whether goods were delivered; current location; whether the buyer claimed ITC; whether the buyer sold any part; whether goods remain marketable; approving authority.
- **Actual status** is one of: returned physically; never dispatched (still at wholesaler/C&F); delivered but held by buyer; partly sold and partly remaining; invoice reversal only, with no goods returned. Only the actual returned or legally reversed quantity is processed.
- **Actual return:** credit note linked to the original invoice; sales-return receipt; exact batch back to stock; receivable reversed; GST adjusted per rules; buyer ITC declaration recorded; iFMS/PoS updated only through the officially permitted correction process. The original invoice stays permanently visible.
- **Fresh sale** allowed only when: return or cancellation completed; stock restored and available; buyer licence currently valid; buyer eligibility rechecked; quantity permitted; current MRP and tax rate applied; fresh sales order; fresh PoS/iFMS transaction where applicable; fresh dispatch or custody instruction.

**Blocked:** changing the original invoice date; deleting the old invoice; creating stock through a return when goods were not returned; re-invoicing merely to extend a subsidy or claim deadline; re-invoicing quantities already sold by the first buyer; duplicate subsidy claims; duplicate PoS transactions; credit note without original invoice reference; fresh invoice before return approval.

A special override may be given only to a senior compliance administrator, after recorded written approval from the appropriate accountant, company, agriculture authority or other competent authority. The full audit trail is preserved.

### 4. Party classification uses separate statuses

"GST registered" and "agriculture licensed" are **not the same** and are stored separately.

- **GST status:** Regular; Composition; Unregistered; Exempt; Government/institutional; Suspended/cancelled.
- **Fertilizer authorization:** Wholesaler; Retailer; Wholesale and retail; Farmer/end user; Institutional consumer; Cooperative society; FPO; Licence not provided; Licence expired; Licence suspended; Licence verification pending.
- **Other agriculture licences** (each separately): fertilizer; seed; pesticide/insecticide; bio-fertilizer; warehouse/godown approval; other state-specific registration.
- **Each licence holds:** number; category; issuing authority; valid from/until; approved premises; approved districts/areas; approved product categories; document copy; verification date; status; renewal reminder.

**Sales eligibility matrix (checked automatically):**

| Customer type | Fertilizer sale |
|---|---|
| Valid licensed wholesaler | Allowed within licence scope |
| Valid licensed retailer | Allowed within licence scope |
| Farmer/end user | Allowed through applicable retail/PoS process |
| GST registered, agriculture licence absent | Block resale of licence-controlled goods |
| Licence expired | Block |
| Licence suspended | Block |
| Unverified party | Hold for approval |
| Institutional consumer | Allowed only per applicable authorization |

A farmer is an end consumer with their own customer category and workflow, not an "unlicensed party".

### 5. Registered/licensed and non-registered sales reports

Separate reports for: GST registered and licensed; GST unregistered but licensed; GST registered but licence unavailable; licensed wholesale dealers; licensed retailers; farmers/end consumers; cooperative societies; FPOs; institutional consumers; suspended or expired licence transactions; sales made under administrative override.

Each report includes: party name; GSTIN; licence number; licence validity; party category; product/grade; batch; quantity; invoice number/date; dispatch location; PoS/iFMS reference; subsidy value; approval reference.

### 6. Farmer master and farmer purchase register

A dedicated **Farmer Master**, not the ordinary cash-customer account.

**Farmer fields:** application-generated farmer ID; name; father's/spouse's name; mobile; alternate mobile; village; Gram Panchayat; block; district; state; PIN; farmer registration number where available; Aadhaar verification reference or masked Aadhaar; PAN when actually required; Kisan Credit Card number where relevant; landowner/tenant/sharecropper status; landholding area; crop; season; cultivated acreage; land-record reference if required; FPO/cooperative membership; preferred retailer; consent and privacy acknowledgement; document verification status.

**Farmer purchase transaction:** farmer; mobile; crop and season; cultivated area; product and grade; quantity; bag count; batch; MRP per bag; amount payable; subsidy per bag; government-borne subsidy; PoS invoice number; iFMS transaction ID; retailer/dealer ID; sale operator; sale date and time; delivery acknowledgement; GPS/location only where legally required; cancellation or return status.

The ERP must preserve the fields that appear in buyer SMS receipts under the DBT system (invoice number, retailer name, quantity, amount payable, subsidy borne by Government) for reconciliation.

### 7. Aadhaar and PAN security

Aadhaar and PAN must not appear openly on invoices, reports, search results or dashboards.

- Collect Aadhaar only when legally or operationally required.
- Display only the masked form (XXXX-XXXX-1234).
- Encrypt any authorised full number separately.
- Never use Aadhaar as a public primary key.
- Prefer verification reference, VID or permitted offline verification.
- Store masked document copies only.
- Restrict access to authorised roles.
- Keep a consent and purpose record.
- Record who viewed or exported KYC information.
- Apply automatic retention and deletion rules.
- Never store Aadhaar biometrics.
- Mask PAN except for authorised accounting/KYC users.
- Watermark downloaded KYC documents.
- Disable bulk KYC export by default.
- Include privacy notices, purpose-based collection, access controls, retention settings and breach-handling procedures.

### 8. Subsidy and PoS reconciliation ledger

A separate subsidy ledger: product; scheme; company; batch; quantity received; quantity transferred; quantity sold through PoS; subsidy per unit; subsidy value; buyer/farmer; PoS transaction; iFMS transaction; ERP invoice; claim period; claim status; rejection reason; correction reference; pending amount; settled amount.

**Controls:** one ERP invoice line maps to one or more PoS lines; one PoS line cannot be claimed twice; product and quantity must match; retailer/dealer ID must match; a return reverses or adjusts the original mapping; a fresh invoice cannot reuse the old PoS transaction; claim-period closing lock; late-adjustment approval; company statement reconciliation; iFMS import audit history.

### 9. Agriculture dashboards and reports

- **Stock:** grade-wise; company-wise; own-warehouse; C&F-held; custody-versus-ownership; batch-wise; subsidised/non-subsidised; iFMS-versus-ERP; physical-versus-book; in-transit; reserved; pending C&F withdrawal; damaged and shortage.
- **Sales:** licensed dealer sales; farmer sales; registered versus unregistered GST sales; licence-wise; district/block/village-wise; product and crop-wise; season-wise; farmer purchase history; high-quantity buyer; frequent buyer; quantity-per-acre exception; sale above MRP; duplicate farmer/identity warning.
- **Returns and re-invoices:** invoice return register; credit note register; returned quantity versus physical receipt; old-to-fresh invoice mapping; subsidy reversal status; ITC declaration status; re-invoice reason; approving authority; repeat re-invoice warning; party-wise frequent return analysis.

### 10. Revised core architecture

1. Organisation, branch, warehouse and C&F setup
2. Product, fertilizer-grade, seed and pesticide masters
3. Customer, dealer, licence and farmer masters
4. Purchase, GRN and C&F receipt management
5. Owned-stock and custody-stock inventory
6. C&F withdrawal and direct dispatch
7. Sales, Bill-to/Ship-to and farmer PoS sales
8. Sales return, credit note and controlled fresh invoicing
9. iFMS, PoS and Agriculture Ledger reconciliation
10. GST purchase/sales registers and GST reconciliation
11. Receivables, payables, cheques and settlement instruments
12. Complete double-entry accounting
13. Bank reconciliation
14. Subsidy and claim tracking
15. Licence compliance and renewal reminders
16. Farmer KYC and privacy management
17. Audit logs, approvals and statutory-period locking

**Core rule:** stock ownership, physical custody, GST invoicing, fertilizer movement, PoS sale, subsidy claim and actual delivery are separate records, but every one must stay linked and reconcilable.

---

## Part 2: Gap analysis against the current code (commit `9666499`)

Legend: **Present** = built and tested; **Partial** = some of it exists; **Missing** = not built.

| Area | Status | What exists | What is missing |
|---|---|---|---|
| Ownership vs custody (C&F) | Partial | C&F custody and confirmation, withdrawals, gate passes (migrations 044, 045); `vw_cf_stock` derives custody from the ledger | Separate ownership field; batch-wise monthly C&F statement vs iFMS; charges and claims |
| Direct C&F-to-customer dispatch | Partial | Bill-to / ship-to fields exist (6 files) | No direct-dispatch workflow that skips the own warehouse |
| Statutory fertilizer ledger (grade, pack, batch, subsidised flag, all movement types) | Missing | Stock ledger holds raw movements | Statutory report format; subsidised flag; sales-to-dealer / retailer / farmer split |
| Four-way reconciliation | Missing | Accounting, GST and FMS import are separate | Location- and product-wise formula; reconciliation across all four sources |
| Agriculture Reconciliation Exception Register | Missing | FMS import reports MATCHED / QTY_MISMATCH etc. for PoS only (migration 042) | Register covering all exception types in §1; no automatic correction (correct per requirement) |
| Party GST status separated from licences | Present | `parties.gst_status` enum; `licences` table linked to party (016) | — |
| Licence scope (products, districts, premises, document, verification, reminders) | Partial | Licence number, type (FERTILIZER / PESTICIDE / SEED / RETAIL), validity dates, status | Approved products, districts, premises, document copy, verification date, renewal reminder; licence entity types are ORGANISATION / PARTY / BRANCH / LOCATION, not the authorization categories in §4 |
| Party categories (licensed wholesaler, retailer, cooperative, FPO, institutional) | Missing | `party_type` is CUSTOMER / SUPPLIER / CF_AGENT / BOTH | Fertilizer authorization category on the party |
| Sales eligibility check (block / hold on licence status) | Missing | None found (no eligibility logic in the posting functions) | Check in `post_sales_invoice` / `post_farmer_sale`; hold-for-approval state |
| Registered/licensed sales reports | Missing | GST registers exist (GSTR-1, purchase and sales registers) | Licence-status and category breakdowns; override reporting |
| Farmer master (core) | Partial | `farmers`: name, phone, village, land area, Aadhaar last-4 column and encrypted column (migration 013/014) | Father's name, GP, block, district, state, PIN, KCC, landowner status, crop/season, FPO membership, consent record |
| Aadhaar/PAN security | Partial | Last-4 display column; encrypted column (pgcrypto); older `aadhaar_number` deprecated | Access logging for KYC views; retention rules; watermarking; bulk-export block; PAN masking; consent records |
| Sales return and credit note | Partial | Credit notes against the original invoice (038); farmer-sale cancel and reissue (041) | Return request workflow; actual-status classification; return-approval gate |
| Controlled fresh invoice (re-invoice rules) | Missing | Posted documents are immutable (039), so date changes are blocked | Re-invoice checks: stock restored, buyer eligibility, no duplicate PoS; senior override with audit |
| Subsidy ledger | Present (core) / Partial (extensions) | `subsidy_claims` and receipts with posting to account 1040 (043); PoS lines unique per tenant (040) | Per-scheme, per-batch subsidy ledger view; claim-period closing lock; late-adjustment approval; correction references |
| Dashboards / anomaly reports (§9) | Missing | Standard accounting and stock reports | Quantity-per-acre, above-MRP, high-quantity and frequent-buyer reports; duplicate identity warning |
| Privacy / KYC governance | Missing | Audit log framework (010) | Consent, purpose, access log for KYC, retention job, watermark |

**Current code rules this addendum must respect:** posted documents stay immutable (039); stock is written only by posting functions (056); GST arithmetic is in `src/lib/gst.ts`; posting logic is never reimplemented in TypeScript.

---

## Part 3: Proposed build order

Each phase is a separate migration set and a separate commit, and each one ends with tests.

**Status:** Phase A done (migrations 057-058). Phase B done (migration 059): statutory ledger, iFMS stock statement import, physical counts, four-way reconciliation and exception register. Phase C done (migration 060): C&F receipt acknowledgement, ownership and custody view, direct dispatch from C&F with delivery proof, monthly C&F statement against iFMS, shortage and damage claims. Phase D done (migration 061): sales return requests (party letter, reason, buyer ITC and PoS status), compliance check (iFMS correction reference, ITC reversal declaration), goods check with the actual status, admin approval, credit notes for goods only from an approved request, controlled re-invoicing (credited quantity, current GST rate, not before the credit note, same buyer only with an admin override) and a return register. Phase E done (migration 062): extended farmer master, full Aadhaar / PAN encrypted by the app server and shown masked, duplicate-identity block, consent records, logged reveal for authorised users, KYC access log, retention purge and bulk-export switch. KYC documents (migration 064): encrypted upload of Aadhaar / PAN copies, land records, KCC, passbook, consent forms and photos; every download is a PDF watermarked with the user, time, purpose and a copy reference from the access log; identity copies need consent and the sensitive permission; purged on consent withdrawal and retention. Phase F done (migration 063): agri dashboard (stock by custody, farmer and dealer sales, subsidy, open compliance items, anomaly counts, sales by district / block / village / product / crop / season and by buyer type), anomaly reports (quantity per acre, above MRP, high quantity, frequent buyer, duplicate identity) with company thresholds and per-product overrides, and the subsidy claim-period lock with one-time late-adjustment approvals by an admin. Settlements (migration 065, outside the addendum): company scheme settlements (rebates, scheme discounts, turnover incentives and freight claims owed by supplier companies). The entitlement is computed from posted purchases less returns. A claim is booked only when the company accepts it, then settled by credit note (with or without GST) or bank receipt; an admin can write off the balance. Bank guarantees, security deposits and cheque instruments were left out by choice.

1. **Phase A: party and licence compliance (no legal ambiguity).** Fertilizer authorization category on parties; licence scope (approved products, districts, document, verification date, reminder); eligibility check in the sale posting functions with block and hold states; licence-based sales reports.
2. **Phase B: statutory ledger and reconciliation.** Agriculture ledger view by grade, pack, batch and subsidised flag; four-way reconciliation; Agriculture Reconciliation Exception Register. Built from existing ledger, GST registers and FMS import, with no stock change.
3. **Phase C: C&F ownership and direct dispatch.** Ownership field on C&F stock; direct-dispatch workflow that bypasses the own warehouse; monthly C&F confirmation vs iFMS.
4. **Phase D: returns and controlled re-invoicing.** Return request workflow; actual-status classification; return approval gate; re-invoice checks; senior override with audit.
5. **Phase E: farmer master and privacy.** Extended farmer fields; consent record; KYC access log; retention job; PAN and Aadhaar masking rules; bulk-export block. **Needs compliance advice first.**
6. **Phase F: dashboards and anomaly reports.** Quantity-per-acre, above-MRP, high-quantity, frequent-buyer and duplicate-identity reports; subsidy claim-period lock.

## Part 4: Decisions (answered by the product owner on 2026-12-20)

| # | Question | Decision |
|---|---|---|
| 1 | Aadhaar | Store the Aadhaar number, encrypted, and show only the last four digits. Applied in Phase E. |
| 2 | Override authority | Only an admin (Super Admin or Branch Admin) can release a held sale or unblock a blocked one. Unblocking also needs the reference of a written approval. Built in migration 060. |
| 3 | iFMS data | By file upload (as built in migrations 042 and 059). |
| 4 | Licence-controlled goods | Fertilizer: retailers who buy government-subsidised fertilizer to resell to farmers and individuals. Pesticide and seed are not checked at sale time. |

### Original questions

1. **Aadhaar:** should the system store any Aadhaar number at all, or only a verification reference? (Recommendation: verification reference only, plus the masked display.)
2. **Override authority:** which roles can grant the senior compliance override in §3?
3. **iFMS data:** will iFMS data be supplied by file import (as now, migration 042) or by an official interface? The four-way reconciliation depends on this.
4. **Scope of "licence-controlled goods":** which products need a licence check at sale time (the requirement lists fertilizer; confirm pesticide and seed).
