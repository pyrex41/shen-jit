import http from 'node:http';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, '..');
const PORT = Number(process.env.PORT || 3000);
const MAX_BODY_BYTES = 256 * 1024;
const ALLOWED_OPTS = new Set(['-O2', '-Os']);
const ALLOWED_TARGETS = new Set(['native', 'wasm32-wasi']);

function runFile(cmd, args, opts = {}) {
  return new Promise((resolve) => {
    const start = Date.now();
    const child = execFile(
      cmd,
      args,
      {
        cwd: opts.cwd || ROOT,
        timeout: opts.timeout || 30000,
        maxBuffer: opts.maxBuffer || 4 * 1024 * 1024,
        env: { ...process.env, SHEN_JIT_MAX_HEAP: '256M', ...(opts.env || {}) },
      },
      (err, stdout, stderr) => {
        const ms = Date.now() - start;
        let code = 0;
        if (err) {
          code = typeof err.code === 'number' ? err.code : 1;
        }
        resolve({ code, stdout: stdout || '', stderr: stderr || '', ms, killed: Boolean(err && err.killed) });
      }
    );
    if (opts.stdin !== undefined && child.stdin) {
      child.stdin.end(String(opts.stdin));
    }
  });
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let total = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > MAX_BODY_BYTES) {
        reject(new Error('Request body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(raw ? JSON.parse(raw) : {});
      } catch {
        reject(new Error('Invalid JSON body'));
      }
    });
    req.on('error', reject);
  });
}

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

async function handleCompile(body) {
  const kernelKl = typeof body.kernelKl === 'string' ? body.kernelKl : '';
  const mainKl = typeof body.mainKl === 'string' ? body.mainKl : '';
  const stdin = typeof body.stdin === 'string' ? body.stdin : '';
  const opt = ALLOWED_OPTS.has(body.opt) ? body.opt : '-O2';
  const target = ALLOWED_TARGETS.has(body.target) ? body.target : 'native';
  const portableMem = Boolean(body.portableMem) || target === 'wasm32-wasi';
  const gcStress = Boolean(body.gcStress);
  const rawArgs = Array.isArray(body.args) ? body.args.slice(0, 16).map(String) : [];

  if (!mainKl.trim()) {
    return { status: 400, data: { error: 'main.kl cannot be empty' } };
  }

  const workDir = await fsp.mkdtemp(path.join(os.tmpdir(), 'shen-aot-web-'));
  try {
    const sliceDir = path.join(workDir, 'slice');
    await fsp.mkdir(sliceDir, { recursive: true });
    await fsp.writeFile(
      path.join(sliceDir, 'yggdrasil.manifest.txt'),
      'kernel-version=43.7\nneeds-eval=false\nuser=main.kl\n',
      'utf8'
    );
    await fsp.writeFile(
      path.join(sliceDir, 'kernel.kl'),
      kernelKl.trim() ? kernelKl : '(defun shen.initialise () true)\n',
      'utf8'
    );
    await fsp.writeFile(path.join(sliceDir, 'main.kl'), mainKl, 'utf8');

    const outBin = path.join(workDir, target === 'wasm32-wasi' ? 'app.wasm' : 'app');
    const outC = path.join(workDir, 'app.c');
    const buildArgs = [
      path.join(ROOT, 'tools/aot-build.sh'),
      sliceDir,
      outBin,
      '--target',
      target,
      '--opt',
      opt,
      '--emit-c',
      outC,
    ];
    if (portableMem && target === 'native') buildArgs.push('--portable-mem');

    const buildRes = await runFile('bash', buildArgs, { timeout: 45000 });
    let generatedC = '';
    try {
      generatedC = await fsp.readFile(outC, 'utf8');
    } catch {
      // Build may have failed before emitting C
    }

    if (buildRes.code !== 0) {
      return {
        status: 200,
        data: {
          ok: false,
          stage: 'build',
          target,
          buildCode: buildRes.code,
          buildMs: buildRes.ms,
          buildLog: (buildRes.stdout + '\n' + buildRes.stderr).trim(),
          generatedC,
        },
      };
    }

    const stat = await fsp.stat(outBin);
    const runEnv = gcStress ? { SHEN_JIT_GC_STRESS: '1', SHEN_JIT_MAX_HEAP: '256M' } : { SHEN_JIT_MAX_HEAP: '256M' };
    const runRes = target === 'wasm32-wasi'
      ? await runFile(process.execPath, ['--no-warnings', path.join(ROOT, 'tools/run-wasi.mjs'), outBin, ...rawArgs], {
          timeout: 15000,
          stdin,
          env: runEnv,
        })
      : await runFile(outBin, rawArgs, { timeout: 10000, stdin, env: runEnv });

    return {
      status: 200,
      data: {
        ok: true,
        target,
        buildMs: buildRes.ms,
        buildLog: (buildRes.stdout + '\n' + buildRes.stderr).trim(),
        binaryBytes: stat.size,
        cBytes: Buffer.byteLength(generatedC, 'utf8'),
        runCode: runRes.code,
        runMs: runRes.ms,
        killed: runRes.killed,
        stdout: runRes.stdout,
        stderr: runRes.stderr,
        generatedC: generatedC.length > 160000
          ? generatedC.slice(0, 160000) + '\n/* ... truncated in viewer (' + generatedC.length + ' bytes total) ... */\n'
          : generatedC,
      },
    };
  } finally {
    await fsp.rm(workDir, { recursive: true, force: true });
  }
}

const INDEX_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Shen/JIT AOT Workbench</title>
<meta name="description" content="Ahead-of-Time C11 & WebAssembly-ready compiler workbench for Shen/JIT and Yggdrasil shaken slices.">
<link rel="icon" type="image/png" href="/assets/shen-jit-icon-light.png" media="(prefers-color-scheme: light)">
<link rel="icon" type="image/png" href="/assets/shen-jit-icon-dark.png" media="(prefers-color-scheme: dark)">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=IBM+Plex+Sans:wght@400;500;600&family=JetBrains+Mono:wght@400;500;600&display=swap">
<style>
:root {
  --bg: #f7f9fb;
  --surface: #ffffff;
  --ink: #1f2328;
  --muted: #56616d;
  --rule: #dbe2e9;
  --code: #edf1f5;
  --slash: #e8a33d;
  --link: #8a5400;
  --mark: #fbf0db;
  --ok: #1a7f37;
  --err: #cf222e;
  --sans: "IBM Plex Sans", -apple-system, "Segoe UI", Roboto, sans-serif;
  --mono: "JetBrains Mono", ui-monospace, Menlo, Consolas, monospace;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #14181d; --surface: #1a2027; --ink: #e6ecf2; --muted: #9aa6b2;
    --rule: #2c343d; --code: #101419; --slash: #e8a33d; --link: #eeb65c;
    --mark: #2c2416; --ok: #3fb950; --err: #f85149; color-scheme: dark;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0; background: var(--bg); color: var(--ink);
  font: 400 15px/1.55 var(--sans);
}
.wrap { max-width: 1200px; margin: 0 auto; padding: 20px 24px 48px; }
header {
  display: flex; align-items: center; justify-content: space-between; gap: 16px;
  padding-bottom: 16px; border-bottom: 1px solid var(--rule); flex-wrap: wrap;
}
.brand-row { display: flex; align-items: center; gap: 14px; }
.brand-row img { height: 34px; width: auto; }
.logo-dark { display: none; }
@media (prefers-color-scheme: dark) {
  .logo-dark { display: block; }
  .logo-light { display: none; }
}
.title-group h1 {
  margin: 0; font: 600 18px/1.2 var(--mono); letter-spacing: -0.02em;
}
.title-group h1 span { color: var(--slash); }
.title-group p { margin: 2px 0 0; color: var(--muted); font-size: 13px; }
.header-actions { display: flex; gap: 8px; flex-wrap: wrap; }
button, select, input[type="text"] {
  font: 500 13px var(--mono); border: 1px solid var(--rule); border-radius: 4px;
  background: var(--surface); color: var(--ink); padding: 7px 12px;
}
button { cursor: pointer; transition: border-color 0.15s, background 0.15s; }
button:hover:not(:disabled) { border-color: var(--slash); }
button:disabled { opacity: 0.55; cursor: wait; }
button.primary {
  background: var(--ink); color: var(--bg); border-color: var(--ink);
}
button.primary:hover:not(:disabled) { opacity: 0.9; }
.toolbar {
  display: flex; align-items: center; justify-content: space-between; gap: 12px;
  margin: 16px 0 14px; flex-wrap: wrap;
}
.presets, .flags { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.preset-btn.active { border-color: var(--slash); background: var(--mark); color: var(--link); }
label.chk {
  display: inline-flex; align-items: center; gap: 6px; font: 400 13px var(--mono);
  color: var(--muted); cursor: pointer; padding: 4px 6px;
}
.grid { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 16px; }
@media (max-width: 900px) { .grid { grid-template-columns: 1fr; } }
.panel {
  background: var(--surface); border: 1px solid var(--rule); border-radius: 6px;
  display: flex; flex-direction: column; overflow: hidden;
}
.panel-head {
  display: flex; align-items: center; justify-content: space-between;
  padding: 9px 12px; border-bottom: 1px solid var(--rule);
  font: 600 12px var(--mono); color: var(--muted); text-transform: lowercase;
}
.panel-head .accent { color: var(--slash); }
textarea {
  width: 100%; border: 0; resize: vertical; padding: 12px;
  background: var(--code); color: var(--ink);
  font: 400 13px/1.55 var(--mono); font-variant-ligatures: none;
  outline: none;
}
.sub-row {
  display: grid; grid-template-columns: 1fr 1fr; gap: 10px;
  padding: 10px 12px; border-top: 1px solid var(--rule); background: var(--surface);
}
.field label { display: block; font: 600 11px var(--mono); color: var(--muted); margin-bottom: 4px; }
.field input { width: 100%; font-size: 12px; padding: 6px 8px; background: var(--code); }
.metrics {
  display: grid; grid-template-columns: repeat(4, minmax(0, 1fr));
  border-bottom: 1px solid var(--rule);
}
.metric { padding: 10px 12px; border-right: 1px solid var(--rule); }
.metric:last-child { border-right: 0; }
.metric .k { font: 500 11px var(--mono); color: var(--muted); }
.metric .v { font: 600 15px var(--mono); margin-top: 2px; }
.metric .v.ok { color: var(--ok); }
.metric .v.err { color: var(--err); }
.tabs { display: flex; border-bottom: 1px solid var(--rule); background: var(--surface); }
.tab {
  border: 0; border-bottom: 2px solid transparent; border-radius: 0;
  background: transparent; padding: 8px 14px; font: 500 12px var(--mono); color: var(--muted);
}
.tab.active { color: var(--ink); border-bottom-color: var(--slash); }
pre.out {
  margin: 0; padding: 12px; background: var(--code); color: var(--ink);
  font: 400 12.5px/1.55 var(--mono); overflow: auto; min-height: 360px; max-height: 520px;
  white-space: pre-wrap; word-break: break-word; font-variant-ligatures: none;
}
.suite-panel { margin-top: 16px; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand-row">
      <img class="logo-light" src="/assets/shen-jit-logo-light.png" alt="Shen/JIT">
      <img class="logo-dark" src="/assets/shen-jit-logo-dark.png" alt="Shen/JIT">
      <div class="title-group">
        <h1><span>/</span> aot workbench</h1>
        <p>Yggdrasil shaken slice &rarr; bytecode (.sbc) &rarr; portable ISO C11 &rarr; standalone native / Wasm-ready binary</p>
      </div>
    </div>
    <div class="header-actions">
      <button id="btn-test" type="button">make test-aot</button>
      <button id="btn-bench" type="button">bench AOT</button>
      <button id="btn-compile" class="primary" type="button">Compile &amp; Run AOT</button>
    </div>
  </header>

  <div class="toolbar">
    <div class="presets">
      <button type="button" class="preset-btn active" data-preset="fib">fib + *argv*</button>
      <button type="button" class="preset-btn" data-preset="tco">mutual TCO</button>
      <button type="button" class="preset-btn" data-preset="trap">trap-error</button>
      <button type="button" class="preset-btn" data-preset="dup">duplicate refusal (exit 3)</button>
    </div>
    <div class="flags">
      <select id="target-flag" aria-label="Target architecture">
        <option value="native">native</option>
        <option value="wasm32-wasi">wasm32-wasi (.wasm)</option>
      </select>
      <select id="opt-flag" aria-label="Optimization level">
        <option value="-O2">-O2 (speed)</option>
        <option value="-Os">-Os (size)</option>
      </select>
      <label class="chk"><input id="portable-mem" type="checkbox"> --portable-mem</label>
      <label class="chk"><input id="gc-stress" type="checkbox"> GC stress</label>
    </div>
  </div>

  <div class="grid">
    <div class="panel">
      <div class="panel-head"><span><span class="accent">[</span>main.kl<span class="accent">]</span> user slice</span><span>KLambda</span></div>
      <textarea id="main-kl" rows="13" spellcheck="false"></textarea>
      <div class="panel-head" style="border-top:1px solid var(--rule)"><span><span class="accent">[</span>kernel.kl<span class="accent">]</span> shaken kernel</span><span>boot hook</span></div>
      <textarea id="kernel-kl" rows="4" spellcheck="false"></textarea>
      <div class="sub-row">
        <div class="field">
          <label for="cli-args">CLI args (comma-separated)</label>
          <input id="cli-args" type="text" value="hello-aot">
        </div>
        <div class="field">
          <label for="stdin-text">stdin</label>
          <input id="stdin-text" type="text" value="">
        </div>
      </div>
    </div>

    <div class="panel">
      <div class="metrics">
        <div class="metric"><div class="k">status</div><div class="v" id="m-status">ready</div></div>
        <div class="metric"><div class="k">binary size</div><div class="v" id="m-size">&mdash;</div></div>
        <div class="metric"><div class="k">build time</div><div class="v" id="m-build">&mdash;</div></div>
        <div class="metric"><div class="k">run time</div><div class="v" id="m-run">&mdash;</div></div>
      </div>
      <div class="tabs">
        <button type="button" class="tab active" data-tab="output">output</button>
        <button type="button" class="tab" data-tab="log">pipeline log</button>
        <button type="button" class="tab" data-tab="c">generated C11</button>
      </div>
      <pre class="out" id="viewer">Click "Compile & Run AOT" to lower, emit C11, compile, strip, and execute.</pre>
    </div>
  </div>

  <div class="panel suite-panel" id="suite-panel" style="display:none">
    <div class="panel-head"><span id="suite-title">suite output</span><span id="suite-status"></span></div>
    <pre class="out" id="suite-out" style="min-height:140px;max-height:340px"></pre>
  </div>
</div>

<script>
const PRESETS = {
  fib: {
    kernelKl: '(defun shen.initialise () (set *kboot* 40))\\n(set *ktop* 2)\\n',
    mainKl: [
      '(defun fib (N) (if (< N 2) N (+ (fib (- N 1)) (fib (- N 2)))))',
      '(defun write-str (S)',
      '  (if (= S "")',
      '      ()',
      '      (do (write-byte (string->n S) (value *stoutput*))',
      '          (write-str (tlstr S)))))',
      '(write-str (cn "boot=" (cn (str (+ (value *kboot*) (value *ktop*)))',
      '           (cn " fib(25)=" (cn (str (fib 25))',
      '           (cn " arg1=" (cn (hd (tl (value *argv*))) (n->string 10))))))))',
      ''
    ].join('\\n'),
    args: 'hello-aot'
  },
  tco: {
    kernelKl: '(defun shen.initialise () true)\\n',
    mainKl: [
      '(defun even? (N) (if (= N 0) true (odd? (- N 1))))',
      '(defun odd? (N) (if (= N 0) false (even? (- N 1))))',
      '(defun write-str (S)',
      '  (if (= S "") () (do (write-byte (string->n S) (value *stoutput*)) (write-str (tlstr S)))))',
      '(write-str (cn "even?(200000)=" (cn (str (even? 200000)) (n->string 10))))',
      ''
    ].join('\\n'),
    args: ''
  },
  trap: {
    kernelKl: '(defun shen.initialise () true)\\n',
    mainKl: [
      '(defun write-str (S)',
      '  (if (= S "") () (do (write-byte (string->n S) (value *stoutput*)) (write-str (tlstr S)))))',
      '(write-str (cn "caught: "',
      '           (cn (trap-error (simple-error "aot trap works") (lambda E (error-to-string E)))',
      '               (n->string 10))))',
      ''
    ].join('\\n'),
    args: ''
  },
  dup: {
    kernelKl: '(defun shen.initialise () true)\\n',
    mainKl: '(defun f (X) X)\\n(defun f (X) (+ X 1))\\n(f 1)\\n',
    args: ''
  }
};

const els = {
  mainKl: document.getElementById('main-kl'),
  kernelKl: document.getElementById('kernel-kl'),
  cliArgs: document.getElementById('cli-args'),
  stdinText: document.getElementById('stdin-text'),
  targetFlag: document.getElementById('target-flag'),
  optFlag: document.getElementById('opt-flag'),
  portableMem: document.getElementById('portable-mem'),
  gcStress: document.getElementById('gc-stress'),
  viewer: document.getElementById('viewer'),
  mStatus: document.getElementById('m-status'),
  mSize: document.getElementById('m-size'),
  mBuild: document.getElementById('m-build'),
  mRun: document.getElementById('m-run'),
  btnCompile: document.getElementById('btn-compile'),
  btnTest: document.getElementById('btn-test'),
  btnBench: document.getElementById('btn-bench'),
  suitePanel: document.getElementById('suite-panel'),
  suiteTitle: document.getElementById('suite-title'),
  suiteStatus: document.getElementById('suite-status'),
  suiteOut: document.getElementById('suite-out')
};

let lastResult = { output: '', log: '', c: '' };
let activeTab = 'output';

function setTab(name) {
  activeTab = name;
  document.querySelectorAll('.tab').forEach(b => b.classList.toggle('active', b.dataset.tab === name));
  els.viewer.textContent = lastResult[name] || '(empty)';
}

function loadPreset(key) {
  const p = PRESETS[key];
  if (!p) return;
  els.mainKl.value = p.mainKl;
  els.kernelKl.value = p.kernelKl;
  els.cliArgs.value = p.args;
  document.querySelectorAll('.preset-btn').forEach(b => b.classList.toggle('active', b.dataset.preset === key));
}

document.querySelectorAll('.preset-btn').forEach(b => b.addEventListener('click', () => loadPreset(b.dataset.preset)));
document.querySelectorAll('.tab').forEach(b => b.addEventListener('click', () => setTab(b.dataset.tab)));

async function compileAndRun() {
  els.btnCompile.disabled = true;
  els.mStatus.textContent = 'compiling...';
  els.mStatus.className = 'v';
  try {
    const args = els.cliArgs.value.trim() ? els.cliArgs.value.split(',').map(s => s.trim()) : [];
    const res = await fetch('/api/compile', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        kernelKl: els.kernelKl.value,
        mainKl: els.mainKl.value,
        stdin: els.stdinText.value,
        args,
        target: els.targetFlag.value,
        opt: els.optFlag.value,
        portableMem: els.portableMem.checked,
        gcStress: els.gcStress.checked
      })
    });
    const d = await res.json();
    if (!d.ok) {
      els.mStatus.textContent = 'exit ' + (d.buildCode ?? res.status);
      els.mStatus.className = 'v err';
      els.mSize.textContent = '—';
      els.mBuild.textContent = d.buildMs ? d.buildMs + ' ms' : '—';
      els.mRun.textContent = '—';
      lastResult = {
        output: d.buildLog || d.error || 'Build failed',
        log: d.buildLog || d.error || '',
        c: d.generatedC || '(no C emitted)'
      };
      setTab('output');
      return;
    }
    els.mStatus.textContent = d.runCode === 0 ? 'exit 0' : 'exit ' + d.runCode;
    els.mStatus.className = d.runCode === 0 ? 'v ok' : 'v err';
    els.mSize.textContent = (d.binaryBytes / 1024).toFixed(1) + ' KiB';
    els.mBuild.textContent = d.buildMs + ' ms';
    els.mRun.textContent = d.runMs + ' ms';
    let out = d.stdout || '';
    if (d.stderr) out += (out ? '\\n--- stderr ---\\n' : '') + d.stderr;
    lastResult = {
      output: out || '(no output)',
      log: d.buildLog + '\\n\\nbinary: ' + d.binaryBytes + ' bytes (' + (d.binaryBytes / 1024).toFixed(1) + ' KiB), generated C: ' + d.cBytes + ' bytes',
      c: d.generatedC || ''
    };
    setTab(activeTab);
  } catch (err) {
    els.mStatus.textContent = 'error';
    els.mStatus.className = 'v err';
    els.viewer.textContent = String(err);
  } finally {
    els.btnCompile.disabled = false;
  }
}

async function runSuite(endpoint, title, btn) {
  btn.disabled = true;
  els.suitePanel.style.display = 'flex';
  els.suiteTitle.textContent = title;
  els.suiteStatus.textContent = 'running...';
  els.suiteOut.textContent = 'Running ' + title + '...';
  try {
    const res = await fetch(endpoint, { method: 'POST' });
    const d = await res.json();
    els.suiteStatus.textContent = (d.code === 0 ? 'PASS' : 'FAIL (exit ' + d.code + ')') + ' · ' + d.ms + ' ms';
    els.suiteOut.textContent = (d.stdout + (d.stderr ? '\\n' + d.stderr : '')).trim();
  } catch (err) {
    els.suiteStatus.textContent = 'ERROR';
    els.suiteOut.textContent = String(err);
  } finally {
    btn.disabled = false;
  }
}

els.btnCompile.addEventListener('click', compileAndRun);
els.btnTest.addEventListener('click', () => runSuite('/api/test', 'make test-aot', els.btnTest));
els.btnBench.addEventListener('click', () => runSuite('/api/bench', 'build/test_aot_bench --measure', els.btnBench));

loadPreset('fib');
</script>
</body>
</html>
`;

const server = http.createServer(async (req, res) => {
  try {
    const parsed = new URL(req.url || '/', `http://localhost:${PORT}`);
    const pathname = parsed.pathname;

    if (req.method === 'GET' && (pathname === '/' || pathname === '/index.html')) {
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8',
        'Content-Length': Buffer.byteLength(INDEX_HTML),
      });
      res.end(INDEX_HTML);
      return;
    }

    if (req.method === 'GET' && pathname === '/api/health') {
      sendJson(res, 200, { ok: true });
      return;
    }

    if (req.method === 'GET' && pathname.startsWith('/assets/')) {
      const name = path.basename(pathname);
      const filePath = path.join(ROOT, 'assets', name);
      if (filePath.startsWith(path.join(ROOT, 'assets') + path.sep) && fs.existsSync(filePath)) {
        const ext = path.extname(name).toLowerCase();
        const mime = ext === '.png' ? 'image/png' : ext === '.svg' ? 'image/svg+xml' : 'application/octet-stream';
        const buf = await fsp.readFile(filePath);
        res.writeHead(200, { 'Content-Type': mime, 'Content-Length': buf.length, 'Cache-Control': 'public, max-age=3600' });
        res.end(buf);
        return;
      }
      res.writeHead(404);
      res.end('Not found');
      return;
    }

    if (req.method === 'POST' && pathname === '/api/compile') {
      const body = await readJsonBody(req);
      const result = await handleCompile(body);
      sendJson(res, result.status, result.data);
      return;
    }

    if (req.method === 'POST' && pathname === '/api/test') {
      const r = await runFile('make', ['test-aot'], { timeout: 60000 });
      sendJson(res, 200, r);
      return;
    }

    if (req.method === 'POST' && pathname === '/api/bench') {
      const benchBin = path.join(ROOT, 'build/test_aot_bench');
      if (!fs.existsSync(benchBin)) {
        await runFile('make', ['build/test_aot_bench'], { timeout: 60000 });
      }
      const r = await runFile(benchBin, ['--measure'], { timeout: 60000 });
      sendJson(res, 200, r);
      return;
    }

    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Not found');
  } catch (err) {
    sendJson(res, 500, { error: err instanceof Error ? err.message : String(err) });
  }
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`Shen/JIT AOT Workbench listening on http://0.0.0.0:${PORT}`);
});
