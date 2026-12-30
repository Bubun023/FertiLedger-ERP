"use client";

import { useEffect, useRef, useState } from "react";
import { toast } from "sonner";
import { getReturnableInvoices, type ReturnableInvoice } from "@/actions/sales-returns";
import { formatDate } from "@/lib/utils";

/** Choose one posted sales invoice. The box searches ALL of them in the database; without a search the latest ones are offered. */
export default function InvoicePicker({ initial, value, onChange, name, required, disabled, heldLabel }: {
  initial: ReturnableInvoice[]; value: string; onChange: (id: string) => void; name?: string; required?: boolean; disabled?: boolean;
  /** text for a chosen invoice that is in no list (an entry being corrected) */
  heldLabel?: string;
}) {
  const [rows, setRows] = useState(initial);
  const [chosen, setChosen] = useState<ReturnableInvoice | null>(null);
  const [q, setQ] = useState("");
  const [busy, setBusy] = useState(false);
  const asked = useRef(0);

  useEffect(() => {
    const mine = ++asked.current, text = q.trim();
    if (!text) { setRows(initial); setBusy(false); return; }
    setBusy(true);
    const t = setTimeout(() => {
      getReturnableInvoices(text)
        .then((r) => { if (mine === asked.current) setRows(r); })
        .catch(() => { if (mine === asked.current) toast.error("Could not search the invoices. Please try again."); })
        .finally(() => { if (mine === asked.current) setBusy(false); });
    }, 350);
    return () => clearTimeout(t);
  }, [q, initial]);

  const missing = value && !rows.some((r) => r.id === value);
  const text = (i: ReturnableInvoice) => `${i.invoice_number} · ${formatDate(i.invoice_date)} · ${i.customer_name ?? "No name"}`;
  return (
    <div className="space-y-1">
      {!disabled && (
        <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Find by invoice number, customer, GSTIN or phone…" aria-label="Find invoice"
          onKeyDown={(e) => { if (e.key === "Enter") e.preventDefault(); }} className="form-input w-full py-1 text-xs" />
      )}
      <select name={name} required={required} disabled={disabled} value={value} aria-label="Invoice" className="form-input w-full"
        onChange={(e) => { setChosen(rows.find((r) => r.id === e.target.value) ?? null); onChange(e.target.value); }}>
        <option value="">{busy ? "Searching…" : rows.length ? "Choose posted invoice…" : q.trim() ? "No posted invoice matches" : "No posted invoices yet"}</option>
        {missing && <option value={value}>{chosen?.id === value ? text(chosen) : heldLabel ?? "Chosen invoice"}</option>}
        {rows.map((i) => <option key={i.id} value={i.id}>{text(i)}</option>)}
      </select>
      {!disabled && !q.trim() && rows.length >= 100 && <p className="text-[11px] text-ink-faint">These are the latest 100. Type above to find an older invoice.</p>}
    </div>
  );
}
