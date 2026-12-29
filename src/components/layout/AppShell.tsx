"use client";

import { useCallback, useEffect, useState } from "react";
import { usePathname } from "next/navigation";
import Sidebar from "./Sidebar";
import Topbar from "./Topbar";
import { DraftsOnlyProvider } from "./StaffRole";
import { isDraftsOnly } from "@/lib/roles";

/** Side menu + top bar. From 1024px the menu is always there; below that it slides in from the menu button. */
export default function AppShell({ userName, role, children }: { userName: string; role: string | null; children: React.ReactNode }) {
  const [menu, setMenu] = useState(false);
  const pathname = usePathname();
  const close = useCallback(() => setMenu(false), []);

  useEffect(() => { setMenu(false); }, [pathname]);
  useEffect(() => {
    if (!menu) return;
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") setMenu(false); };
    window.addEventListener("keydown", esc);
    document.body.style.overflow = "hidden";       // the page behind the menu stays still
    return () => { window.removeEventListener("keydown", esc); document.body.style.overflow = ""; };
  }, [menu]);

  return (
    <div className="min-h-screen bg-surface-bg">
      {menu && <div className="fixed inset-0 z-40 bg-black/40 lg:hidden" onClick={close} aria-hidden="true" />}
      <Sidebar open={menu} onClose={close} userName={userName} role={role} />
      <Topbar menuOpen={menu} onMenu={() => setMenu(true)} />
      <main id="main" className="app-main">
        {isDraftsOnly(role) && (
          <p className="mb-4 rounded-md border border-surface-border bg-surface-subtle px-4 py-2 text-sm text-ink-muted">
            What you enter is saved as a draft. A CO-1, DO-1 or the Manager checks and posts it.
          </p>
        )}
        <DraftsOnlyProvider value={isDraftsOnly(role)}>{children}</DraftsOnlyProvider>
      </main>
    </div>
  );
}
