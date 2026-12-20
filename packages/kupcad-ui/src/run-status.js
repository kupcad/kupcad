// How the run a viewer shows went, for its status line, and what it said went wrong: from the
// preview frame's header, the same for every host.

/** @import { FrameHeader } from '@kupcad/protocol/types' */

/**
 * The run of the script shown: running, done, or failed; how long it took (ms): the script's run,
 * then the model's build (its geometry is made as it is shown, so a slow boolean lands here, not
 * in the run); and how many warnings it gave.
 * @typedef {object} RunStatus
 * @property {'running' | 'ready' | 'failed'} state
 * @property {number} [runMs]
 * @property {number} [renderMs]
 * @property {number} [warnings]
 */

/**
 * Something the run said went wrong: why it failed, or a warning, and where in the script it
 * was (a 1-based line and column, in UTF-8 bytes), null where it wasn't running.
 * @typedef {object} Problem
 * @property {'error' | 'warning'} severity
 * @property {string} message
 * @property {number | null} line
 * @property {number | null} column
 * @property {string | null} file the path in the project of the module whose code it is in (a
 *   library's function), its line and column that module's; null for the script shown
 */

/** @type {Record<RunStatus['state'], string>} */
const STATES = { running: 'Running…', ready: 'Ready', failed: 'Failed' };

/**
 * The run whose frame is `header`: running while none came (null).
 * @param {FrameHeader | null} header
 * @returns {RunStatus}
 */
export function runStatusOf(header) {
  if (!header) return { state: 'running' };
  return {
    state: header.error ? 'failed' : 'ready',
    runMs: header.timing.runMs,
    renderMs: header.timing.renderMs,
    warnings: header.warnings.length,
  };
}

/**
 * A time in ms said briefly: whole milliseconds under a second, else seconds to a tenth.
 * @param {number} ms
 */
const timeOf = (ms) => (ms < 999.5 ? `${Math.round(ms)} ms` : `${(ms / 1000).toFixed(1)} s`);

/**
 * What the status line says of `run`: its state, then its time (the run and the model's build
 * together, and apart once the build took a second or more) and its warnings.
 * @param {RunStatus} run
 */
export function describeRun(run) {
  const said = [STATES[run.state]];
  if (run.runMs !== undefined) {
    const renderMs = run.renderMs ?? 0;
    let time = timeOf(run.runMs + renderMs);
    if (renderMs >= 1000) time += ` (run ${timeOf(run.runMs)}, model ${timeOf(renderMs)})`;
    said.push(time);
  }
  if (run.warnings) said.push(`${run.warnings} warning${run.warnings === 1 ? '' : 's'}`);
  return said.join(' · ');
}

/**
 * What the run whose frame is `header` said went wrong: why it failed first, then its warnings;
 * nothing while none came (null).
 * @param {FrameHeader | null} header
 * @returns {Problem[]}
 */
export function problemsOf(header) {
  if (!header) return [];
  /** @type {Problem[]} */
  const problems = header.warnings.map(({ message, line, column, file }) => ({
    severity: 'warning',
    message,
    line,
    column,
    file: file ?? null,
  }));
  const { error } = header;
  if (error) {
    problems.unshift({
      severity: 'error',
      message: error.message,
      line: error.line,
      column: error.column,
      file: null,
    });
  }
  return problems;
}
