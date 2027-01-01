import * as fs from 'node:fs';
import { beforeEach, describe, expect, it } from 'vitest';
import { ScriptValues } from '@kupcad/protocol';
import { DEBUG_TYPE, refusalOf, registerDebugger } from './debug.js';
import { documentAt, fake, resetFake, window } from './testing/vscode.js';

const SCRIPT = '/work/box.kup';
const LAUNCH = { type: DEBUG_TYPE, request: 'launch', name: 'Box', program: SCRIPT };
const manifest = JSON.parse(
  fs.readFileSync(new URL('../../package.json', import.meta.url), 'utf8'),
);

/** @type {ScriptValues} */
let values;
/** @type {ReturnType<typeof window.createOutputChannel>} */
let log;

/** @param {{ kupcad?: string | null }} [world] */
function registered(world = {}) {
  registerDebugger({
    kupcad: async () => (world.kupcad === undefined ? '/usr/local/bin/kupcad' : world.kupcad),
    memoryLimit: () => 6,
    values,
    log: /** @type {any} */ (log),
  });
  return {
    configuration: fake.debuggers[`${DEBUG_TYPE} configuration`],
    adapter: fake.debuggers[`${DEBUG_TYPE} adapter`],
    tracker: fake.debuggers[`${DEBUG_TYPE} tracker`],
  };
}

/** What the adapter is sent for `config`, or undefined, refused. @param {object} config */
const resolved = (config) =>
  registered().configuration.resolveDebugConfigurationWithSubstitutedVariables(undefined, config);

beforeEach(() => {
  resetFake();
  values = new ScriptValues();
  log = window.createOutputChannel();
});

describe('a launch configuration', () => {
  it('is the editor’s script when there is none', () => {
    const { configuration } = registered();
    expect(configuration.resolveDebugConfiguration(undefined, {})).toEqual({});
    fake.showEditor(documentAt('/work/notes.txt', 'plaintext'));
    expect(configuration.resolveDebugConfiguration(undefined, {})).toEqual({});
    fake.showEditor(documentAt(SCRIPT));
    const config = configuration.resolveDebugConfiguration(undefined, {});
    expect(config).toMatchObject({ type: DEBUG_TYPE, request: 'launch', program: SCRIPT });
    expect(refusalOf(config)).toBeNull();
    expect(configuration.resolveDebugConfiguration(undefined, LAUNCH)).toBe(LAUNCH);
  });

  it('takes the viewer’s values as they are at each start, the script’s defaults, or its own', async () => {
    const { adapter } = registered();
    /** What the adapter for the launch `configuration` is started with, past its memory limit. */
    const given = async (/** @type {object} */ configuration) =>
      (await adapter.createDebugAdapterDescriptor({ configuration })).args.slice(3);
    values.set(`file://${SCRIPT}`, { width: 50 });
    for (const config of [LAUNCH, { ...LAUNCH, params: 'viewer' }]) {
      const launch = resolved(config);
      expect(launch).not.toHaveProperty('params');
      values.set(`file://${SCRIPT}`, { width: 50 });
      expect(await given(launch)).toEqual(['-p', 'width=50']);
      // Restart starts an adapter for the same launch
      values.set(`file://${SCRIPT}`, { width: 60 });
      expect(await given(launch)).toEqual(['-p', 'width=60']);
    }
    for (const [params, sent] of [
      ['defaults', {}],
      [{ width: 7 }, { width: 7 }],
    ]) {
      const launch = resolved({ ...LAUNCH, params });
      expect(launch.params).toEqual(sent);
      expect(await given(launch)).toEqual([]);
    }
  });

  it('names the scripts shown with changes that aren’t saved', () => {
    documentAt('/work/lid.kup').isDirty = true;
    documentAt('/work/notes.txt', 'plaintext').isDirty = true;
    documentAt(SCRIPT);
    expect(resolved(LAUNCH).unsaved).toEqual(['/work/lid.kup']);
  });

  it.each([
    ['a program to run', { runtimeExecutable: '/bin/sh' }],
    ['arguments', { args: ['--memory-limit', '900GB'] }],
    ['an environment', { env: { KUPCAD_TIMEOUT: '0' } }],
    ['a folder', { cwd: '/' }],
    ['a port to debug on', { debugServer: 4711 }],
    ['what the extension itself adds', { unsaved: ['/etc/passwd'] }],
    ['no script', { program: undefined }],
    ['a script by a path from nowhere', { program: 'box.kup' }],
    ['values of no parameter', { params: [1] }],
    ['a word for the values it doesn’t know', { params: 'preset' }],
    ['another request', { request: 'attach' }],
  ])('is refused with %s', (_what, extra) => {
    expect(resolved({ ...LAUNCH, ...extra })).toBeUndefined();
    expect(fake.messages).toHaveLength(1);
    expect(fake.messages[0]).toMatchObject({ level: 'error' });
  });

  it('may hold what VS Code reads of any', () => {
    expect(
      refusalOf({ ...LAUNCH, noDebug: true, preLaunchTask: 'build', __sessionId: '1' }),
    ).toBeNull();
  });

  it('has a schema of the same attributes', () => {
    const [contributed] = manifest.contributes.debuggers;
    expect(contributed.type).toBe(DEBUG_TYPE);
    const schema = contributed.configurationAttributes.launch;
    expect(Object.keys(schema.properties)).toEqual(['program', 'params']);
    expect(schema.additionalProperties).toBe(false);
    for (const config of contributed.initialConfigurations) {
      expect(refusalOf({ ...config, program: SCRIPT })).toBeNull();
    }
    expect(manifest.capabilities.untrustedWorkspaces.supported).toBe(false);
  });
});

describe('the adapter', () => {
  it('is the kupcad that runs, with the memory limit, in the project’s folder', async () => {
    const { adapter } = registered();
    const folder = { uri: { fsPath: '/work' } };
    const started = await adapter.createDebugAdapterDescriptor({
      configuration: { ...LAUNCH, program: '/work/parts/box.kup' },
      workspaceFolder: folder,
    });
    expect(started).toMatchObject({
      command: '/usr/local/bin/kupcad',
      args: ['dap', '--memory-limit', '6GB'],
      options: { cwd: '/work' },
    });
    const alone = await adapter.createDebugAdapterDescriptor({
      configuration: { ...LAUNCH, program: '/else/box.kup' },
    });
    expect(alone.options.cwd).toBe('/else');
  });

  it('says so when no kupcad runs', async () => {
    const { adapter } = registered({ kupcad: null });
    await expect(adapter.createDebugAdapterDescriptor({ configuration: LAUNCH })).rejects.toThrow(
      /isn't running/,
    );
  });

  it('has why it ended written in the log', () => {
    const { tracker } = registered();
    const ended = tracker.createDebugAdapterTracker({});
    ended.onDidSendMessage({});
    ended.onExit(0, undefined);
    ended.onExit(undefined, 'SIGSEGV');
    ended.onError(new Error('spawn EACCES'));
    expect(log.lines).toEqual([
      'info: The debugger ended.',
      'error: The debugger ended with signal SIGSEGV.',
      'error: The debugger failed: spawn EACCES',
    ]);
    expect(fake.messages).toHaveLength(0);
    // A kupcad from before the debugger refuses the command, and says nothing of the protocol's
    tracker.createDebugAdapterTracker({}).onExit(1, undefined);
    expect(fake.messages[0].text).toMatch(/Update CLI/);
  });
});
