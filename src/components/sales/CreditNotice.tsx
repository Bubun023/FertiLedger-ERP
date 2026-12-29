"use client";

import { useEffect, useState } from "react";
import { loadCreditPosition } from "@/actions/credit";
import { overBy, type CreditPosition } from "@/lib/credit";
import { cn, formatCurrency, formatDate } from "@/lib/utils";

/** What a customer owes and has left, shown while an invoice or order is being entered. */
export default function CreditNotice({ partyId, amount, saleType, what, booked = 0, waiting = 0 }: {
  partyId: string; amount: number; saleType?: string; what: "invoice" | "order" | "delivery";
  /** value of goods already delivered on challans and not invoiced yet */ waiting?: number;
  /** a posted invoice being corrected: what the customer already owes on it */ booked?: number;
}) {
  const [p, setP] = useState<CreditPosition | null>(null);
  useEffect(() => {
    let live = true;
    setP(null);
    if (partyId) loadCreditPosition(partyId).then((r) => { if (live) setP(r); });
    return () => { live = false; };
  }, [partyId]);
  if (!partyId || !p) return null;
  const over = overBy(p, amount - booked + waiting, saleType);
  if (p.available === null && p.used <= 0 && p.overdue <= 0 && waiting <= 0) return null;
  return (
    <div role="status" className={cn("rounded-lg border p-3 text-sm", over > 0 ? "border-amber-300 bg-amber-50 text-amber-900" : "border-surface-border bg-surface-subtle text-ink")}>
      <div>
        Owes <b>{formatCurrency(Math.max(0, p.used))}</b>{p.used < 0 && <> (has {formatCurrency(-p.used)} paid in advance)</>}
        {p.available !== null && <> · {p.cash_only ? "cash only, no credit" : <>limit {formatCurrency(p.credit_limit)}, <b>{formatCurrency(Math.max(0, p.available))}</b> left</>}</>}
      </div>
      {p.uncleared > 0 && <div className="text-xs">Includes {formatCurrency(p.uncleared)} in cheques not cleared.</div>}
      {waiting > 0 && <div className="text-xs">About {formatCurrency(waiting)} more is delivered on challans and not invoiced yet.</div>}
      {p.overdue > 0 && p.oldest_due && <div className="text-xs text-red-700">{formatCurrency(p.overdue)} is past its due date (oldest {formatDate(p.oldest_due)}).</div>}
      {saleType === "CASH" && p.available !== null && <div className="text-xs">Sale type CASH: the limit is not checked. Use it only when the money is received now.</div>}
      {over > 0 && <div className="mt-1 font-medium">This {what} goes {formatCurrency(over)} over. {p.cash_only
        ? (what === "invoice" ? "You can save it, but an admin must approve it before it is posted." : what === "delivery" ? "An admin must approve it before the goods leave." : "The invoice will need an admin's approval.")
        : `${what === "invoice" ? "It" : "The invoice"} can be posted; the extra credit is recorded with your name.`}</div>}
    </div>
  );
}
