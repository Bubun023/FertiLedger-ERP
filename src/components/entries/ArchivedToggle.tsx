"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";

/** Switches a master list between what is in use and what was archived. */
export default function ArchivedToggle({ archived }: { archived: boolean }) {
  const path = usePathname();
  return (
    <div className="flex gap-2 text-xs font-medium" role="group" aria-label="Which records">
      {([["In use", path, !archived], ["Archived", `${path}?archived=1`, archived]] as const).map(([label, href, on]) => (
        <Link key={label} href={href} aria-current={on ? "page" : undefined}
          className={`rounded-full border px-3 py-1.5 ${on ? "border-leaf-600 bg-leaf-600 text-white" : "border-surface-border bg-white text-ink-muted hover:border-leaf-600"}`}>{label}</Link>
      ))}
    </div>
  );
}
