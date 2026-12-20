import { describe, expect, it } from 'vitest';
import { describeRun, problemsOf, runStatusOf } from './run-status.js';

/** @import { FrameHeader } from '@kupcad/protocol/types' */

/**
 * A frame's header, as far as a run's status reads it.
 * @param {Partial<FrameHeader>} header
 */
const headerOf = (header) =>
  /** @type {FrameHeader} */ ({
    warnings: [],
    error: null,
    timing: { runMs: 42, renderMs: 3 },
    ...header,
  });

describe('a run status', () => {
  it('is running while no frame came, then ready or failed with its time and warnings', () => {
    expect(runStatusOf(null)).toEqual({ state: 'running' });
    expect(runStatusOf(headerOf({}))).toEqual({
      state: 'ready',
      runMs: 42,
      renderMs: 3,
      warnings: 0,
    });
    const failed = headerOf({
      error: { message: 'boom', line: 2, column: 1, param: null, path: [] },
      warnings: [{ message: 'mended', line: 1, column: 1 }],
    });
    expect(runStatusOf(failed)).toEqual({ state: 'failed', runMs: 42, renderMs: 3, warnings: 1 });
  });

  it('is said as its state, its time rounded, and its warnings counted', () => {
    expect(describeRun({ state: 'running' })).toBe('Running…');
    expect(describeRun({ state: 'ready', runMs: 41.6, warnings: 0 })).toBe('Ready · 42 ms');
    expect(describeRun({ state: 'failed', runMs: 3, warnings: 2 })).toBe(
      'Failed · 3 ms · 2 warnings',
    );
  });

  it("counts the model's build in the time, and says it apart once it took a second", () => {
    expect(describeRun({ state: 'ready', runMs: 20, renderMs: 30.4, warnings: 0 })).toBe(
      'Ready · 50 ms',
    );
    expect(describeRun({ state: 'ready', runMs: 20, renderMs: 980, warnings: 0 })).toBe(
      'Ready · 1.0 s',
    );
    expect(describeRun({ state: 'ready', runMs: 20, renderMs: 36_218, warnings: 1 })).toBe(
      'Ready · 36.2 s (run 20 ms, model 36.2 s) · 1 warning',
    );
  });
});

describe("a run's problems", () => {
  it('are why it failed, then its warnings, each where it was', () => {
    expect(problemsOf(null)).toEqual([]);
    expect(problemsOf(headerOf({}))).toEqual([]);
    const failed = headerOf({
      error: { message: 'boom', line: 2, column: 5, param: 'width', path: [] },
      warnings: [
        { message: 'mended', line: 1, column: 1 },
        { message: 'meshed coarse', line: null, column: null },
        // A library's function warned: in that module, at its line
        { message: 'thin wall', line: 4, column: 3, file: 'lib/holes.kup' },
      ],
    });
    expect(problemsOf(failed)).toEqual([
      { severity: 'error', message: 'boom', line: 2, column: 5, file: null },
      { severity: 'warning', message: 'mended', line: 1, column: 1, file: null },
      { severity: 'warning', message: 'meshed coarse', line: null, column: null, file: null },
      { severity: 'warning', message: 'thin wall', line: 4, column: 3, file: 'lib/holes.kup' },
    ]);
  });
});
