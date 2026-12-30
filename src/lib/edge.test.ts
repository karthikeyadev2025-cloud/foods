import { describe, expect, it } from 'vitest';
import { reasonFor } from './edge';

/**
 * The whole point of this file is that a failure says WHY. Every case here is
 * one that was previously reported to the shop as "Edge Function returned a
 * non-2xx status code" and nothing else.
 */
describe('digging the reason out of a failed edge call', () => {
  it('reads the message the function actually wrote', async () => {
    const err = Object.assign(new Error('Edge Function returned a non-2xx status code'), {
      context: { status: 500, json: async () => ({ error: 'canceling statement due to statement timeout' }) },
    });
    expect(await reasonFor(err, 'backup-org')).toBe('canceling statement due to statement timeout');
  });

  it('takes `message` when the function used that key instead', async () => {
    const err = Object.assign(new Error('non-2xx'), {
      context: { status: 400, json: async () => ({ message: 'That role does not exist in this organisation' }) },
    });
    expect(await reasonFor(err, 'create-user')).toBe('That role does not exist in this organisation');
  });

  it('falls back to the body as text when the runtime crashed and sent no JSON', async () => {
    const err = Object.assign(new Error('non-2xx'), {
      context: {
        status: 500,
        json: async () => { throw new SyntaxError('Unexpected token'); },
        text: async () => 'InvalidWorkerResponse: worker boot error\n  at file:///src/index.ts:12\n  at ...',
      },
    });
    expect(await reasonFor(err, 'backup-org')).toBe('InvalidWorkerResponse: worker boot error');
  });

  it('never replaces a message with a worse one when the body is unreadable', async () => {
    const err = Object.assign(new Error('Failed to fetch'), { context: { status: 503 } });
    expect(await reasonFor(err, 'backup-org')).toBe('Failed to fetch (HTTP 503)');
  });

  it('copes with an error that carries no response at all — a network drop', async () => {
    expect(await reasonFor(new Error('Failed to fetch'), 'backup-org')).toBe('Failed to fetch');
    expect(await reasonFor({}, 'backup-org')).toBe('backup-org failed');
    expect(await reasonFor(null, 'backup-org')).toBe('backup-org failed');
  });

  it('does not throw while explaining a throw', async () => {
    const err = Object.assign(new Error('non-2xx'), {
      context: {
        status: 500,
        json: async () => { throw new Error('boom'); },
        text: async () => { throw new Error('boom'); },
      },
    });
    expect(await reasonFor(err, 'backup-org')).toBe('non-2xx (HTTP 500)');
  });

  it('ignores an empty or blank error field rather than showing a blank toast', async () => {
    const err = Object.assign(new Error('non-2xx'), {
      context: { status: 500, json: async () => ({ error: '   ' }), text: async () => '' },
    });
    expect(await reasonFor(err, 'backup-org')).toBe('non-2xx (HTTP 500)');
  });

  it('trims a very long body so a toast stays readable', async () => {
    const err = Object.assign(new Error('non-2xx'), {
      context: { status: 500, json: async () => { throw new Error('x'); }, text: async () => 'E'.repeat(900) },
    });
    const out = await reasonFor(err, 'backup-org');
    expect(out.length).toBe(300);
  });
});
