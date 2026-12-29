"use client";

import { useState, useTransition, useMemo, useEffect, useRef } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { ReceiptText, Plus, CheckCircle, AlertTriangle, Users, X, Trash2, Printer, Split, ClipboardList } from "lucide-react";
import { toast } from "sonner";
import {
  createSalesInvoice, postSalesInvoice, recordSaleComplianceOverride, setInvoiceMfmsDd,
  type MfmsDdPending, type OrderToInvoice,
} from "@/actions/sales-invoices";
import { setInvoiceMfmsReceipt } from "@/actions/daily-work";
import { describeSplit, needsSplit, splitLine } from "@/lib/case-split";
import { getStockBalance } from "@/actions/stock-ledger";
import { approveReinvoiceOverride } from "@/actions/sales-returns";
import { approveCreditOverride, loadCreditPosition } from "@/actions/credit";
import { creditOverText, isCreditBlock, overBy, type CreditOver } from "@/lib/credit";
import CreditNotice from "@/components/sales/CreditNotice";
import SendInvoice from "@/components/sales/SendInvoice";
import EntryActions from "@/components/entries/EntryActions";
import { useEntryEdit, correctedToast, EditBanner, EntryNote } from "@/components/entries/useEntryEdit";
import type { EntryForEdit, EntryRight } from "@/lib/entries";
import { cannotInvoiceTogether, invoiceItems, type OpenChallan } from "@/lib/sale-challans";
import { formatCurrency, formatDate, cn } from "@/lib/utils";
import { istToday } from "@/lib/daily-work";
import { resolvePlaceOfSupply, expectedInterstate, supplyTypeMismatch } from "@/lib/gst";
import { useDraftsOnly } from "@/components/layout/StaffRole";

/* ── types ── */
export type InvoiceFormOptions = {
  customers: { id: string; name: string; gstin: string | null; phone: string | null; address: string | null; fertAuthorization: string | null;
               stateCode: string | null; creditDays: number }[];
  /** company's GST state code (organisation state code or GSTIN), null when not set up */
  companyState: string | null;
  locations: { id: string; name: string; code: string | null; isCf: boolean; isRetailCounter: boolean }[];
  products: { id: string; name: string; code: string | null; hsn: string; uom: string; gstRate: number; price: number; category: string;
              unitsPerCase: number | null }[];
};
type StockRow = { product_id: string; location_id: string; batch_id: string | null; balance_qty: number;
                  batch_register: { batch_number: string; expiry_date: string | null } | null };
type Invoice = {
  id: string; invoice_number: string; invoice_date: string;
  invoice_type: string; sale_type: string; status: string;
  customer_id: string | null; customer_name: string | null; customer_gstin: string | null;
  parties: { name: string } | null;
  locations: { name: string; code: string } | null;
  is_interstate: boolean; place_of_supply: string | null;
  taxable_amount: number; cgst_amount: number; sgst_amount: number;
  igst_amount: number; total_gst_amount: number;
  other_charges: number; net_receivable: number;
  amount_received: number | null; outstanding_amount: number | null;
  due_date: string | null; created_at: string; posted_at: string | null;
  so_id: string | null; is_counter_memo: boolean | null; mfms_dd_number: string | null; mfms_receipt_ref: string | null; mfms_receipt_date: string | null;
  cancelled_at: string | null; cancelled_by_name: string | null; cancel_reason: string | null; corrected_at: string | null;
};
type Receivable = {
  customer_id: string; customer_name: string; customer_gstin: string | null;
  invoice_count: number; total_invoiced: number; total_received: number;
  total_outstanding: number; earliest_due_date: string | null;
};
type LineItem = {
  id: number; product_id: string;
  /** the stored item this row corrects */
  row_id?: string;
  /** "" = the dispatch location of the invoice */
  location_id: string; so_line_id: string;
  /** goods that already left on a challan: product, batch, place and unit are fixed */ challan_line_id?: string; challan?: string; challan_max?: number;
  description: string; hsn_code: string;
  batch_id: string; batch_number: string; expiry_date: string;
  qty: string; unit_of_measure: string; unit_price: string;
  mrp: string; discount_percent: string; gst_rate: string;
};

const STATUS_CLASS: Record<string, string> = {
  DRAFT: "badge-warning", POSTED: "badge-success", CANCELLED: "badge-danger",
};
const TYPE_CLASS: Record<string, string> = {
  B2B: "badge-info", B2C_LARGE: "badge", B2C_SMALL: "badge", EXPORT: "badge-warning",
  SEZ: "badge-warning", PROFORMA: "badge",
};
const SALE_TYPES = ["CASH","CREDIT","ADVANCE","SUBSIDY","EXCHANGE"];
const GST_RATES = ["0","5","12","18","28"];
const UOM_LIST = ["BAG","KG","LTR","ML","NOS","BOX","TON","MT","QTL","PKT","SET"];

function blankLine(id: number): LineItem {
  return { id, product_id:"", location_id:"", so_line_id:"", description:"", hsn_code:"", batch_id:"", batch_number:"",
    expiry_date:"", qty:"", unit_of_measure:"BAG", unit_price:"", mrp:"", discount_percent:"0", gst_rate:"0" };
}

export default function SalesInvoicesClient({
  initialInvoices, customerReceivables, options, orders, mfmsPending, initialOrderId, challans, initialChallanIds, isAdmin, right,
}: {
  initialInvoices: Invoice[];
  customerReceivables: Receivable[];
  options: InvoiceFormOptions;
  orders: OrderToInvoice[];
  mfmsPending: MfmsDdPending[];
  /** ?order=<id>: open the form with this sales order loaded */
  initialOrderId?: string;
  /** goods delivered on challans and not invoiced yet; ?challans=<id>,<id> opens the form with them */
  challans: OpenChallan[]; initialChallanIds?: string[];
  isAdmin: boolean;
  /** may this user edit / cancel / delete invoices (migration 084) */
  right: EntryRight;
}) {
  const draftsOnly = useDraftsOnly();
  const router = useRouter();
  const [invoices, setInvoices] = useState(initialInvoices);
  useEffect(() => setInvoices(initialInvoices), [initialInvoices]);
  const [tab, setTab] = useState<"invoices"|"receivables"|"mfms">("invoices");
  const [soId, setSoId] = useState("");
  const [saleType, setSaleType] = useState<string>(SALE_TYPES[0]);
  const [terms, setTerms] = useState("0");
  const counter = options.locations.find((l) => l.isRetailCounter) ?? null;
  const [statusFilter, setStatusFilter] = useState("ALL");
  const [typeFilter, setTypeFilter] = useState("ALL");
  const [search, setSearch] = useState("");
  const [showPanel, setShowPanel] = useState(false);
  const [isInterstate, setIsInterstate] = useState(false);
  const [lines, setLines] = useState<LineItem[]>([blankLine(1)]);
  const edit = useEntryEdit("sales_invoices");
  const old = edit.entry?.header;
  const [isPending, startTransition] = useTransition();
  // bill-to / ship-to / dispatch location (Phase C)
  const [cust, setCust] = useState({ id: "", name: "", gstin: "", phone: "", address: "" });
  const [fromLocation, setFromLocation] = useState("");
  const [shipToId, setShipToId] = useState("");
  // place of supply: typed, else from the customer's GSTIN / state; the Interstate tick follows it
  const [pos, setPos] = useState("");
  const [custState, setCustState] = useState("");
  const effectivePos = resolvePlaceOfSupply(pos, cust.gstin, custState);
  const expected = expectedInterstate(options.companyState, effectivePos);
  const supplyMismatch = supplyTypeMismatch(options.companyState, effectivePos, isInterstate);
  useEffect(() => { if (expected !== null) setIsInterstate(expected); }, [expected]);
  // qty the invoice being corrected holds of a batch: free again once it is taken back
  const heldBatches = edit.entry && edit.posted ? edit.entry.lines.filter((l) => l.batch_id) : [];
  // saleable stock per location, fetched when a location is first used (dispatch location or a line's own)
  const [stock, setStock] = useState<Record<string, StockRow[]>>({});
  const asked = useRef(new Set<string>());
  const location = options.locations.find((l) => l.id === fromLocation);
  function ensureStock(locId: string) {
    if (!locId || asked.current.has(locId)) return;
    asked.current.add(locId);
    startTransition(async () => {
      const rows = await getStockBalance(undefined, locId);
      setStock((m) => ({ ...m, [locId]: rows as unknown as StockRow[] }));
    });
  }
  const optionsFor = <T extends { id: string }>(rows: T[], only: string | undefined) => (only ? rows.filter((r) => r.id === only) : rows);
  const lineLoc = (l: LineItem) => l.location_id || fromLocation;

  function pickCustomer(id: string) {
    const c = options.customers.find((x) => x.id === id);
    setCust(c ? { id: c.id, name: c.name, gstin: c.gstin ?? "", phone: c.phone ?? "", address: c.address ?? "" }
              : { id: "", name: "", gstin: "", phone: "", address: "" });
    setCustState(c?.stateCode ?? "");
    // a party of the master normally buys on credit; CASH books money into the cash account and skips the credit check
    setSaleType(c ? "CREDIT" : "CASH");
    setTerms(String(c?.creditDays ?? 0));   // the due date, and so "past due", follows from this
  }
  function pickLocation(id: string) {
    setFromLocation(id);
    const cf = options.locations.find((l) => l.id === id)?.isCf;
    // a C&F depot dispatches every line itself; lines that followed the old dispatch location lose their batch
    setLines((ls) => ls.map((l) => (l.location_id && !cf) ? l
      : { ...l, location_id: "", batch_id: "", batch_number: "", expiry_date: "" }));
    ensureStock(id);
  }
  function pickLineLocation(lineId: number, locId: string) {
    setLines((ls) => ls.map((l) => l.id !== lineId ? l
      : { ...l, location_id: locId === fromLocation ? "" : locId, batch_id: "", batch_number: "", expiry_date: "" }));
    ensureStock(locId || fromLocation);
  }
  function splitAt(lineId: number) {
    const l = lines.find((x) => x.id === lineId);
    const p = l && options.products.find((x) => x.id === l.product_id);
    if (!l || !p || !counter) return;
    const parts = splitLine({ ...l, qty: parseFloat(l.qty) || 0, locationId: lineLoc(l) }, p.unitsPerCase, counter.id);
    if (parts.length < 2) return;
    ensureStock(counter.id);
    const next = Math.max(...lines.map((x) => x.id)) + 1;
    setLines((ls) => ls.flatMap((x) => x.id !== lineId ? [x] : parts.map(({ qty, locationId, ...rest }, i) => ({
      ...rest, id: i === 0 ? x.id : next + i, row_id: i === 0 ? x.row_id : undefined, qty: String(qty),
      location_id: locationId === fromLocation ? "" : locationId,
      ...(locationId !== lineLoc(x) ? { batch_id: "", batch_number: "", expiry_date: "" } : {}),
    }))));
  }
  function loadOrder(id: string) {
    const o = orders.find((x) => x.id === id);
    setSoId(o ? o.id : "");
    if (!o) return;
    if (o.customer_id) pickCustomer(o.customer_id);
    else { setCust({ id: "", name: o.customer_name ?? "", gstin: "", phone: "", address: "" }); setCustState(""); }
    const head = o.from_location ?? o.lines.find((l) => l.location_id)?.location_id ?? "";
    setFromLocation(head);
    ensureStock(head);
    for (const l of o.lines) if (l.location_id) ensureStock(l.location_id);
    setLines(o.lines.map((l, i) => {
      const p = options.products.find((x) => x.id === l.product_id);
      return {
        ...blankLine(i + 1), product_id: l.product_id, so_line_id: l.id, description: l.description ?? "",
        location_id: l.location_id && l.location_id !== head ? l.location_id : "",
        hsn_code: p?.hsn ?? "", qty: String(l.pending_qty), unit_of_measure: l.unit_of_measure,
        unit_price: String(l.unit_price), discount_percent: String(l.discount_percent), gst_rate: String(l.gst_rate),
      };
    }));
  }
  /* ── goods delivered earlier on challans (migration 088) ── */
  const fromChallan = lines.some((l) => l.challan_line_id);
  const openOfParty = challans.filter((c) => c.party_id === cust.id && !c.draft_invoices && !c.lines.every((l) => lines.some((x) => x.challan_line_id === l.id)));
  function loadChallans(ids: string[]) {
    const list = challans.filter((c) => ids.includes(c.id));
    if (!list.length) { toast.error("Nothing is left to invoice on these challans."); return false; }
    const problem = cannotInvoiceTogether(list);
    if (problem) { toast.error(problem); return false; }
    const { header, items } = invoiceItems(list, options.products);
    pickCustomer(list[0].party_id);
    setSoId(""); setFromLocation(header);
    for (const loc of [header, ...items.map((i) => i.location_id)]) if (loc) ensureStock(loc);
    setLines(items.map((i, k) => ({ ...blankLine(k + 1), ...i, qty: String(i.qty), unit_price: String(i.unit_price), gst_rate: String(i.gst_rate), challan_max: i.qty })));
    return true;
  }
  // arriving from the order screen with ?order=<id>, or from the challans with ?challans=<id>,<id>
  const loadedInitial = useRef(false);
  useEffect(() => {
    if (loadedInitial.current || (!initialOrderId && !initialChallanIds?.length)) return;
    loadedInitial.current = true;
    if (initialChallanIds?.length) { if (loadChallans(initialChallanIds)) setShowPanel(true); return; }
    if (initialOrderId && orders.some((o) => o.id === initialOrderId)) { setShowPanel(true); loadOrder(initialOrderId); }
    else toast.error("That sales order has nothing left to invoice.");
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [initialOrderId]);
  function pickProduct(lineId: number, productId: string) {
    const p = options.products.find((x) => x.id === productId);
    setLines((ls) => ls.map((l) => l.id !== lineId ? l : {
      ...l, product_id: productId, batch_id: "", batch_number: "", expiry_date: "",
      hsn_code: p?.hsn ?? l.hsn_code, unit_of_measure: p?.uom ?? l.unit_of_measure,
      gst_rate: p ? String(p.gstRate) : l.gst_rate, unit_price: p && p.price ? String(p.price) : l.unit_price,
    }));
  }
  function pickBatch(lineId: number, batchId: string) {
    const l0 = lines.find((x) => x.id === lineId);
    const s = (stock[l0 ? lineLoc(l0) : fromLocation] ?? []).find((x) => x.batch_id === batchId);
    setLines((ls) => ls.map((l) => l.id !== lineId ? l : {
      ...l, batch_id: batchId, batch_number: s?.batch_register?.batch_number ?? "", expiry_date: s?.batch_register?.expiry_date ?? "",
    }));
  }

  /* ── stats ── */
  const postedInvoices = invoices.filter(i => i.status === "POSTED");
  const totalOutstanding = postedInvoices.reduce((s, i) => s + (i.outstanding_amount ?? 0), 0);
  const overdueCount = postedInvoices.filter(i =>
    (i.outstanding_amount ?? 0) > 0 && i.due_date && i.due_date < new Date().toISOString().split("T")[0]
  ).length;

  /* ── filters ── */
  const filtered = useMemo(() => invoices.filter(inv => {
    if (statusFilter !== "ALL" && inv.status !== statusFilter) return false;
    if (typeFilter !== "ALL" && inv.invoice_type !== typeFilter) return false;
    if (search) {
      const s = search.toLowerCase();
      return (inv.invoice_number?.toLowerCase().includes(s) ||
        (inv.customer_name ?? "").toLowerCase().includes(s) ||
        (inv.parties?.name ?? "").toLowerCase().includes(s) ||
        (inv.customer_gstin ?? "").toLowerCase().includes(s));
    }
    return true;
  }), [invoices, statusFilter, typeFilter, search]);

  /* ── line totals ── */
  const totals = useMemo(() => {
    let taxable = 0, cgst = 0, sgst = 0, igst = 0;
    for (const l of lines) {
      const qty = parseFloat(l.qty) || 0;
      const price = parseFloat(l.unit_price) || 0;
      const disc = parseFloat(l.discount_percent) || 0;
      const rate = parseFloat(l.gst_rate) || 0;
      const t = qty * price * (1 - disc / 100);
      const gstAmt = (t * rate) / 100;
      taxable += t;
      if (isInterstate) igst += gstAmt;
      else { cgst += gstAmt / 2; sgst += gstAmt / 2; }
    }
    return { taxable, cgst, sgst, igst, total: taxable + cgst + sgst + igst };
  }, [lines, isInterstate]);

  /* ── add/remove lines ── */
  const addLine = () => setLines(ls => [...ls, blankLine(Math.max(0, ...ls.map(l => l.id)) + 1)]);
  const removeLine = (id: number) => setLines(ls => ls.filter(l => l.id !== id));
  const resetForm = () => {
    setLines([blankLine(1)]);
    setCust({ id: "", name: "", gstin: "", phone: "", address: "" });
    setFromLocation(""); setShipToId(""); setPos(""); setCustState(""); setSoId(""); setSaleType(SALE_TYPES[0]); setTerms("0");
    edit.close();
  };
  function closePanel() { setShowPanel(false); if (edit.entry) resetForm(); }

  /* ── correct an invoice ── */
  function fillFrom(e: EntryForEdit) {
    const h = e.header;
    setSoId(h.so_id ?? "");
    setCust({ id: h.customer_id ?? "", name: h.customer_name ?? "", gstin: h.customer_gstin ?? "", phone: h.customer_phone ?? "", address: h.customer_address ?? "" });
    setCustState(h.customer_state_code ?? ""); setPos(h.place_of_supply ?? ""); setIsInterstate(!!h.is_interstate);
    setSaleType(h.sale_type); setTerms(String(h.payment_terms_days ?? 0));
    setFromLocation(h.from_location ?? ""); setShipToId(h.ship_to_customer_id ?? "");
    for (const loc of [h.from_location, ...e.lines.map((l) => l.location_id)]) if (loc) ensureStock(loc);
    const t = (v: unknown) => (v === null || v === undefined ? "" : String(v));
    setLines(e.lines.map((l, i) => ({
      id: i + 1, row_id: l.id, product_id: l.product_id, location_id: t(l.location_id), so_line_id: t(l.so_line_id), challan_line_id: l.challan_line_id ?? undefined, challan: l.challan_line_id ? "delivered earlier" : undefined, description: t(l.description),
      hsn_code: t(l.hsn_code), batch_id: t(l.batch_id), batch_number: t(l.batch_number), expiry_date: t(l.expiry_date), qty: t(l.qty),
      unit_of_measure: l.unit_of_measure, unit_price: t(l.unit_price), mrp: t(l.mrp), discount_percent: t(l.discount_percent), gst_rate: t(l.gst_rate),
    })));
    setShowPanel(true);
  }

  /* ── MFMS DD number (after the sale is entered on the MFMS portal) ── */
  function handleMfmsDd(id: string, num: string, current: string | null) {
    const dd = window.prompt(`${current ? `Change the MFMS DD number of ${num} (now ${current})` : `MFMS DD number for ${num}`}:`, current ?? "")?.trim();
    if (!dd || dd.toUpperCase() === (current ?? "").toUpperCase()) return;
    let reason: string | undefined;
    if (current) {
      reason = window.prompt("Reason for changing it (kept in the invoice history):")?.trim();
      if (!reason) { toast.error("A reason is needed to change an MFMS DD number."); return; }
    }
    startTransition(async () => {
      const res = await setInvoiceMfmsDd(id, dd, reason);
      if (res.success) { toast.success(`${num}: MFMS DD ${dd.toUpperCase()} recorded`); router.refresh(); }
      else toast.error(res.error ?? "Could not record the MFMS DD number.");
    });
  }
  /* A receipt is first entered on the Daily Work screen; here a wrong one is corrected. */
  function handleMfmsReceipt(inv: Invoice) {
    const ref = window.prompt(`Correct the MFMS receipt id of ${inv.invoice_number}:`, inv.mfms_receipt_ref ?? "")?.trim();
    if (!ref) return;
    const date = window.prompt("Receipt date (YYYY-MM-DD):", inv.mfms_receipt_date ?? "")?.trim();
    if (!date || (date === inv.mfms_receipt_date && ref.toUpperCase() === inv.mfms_receipt_ref)) return;
    const reason = window.prompt("Reason for changing it (kept in the invoice history):")?.trim();
    if (!reason) { toast.error("A reason is needed to change an MFMS receipt."); return; }
    startTransition(async () => {
      const res = await setInvoiceMfmsReceipt(inv.id, ref, date, reason);
      if (res.success) { toast.success(`${inv.invoice_number}: MFMS receipt corrected`); router.refresh(); }
      else toast.error(res.error);
    });
  }
  const updateLine = (id: number, key: keyof LineItem, val: string) =>
    setLines(ls => ls.map(l => l.id === id ? { ...l, [key]: val } : l));

  /* ── post invoice ── */
  function warnCredit(name: string, over: CreditOver | undefined) {
    if (over) toast.warning(creditOverText(name, over), { description: "Recorded in Credit Control.", duration: 12000 });
  }
  /** A cash-only customer: an admin may approve here with a reason, anyone else is told whom to ask. Null = not approved. */
  async function approveCredit(id: string, message: string) {
    if (!isAdmin) { toast.error(`${message} It is listed under Sales, Credit Control.`, { duration: 12000 }); return null; }
    const reason = window.prompt(`${message}\n\nTo approve it, enter the reason (at least 10 characters):`);
    if (!reason || reason.trim().length < 10) { toast.error("Not posted: a reason of at least 10 characters is required."); return null; }
    const ok = await approveCreditOverride(id, reason);
    if (!ok.success) { toast.error(ok.error ?? "Could not record the approval."); return null; }
    return postSalesInvoice(id);
  }
  function handlePost(id: string, num: string) {
    const inv = invoices.find((i) => i.id === id);
    const name = inv?.parties?.name ?? inv?.customer_name ?? "The customer";
    startTransition(async () => {
      const pos = inv?.customer_id && inv.sale_type !== "CASH" ? await loadCreditPosition(inv.customer_id) : null;
      const over = pos && !pos.cash_only && overBy(pos, inv!.net_receivable, inv!.sale_type) > 0
        ? `CREDIT LIMIT: ${creditOverText(name, { dues_after: pos.used + inv!.net_receivable, credit_limit: pos.credit_limit, cash_only: false })}\n\nIt can still be posted; the extra credit is recorded with your name.\n\n` : "";
      if (!confirm(`${over}Post invoice ${num}? Stock and accounts are updated.`)) return;
      let res = await postSalesInvoice(id);
      // A fertilizer sale on compliance hold needs a written override from a Super/Branch Admin;
      // a BLOCKED sale also needs the reference of the written approval from the competent authority.
      const held = !res.success && !!res.error?.includes("on hold for compliance approval");
      const blocked = !res.success && !!res.error?.startsWith("Sale blocked");
      if (held || blocked) {
        const reason = window.prompt(
          `${res.error}\n\n${blocked ? "Admins only: to unblock this sale, enter" : "Enter"} the written reason for the override (at least 10 characters):`
        );
        if (!reason || reason.trim().length < 10) {
          toast.error("Posting cancelled: an override reason of at least 10 characters is required.");
          return;
        }
        let approvalRef: string | undefined;
        if (blocked) {
          approvalRef = window.prompt("Reference of the written approval (letter / order number) from the competent authority:")?.trim();
          if (!approvalRef) { toast.error("Posting cancelled: a blocked sale needs the approval reference."); return; }
        }
        const ov = await recordSaleComplianceOverride(id, reason, approvalRef);
        if (!ov.success) { toast.error(ov.error ?? "Could not record the override."); return; }
        res = await postSalesInvoice(id);
      }
      // Fresh invoice of returned goods to the SAME buyer (migration 061): admin override with the written approval reference.
      if (!res.success && res.error?.includes("same buyer needs a senior compliance override")) {
        const reason = window.prompt(`${res.error}\n\nAdmins only: written reason for re-invoicing the same buyer (at least 10 characters):`);
        if (!reason || reason.trim().length < 10) { toast.error("Posting cancelled: a reason of at least 10 characters is required."); return; }
        const approvalRef = window.prompt("Reference of the written approval (accountant / company / agriculture authority):")?.trim();
        if (!approvalRef) { toast.error("Posting cancelled: the approval reference is required."); return; }
        const ov = await approveReinvoiceOverride(id, reason, approvalRef);
        if (!ov.success) { toast.error(ov.error); return; }
        res = await postSalesInvoice(id);
      }
      if (!res.success && isCreditBlock(res.error)) {
        const again = await approveCredit(id, res.error!);
        if (!again) return;
        res = again;
      }
      if (res.success) {
        toast.success(`Invoice ${num} posted. Stock updated.`);
        warnCredit(name, res.creditOver);
        setInvoices(prev => prev.map(i => i.id === id ? { ...i, status: "POSTED" } : i));
        router.refresh();
      } else toast.error(res.error ?? "Failed to post.");
    });
  }

  /* ── create invoice ── */
  function handleCreate(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const fd = new FormData(e.currentTarget);
    fd.set("is_interstate", isInterstate ? "true" : "false");
    if (supplyMismatch) { toast.error(supplyMismatch); return; }
    if (!fromLocation) { toast.error("Choose the dispatch location"); return; }
    if (location?.isCf && (!String(fd.get("cf_delivery_order_ref") ?? "").trim() || !String(fd.get("cf_withdrawal_req_no") ?? "").trim())) {
      toast.error("Dispatch from a C&F depot needs the company delivery order and the C&F withdrawal request number");
      return;
    }
    if (soId) fd.set("so_id", soId);
    if (!edit.apply(fd)) return;
    fd.set("lines", JSON.stringify(lines.map(l => ({
      id: l.row_id,
      product_id: l.product_id, location_id: l.location_id || undefined, so_line_id: l.so_line_id || undefined, challan_line_id: l.challan_line_id,
      description: l.description, hsn_code: l.hsn_code,
      batch_id: l.batch_id || undefined, batch_number: l.batch_number, expiry_date: l.expiry_date,
      qty: parseFloat(l.qty) || 0, unit_of_measure: l.unit_of_measure,
      unit_price: parseFloat(l.unit_price) || 0, mrp: parseFloat(l.mrp) || undefined,
      discount_percent: parseFloat(l.discount_percent) || 0, gst_rate: parseFloat(l.gst_rate) || 0,
    }))));
    startTransition(async () => {

      let res = await createSalesInvoice(undefined as never, fd);
      if (edit.entry && !res.success && isAdmin && isCreditBlock(res.error)) {
        const why = window.prompt(`${res.error}\n\nTo approve it, enter the reason (at least 10 characters):`);
        if (!why || why.trim().length < 10) { toast.error("Not saved: a reason of at least 10 characters is required."); return; }
        fd.set("entry_credit_reason", why.trim());
        res = await createSalesInvoice(undefined as never, fd);
      }
      if (res.success) {
        if (res.corrected) correctedToast(res.invoiceNumber, res.freed);
        else toast.success(`Invoice ${res.invoiceNumber} created.`);
        warnCredit(cust.name || "The customer", res.creditOver);
        setShowPanel(false);
        resetForm();
        router.refresh();
      } else {
        toast.error(res.error ?? "Failed to create invoice.");
      }
    });
  }

  return (
    <div className="max-w-7xl mx-auto space-y-6">
      {/* Header */}
      <div className="page-header">
        <div>
          <h1 className="page-title">Tax Invoices</h1>
          <p className="page-subtitle">GST B2B and B2C statutory invoices — tax computed from HSN × customer GST status</p>
        </div>
        <div className="flex gap-2">
          <Link href="/sales/counter" className="btn border border-surface-border text-ink-muted hover:bg-surface-subtle flex items-center gap-2">
            <ReceiptText className="w-4 h-4" /> Counter Sale
          </Link>
          <button onClick={() => { if (edit.entry) resetForm(); setShowPanel(true); }} className="btn btn-primary flex items-center gap-2">
            <Plus className="w-4 h-4" /> New Invoice
          </button>
        </div>
      </div>

      {/* Stats */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div className="card p-4">
          <p className="text-xs text-ink-muted uppercase tracking-wide">Total Invoices</p>
          <p className="text-2xl font-bold text-ink mt-1">{invoices.length}</p>
        </div>
        <div className="card p-4">
          <p className="text-xs text-ink-muted uppercase tracking-wide">Posted</p>
          <p className="text-2xl font-bold text-leaf-700 mt-1">{postedInvoices.length}</p>
        </div>
        <div className={cn("card p-4", totalOutstanding > 0 ? "border-red-300 bg-red-50" : "")}>
          <p className="text-xs text-ink-muted uppercase tracking-wide">Total Outstanding</p>
          <p className={cn("text-2xl font-bold mt-1", totalOutstanding > 0 ? "text-red-600" : "text-ink")}>
            {formatCurrency(totalOutstanding)}
          </p>
        </div>
        <div className={cn("card p-4", overdueCount > 0 ? "border-red-300 bg-red-50" : "")}>
          <p className="text-xs text-ink-muted uppercase tracking-wide">Overdue</p>
          <p className={cn("text-2xl font-bold mt-1", overdueCount > 0 ? "text-red-600" : "text-ink")}>
            {overdueCount}
          </p>
        </div>
      </div>

      {/* Tabs */}
      <div className="tab-row flex gap-1 border-b border-surface-border">
        {(["invoices","receivables","mfms"] as const).map(t => (
          <button key={t} onClick={() => setTab(t)}
            className={cn("px-4 py-2 text-sm font-medium border-b-2 -mb-px transition-colors", tab === t
              ? "border-leaf-700 text-leaf-700"
              : "border-transparent text-ink-muted hover:text-ink")}>
            {t === "invoices" ? `Invoices (${invoices.length})` : t === "receivables" ? `Receivables (${customerReceivables.length})`
              : <span className={mfmsPending.length ? "text-amber-700" : ""}>MFMS DD pending ({mfmsPending.length})</span>}
          </button>
        ))}
      </div>

      {tab === "invoices" && (
        <>
          {/* Filters */}
          <div className="flex flex-wrap gap-3 items-center">
            <input value={search} onChange={e => setSearch(e.target.value)} placeholder="Search invoice, customer, GSTIN…"
              className="border border-surface-border rounded-lg px-3 py-2 text-sm w-72 focus:outline-none focus:ring-2 focus:ring-leaf-600" />
            <div className="flex flex-wrap gap-1">
              {["ALL","DRAFT","POSTED","CANCELLED"].map(s => (
                <button key={s} onClick={() => setStatusFilter(s)}
                  className={cn("px-3 py-1.5 text-xs font-medium rounded-lg border transition-colors", statusFilter === s
                    ? "bg-navy-950 text-white border-navy-950"
                    : "border-surface-border text-ink-muted hover:bg-surface-subtle")}>
                  {s}
                </button>
              ))}
            </div>
            <div className="flex flex-wrap gap-1">
              {["ALL","B2B","B2C_LARGE","B2C_SMALL","EXPORT"].map(t => (
                <button key={t} onClick={() => setTypeFilter(t)}
                  className={cn("px-3 py-1.5 text-xs font-medium rounded-lg border transition-colors", typeFilter === t
                    ? "bg-navy-950 text-white border-navy-950"
                    : "border-surface-border text-ink-muted hover:bg-surface-subtle")}>
                  {t}
                </button>
              ))}
            </div>
          </div>

          {/* Table */}
          {filtered.length === 0 ? (
            <div className="card p-12 flex flex-col items-center gap-4 text-center">
              <div className="p-4 rounded-2xl bg-surface-subtle"><ReceiptText className="w-8 h-8 text-ink-faint" strokeWidth={1.5} /></div>
              <p className="text-sm text-ink-muted">No invoices found</p>
            </div>
          ) : (
            <div className="card overflow-x-auto">
              <table className="data-table w-full text-sm">
                <thead>
                  <tr>
                    <th>Invoice No</th><th>Date</th><th>Type</th><th>Customer</th><th>GSTIN</th>
                    <th>Location</th><th>Taxable</th><th>GST</th><th>Net Receivable</th>
                    <th>Outstanding</th><th>Due</th><th>MFMS DD</th><th>Status</th><th>Action</th>
                  </tr>
                </thead>
                <tbody>
                  {filtered.map(inv => {
                    const gstDisplay = inv.is_interstate
                      ? `IGST ${formatCurrency(inv.igst_amount)}`
                      : `CGST ${formatCurrency(inv.cgst_amount)} / SGST ${formatCurrency(inv.sgst_amount)}`;
                    const isOverdue = (inv.outstanding_amount ?? 0) > 0 &&
                      inv.due_date && inv.due_date < new Date().toISOString().split("T")[0];
                    return (
                      <tr key={inv.id}>
                        <td className="font-mono text-leaf-700 text-xs whitespace-nowrap">
                          {inv.invoice_number}
                          {inv.is_counter_memo && <span className="badge ml-1 text-[10px]" title="Retail counter memo">CM</span>}
                        </td>
                        <td>{formatDate(inv.invoice_date)}</td>
                        <td><span className={cn("badge text-xs", TYPE_CLASS[inv.invoice_type] ?? "badge")}>{inv.invoice_type}</span></td>
                        <td className="max-w-[160px] truncate">{inv.parties?.name ?? inv.customer_name ?? "—"}</td>
                        <td className="font-mono text-xs text-ink-muted">{inv.customer_gstin ?? "—"}</td>
                        <td className="text-xs text-ink-muted">{inv.locations?.name ?? "—"}</td>
                        <td className="text-right">{formatCurrency(inv.taxable_amount)}</td>
                        <td className="text-right text-xs text-ink-muted">{gstDisplay}</td>
                        <td className="text-right font-medium">{formatCurrency(inv.net_receivable)}</td>
                        <td className={cn("text-right font-medium", (inv.outstanding_amount ?? 0) > 0 ? "text-red-600" : "text-ink-muted")}>
                          {formatCurrency(inv.outstanding_amount ?? 0)}
                        </td>
                        <td className={cn("text-xs", isOverdue ? "text-red-600 font-medium" : "text-ink-muted")}>
                          {inv.due_date ? formatDate(inv.due_date) : "—"}
                        </td>
                        <td className="text-xs">
                          {inv.is_counter_memo || inv.status === "CANCELLED" || (draftsOnly && !inv.mfms_dd_number) ? <span className="text-ink-faint">—</span> : draftsOnly ? <span className="font-mono">{inv.mfms_dd_number}</span> : (
                            <button onClick={() => handleMfmsDd(inv.id, inv.invoice_number, inv.mfms_dd_number)} disabled={isPending}
                              title={inv.mfms_dd_number ? "Change the MFMS DD number" : "Record the MFMS DD number"}
                              className={cn("font-mono hover:underline disabled:opacity-50", inv.mfms_dd_number ? "text-ink" : "text-leaf-700")}>
                              {inv.mfms_dd_number ?? "+ Add"}
                            </button>
                          )}
                          {inv.mfms_receipt_ref && !draftsOnly && (
                            <button onClick={() => handleMfmsReceipt(inv)} disabled={isPending} title="Correct the MFMS receipt"
                              className="block font-mono text-ink-muted hover:underline disabled:opacity-50">
                              Receipt {inv.mfms_receipt_ref}
                            </button>
                          )}
                        </td>
                        <td><span className={cn("badge text-xs", STATUS_CLASS[inv.status] ?? "badge")}>{inv.status}</span><EntryNote row={inv} /></td>
                        <td className="whitespace-nowrap">
                          {inv.status === "DRAFT" && !draftsOnly && (
                            <button onClick={() => handlePost(inv.id, inv.invoice_number)} disabled={isPending}
                              className="text-xs px-2 py-1 bg-leaf-700 text-white rounded hover:bg-leaf-700/90 disabled:opacity-50">
                              Post
                            </button>
                          )}
                          <Link href={`/sales/invoices/${inv.id}/print`} target="_blank" title="Print" aria-label={`Print ${inv.invoice_number}`}
                            className="ml-1 inline-flex items-center rounded p-1 text-ink-muted hover:bg-surface-subtle hover:text-ink">
                            <Printer className="w-4 h-4" />
                          </Link>
                          {inv.status === "POSTED" && <SendInvoice invoiceId={inv.id} invoiceNumber={inv.invoice_number} />}
                          <EntryActions type="sales_invoices" id={inv.id} number={inv.invoice_number} status={inv.status} right={right}
                            busy={edit.opening} onEdit={() => edit.open(inv.id, fillFrom)} />
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {tab === "receivables" && (
        <div className="card overflow-x-auto">
          {customerReceivables.length === 0 ? (
            <div className="p-12 flex flex-col items-center gap-4 text-center">
              <Users className="w-8 h-8 text-ink-faint" />
              <p className="text-sm text-ink-muted">No outstanding receivables</p>
            </div>
          ) : (
            <table className="data-table w-full text-sm">
              <thead>
                <tr>
                  <th>Customer</th><th>GSTIN</th><th>Invoices</th>
                  <th>Total Invoiced</th><th>Total Received</th><th>Outstanding</th><th>Earliest Due</th>
                </tr>
              </thead>
              <tbody>
                {customerReceivables.map(r => {
                  const isOverdue = r.earliest_due_date && r.earliest_due_date < new Date().toISOString().split("T")[0];
                  return (
                    <tr key={r.customer_id}>
                      <td className="font-medium">{r.customer_name}</td>
                      <td className="font-mono text-xs text-ink-muted">{r.customer_gstin ?? "—"}</td>
                      <td className="text-center">{r.invoice_count}</td>
                      <td className="text-right">{formatCurrency(r.total_invoiced)}</td>
                      <td className="text-right text-leaf-700">{formatCurrency(r.total_received)}</td>
                      <td className={cn("text-right font-semibold", r.total_outstanding > 0 ? "text-red-600" : "")}>
                        {formatCurrency(r.total_outstanding)}
                      </td>
                      <td className={cn("text-xs", isOverdue ? "text-red-600 font-medium" : "text-ink-muted")}>
                        {r.earliest_due_date ? formatDate(r.earliest_due_date) : "—"}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === "mfms" && (
        <div className="card overflow-x-auto">
          <p className="px-4 pt-4 text-xs text-ink-muted">
            Posted fertilizer invoices whose sale has not yet been entered on the MFMS portal (no DD number recorded). Oldest first.
          </p>
          {mfmsPending.length === 0 ? (
            <div className="p-12 text-center text-sm text-ink-muted">Every posted fertilizer invoice has its MFMS DD number.</div>
          ) : (
            <table className="data-table w-full text-sm">
              <thead><tr><th>Invoice No</th><th>Date</th><th>Customer</th><th>Fertilizer qty</th><th>Net Receivable</th><th>Days pending</th><th></th></tr></thead>
              <tbody>
                {mfmsPending.map((r) => (
                  <tr key={r.id}>
                    <td className="font-mono text-xs text-leaf-700">{r.invoice_number}</td>
                    <td>{formatDate(r.invoice_date)}</td>
                    <td className="max-w-[220px] truncate">{r.customer_name ?? "—"}</td>
                    <td className="text-right">{Number(r.fertilizer_qty).toLocaleString("en-IN")}</td>
                    <td className="text-right">{formatCurrency(r.net_receivable)}</td>
                    <td className={cn("text-right", r.days_pending > 1 ? "font-semibold text-red-600" : "")}>{r.days_pending}</td>
                    <td>
                      {!draftsOnly && <button onClick={() => handleMfmsDd(r.id, r.invoice_number, null)} disabled={isPending}
                        className="text-xs px-2 py-1 border border-leaf-700 text-leaf-700 rounded hover:bg-leaf-700/10 disabled:opacity-50">
                        Add DD no
                      </button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {/* ── New Invoice Slide-over ── */}
      {showPanel && (
        <>
          <div className="fixed inset-0 bg-black/40 z-40" onClick={closePanel} />
          <div className="fixed inset-y-0 right-0 z-50 w-full max-w-2xl bg-white shadow-xl flex flex-col">
            <div className="flex items-center justify-between px-6 py-4 border-b border-surface-border">
              <div>
                <h2 className="text-base font-semibold text-ink">{edit.entry ? "Edit Invoice" : "New Tax Invoice"}</h2>
                <p className="text-xs text-ink-muted">GST type auto-determined from GSTIN + amount</p>
              </div>
              <button onClick={closePanel} aria-label="Close" className="text-ink-muted hover:text-ink">
                <X className="w-5 h-5" />
              </button>
            </div>

            <form key={edit.entry?.id ?? "new"} onSubmit={handleCreate} className="flex-1 overflow-y-auto px-6 py-4 space-y-5">
              <EditBanner edit={edit} />
              {orders.length > 0 && !edit.entry && (
                <div className="flex items-center gap-3 p-3 rounded-lg border border-surface-border">
                  <ClipboardList className="w-4 h-4 text-ink-muted shrink-0" />
                  <label htmlFor="inv-order" className="text-sm font-medium text-ink whitespace-nowrap">Invoice a sales order</label>
                  <select id="inv-order" value={soId} onChange={e => { if (e.target.value) loadOrder(e.target.value); else { setSoId(""); resetForm(); } }}
                    className="flex-1 border border-surface-border rounded-lg px-3 py-1.5 text-sm">
                    <option value="">None (direct invoice)</option>
                    {orders.map(o => (
                      <option key={o.id} value={o.id}>{o.order_number} · {o.customer_name ?? ""} · {o.lines.length} line{o.lines.length === 1 ? "" : "s"} pending</option>
                    ))}
                  </select>
                </div>
              )}
              {/* Interstate toggle */}
              <div className="flex items-center gap-3 p-3 bg-surface-subtle rounded-lg">
                <input type="checkbox" id="is_interstate" checked={isInterstate}
                  onChange={e => setIsInterstate(e.target.checked)}
                  className="w-4 h-4 accent-leaf-700" />
                <label htmlFor="is_interstate" className="text-sm font-medium text-ink cursor-pointer">
                  Interstate Sale (IGST applies instead of CGST+SGST)
                </label>
                <span className="ml-auto text-xs text-ink-muted">
                  {expected === null
                    ? (options.companyState ? "Set by hand: no place of supply yet" : "Set by hand: company state not set up")
                    : `Company state ${options.companyState} · place of supply ${effectivePos}`}
                </span>
              </div>
              {supplyMismatch && (
                <div className="flex items-start gap-2 p-3 rounded-lg border border-amber-300 bg-amber-50 text-sm text-amber-900">
                  <AlertTriangle className="w-4 h-4 mt-0.5 shrink-0" />
                  <span>{supplyMismatch} The invoice cannot be saved like this.</span>
                </div>
              )}

              {/* Header fields */}
              <div className="grid grid-cols-2 gap-4">
                <div>
                  <label className="form-label">Invoice Date *</label>
                  <input name="invoice_date" type="date" required defaultValue={old?.invoice_date ?? istToday()}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Sale Type</label>
                  <select name="sale_type" value={saleType} onChange={e => setSaleType(e.target.value)} className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600">
                    {SALE_TYPES.map(t => <option key={t}>{t}</option>)}
                  </select>
                </div>
                <div className="col-span-2">
                  <label className="form-label">Bill to (customer)</label>
                  <select name="customer_id" value={cust.id} onChange={e => pickCustomer(e.target.value)}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600">
                    {!fromChallan && <option value="">Walk-in / cash customer (type the name below)</option>}
                    {optionsFor(options.customers, fromChallan ? cust.id : undefined).map(c => (
                      <option key={c.id} value={c.id}>{c.name}{c.gstin ? ` · ${c.gstin}` : ""}{c.fertAuthorization ? ` · ${c.fertAuthorization}` : ""}</option>
                    ))}
                  </select>
                </div>
                {cust.id && !edit.entry && openOfParty.length > 0 && (
                  <div className="col-span-2 flex flex-wrap items-center justify-between gap-2 rounded-lg border border-amber-300 bg-amber-50 p-3 text-sm text-amber-900">
                    <span>{openOfParty.length === 1 ? "A challan" : `${openOfParty.length} ${fromChallan ? "more " : ""}challans`} of this party {openOfParty.length === 1 ? "is" : "are"} not invoiced yet. Those goods have already left the stock.</span>
                    <button type="button" className="font-medium underline" onClick={() => loadChallans(challans.filter((c) => c.party_id === cust.id && !c.draft_invoices).map((c) => c.id))}>Invoice {fromChallan ? "all of them" : "them here"}</button>
                  </div>
                )}
                {cust.id && <div className="col-span-2"><CreditNotice partyId={cust.id} amount={totals.total} saleType={saleType} what="invoice"
                  booked={edit.posted && old?.customer_id === cust.id && old?.sale_type !== "CASH" ? Number(old?.net_receivable ?? 0) : 0} /></div>}
                <div>
                  <label className="form-label">Customer Name</label>
                  <input name="customer_name" value={cust.name} onChange={e => setCust({ ...cust, name: e.target.value })}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Customer GSTIN</label>
                  <input name="customer_gstin" maxLength={15} placeholder="15-char GSTIN or blank for B2C"
                    value={cust.gstin} onChange={e => setCust({ ...cust, gstin: e.target.value.toUpperCase() })}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm font-mono focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Customer Phone</label>
                  <input name="customer_phone" type="tel" value={cust.phone} onChange={e => setCust({ ...cust, phone: e.target.value })}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Place of Supply (State Code)</label>
                  <input name="place_of_supply" maxLength={2} value={pos}
                    onChange={e => setPos(e.target.value.replace(/\D/g, ""))}
                    placeholder={effectivePos ? `${effectivePos} (from customer)` : "e.g. 07"}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm font-mono focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div className={edit.entry ? "hidden" : undefined}>
                  <label className="form-label" htmlFor="inv-mfms-dd">MFMS DD number</label>
                  <input id="inv-mfms-dd" name="mfms_dd_number" maxLength={30} placeholder="Can be added after posting"
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm font-mono uppercase focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <input type="hidden" name="customer_address" value={cust.address} />
                <input type="hidden" name="customer_state_code" value={custState} />
                <div className="col-span-2">
                  <label className="form-label">Dispatch from *</label>
                  <select name="from_location" required value={fromLocation} onChange={e => pickLocation(e.target.value)}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600">
                    {!fromChallan && <option value="">Choose the godown / C&amp;F depot…</option>}
                    {optionsFor(options.locations, fromChallan ? fromLocation : undefined).map(l => (
                      <option key={l.id} value={l.id}>{l.name}{l.code ? ` (${l.code})` : ""}{l.isCf ? " · C&F depot (direct dispatch)" : ""}</option>
                    ))}
                  </select>
                </div>
                {location?.isCf && (
                  <div className="col-span-2 grid grid-cols-2 gap-4 p-3 rounded-lg border border-leaf-200 bg-leaf-50">
                    <p className="col-span-2 text-xs text-ink-muted">
                      Direct dispatch from the C&amp;F depot: stock leaves the depot only, with no movement through our godown.
                    </p>
                    <div>
                      <label className="form-label">Company delivery order / release ref *</label>
                      <input name="cf_delivery_order_ref" maxLength={100} defaultValue={old?.cf_delivery_order_ref ?? ""}
                        className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                    </div>
                    <div>
                      <label className="form-label">C&amp;F withdrawal request no *</label>
                      <input name="cf_withdrawal_req_no" maxLength={100} defaultValue={old?.cf_withdrawal_req_no ?? ""}
                        className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                    </div>
                  </div>
                )}
                <div>
                  <label className="form-label">Ship to (if a different receiver)</label>
                  <select name="ship_to_customer_id" value={shipToId} onChange={e => setShipToId(e.target.value)}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600">
                    <option value="">Same as bill to</option>
                    {options.customers.filter(c => c.id !== cust.id).map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                  </select>
                </div>
                <div>
                  <label className="form-label">E-way bill no</label>
                  <input name="eway_bill_number" maxLength={20} defaultValue={old?.eway_bill_number ?? ""}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm font-mono focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div className="col-span-2">
                  <label className="form-label">Ship-to address</label>
                  <input name="ship_to_address" maxLength={500} defaultValue={old?.ship_to_address ?? ""} placeholder="Where the goods are actually delivered"
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Payment Terms (days)</label>
                  <input name="payment_terms_days" type="number" min={0} value={terms} onChange={e => setTerms(e.target.value)}
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Other Charges (₹)</label>
                  <input name="other_charges" type="number" min={0} defaultValue={old?.other_charges ?? 0} step="0.01"
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
                <div>
                  <label className="form-label">Round Off (₹)</label>
                  <input name="round_off" type="number" defaultValue={old?.round_off ?? 0} step="0.01"
                    className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
                </div>
              </div>
              <div>
                <label className="form-label">Narration</label>
                <textarea name="narration" rows={2} defaultValue={old?.narration ?? ""}
                  className="w-full border border-surface-border rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-leaf-600" />
              </div>

              {/* Line items */}
              <div>
                <div className="flex items-center justify-between mb-2">
                  <p className="text-sm font-semibold text-ink">Line Items</p>
                  <button type="button" onClick={addLine}
                    className="text-xs px-2 py-1 border border-leaf-700 text-leaf-700 rounded hover:bg-leaf-700/10">
                    + Add Row
                  </button>
                </div>
                <div className="space-y-3">
                  {lines.map(l => (
                    <div key={l.id} className="border border-surface-border rounded-lg p-3 bg-surface-subtle space-y-3">
                      {l.challan_line_id && <p className="text-xs font-medium text-leaf-700">Delivered on challan{l.challan && l.challan_max ? ` ${l.challan}: ${l.challan_max.toLocaleString("en-IN")} ${l.unit_of_measure} to invoice` : ""}. The goods have left the stock already.
                        {l.challan_max && parseFloat(l.qty) > l.challan_max ? <span className="block text-red-700">More than was delivered.</span> : null}</p>}
                      <div className="grid grid-cols-3 gap-2">
                        <div className="col-span-2">
                          <label className="form-label text-xs">Product *</label>
                          <select value={l.product_id} onChange={e => pickProduct(l.id, e.target.value)} required
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600">
                            {!l.challan_line_id && <option value="">Choose…</option>}
                            {optionsFor(options.products, l.challan_line_id && l.product_id).map(p => <option key={p.id} value={p.id}>{p.name}{p.code ? ` (${p.code})` : ""}</option>)}
                          </select>
                        </div>
                        <div>
                          <label className="form-label text-xs">HSN *</label>
                          <input value={l.hsn_code} onChange={e => updateLine(l.id, "hsn_code", e.target.value)} required
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs font-mono focus:outline-none focus:ring-1 focus:ring-leaf-600" />
                        </div>
                        <div>
                          <label className="form-label text-xs">Stock from</label>
                          <select value={l.location_id || fromLocation} onChange={e => pickLineLocation(l.id, e.target.value)}
                            disabled={!fromLocation || !!location?.isCf}
                            title={location?.isCf ? "A C&F direct dispatch sends every line from the depot" : undefined}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600 disabled:opacity-60">
                            {!fromLocation && <option value="">Dispatch location first</option>}
                            {optionsFor(options.locations, l.challan_line_id && lineLoc(l)).filter(x => location?.isCf ? x.id === fromLocation : !x.isCf).map(x => (
                              <option key={x.id} value={x.id}>{x.name}{x.isRetailCounter ? " (counter)" : ""}</option>
                            ))}
                          </select>
                        </div>
                        <div className="col-span-2">
                          <label className="form-label text-xs">Batch (stock at that location)</label>
                          <select value={l.batch_id} onChange={e => pickBatch(l.id, e.target.value)} disabled={!lineLoc(l) || !l.product_id}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600 disabled:opacity-60">
                            {!(l.challan_line_id && l.batch_id) && <option value="">{!lineLoc(l) ? "Choose the dispatch location first" : "No batch / choose…"}</option>}
                            {(l.challan_line_id ? [] : stock[lineLoc(l)] ?? []).filter(s => s.product_id === l.product_id && s.batch_id).map(s => (
                              <option key={s.batch_id!} value={s.batch_id!}>
                                {s.batch_register?.batch_number ?? "batch"} · {Number(s.balance_qty).toLocaleString("en-IN")} available
                                {s.batch_register?.expiry_date ? ` · exp ${formatDate(s.batch_register.expiry_date)}` : ""}
                              </option>
                            ))}
                            {/* the batch the row has now may be sold out: it is still this invoice's */}
                            {l.batch_id && (l.challan_line_id || !(stock[lineLoc(l)] ?? []).some(s => s.batch_id === l.batch_id)) && <option value={l.batch_id}>{l.batch_number || "this invoice's batch"}</option>}
                          </select>
                          {(() => {
                            const held = heldBatches.filter(b => b.batch_id === l.batch_id && l.batch_id && !l.challan_line_id && !b.challan_line_id).reduce((n, b) => n + Number(b.qty), 0);
                            return held > 0 && <p className="mt-1 text-[11px] text-ink-muted">This invoice already holds {held.toLocaleString("en-IN")} of this batch, on top of what is available.</p>;
                          })()}
                        </div>
                      </div>
                      <div className="grid grid-cols-4 gap-2">
                        <div>
                          <label className="form-label text-xs">Qty *</label>
                          <input value={l.qty} onChange={e => updateLine(l.id, "qty", e.target.value)}
                            type="number" min={0} step="any" required
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600" />
                        </div>
                        <div>
                          <label className="form-label text-xs">UoM</label>
                          <select value={l.unit_of_measure} onChange={e => updateLine(l.id, "unit_of_measure", e.target.value)}
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600">
                            {(l.challan_line_id ? [l.unit_of_measure] : UOM_LIST).map(u => <option key={u}>{u}</option>)}
                          </select>
                        </div>
                        <div>
                          <label className="form-label text-xs">Unit Price *</label>
                          <input value={l.unit_price} onChange={e => updateLine(l.id, "unit_price", e.target.value)}
                            type="number" min={0} step="any" required
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600" />
                        </div>
                        <div>
                          <label className="form-label text-xs">Disc %</label>
                          <input value={l.discount_percent} onChange={e => updateLine(l.id, "discount_percent", e.target.value)}
                            type="number" min={0} max={100} step="any"
                            className="w-full border border-surface-border rounded px-2 py-1.5 text-xs focus:outline-none focus:ring-1 focus:ring-leaf-600" />
                        </div>
                      </div>
                      <div className="flex items-center justify-between gap-2">
                        <div className="flex gap-2 items-center">
                          <label className="form-label text-xs mb-0">GST%</label>
                          <div className="flex gap-1">
                            {GST_RATES.map(r => (
                              <button key={r} type="button" onClick={() => updateLine(l.id, "gst_rate", r)}
                                className={cn("px-2 py-0.5 text-xs rounded border", l.gst_rate === r
                                  ? "bg-navy-950 text-white border-navy-950"
                                  : "border-surface-border text-ink-muted")}>
                                {r}%
                              </button>
                            ))}
                          </div>
                        </div>
                        {(() => {
                          const p = options.products.find(x => x.id === l.product_id);
                          const q = parseFloat(l.qty) || 0;
                          const hint = p ? describeSplit(q, p.unitsPerCase) : null;
                          return hint ? (
                            <span className="flex items-center gap-1 text-[11px] text-ink-faint">
                              {hint}
                              {counter && !l.challan_line_id && !location?.isCf && p && needsSplit(q, p.unitsPerCase) && lineLoc(l) !== counter.id && (
                                <button type="button" onClick={() => splitAt(l.id)} title={`Full cases from this line's location, loose units from ${counter.name}`}
                                  className="inline-flex items-center gap-0.5 rounded border border-leaf-200 px-1.5 py-0.5 font-medium text-leaf-700 hover:bg-leaf-50">
                                  <Split className="h-3 w-3" /> Loose from counter
                                </button>
                              )}
                            </span>
                          ) : null;
                        })()}
                        {lines.length > 1 && (
                          <button type="button" onClick={() => removeLine(l.id)} className="text-red-500 hover:text-red-700" aria-label="Remove line">
                            <Trash2 className="w-4 h-4" />
                          </button>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
              </div>

              {/* Totals footer */}
              <div className="bg-surface-subtle rounded-lg p-4 space-y-1 text-sm">
                <div className="flex justify-between text-ink-muted">
                  <span>Taxable Amount</span><span>{formatCurrency(totals.taxable)}</span>
                </div>
                {isInterstate ? (
                  <div className="flex justify-between text-ink-muted">
                    <span>IGST</span><span>{formatCurrency(totals.igst)}</span>
                  </div>
                ) : (
                  <>
                    <div className="flex justify-between text-ink-muted">
                      <span>CGST</span><span>{formatCurrency(totals.cgst)}</span>
                    </div>
                    <div className="flex justify-between text-ink-muted">
                      <span>SGST</span><span>{formatCurrency(totals.sgst)}</span>
                    </div>
                  </>
                )}
                <div className="flex justify-between font-semibold text-ink border-t border-surface-border pt-2 mt-2">
                  <span>Net Receivable (preview)</span><span>{formatCurrency(totals.total)}</span>
                </div>
                <p className="text-xs text-amber-700 mt-1 flex items-center gap-1">
                  <AlertTriangle className="w-3 h-3" />
                  Final amount is computed server-side from HSN + customer GST status
                </p>
              </div>
            </form>

            <div className="px-6 py-4 border-t border-surface-border flex justify-end gap-3">
              <button type="button" onClick={closePanel}
                className="btn border border-surface-border text-ink-muted hover:bg-surface-subtle">Cancel</button>
              <button form="inv-form" type="submit" disabled={isPending}
                onClick={(e) => {
                  const form = (e.currentTarget.closest(".flex-col") as HTMLElement)?.querySelector("form");
                  if (form) form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
                }}
                className="btn btn-primary flex items-center gap-2 disabled:opacity-50">
                <CheckCircle className="w-4 h-4" />
                {isPending ? "Saving…" : edit.entry ? "Save correction" : "Create Invoice (Draft)"}
              </button>
            </div>
          </div>
        </>
      )}
    </div>
  );
}
