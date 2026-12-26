"use client";

import { useCallback, useEffect, useState } from "react";
import { usePathname } from "next/navigation";
import Sidebar from "./Sidebar";
import Topbar from "./Topbar";

/** Side menu + top bar. From 1024px the menu is always there; below that it slides in from the menu button. */
export default function AppShell({ userName, userRole, children }: { userName: string; userRole: string; children: React.ReactNode }) {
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
      <Sidebar open={menu} onClose={close} userName={userName} userRole={userRole} />
      <Topbar menuOpen={menu} onMenu={() => setMenu(true)} />
      <main id="main" className="app-main">{children}</main>
    </div>
  );
}
