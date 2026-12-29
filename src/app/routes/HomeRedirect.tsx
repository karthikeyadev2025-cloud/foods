import { Navigate } from 'react-router-dom';
import { Spinner } from '@/components/Spinner';
import { usePermissions } from '@/features/auth/hooks';
import { NAV } from '../nav';

/**
 * Where signing in lands you.
 *
 * It used to be the dashboard, and the shop asked for it not to be: nobody
 * arrives at a billing counter wanting yesterday's figures. They want the
 * screen they are about to work on, and the dashboard is one click away in
 * the menu for the times they do want it.
 *
 * Sales Invoices is the answer for almost everybody, because almost everybody
 * who signs in here is about to make a bill. But not everybody can see it —
 * a chief has production and nothing else, a store keeper has no invoices —
 * and sending them to a screen their role refuses is a worse welcome than the
 * dashboard was. So the rule is: Sales Invoices if the role has it, otherwise
 * the first screen in their own menu, and the dashboard only if that is all
 * they have.
 */
const PREFERRED = '/invoices';

export function HomeRedirect() {
  const perms = usePermissions();

  // Until the role and the licence have answered, every canView() is a guess.
  // Redirecting on a guess sends somebody to a screen that then bounces them
  // back here, and the two take turns.
  if (perms.loading) return <Spinner label="Opening…" full />;

  if (perms.canView('invoices')) return <Navigate to={PREFERRED} replace />;

  const first = NAV.flatMap((g) => g.items).find((i) => i.to !== '/' && perms.canView(i.module));
  if (first) return <Navigate to={first.to} replace />;

  // Nothing else is theirs to see. The dashboard it is — it is the one screen
  // that shows only what the role is allowed to know.
  return <Navigate to="/dashboard" replace />;
}
