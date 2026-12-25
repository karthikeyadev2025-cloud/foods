/**
 * Keeping the access token alive on a counter machine.
 *
 * From the shop, 25-Dec, 11:05 AM: a bill that had been on screen since the
 * morning answered "Could not save the invoice — JWT expired (PGRST303)".
 *
 * Supabase hands out an access token that lives one hour and refreshes itself
 * on a timer. The timer is a `setInterval` in the page, and a billing counter
 * breaks every assumption that design makes:
 *
 *  - Windows sleeps, or the screen locks, and the interval stops firing. On
 *    wake the token is already an hour stale and the next save is the thing
 *    that discovers it.
 *  - supabase-js also refreshes on `visibilitychange`, but the Electron window
 *    is never hidden — the whole MACHINE went away, which fires nothing.
 *  - The counter does not reload the app for days. A browser tab gets closed
 *    every evening; this does not.
 *
 * So the token expiring is not an edge case here, it is a daily certainty, and
 * the only safe assumption is that it WILL be stale at the moment somebody
 * presses Save. Two defences, in this file and in lib/supabase.ts:
 *
 *  1. recover — a refused call refreshes the token and goes again, once, so the
 *     save succeeds and nobody sees anything (lib/supabase.ts).
 *  2. prevent — notice that time jumped, which is what sleeping looks like from
 *     inside the page, and refresh before the next save (below).
 *
 * Recovery alone would do, but it spends a round trip and a failed write on
 * every wake. Prevention alone cannot be trusted, because no timer catches
 * every case. Both.
 */

/** PostgREST's code for an access token that has passed its expiry. */
export const JWT_EXPIRED = 'PGRST303';

/**
 * Is this the one failure worth retrying?
 *
 * Deliberately narrow. PGRST301 (no suitable key / bad signature) and 42501
 * (permission denied) are also 401/403-shaped, and retrying either would hide
 * a real misconfiguration behind a loop. Only an EXPIRED token is recoverable,
 * because only an expired token becomes valid again by asking for a new one.
 */
export function isJwtExpired(err: unknown): boolean {
  if (typeof err !== 'object' || err === null) return false;
  const e = err as { code?: unknown; message?: unknown };
  if (e.code === JWT_EXPIRED) return true;
  // PostgREST answers the REST endpoints with a code; some paths only carry
  // the sentence. Both say the same thing.
  return typeof e.message === 'string' && /jwt expired/i.test(e.message);
}

/** The same question, asked of a raw HTTP response body before it is parsed. */
export function isJwtExpiredBody(status: number, body: string): boolean {
  if (status !== 401) return false;
  return body.includes(JWT_EXPIRED) || /jwt expired/i.test(body);
}

/**
 * Should the token be replaced before it is used?
 *
 * `expiresAt` is Supabase's `session.expires_at`: SECONDS since the epoch, not
 * milliseconds. Mixing the two reads every live token as expired in 1970 and
 * refreshes on every single call, which is how you rotate yourself out of your
 * own session.
 *
 * The margin is 90 seconds rather than the few seconds it takes to save,
 * because the shop's clock and Supabase's are not the same clock, and a counter
 * PC that has never been told to sync NTP can sit a minute out.
 */
export function needsRefresh(expiresAt: number | undefined | null, nowMs: number, marginSeconds = 90): boolean {
  if (typeof expiresAt !== 'number' || !Number.isFinite(expiresAt)) return true;
  return expiresAt * 1000 - nowMs <= marginSeconds * 1000;
}

/**
 * Did the machine sleep?
 *
 * A `setInterval` that should have fired 30 seconds ago and fired 40 minutes
 * late was not slow — it was suspended, with the whole page, while the lid was
 * shut. That gap is the only signal the renderer gets that it has been away.
 *
 * The tolerance is generous (double the interval) because a busy render or a
 * long print job also delays a timer by a second or two, and refreshing the
 * token every time the UI stutters is pointless churn.
 */
export function wokeFromSleep(elapsedMs: number, intervalMs: number): boolean {
  return elapsedMs > intervalMs * 2;
}

/** How often the watchdog looks at the clock. */
const TICK_MS = 30_000;

/**
 * Watch for the machine coming back and for the token ageing out, and refresh
 * before the next save needs it.
 *
 * `refresh` is passed in rather than imported so this file stays free of the
 * Supabase client and can be tested with a fake clock.
 *
 * Returns the unsubscribe.
 */
export function startSessionWatchdog(
  refresh: (reason: 'woke' | 'ageing' | 'online' | 'focus') => void,
  options: { expiresAt: () => number | undefined | null; now?: () => number; intervalMs?: number } = {
    expiresAt: () => undefined,
  },
): () => void {
  const now = options.now ?? Date.now;
  const intervalMs = options.intervalMs ?? TICK_MS;
  let last = now();

  const tick = () => {
    const at = now();
    const elapsed = at - last;
    last = at;
    // Sleep first: after a wake the token is almost certainly past expiry too,
    // and reporting it as 'woke' is what makes the log readable at 9am.
    if (wokeFromSleep(elapsed, intervalMs)) refresh('woke');
    else if (needsRefresh(options.expiresAt(), at)) refresh('ageing');
  };

  const timer = setInterval(tick, intervalMs);

  // Coming back from a dead connection, and the operator clicking back into the
  // window, are both moments when a stale token is about to be used.
  const onOnline = () => refresh('online');
  const onFocus = () => {
    last = now(); // the window was not necessarily asleep; don't call it a wake
    if (needsRefresh(options.expiresAt(), now())) refresh('focus');
  };

  if (typeof window !== 'undefined') {
    window.addEventListener('online', onOnline);
    window.addEventListener('focus', onFocus);
  }

  return () => {
    clearInterval(timer);
    if (typeof window !== 'undefined') {
      window.removeEventListener('online', onOnline);
      window.removeEventListener('focus', onFocus);
    }
  };
}
