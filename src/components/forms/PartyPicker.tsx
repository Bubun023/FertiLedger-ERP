"use client";

import { useEffect, useState } from "react";
import { findCustomers, getPartiesById, type FoundParty } from "@/actions/party-search";
import SearchPicker from "./SearchPicker";

const about = (p: FoundParty) => [p.approval === "PENDING" ? "awaiting approval" : p.approval === "REJECTED" ? "REJECTED" : null, p.is_active ? null : "archived",
  [p.place, p.district].filter(Boolean).join(", "), p.gstin, p.fert_authorization?.replace(/_/g, " ").toLowerCase(), p.phone].filter(Boolean).join(" · ");
const find = (q: string) => findCustomers(q);

/** Choose one customer; the form keeps the id. A customer set by the form itself (order, challan, correction) is shown as `label` until it is read. */
export default function CustomerPicker({ value, label, onChange, ...rest }: {
  name: string; value: string; label?: string; onChange: (p: FoundParty | null) => void; placeholder?: string; required?: boolean; locked?: boolean; except?: string;
}) {
  const [known, setKnown] = useState<FoundParty | null>(null);
  const missing = value && known?.id !== value ? value : "";
  useEffect(() => {
    if (!missing) return;
    let live = true;
    getPartiesById([missing]).then((r) => { if (live && r[0]) setKnown(r[0]); }).catch(() => undefined);      // the id is kept; only the details are not shown
    return () => { live = false; };
  }, [missing]);
  const shown: FoundParty | null = !value ? null : known?.id === value ? known
    : { id: value, name: label || "Chosen customer", code: null, gstin: null, phone: null, address: null, place: null, district: null, fert_authorization: null,
        state_code: null, credit_days: null, approval: "APPROVED", is_active: true };
  return <SearchPicker placeholder="Type name, LOA, GSTIN, phone or village…" {...rest} value={shown} onChange={(p) => { setKnown(p); onChange(p); }} find={find} about={about}
    what="customer" notFound="add them under Master Data > Parties" />;
}
