#!/usr/bin/env node
// Minimal WASI preview1 runner for Shen/JIT AOT .wasm binaries using Node's built-in node:wasi.
//
//   node tools/run-wasi.mjs FILE.wasm [ARGS...]
//
// SHEN_JIT_WASM_STACK_MB runs the module in a Worker whose stack is that many MiB, for a
// module built with as much (aot-build.sh --stack-size): Shen calls nest on the engine's
// stack. node --stack-size cannot give more than the thread has, and past that Node crashes.
import fs from 'node:fs';
import { isMainThread, Worker, workerData } from 'node:worker_threads';
import { WASI } from 'node:wasi';

async function run(args) {
  const wasi = new WASI({ version: 'preview1', args, env: process.env, returnOnExit: true });
  const mod = await WebAssembly.compile(fs.readFileSync(args[0]));
  const inst = await WebAssembly.instantiate(mod, wasi.getImportObject());
  const code = wasi.start(inst);
  return typeof code === 'number' ? code : 0;
}

if (!isMainThread) {
  process.exitCode = await run(workerData.args);
} else {
  const args = process.argv.slice(2);
  if (args.length < 1) {
    console.error('usage: node tools/run-wasi.mjs <file.wasm> [args...]');
    process.exit(2);
  }
  const mb = Number(process.env.SHEN_JIT_WASM_STACK_MB || 0);
  if (mb > 0) {
    const worker = new Worker(new URL(import.meta.url), {
      workerData: { args },
      resourceLimits: { stackSizeMb: mb },
    });
    worker.on('error', (e) => {
      console.error(e);
      process.exitCode = 1;
    });
    worker.on('exit', (code) => {
      process.exitCode ||= code;
    });
  } else {
    process.exit(await run(args));
  }
}
