"use client";

import { useEffect } from "react";
import { Printer } from "lucide-react";

export default function PrintButton({ auto }: { auto?: boolean }) {
  // opened straight after a counter sale: show the print dialog at once
  useEffect(() => {
    if (!auto) return;
    const t = setTimeout(() => window.print(), 300);
    return () => clearTimeout(t);
  }, [auto]);
  return (
    <button type="button" onClick={() => window.print()}
      className="inline-flex items-center gap-2 rounded-lg bg-navy-950 px-4 py-2 text-sm font-medium text-white hover:bg-navy-950/90">
      <Printer className="h-4 w-4" /> Print
    </button>
  );
}
