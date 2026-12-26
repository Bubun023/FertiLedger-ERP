import { Suspense } from 'react';
import { getOrgUsers, getInvitations, getInvitationEmailStatus } from '@/actions/admin';
import { getEntryRights } from '@/actions/entries';
import { getUserContext } from '@/actions/context';
import UsersAdminClient from './UsersAdminClient';

export const metadata = { title: 'Users | FertiLedger ERP' };
export const dynamic = 'force-dynamic';

export default async function UsersAdminPage() {
  const [users, invitations, emailStatus, rights, ctx] = await Promise.all([
    getOrgUsers(),
    getInvitations(),
    getInvitationEmailStatus(),
    getEntryRights(),
    getUserContext(),
  ]);

  return (
    <div className="p-6 space-y-6">
      <div>
        <h1 className="text-2xl font-bold text-slate-900">Users & Access</h1>
        <p className="text-sm text-slate-500 mt-1">
          Manage team members, their roles, and what each of them may edit, cancel or delete
        </p>
      </div>

      <Suspense fallback={<div className="text-slate-400 text-sm">Loading users...</div>}>
        <UsersAdminClient initialUsers={users} initialInvitations={invitations} emailConfigured={emailStatus.configured}
          rights={rights} mayGiveRights={ctx.roleName === 'SUPER_ADMIN'} />
      </Suspense>
    </div>
  );
}
