"use client";

import { useState } from "react";

/** A box for an amount: keeps what is being typed ("-.1", "12.") and hands over the number. Empty = null. */
export default function NumBox({ value, onChange, negative = false, className = "", ...rest }: {
  value: number | null;
  onChange: (v: number | null) => void;
  negative?: boolean;
  className?: string;
  placeholder?: string;
  name?: string;
  disabled?: boolean;
  "aria-label"?: string;
}) {
  const [text, setText] = useState<string | null>(null);
  return (
    <input {...rest} type="text" inputMode={negative ? "text" : "decimal"} autoComplete="off" value={text ?? (value === null ? "" : String(value))}
      onFocus={(e) => e.target.select()} onBlur={() => setText(null)}
      onChange={(e) => {
        const t = e.target.value.replace(/,/g, "");
        if (!(negative ? /^-?\d*\.?\d*$/ : /^\d*\.?\d*$/).test(t)) return;
        setText(t);
        const n = Number(t);
        onChange(t === "" ? null : Number.isFinite(n) ? n : 0);
      }}
      className={`w-full border border-surface-border rounded px-2 py-1.5 text-xs bg-white focus:outline-none focus:ring-1 focus:ring-navy-500/20 disabled:bg-surface-subtle ${className}`} />
  );
}
