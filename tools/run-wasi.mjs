#!/usr/bin/env node
// Minimal WASI preview1 runner for Shen/JIT AOT .wasm binaries using Node's built-in node:wasi.
import fs from 'node:fs';
import { WASI } from 'node:wasi';

const args = process.argv.slice(2);
if (args.length < 1) {
  console.error('usage: node tools/run-wasi.mjs <file.wasm> [args...]');
  process.exit(2);
}

const wasmPath = args[0];
const wasi = new WASI({
  version: 'preview1',
  args,
  env: process.env,
  returnOnExit: true,
});

const bytes = fs.readFileSync(wasmPath);
const mod = await WebAssembly.compile(bytes);
const inst = await WebAssembly.instantiate(mod, wasi.getImportObject());
const code = wasi.start(inst);
process.exit(typeof code === 'number' ? code : 0);
