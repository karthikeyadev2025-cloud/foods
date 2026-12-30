import { supabase } from './supabase';

/**
 * Call an edge function and get the REASON back when it fails.
 *
 * supabase-js throws away the response body on a non-2xx. Every failure
 * arrives as the same sentence — "Edge Function returned a non-2xx status
 * code" — while the actual message the function wrote sits unread in the
 * response it just discarded.
 *
 * That turned every edge-function fault into a guessing game. A backup failing
 * because the snapshot timed out and one failing because a storage bucket was
 * missing produced identical text on screen, and the only way to tell them
 * apart was to go into the Supabase dashboard and read the function logs — so
 * in practice nobody did, and the shop reported "backup error" for weeks.
 *
 * supabase-js does keep the Response on the error as `context`. This reads it.
 */
export async function callEdge<T>(name: string, body: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await supabase.functions.invoke<T | { error: string }>(name, { body });

  if (error) throw new Error(await reasonFor(error, name));

  // Some functions answer 200 with { error } in the body rather than a status.
  if (data && typeof data === 'object' && 'error' in data && typeof (data as { error: unknown }).error === 'string') {
    throw new Error((data as { error: string }).error);
  }
  if (data === null || data === undefined) throw new Error(`${name} returned nothing`);
  return data as T;
}

/**
 * Dig the function's own message out of a failed invoke.
 *
 * Falls back through: the JSON body's `error`, the body as text, and finally
 * whatever supabase-js said — so this never replaces a useful message with a
 * worse one, and never throws while trying to explain a throw.
 */
export async function reasonFor(error: unknown, name: string): Promise<string> {
  const fallback = error instanceof Error && error.message ? error.message : `${name} failed`;
  const ctx = (error as { context?: unknown })?.context;
  if (!ctx || typeof ctx !== 'object') return fallback;

  const res = ctx as { json?: () => Promise<unknown>; text?: () => Promise<string>; status?: number };
  // The body can only be read once, so JSON is tried on a clone where the
  // runtime offers one and the text fallback is used otherwise.
  if (typeof res.json === 'function') {
    try {
      const parsed = (await res.json()) as { error?: unknown; message?: unknown };
      const found = parsed?.error ?? parsed?.message;
      if (typeof found === 'string' && found.trim()) return found;
    } catch {
      // not JSON, or already read — fall through to text
    }
  }
  if (typeof res.text === 'function') {
    try {
      const text = (await res.text()).trim();
      // A runtime crash answers with a plain-text stack. The first line of it
      // is the useful part; the rest is noise on a toast.
      if (text) return text.split('\n')[0]?.slice(0, 300) ?? fallback;
    } catch {
      // nothing readable
    }
  }
  return res.status ? `${fallback} (HTTP ${res.status})` : fallback;
}
