// The real `kupcad dap` (the core's build, or the one KUPCAD names) as VS Code's own test client
// of debug adapters speaks to it: the protocol as an editor has it, not as we do.

import assert from 'node:assert/strict';
import { dirname } from 'node:path';
import { after, afterEach, beforeEach, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { DebugClient } from '@vscode/debugadapter-testsupport';
import { KUPCAD } from './kupcad.js';

const SCRIPT = fileURLToPath(new URL('workspace/stepped.kup', import.meta.url));
const BROKEN = fileURLToPath(new URL('workspace/broken.kup', import.meta.url));
const THREAD = { threadId: 1 };
/** How long an answer or an event may take, on a loaded machine too. */
const ANSWER_MS = 30_000;

/** @type {DebugClient} */
let client;

beforeEach(async () => {
  client = new DebugClient(KUPCAD, 'dap', 'kupcad', { cwd: dirname(SCRIPT) });
  client.defaultTimeout = ANSWER_MS;
  await client.start();
});
afterEach(() => client.stop());

test('a breakpoint, a step, the variables and a typed expression', async () => {
  const stopped = client.waitForEvent('stopped');
  await Promise.all([
    client.waitForEvent('initialized').then(async () => {
      await client.setBreakpointsRequest({ source: { path: SCRIPT }, breakpoints: [{ line: 2 }] });
      await client.configurationDoneRequest();
    }),
    client.launch({ program: SCRIPT, params: { width: 21 } }),
    client.assertStoppedLocation('breakpoint', { path: SCRIPT, line: 2 }),
  ]);
  assert.deepEqual((await stopped).body.hitBreakpointIds, [1]);

  await Promise.all([
    client.nextRequest(THREAD),
    client.assertStoppedLocation('step', { path: SCRIPT, line: 3 }),
  ]);
  const { stackFrames } = (await client.stackTraceRequest(THREAD)).body;
  assert.deepEqual(
    stackFrames.map((frame) => frame.name),
    ['twice', 'script'],
  );
  const frameId = stackFrames[0].id;
  const [locals] = (await client.scopesRequest({ frameId })).body.scopes;
  const { variables } = (
    await client.variablesRequest({ variablesReference: locals.variablesReference })
  ).body;
  assert.deepEqual(
    variables.map(({ name, value }) => [name, value]),
    [
      ['n', '21'],
      ['doubled', '42'],
    ],
  );
  const typed = { expression: 'doubled = 5', frameId, context: 'repl' };
  assert.equal((await client.evaluateRequest(typed)).body.result, '5');

  await Promise.all([
    client.continueRequest(THREAD),
    client.assertOutput('stdout', '5\n'),
    client.waitForEvent('terminated'),
  ]);
});

test('a script that doesn’t compile says why', async () => {
  await Promise.all([
    client.configurationSequence(),
    client.launch({ program: BROKEN }),
    client.waitForEvent('terminated'),
    client.waitForEvent('output').then(({ body }) => {
      assert.equal(body.category, 'stderr');
      assert.match(body.output, /broken\.kup:2:/);
    }),
  ]);
});

// The client keeps its timers: without an end, the run waits for them
after(() => setImmediate(() => process.exit()));
