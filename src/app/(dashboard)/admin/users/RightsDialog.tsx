'use client';

import { Fragment, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';
import { X } from 'lucide-react';
import { toast } from 'sonner';
import { saveEntryRights } from '@/actions/entries';
import type { OrgUser } from '@/actions/admin';
import { ENTRY_TYPES, defaultRight, isKept, type EntryRight, type EntryRights, type EntryType } from '@/lib/entries';

const WHAT = [['edit', 'Edit'], ['cancel', 'Cancel / archive'], ['delete', 'Delete']] as const;

/** What makes no sense for a kind of entry: credit notes are not edited, gate passes are never drafts. */
const none = (k: keyof EntryRight, t: (typeof ENTRY_TYPES)[number]) => (k === 'edit' && !t.edit) || (k === 'delete' && isKept(t.type));

const rightsOf = (role: string, saved: Partial<EntryRights> | undefined) =>
  Object.fromEntries(ENTRY_TYPES.map((t) => [t.type, saved?.[t.type] ?? defaultRight(role, t.type)])) as EntryRights;

/** One line for the users list. */
export function rightsSummary(role: string, saved: Partial<EntryRights> | undefined): string {
  if (role === 'SUPER_ADMIN') return 'All entries';
  if (role === 'VIEWER') return 'None (can only read)';
  const now = rightsOf(role, saved);
  const some = ENTRY_TYPES.filter((t) => WHAT.some(([k]) => now[t.type][k]));
  if (!some.length) return 'None';
  const all = ENTRY_TYPES.every((t) => WHAT.every(([k]) => now[t.type][k] || none(k, t)));
  return all ? 'All entries' : `${some.length} of ${ENTRY_TYPES.length} kinds of entry`;
}

export default function RightsDialog({ user, saved, onClose }: { user: OrgUser; saved: Partial<EntryRights> | undefined; onClose: () => void }) {
  const router = useRouter();
  const [rights, setRights] = useState(() => rightsOf(user.role_name, saved));
  const [error, setError] = useState('');
  const [busy, start] = useTransition();
  const name = user.full_name ?? user.email;
  const set = (type: EntryType, k: keyof EntryRight, v: boolean) => setRights((r) => ({ ...r, [type]: { ...r[type], [k]: v } }));
  const setAll = (k: keyof EntryRight, v: boolean) => setRights((r) => Object.fromEntries(ENTRY_TYPES.map((t) => [t.type, { ...r[t.type], [k]: v && !none(k, t) }])) as EntryRights);
  const allOn = (k: keyof EntryRight) => ENTRY_TYPES.every((t) => rights[t.type][k] || none(k, t));

  function save() {
    setError('');
    start(async () => {
      const res = await saveEntryRights(user.user_id, user.role_name, rights);
      if (!res.success) { setError(res.error ?? 'Could not save the rights'); return; }
      toast.success(`Rights of ${name} saved`);
      onClose();
      router.refresh();
    });
  }

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/40 p-4" onClick={busy ? undefined : onClose}>
      <div role="dialog" aria-modal="true" aria-label={`Rights of ${name}`} className="flex max-h-[92vh] w-full max-w-xl flex-col rounded-xl bg-white shadow-xl" onClick={(e) => e.stopPropagation()}>
        <div className="flex items-start justify-between gap-3 border-b border-slate-200 px-5 py-4">
          <div>
            <h2 className="font-semibold text-slate-900">What may {name} change?</h2>
            <p className="text-xs text-slate-500">{user.role_name} · {user.email}</p>
          </div>
          <button type="button" onClick={onClose} disabled={busy} aria-label="Close" className="text-slate-500 hover:text-slate-800"><X className="h-5 w-5" /></button>
        </div>
        <div className="overflow-y-auto px-5 py-3">
          <table className="w-full !min-w-0 text-sm">
            <thead>
              <tr className="border-b border-slate-200 text-xs text-slate-600">
                <th className="py-2 text-left font-semibold">Kind of entry</th>
                {WHAT.map(([k, label]) => <th key={k} className="w-20 px-1 py-2 text-center font-semibold">{label}</th>)}
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100">
              <tr className="bg-slate-50">
                <td className="py-2 pl-1 font-medium text-slate-700">All of them</td>
                {WHAT.map(([k, label]) => (
                  <td key={k} className="text-center"><input type="checkbox" className="h-4 w-4" aria-label={`${label}: all`} checked={allOn(k)} onChange={(e) => setAll(k, e.target.checked)} /></td>
                ))}
              </tr>
              {ENTRY_TYPES.map((t, i) => (
                <Fragment key={t.type}>
                {t.group !== ENTRY_TYPES[i - 1]?.group && (
                  <tr><td colSpan={4} className="pb-1 pl-1 pt-4 text-xs font-semibold uppercase tracking-wide text-slate-500">{t.group}</td></tr>
                )}
                <tr>
                  <td className="py-2 pl-1 text-slate-800">{t.name}</td>
                  {WHAT.map(([k, label]) => (
                    <td key={k} className="text-center">
                      {none(k, t) ? <span className="text-slate-400" title={k === 'edit' ? 'Cancel it and make a new one' : 'It is cancelled, never deleted'}>–</span>
                        : <input type="checkbox" className="h-4 w-4" aria-label={`${label}: ${t.name}`} checked={rights[t.type][k]} onChange={(e) => set(t.type, k, e.target.checked)} />}
                    </td>
                  ))}
                </tr>
                </Fragment>
              ))}
            </tbody>
          </table>
          <ul className="mt-3 list-disc space-y-1 pl-4 text-xs text-slate-500">
            <li><b>Edit</b>: a posted entry keeps its number; stock and accounts follow the correction. This also needs the role&apos;s permission to post that kind of entry.</li>
            <li><b>Cancel</b>: stock and accounts are reversed; the entry stays in the list as cancelled.</li>
            <li><b>Delete</b>: drafts only. Gate passes, claims and return requests are never drafts: they are cancelled.</li>
            <li>Master data: <b>Cancel</b> means archive or restore, and <b>Delete</b> works only for a record that was never used. Whoever adds a record can still correct it for 30 minutes.</li>
            <li>Credit and debit notes are cancelled and made again, not edited.</li>
          </ul>
          {error && <p role="alert" className="mt-3 rounded-lg border border-red-200 bg-red-50 p-2 text-sm text-red-700">{error}</p>}
        </div>
        <div className="flex justify-end gap-2 border-t border-slate-200 px-5 py-3">
          <button type="button" onClick={onClose} disabled={busy} className="rounded-lg bg-slate-100 px-4 py-2 text-sm text-slate-700 hover:bg-slate-200">Close</button>
          <button type="button" onClick={save} disabled={busy} className="rounded-lg bg-green-700 px-4 py-2 text-sm font-medium text-white hover:bg-green-800 disabled:opacity-50">{busy ? 'Saving…' : 'Save rights'}</button>
        </div>
      </div>
    </div>
  );
}
