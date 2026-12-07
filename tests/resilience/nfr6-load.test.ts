/**
 * NFR-6 — ≥ 10 concurrent isolated sessions on a 16 GB / 8-core machine.
 *
 * The session pool's correctness was always tested (`tests/integration/
 * browser-pool.test.ts`), but the load claim itself was deferred: a real
 * load test means ten real Chromium processes, which a standard CI runner
 * should not be asked for. This suite is that load test, opt-in:
 *
 *     SEPIA_LOAD_TEST=1 make test-load
 *
 * It runs the same topology `serve` runs at `maxConcurrent: 10` — one pool,
 * ten concurrent borrowers, each building its own `BrowserContext` inside a
 * pooled process — and checks the two things the NFR actually claims:
 *
 *  1. **Concurrency:** all ten sessions complete, each against a real page.
 *  2. **Isolation:** after all ten have written a marker cookie, every
 *     context holds exactly its own and none of the others'.
 *
 * Wall time is reported so the number is on the record, not asserted: what
 * the NFR constrains is that the machine can carry ten sessions, and a
 * threshold would encode one runner's speed as a spec.
 */

import { createServer } from 'node:http';
import type { Server } from 'node:http';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createBrowserPool, createEngine } from '../../engine/index.js';
import type { BrowserPool, SepiaEngine } from '../../engine/index.js';
import type { BrowserContext } from 'playwright';

const SESSION_COUNT = 10;
const LOAD_TEST = process.env.SEPIA_LOAD_TEST === '1';

const PAGE = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Load fixture</title></head>
<body><h1>Load fixture</h1><button>Press me</button></body></html>`;

describe.runIf(LOAD_TEST)('NFR-6 — ten concurrent isolated sessions', () => {
  let server: Server;
  let baseUrl: string;
  let pool: BrowserPool;

  /** One entry per completed session, in launch order. */
  const outcomes: Array<{ nodes: number; error?: string }> = [];
  /**
   * The contexts, kept open so the cross-check can read them after the
   * barrier — a closed context answers nothing. Each entry carries its launch
   * index alongside the context, captured together at acquisition time: the
   * sessions finish out of order, so an array pushed in completion order
   * would mislabel whose cookie jar is whose, and the isolation check would
   * be testing my bookkeeping instead of the browser.
   */
  const contexts: Array<{ index: number; ctx: BrowserContext }> = [];
  const engines: SepiaEngine[] = [];
  let elapsedMs = 0;

  beforeAll(async () => {
    server = createServer((_req, res) => {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end(PAGE);
    });
    await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
    const addr = server.address() as { port: number };
    baseUrl = `http://127.0.0.1:${addr.port}`;

    pool = createBrowserPool({ maxSize: SESSION_COUNT, headless: true });

    const started = Date.now();
    await Promise.all(
      Array.from({ length: SESSION_COUNT }, async (_, i) => {
        const browser = await pool.acquire();
        try {
          const engine = await createEngine({ headless: true, browser });
          engines.push(engine);
          await engine.open(`${baseUrl}/`);
          const view = await engine.observe();
          outcomes.push({ nodes: view.nodes.length });

          // The context is the isolation boundary. Keep a handle so the
          // cross-check below can read every session's cookie jar after the
          // barrier — a closed context answers nothing.
          const ctx = browser.contexts()[browser.contexts().length - 1];
          if (ctx !== undefined) {
            contexts.push({ index: i, ctx });
            await ctx.addCookies([
              { name: 'sepia_load_probe', value: `session-${i}`, url: baseUrl },
            ]);
          } else {
            outcomes.push({ nodes: 0, error: 'no context found on borrowed browser' });
          }
        } catch (err) {
          outcomes.push({ nodes: 0, error: String(err) });
        }
      }),
    );
    elapsedMs = Date.now() - started;
    console.info(`NFR-6: ${SESSION_COUNT} concurrent sessions completed in ${elapsedMs}ms`);
  }, 300_000);

  afterAll(async () => {
    for (const engine of engines) {
      await engine.close().catch(() => {});
    }
    if (pool !== undefined) await pool.close();
    if (server !== undefined) await new Promise<void>((r) => server.close(() => r()));
  });

  it('runs every session to completion against a real page', () => {
    expect(outcomes).toHaveLength(SESSION_COUNT);
    const failed = outcomes.filter((o) => o.error !== undefined || o.nodes === 0);
    expect(failed, `sessions failed: ${JSON.stringify(failed)}`).toEqual([]);
  });

  it('keeps every session’s cookies to itself', async () => {
    // The barrier already passed: all ten markers are written. Each context
    // must hold exactly its own — a single foreign cookie is a leak.
    expect(contexts).toHaveLength(SESSION_COUNT);

    // Every launch index present exactly once: a missing or duplicated entry
    // would let the harness's own bookkeeping hide a leak.
    const indices = contexts.map((c) => c.index).sort((a, b) => a - b);
    expect(indices).toEqual(Array.from({ length: SESSION_COUNT }, (_, i) => i));

    for (const { index, ctx } of contexts) {
      const cookies = await ctx.cookies(baseUrl);
      expect(
        cookies.map((c) => c.value),
        `session ${index} sees foreign cookie state`,
      ).toEqual([`session-${index}`]);
    }
  });

  it('never holds more browsers than the ceiling', () => {
    expect(pool.size()).toBeLessThanOrEqual(SESSION_COUNT);
  });

  it('records the wall time on the record', () => {
    // Not an assertion — the NFR constrains that the machine carries ten
    // sessions, not one runner's speed. The number is here so a future
    // regression in concurrency (a serialising lock, a pool that launches
    // one at a time) shows up as a number someone notices.
    expect(elapsedMs).toBeGreaterThan(0);
  });
});
