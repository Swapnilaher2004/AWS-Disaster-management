/**
 * Parses every application source file and verifies that each
 * module can be imported. Run with: npm run syntax
 *
 * Catches the failure that matters most here: a module that
 * parses but throws at import time would take down every
 * instance in the fleet at once, because they all boot the
 * same golden AMI.
 */

import { readdir } from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const root = path.resolve(import.meta.dirname, '..');
const skip = new Set(['node_modules', 'public', '.git']);

async function collect(dir) {
  const entries = await readdir(dir, { withFileTypes: true });
  const files = [];

  for (const entry of entries) {
    if (skip.has(entry.name)) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) files.push(...await collect(full));
    else if (entry.name.endsWith('.js') || entry.name.endsWith('.mjs')) files.push(full);
  }

  return files;
}

// server.js binds a port on import, so it is parsed but not run.
// This script must skip itself too, or importing itself hangs.
const importSkip = new Set(['server.js', 'scripts/syntax-check.mjs']);

const files = (await collect(root)).sort();
let failures = 0;

for (const file of files) {
  const relative = path.relative(root, file).replace(/\\/g, '/');

  if (importSkip.has(relative)) {
    console.log(`  skipped import (starts a server): ${relative}`);
    continue;
  }

  try {
    await import(pathToFileURL(file).href);
    console.log(`  ok  ${relative}`);
  } catch (error) {
    failures += 1;
    console.error(`  FAIL ${relative}: ${error.message}`);
  }
}

console.log(`\n${files.length - failures} of ${files.length} modules loaded.`);

if (failures > 0) {
  console.error(`${failures} module(s) failed to load.`);
  process.exit(1);
}
