"use client";

import { useEffect, useId, useRef, useState } from "react";
import { Search, X } from "lucide-react";

export interface Findable { id: string; name: string }

/** Choose one record by typing a few letters; the database searches all of them. Arrow keys and Enter work too. Used by FarmerPicker and PartyPicker. */
export default function SearchPicker<T extends Findable>({ name, value, onChange, find, about, what, placeholder, notFound, required, locked, except }: {
  name: string; value: T | null; onChange: (v: T | null) => void;
  /** must be the same function on every render */ find: (q: string) => Promise<{ rows: T[]; total: number }>;
  /** the small line under the name */ about: (v: T) => string;
  /** "farmer", "customer": used in messages and as the label */ what: string;
  placeholder: string; notFound: string; required?: boolean;
  /** shown, but cannot be changed */ locked?: boolean;
  /** id that is not offered */ except?: string;
}) {
  const listId = useId();
  const box = useRef<HTMLInputElement>(null);
  const [q, setQ] = useState("");
  const [open, setOpen] = useState(false);
  const [found, setFound] = useState<{ q: string; rows: T[]; total: number } | null>(null);
  const [failed, setFailed] = useState(false);
  const [at, setAt] = useState(0);
  const text = q.trim();
  const ready = found?.q === text;      // never offer the result of an earlier search

  useEffect(() => {
    if (!open || value) return;
    let live = true;
    setFailed(false);
    const t = setTimeout(() => {
      find(text).then((r) => { if (live) { setFound({ q: text, ...r }); setAt(0); } }).catch(() => { if (live) setFailed(true); });
    }, text ? 250 : 0);
    return () => { live = false; clearTimeout(t); };
  }, [text, open, value, find]);

  // typing a name is not enough: one of the list must be chosen
  useEffect(() => {
    box.current?.setCustomValidity(value || (!required && !text) ? "" : `Choose a ${what} from the list${required ? "" : ", or empty this box"}`);
  }, [required, value, text, what]);

  const pick = (f: T) => { onChange(f); setQ(""); setOpen(false); };

  if (value) return (
    <div className="flex items-center justify-between gap-3 rounded-lg border border-leaf-500 bg-leaf-50 px-3 py-2">
      <input type="hidden" name={name} value={value.id} />
      <div className="min-w-0">
        <div className="text-sm font-medium text-ink">{value.name}</div>
        <div className="text-xs text-ink-muted">{about(value)}</div>
      </div>
      {!locked && <button type="button" onClick={() => { onChange(null); setOpen(true); setTimeout(() => box.current?.focus(), 0); }}
        className="inline-flex shrink-0 items-center gap-1 text-xs text-leaf-700 hover:underline"><X className="h-3 w-3" /> Change</button>}
    </div>
  );

  const rows = ready ? found.rows.filter((r) => r.id !== except) : [];
  return (
    <div>
      <input type="hidden" name={name} value="" />
      <div className="relative">
        <Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-ink-muted" />
        <input ref={box} type="text" role="combobox" aria-label={what[0].toUpperCase() + what.slice(1)} aria-expanded={open} aria-controls={listId} aria-autocomplete="list"
          aria-activedescendant={open && rows[at] ? `${listId}-${at}` : undefined} autoComplete="off" value={q} placeholder={placeholder}
          onChange={(e) => { setQ(e.target.value); setOpen(true); }} onFocus={() => setOpen(true)} onBlur={() => setOpen(false)}
          onKeyDown={(e) => {
            if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); setOpen(true); setAt((i) => Math.max(0, Math.min(rows.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)))); }
            else if (e.key === "Enter") { e.preventDefault(); if (open && rows[at]) pick(rows[at]); }
            else if (e.key === "Escape") setOpen(false);
          }}
          className="input w-full pl-9" style={{ paddingLeft: "2.25rem" }} />
      </div>
      {open && (
        <div className="mt-1 max-h-64 overflow-y-auto rounded-lg border border-surface-border bg-white shadow-sm" onMouseDown={(e) => e.preventDefault()}>
          <ul id={listId} role="listbox" aria-label="Found">
            {rows.map((f, i) => (
              <li key={f.id} id={`${listId}-${i}`} role="option" aria-selected={i === at} onClick={() => pick(f)} onMouseEnter={() => setAt(i)}
                ref={(el) => { if (i === at) el?.scrollIntoView({ block: "nearest" }); }}
                className={`cursor-pointer px-3 py-2 ${i === at ? "bg-leaf-50" : ""}`}>
                <div className="text-sm font-medium text-ink">{f.name}</div>
                <div className="text-xs text-ink-muted">{about(f)}</div>
              </li>
            ))}
          </ul>
          {failed ? <p className="px-3 py-2 text-xs text-danger-600">Could not search. Please type again.</p>
            : !ready ? <p className="px-3 py-2 text-xs text-ink-muted">Searching…</p>
            : rows.length === 0 ? <p className="px-3 py-2 text-xs text-ink-muted">{text ? `No ${what} found. Check the spelling, or ${notFound}.` : `Nothing to choose yet: ${notFound}.`}</p>
            : found.total > found.rows.length && <p className="border-t border-surface-border px-3 py-2 text-xs text-ink-muted">First {found.rows.length} of {found.total.toLocaleString("en-IN")}. Type more to narrow it down.</p>}
        </div>
      )}
    </div>
  );
}
