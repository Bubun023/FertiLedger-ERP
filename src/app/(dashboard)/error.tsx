"use client";

import { useEffect } from "react";

export default function DashboardError({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  useEffect(() => { console.error(error); }, [error]);
  return (
    <div className="max-w-xl mx-auto card p-8 text-center space-y-3" role="alert">
      <h1 className="text-lg font-semibold text-ink">This page could not be loaded</h1>
      <p className="text-sm text-ink-muted">
        Try again. If it keeps happening, an admin can look under Administration &gt; System Check for missing database updates.
        {error.digest && <> Error reference: <span className="font-mono">{error.digest}</span></>}
      </p>
      <button type="button" onClick={reset} className="btn-primary">Try again</button>
    </div>
  );
}
