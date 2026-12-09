#!/usr/bin/env node
// Parse-checks Mermaid sources without rendering them. Exits 0 when every
// file parses, 1 when any does not, 2 on a usage error.
//
// Rendering needs Chromium, whose sandbox cannot start under the session's
// flags, and Chromium is never run without it. See
// docs/designs/0208-documentation-tooling.md, Decision 4.
//
// mermaid expects a DOM when it loads; jsdom provides one. Nothing is laid
// out or drawn.
import { readFile } from 'node:fs/promises';
import { JSDOM } from 'jsdom';

const files = process.argv.slice(2);
if (files.length === 0) {
  console.error('usage: mmd-check FILE...');
  process.exit(2);
}

const { window } = new JSDOM('');
globalThis.window = window;
globalThis.document = window.document;
const { default: mermaid } = await import('mermaid');
mermaid.initialize({ startOnLoad: false });

let failed = 0;
for (const file of files) {
  try {
    await mermaid.parse(await readFile(file, 'utf8'));
  } catch (err) {
    failed = 1;
    console.error(`${file}: ${String(err?.message ?? err).split('\n').join('\n  ')}`);
  }
}
process.exit(failed);
