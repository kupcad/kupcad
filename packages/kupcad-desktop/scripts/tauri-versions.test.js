// `tauri build` refuses an app whose npm packages and Rust crates are on different minor releases
// of Tauri, and only a release runs it. The two lock files move apart (`pnpm update` or `cargo
// update`, one without the other), so this fails here what would fail there, at a tag.

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const NPM_SCOPE = '@tauri-apps/';
/** The npm package of Tauri itself; a plugin's has its crate's name without `tauri-`. */
const API = `${NPM_SCOPE}api`;

const ROOT = join(import.meta.dirname, '..');
const manifest = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'));
const cargoLock = readFileSync(join(ROOT, 'src-tauri/Cargo.lock'), 'utf8');

/**
 * The version Cargo.lock holds a crate at.
 * @param {string} crate
 * @returns {string | undefined}
 */
function crateVersion(crate) {
  return new RegExp(`^name = "${crate}"\\r?\\nversion = "([^"]+)"`, 'm').exec(cargoLock)?.[1];
}

/**
 * The version of an npm package as installed: read from its folder, as a plugin's `exports` keep
 * its package.json from being resolved.
 * @param {string} name
 * @returns {string}
 */
function npmVersion(name) {
  return JSON.parse(readFileSync(join(ROOT, 'node_modules', name, 'package.json'), 'utf8')).version;
}

/** @param {string} version */
const minor = (version) => version.split('.').slice(0, 2).join('.');

const PAIRS = Object.keys(manifest.dependencies)
  .filter((name) => name.startsWith(NPM_SCOPE))
  .map((name) => ({
    name,
    crate: name === API ? 'tauri' : `tauri-${name.slice(NPM_SCOPE.length)}`,
  }));

describe("Tauri's npm packages and Rust crates", () => {
  it('pairs the api and every plugin the app depends on', () => {
    expect(PAIRS.map(({ name }) => name)).toContain(API);
    expect(PAIRS.length).toBeGreaterThan(1);
  });

  it.each(PAIRS)('$name is on the minor release of the $crate crate', ({ name, crate }) => {
    const locked = crateVersion(crate);
    expect(locked, `${crate} in src-tauri/Cargo.lock`).toBeDefined();
    expect(`${name} ${minor(npmVersion(name))}`).toBe(
      `${name} ${minor(/** @type {string} */ (locked))}`,
    );
  });
});
