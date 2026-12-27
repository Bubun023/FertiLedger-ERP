"use client";

import { useMemo, useState } from "react";
import { matchesSearch } from "@/lib/party-master";

export interface LookupOption { value: string; label: string; hint?: string | null; /** found by the filter box, not shown */ search?: string }

type Props = {
  options: LookupOption[];
  /** form field name (uncontrolled forms read it with FormData) */
  name?: string;
  value?: string;
  defaultValue?: string;
  onChange?: (value: string) => void;
  placeholder?: string;
  required?: boolean;
  disabled?: boolean;
  className?: string;
  id?: string;
  "aria-label"?: string;
  /** show a type-to-filter box when there are more options than this (default 25) */
  searchFrom?: number;
  /** text of the first entry when there is nothing to choose */
  emptyText?: string;
};

/** A native <select> of real records (with a filter box for long lists), so nobody has to paste an ID. */
export default function LookupSelect({
  options, name, value, defaultValue, onChange, placeholder = "Choose…", required, disabled, className, id,
  searchFrom = 25, emptyText = "Nothing to choose — add it in Master Data first", ...rest
}: Props) {
  const controlled = value !== undefined;
  const [inner, setInner] = useState(defaultValue ?? "");
  const current = controlled ? value : inner;
  const [q, setQ] = useState("");

  const shown = useMemo(() => {
    const t = q.trim().toLowerCase();
    if (!t) return options;
    return options.filter((o) => o.value === current || o.label.toLowerCase().includes(t) || (o.hint ?? "").toLowerCase().includes(t)
      || (o.search ? matchesSearch(o.search, t) : false));
  }, [options, q, current]);

  const set = (v: string) => { if (!controlled) setInner(v); onChange?.(v); };

  return (
    <div className="space-y-1">
      {options.length > searchFrom && (
        <input type="search" className="form-input w-full text-xs py-1" placeholder={`Filter ${options.length} entries…`}
          value={q} onChange={(e) => setQ(e.target.value)} disabled={disabled} aria-label="Filter list" />
      )}
      <select id={id} name={name} value={current} onChange={(e) => set(e.target.value)} required={required} disabled={disabled}
        className={className ?? "form-input w-full"} aria-label={rest["aria-label"]}>
        <option value="">{options.length === 0 ? emptyText : placeholder}</option>
        {shown.map((o) => (
          <option key={o.value} value={o.value}>{o.hint ? `${o.label} — ${o.hint}` : o.label}</option>
        ))}
      </select>
    </div>
  );
}

/** While an entry is corrected: what it holds stays choosable although it is archived or out of stock by now. */
export function keepOptions(options: LookupOption[], held: (LookupOption | null | undefined | false)[]): LookupOption[] {
  const extra = held.filter((h): h is LookupOption => !!h && !!h.value && !options.some((o) => o.value === h.value));
  return extra.length ? [...extra.filter((h, i) => extra.findIndex((x) => x.value === h.value) === i), ...options] : options;
}

// ── option builders shared by the forms ─────────────────────────
type P = { id: string; name: string; code: string | null; gstin: string | null; approval?: string; search?: string };
export const partyOptions = (rows: P[]): LookupOption[] =>
  rows.map((p) => ({ value: p.id, label: p.name + (p.approval === "PENDING" ? " [awaiting approval]" : p.approval === "REJECTED" ? " [rejected]" : ""),
                     hint: p.gstin ?? p.code, search: p.search }));
export const locationOptions = (rows: { id: string; name: string; code: string | null; type: string }[]): LookupOption[] =>
  rows.map((l) => ({ value: l.id, label: l.name, hint: [l.code, l.type.replace(/_/g, " ").toLowerCase()].filter(Boolean).join(" · ") }));
export const productOptions = (rows: { id: string; name: string; code: string | null; uom: string }[]): LookupOption[] =>
  rows.map((p) => ({ value: p.id, label: p.name, hint: [p.code, p.uom].filter(Boolean).join(" · ") }));
export const accountOptions = (rows: { id: string; code: string; name: string }[]): LookupOption[] =>
  rows.map((a) => ({ value: a.id, label: `${a.code} ${a.name}` }));
export const batchOptions = (rows: { id: string; batchNumber: string; qty: number; expiry: string | null }[]): LookupOption[] =>
  rows.map((b) => ({ value: b.id, label: b.batchNumber, hint: `${b.qty} in stock${b.expiry ? ` · exp ${b.expiry}` : ""}` }));
