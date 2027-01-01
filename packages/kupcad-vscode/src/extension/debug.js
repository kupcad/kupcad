// The debugger: VS Code's own, over `kupcad dap`. A launch names a script and where its
// parameters' values come from, and nothing else: what runs is the kupcad the extension runs,
// with the options it gives it, so a launch.json that came with a project can't name a program.

import * as path from 'node:path';
import * as vscode from 'vscode';
import { errorText, memoryLimitOptions, paramOptions } from '@kupcad/protocol';
import { isScriptFile, NOT_RUNNING } from './scripts.js';

/** @import { ScriptValues } from '@kupcad/protocol' */

/** The debugger's type in a launch configuration, as the manifest has it. */
export const DEBUG_TYPE = 'kupcad';
/** Where a launch takes its parameters' values from, when it has none itself. */
export const PARAMS_FROM = { viewer: 'viewer', defaults: 'defaults' };
/** What a launch may say: the manifest's schema, which VS Code only warns by. */
const OWN_ATTRIBUTES = ['program', 'params'];
/** What VS Code itself reads of any launch. Not `debugServer`, which names a port to debug on. */
const VSCODE_ATTRIBUTES = [
  'type',
  'request',
  'name',
  'noDebug',
  'preLaunchTask',
  'postDebugTask',
  'presentation',
  'internalConsoleOptions',
  'suppressMultipleSessionWarning',
];
/** What VS Code adds for itself begins so (`__sessionId`). */
const VSCODE_PRIVATE = '__';

/**
 * @typedef {object} DebugOptions
 * @property {() => Promise<string | null>} kupcad the kupcad that runs, once its start is done, or null
 * @property {() => number} memoryLimit the most memory, in GB, the script may hold (the setting)
 * @property {ScriptValues} values
 * @property {vscode.LogOutputChannel} log
 */

/**
 * @param {DebugOptions} options
 * @returns {vscode.Disposable[]}
 */
export function registerDebugger(options) {
  return [
    vscode.debug.registerDebugConfigurationProvider(DEBUG_TYPE, {
      resolveDebugConfiguration: (_folder, config) => withScript(config),
      resolveDebugConfigurationWithSubstitutedVariables: (_folder, config) => {
        const refusal = refusalOf(config);
        if (refusal === null) return launchOf(config);
        void vscode.window.showErrorMessage(`The script can't be debugged: ${refusal}`);
        return undefined;
      },
    }),
    vscode.debug.registerDebugAdapterDescriptorFactory(DEBUG_TYPE, {
      async createDebugAdapterDescriptor(session) {
        const kupcad = await options.kupcad();
        if (!kupcad) throw new Error(NOT_RUNNING);
        // Where `kupcad run` runs: the project's folder, whose settings and packages it reads
        const cwd =
          session.workspaceFolder?.uri.fsPath ?? path.dirname(session.configuration.program);
        options.log.info(`Debugging ${session.configuration.program} with ${kupcad}`);
        return new vscode.DebugAdapterExecutable(
          kupcad,
          [
            'dap',
            ...memoryLimitOptions(options.memoryLimit()),
            ...viewerOptions(session.configuration, options.values),
          ],
          { cwd },
        );
      },
    }),
    vscode.debug.registerDebugAdapterTrackerFactory(DEBUG_TYPE, {
      createDebugAdapterTracker: () => trackerOf(options.log),
    }),
  ];
}

/**
 * `config`, or, when there is none (F5 without a launch.json), one for the editor's script; as
 * it is, for VS Code to open the launch.json of, when the editor has none.
 * @param {vscode.DebugConfiguration} config
 * @returns {vscode.DebugConfiguration}
 */
function withScript(config) {
  if (config.type || config.request || config.name) return config;
  const document = vscode.window.activeTextEditor?.document;
  if (!document || !isScriptFile(document)) return config;
  return {
    ...config,
    type: DEBUG_TYPE,
    request: 'launch',
    name: 'Debug the script',
    program: document.uri.fsPath,
  };
}

/**
 * Why `config` is no launch the extension makes, its variables filled in; null when it is one.
 * @param {vscode.DebugConfiguration} config
 * @returns {string | null}
 */
export function refusalOf(config) {
  if (config.request !== 'launch') return `a script is launched, not "${config.request}".`;
  const unknown = Object.keys(config).filter(
    (name) =>
      !OWN_ATTRIBUTES.includes(name) &&
      !VSCODE_ATTRIBUTES.includes(name) &&
      !name.startsWith(VSCODE_PRIVATE),
  );
  if (unknown.length > 0) {
    return `its launch configuration has ${unknown.map((name) => `"${name}"`).join(', ')}, which isn't known. It takes "program" and "params".`;
  }
  const { program, params } = config;
  if (typeof program !== 'string' || !path.isAbsolute(program)) {
    return 'its launch configuration\'s "program" must be the path of a .kup file.';
  }
  const given =
    params === undefined ||
    Object.values(PARAMS_FROM).includes(params) ||
    (typeof params === 'object' && params !== null && !Array.isArray(params));
  return given
    ? null
    : 'its launch configuration\'s "params" must be "viewer", "defaults" or an object of values.';
}

/**
 * The launch the adapter is sent for `config`: the values it names itself, none for the viewer's
 * (`viewerOptions`), and the files that run as they are on disk, not as the editor shows them.
 * @param {vscode.DebugConfiguration} config
 * @returns {vscode.DebugConfiguration}
 */
function launchOf({ params, ...config }) {
  const unsaved = vscode.workspace.textDocuments
    .filter((document) => document.isDirty && isScriptFile(document))
    .map((document) => document.uri.fsPath);
  const launch = { ...config, unsaved };
  if (params === undefined || params === PARAMS_FROM.viewer) return launch;
  return { ...launch, params: params === PARAMS_FROM.defaults ? {} : params };
}

/**
 * The adapter's options for the values the script has in the viewer now, when the `launch`
 * (`launchOf`) has none of its own. Given as the adapter starts, not in the launch: Restart
 * starts an adapter again with the launch as it was first made.
 * @param {vscode.DebugConfiguration} launch
 * @param {ScriptValues} values
 * @returns {string[]}
 */
function viewerOptions({ program, params }, values) {
  return params === undefined ? paramOptions(values.of(vscode.Uri.file(program).toString())) : [];
}

/**
 * Writes in `log` why an adapter ended.
 * @param {vscode.LogOutputChannel} log
 * @returns {vscode.DebugAdapterTracker}
 */
function trackerOf(log) {
  let spoke = false;
  return {
    onDidSendMessage: () => {
      spoke = true;
    },
    onError: (error) => log.error(`The debugger failed: ${errorText(error)}`),
    onExit: (code, signal) => {
      if (code === 0) return log.info('The debugger ended.');
      log.error(`The debugger ended with ${signal ? `signal ${signal}` : `code ${code}`}.`);
      // One that knows no `dap` says so on its stderr, which VS Code keeps to itself
      if (spoke) return;
      void vscode.window.showErrorMessage(
        "The kupcad that runs has no debugger, or couldn't start it: KupCAD: Update CLI installs the newest.",
      );
    },
  };
}
