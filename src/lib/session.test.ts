import { afterEach, describe, expect, it, vi } from 'vitest';
import { isJwtExpired, isJwtExpiredBody, needsRefresh, startSessionWatchdog, wokeFromSleep } from './session';

/**
 * 25-Dec, 11:05 AM, from the counter: "Could not save the invoice — JWT expired
 * (PGRST303)". The bill had been on screen since the machine was switched on.
 */
describe('isJwtExpired', () => {
  it('knows the code PostgREST sends', () => {
    expect(isJwtExpired({ code: 'PGRST303', message: 'JWT expired' })).toBe(true);
  });

  it('knows the sentence on its own, for the paths that send no code', () => {
    expect(isJwtExpired({ message: 'JWT expired' })).toBe(true);
    expect(isJwtExpired(new Error('jwt expired'))).toBe(true);
  });

  // Retrying either of these would hide a real misconfiguration behind a
  // refresh that cannot possibly help: a bad signing key is still bad, and a
  // denied row is still denied, with a brand new token.
  it('leaves a bad key and a denied row alone', () => {
    expect(isJwtExpired({ code: 'PGRST301', message: 'JWSError JWSInvalidSignature' })).toBe(false);
    expect(isJwtExpired({ code: '42501', message: 'permission denied for table invoices' })).toBe(false);
  });

  it('copes with the things that are not errors at all', () => {
    expect(isJwtExpired(null)).toBe(false);
    expect(isJwtExpired(undefined)).toBe(false);
    expect(isJwtExpired('JWT expired')).toBe(false);
  });
});

describe('isJwtExpiredBody', () => {
  it('matches a 401 that says so', () => {
    expect(isJwtExpiredBody(401, '{"message":"JWT expired","code":"PGRST303"}')).toBe(true);
  });

  // A 401 for any other reason must reach the screen unchanged.
  it('ignores a 401 that says something else', () => {
    expect(isJwtExpiredBody(401, '{"message":"Invalid API key"}')).toBe(false);
  });

  it('ignores every other status, whatever the body says', () => {
    expect(isJwtExpiredBody(403, '{"code":"PGRST303"}')).toBe(false);
    expect(isJwtExpiredBody(200, 'JWT expired')).toBe(false);
  });
});

describe('needsRefresh', () => {
  const now = Date.UTC(2026, 11, 25, 5, 35, 0); // 11:05 IST, when it failed

  // expires_at is SECONDS. Reading it as milliseconds puts every live token in
  // 1970, refreshes on every call, and rotates the session to death.
  it('reads expires_at as seconds, not milliseconds', () => {
    const inAnHour = now / 1000 + 3600;
    expect(needsRefresh(inAnHour, now)).toBe(false);
  });

  it('replaces a token that has already lapsed', () => {
    expect(needsRefresh(now / 1000 - 60, now)).toBe(true);
  });

  // The shop's clock and Supabase's are not the same clock.
  it('replaces a token that is inside the margin', () => {
    expect(needsRefresh(now / 1000 + 30, now)).toBe(true);
    expect(needsRefresh(now / 1000 + 120, now)).toBe(false);
  });

  it('treats a missing expiry as needing one', () => {
    expect(needsRefresh(undefined, now)).toBe(true);
    expect(needsRefresh(null, now)).toBe(true);
    expect(needsRefresh(Number.NaN, now)).toBe(true);
  });
});

describe('wokeFromSleep', () => {
  // A lid shut at 7pm and opened at 9am is a 14-hour gap in a 30-second timer.
  it('sees the overnight gap', () => {
    expect(wokeFromSleep(14 * 60 * 60 * 1000, 30_000)).toBe(true);
  });

  // A slow render or a long print delays a timer by a moment. Refreshing the
  // token every time the UI stutters is pointless churn.
  it('ignores an ordinary late tick', () => {
    expect(wokeFromSleep(31_000, 30_000)).toBe(false);
    expect(wokeFromSleep(45_000, 30_000)).toBe(false);
  });
});

describe('startSessionWatchdog', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('refreshes when the clock jumps, and says why', () => {
    vi.useFakeTimers();
    const refresh = vi.fn();
    let clock = 1_000_000;
    const stop = startSessionWatchdog(refresh, {
      expiresAt: () => clock / 1000 + 3600,
      now: () => clock,
      intervalMs: 30_000,
    });

    clock += 14 * 60 * 60 * 1000; // asleep all night
    vi.advanceTimersByTime(30_000);

    expect(refresh).toHaveBeenCalledWith('woke');
    stop();
  });

  it('refreshes a token that is ageing out while the machine stays awake', () => {
    vi.useFakeTimers();
    const refresh = vi.fn();
    let clock = 1_000_000;
    const stop = startSessionWatchdog(refresh, {
      expiresAt: () => clock / 1000 + 10, // 10s left
      now: () => clock,
      intervalMs: 30_000,
    });

    clock += 30_000;
    vi.advanceTimersByTime(30_000);

    expect(refresh).toHaveBeenCalledWith('ageing');
    stop();
  });

  it('leaves a healthy session alone', () => {
    vi.useFakeTimers();
    const refresh = vi.fn();
    let clock = 1_000_000;
    const stop = startSessionWatchdog(refresh, {
      expiresAt: () => clock / 1000 + 3600,
      now: () => clock,
      intervalMs: 30_000,
    });

    for (let i = 0; i < 10; i += 1) {
      clock += 30_000;
      vi.advanceTimersByTime(30_000);
    }

    expect(refresh).not.toHaveBeenCalled();
    stop();
  });

  it('stops listening when it is torn down', () => {
    vi.useFakeTimers();
    const refresh = vi.fn();
    let clock = 1_000_000;
    const stop = startSessionWatchdog(refresh, {
      expiresAt: () => undefined,
      now: () => clock,
      intervalMs: 30_000,
    });
    stop();

    clock += 14 * 60 * 60 * 1000;
    vi.advanceTimersByTime(60_000);

    expect(refresh).not.toHaveBeenCalled();
  });
});
