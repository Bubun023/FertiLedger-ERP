import { AlertCircle } from "lucide-react";

/** Shown instead of an empty list when a page's data could not be loaded ("No parties yet" would be untrue). */
export default function LoadError({ title, message }: { title: string; message: string }) {
  return (
    <div className="max-w-3xl mx-auto">
      <div className="page-header"><h1 className="page-title">{title}</h1></div>
      <div className="card p-6 flex items-start gap-3" role="alert">
        <AlertCircle className="h-5 w-5 shrink-0 text-danger-500 mt-0.5" />
        <div className="space-y-1">
          <p className="font-semibold text-ink">This list could not be loaded</p>
          <p className="text-sm text-ink-muted">{message}</p>
        </div>
      </div>
    </div>
  );
}
