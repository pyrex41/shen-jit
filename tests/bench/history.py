"""Measure published releases of Shen/JIT together, for the performance history.

    python3 tests/bench/history.py measure --machine NAME [--full] [--rounds N] [--kernel DIR]
                                          [--cache DIR] [--dir DIR] VERSION...
    python3 tests/bench/history.py sizes [--cache DIR] [--out FILE] VERSION...

measure takes each version's archive for this platform, as users install it, and times
releases.py's workloads with every release in one run, on one machine. Each round runs each
release once, starting from a different one, and the newest release runs a second time under
its own label: what that copy differs by is the run's noise. A workload a release cannot run is
recorded as unavailable. Each release also runs every workload once with SHEN_JIT_STATS, for
its collector and code counts, which do not depend on the machine. NAME names the machine in
public: give its model, not its host name.

A run goes to DIR/MACHINE-PLATFORM/SERIES/, a file for each release it adds, VERSION.json, and
is never rewritten. The first measures every
VERSION and starts the machine's series. A later one measures only the VERSIONs the series
lacks, beside its newest and oldest release on record: the page scales the new ones by how
this run measured the newest against its record, and the run is kept only if the oldest then
matches its record and their exact counts agree. If not, the machine has changed, and --full
measures every VERSION again, starting another series. So does a change to the workloads, or
to how this file measures.

sizes records the size of each version's archives and executables on every platform, from
the archives alone, into FILE, keeping the versions it does not name.

Archives are kept in --cache, under vVERSION/, with the release's SHA256SUMS, which each is
checked against. One that is there is not fetched again: copy a draft's archives there to
measure it without downloading. Fetching uses gh, which can read drafts, if it is on the PATH,
and else HTTPS where gh fails."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
import zipfile

import independent
import releases
sys.path.insert(0, str(independent.REPO / 'tools'))
import perf_history  # noqa: E402  The page's merge of a machine's runs, which a run is checked by.

REPO = independent.REPO
SLUG = 'tizoc/shen-jit'
PLATFORMS = ('linux-arm64', 'linux-arm64-static', 'linux-x86_64', 'linux-x86_64-static',
             'macos-arm64', 'windows-x86_64')
# What the workloads are and how they are measured: a change to any of these needs another
# series. A change to how this file measures needs one too, which --full starts.
HARNESS = ('tests/bench/releases.py', 'tests/bench/rusage.c', 'tests/bench/independent.py',
           'tests/bench/numeric-typed.shenmod', 'tests/bench/numeric-typed.shen',
           'tests/bench/numeric-typed-run.shen', 'tests/thorn-setup.shen', 'tests/thorn.expected')
COUNTERS = (('collections', r'(\d+) collections'), ('peak_heap_kb', r'peak occupied heap (\d+) KB'),
            ('native_code_kb', r'native code generated: (\d+) KB'),
            ('code_objects', r'(\d+) code objects compiled'))


# --- Archives ----------------------------------------------------------------------------------

def version_of(v):
    return v[1:] if v.startswith('v') else v


def asset(version, plat):
    return f'shen-jit-{version}-{plat}.' + ('zip' if plat.startswith('windows') else 'tar.gz')


def host_platform():
    machine = platform.machine().lower()
    arch = {'aarch64': 'arm64', 'arm64': 'arm64', 'x86_64': 'x86_64', 'amd64': 'x86_64'}.get(machine)
    system = {'darwin': 'macos', 'linux': 'linux', 'win32': 'windows'}.get(sys.platform)
    if not arch or not system:
        sys.exit(f'no release archive for {sys.platform} {machine}')
    return f'{system}-{arch}'


def download(version, name, dest):
    tmp = dest.with_suffix(dest.suffix + '.part')
    if shutil.which('gh'):
        # gh when it is signed in; the releases are public, so a plain download otherwise.
        with tempfile.TemporaryDirectory(dir=dest.parent) as d:
            got = subprocess.run(['gh', 'release', 'download', 'v' + version, '-R', SLUG, '-p', name, '-D', d],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if got.returncode == 0:
                Path(d, name).replace(dest)
                return
    url = f'https://github.com/{SLUG}/releases/download/v{version}/{name}'
    with urllib.request.urlopen(url) as r, open(tmp, 'wb') as f:
        shutil.copyfileobj(r, f)
    tmp.replace(dest)


def fetch(version, name, cache):
    """The path of a release's asset in the cache, fetched if missing and checked against the
    release's SHA256SUMS."""
    folder = cache / f'v{version}'
    folder.mkdir(parents=True, exist_ok=True)
    sums = folder / 'SHA256SUMS'
    if not sums.exists():
        download(version, 'SHA256SUMS', sums)
    expected = {}
    for line in sums.read_text().splitlines():
        if line.strip():
            digest, file = line.split(maxsplit=1)
            expected[file.lstrip('*')] = digest
    if name not in expected:
        raise ValueError(f'{sums} does not list {name}')
    path = folder / name
    if not path.exists():
        download(version, name, path)
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected[name]:
        raise ValueError(f'{path} does not match {sums}')
    return path


def members(archive):
    """The sizes of the files in an archive, by their path inside it."""
    if archive.suffix == '.zip':
        with zipfile.ZipFile(archive) as z:
            return {i.filename: i.file_size for i in z.infolist() if not i.is_dir()}
    with tarfile.open(archive) as t:
        return {m.name: m.size for m in t.getmembers() if m.isfile()}


def unpack(archive, dest):
    """Unpacks an archive into dest once, and returns dest."""
    done = dest / '.unpacked'
    if done.exists():
        return dest
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True)
    if archive.suffix == '.zip':
        with zipfile.ZipFile(archive) as z:
            z.extractall(dest)
    else:
        root = str(dest.resolve())
        with tarfile.open(archive) as t:
            for m in t.getmembers():
                target = str((dest / m.name).resolve())
                if not (m.isfile() or m.isdir()) or os.path.commonpath([root, target]) != root:
                    raise ValueError(f'{archive}: unexpected member {m.name}')
            if hasattr(tarfile, 'data_filter'):
                t.extractall(dest, filter='data')
            else:
                t.extractall(dest)
    done.touch()
    return dest


def executable(version, plat, cache):
    """The release's shen-jit for this platform, unpacked with its libraries."""
    name = asset(version, plat)
    top = unpack(fetch(version, name, cache), cache / f'v{version}' / plat)
    exe = 'shen-jit' + ('.exe' if plat.startswith('windows') else '')
    return top / f'shen-jit-{version}-{plat}' / exe


def sizes(versions, cache, out):
    data = json.loads(out.read_text()) if out.exists() else {'format': 1, 'releases': {}}
    for version in versions:
        row = {'date': tag_date(version), 'platforms': {}}
        for plat in PLATFORMS:
            archive = fetch(version, asset(version, plat), cache)
            inside = members(archive)
            ext = '.exe' if plat.startswith('windows') else ''
            top = f'shen-jit-{version}-{plat}/'
            row['platforms'][plat] = {'archive_bytes': archive.stat().st_size,
                                      'shen_jit_bytes': inside[top + 'shen-jit' + ext],
                                      'stlib_bytes': inside.get(top + 'shen-jit-stlib' + ext)}
        data['releases'][version] = row
    data['releases'] = dict(sorted(data['releases'].items(), key=lambda kv: version_key(kv[0])))
    out.write_text(perf_history.dumps(data))


def version_key(v):
    return tuple(int(x) if x.isdigit() else x for x in re.split(r'[.-]', v))


def tag_date(version):
    p = subprocess.run(['git', '-C', str(REPO), 'for-each-ref', f'refs/tags/v{version}',
                        '--format=%(creatordate:short)'], capture_output=True, text=True)
    return p.stdout.strip() or None


# --- The machine -------------------------------------------------------------------------------

def cpu():
    try:
        if sys.platform == 'darwin':
            return subprocess.run(['sysctl', '-n', 'machdep.cpu.brand_string'],
                                  capture_output=True, text=True, check=True).stdout.strip()
        if sys.platform == 'linux':
            info = Path('/proc/cpuinfo').read_text()
            m = re.search(r'^model name\s*:\s*(.+)$', info, re.M)
            if m:
                return m.group(1).strip()
            p = subprocess.run(['lscpu'], capture_output=True, text=True)
            m = re.search(r'^Model name:\s*(.+)$', p.stdout, re.M)
            if m:
                return m.group(1).strip()
        if sys.platform == 'win32':
            import winreg
            key = winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'HARDWARE\DESCRIPTION\System\CentralProcessor\0')
            return winreg.QueryValueEx(key, 'ProcessorNameString')[0].strip()
    except (OSError, subprocess.CalledProcessError):
        pass
    return platform.processor() or platform.machine()


def operating_system():
    if sys.platform == 'darwin':
        return f'macOS {platform.mac_ver()[0]}'
    if sys.platform == 'linux':
        try:
            m = re.search(r'^PRETTY_NAME="?([^"\n]+)', Path('/etc/os-release').read_text(), re.M)
            name = m.group(1) if m else 'Linux'
        except OSError:
            name = 'Linux'
        return f'{name}, kernel {platform.release()}'
    return f'{platform.system()} {platform.version()}'


def harness_hash():
    h = hashlib.sha256()
    for rel in HARNESS:
        h.update(rel.encode() + b'\0' + (REPO / rel).read_bytes() + b'\0')
    return h.hexdigest()


# --- Measuring ---------------------------------------------------------------------------------

def measure_windows(command, cwd, stdin, ok):
    """releases.measure on Windows: CPU time and the peak working set from the process handle
    after the child exits, as Python has no wait4 there."""
    import ctypes
    from ctypes import wintypes

    class FILETIME(ctypes.Structure):
        _fields_ = [('low', wintypes.DWORD), ('high', wintypes.DWORD)]

    class COUNTERS(ctypes.Structure):
        _fields_ = [('cb', wintypes.DWORD), ('PageFaultCount', wintypes.DWORD)] + \
                   [(n, ctypes.c_size_t) for n in ('PeakWorkingSetSize', 'WorkingSetSize',
                                                   'QuotaPeakPagedPoolUsage', 'QuotaPagedPoolUsage',
                                                   'QuotaPeakNonPagedPoolUsage', 'QuotaNonPagedPoolUsage',
                                                   'PagefileUsage', 'PeakPagefileUsage')]

    kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
    with tempfile.TemporaryFile() as src, tempfile.TemporaryFile() as dst:
        src.write(stdin.encode())
        src.seek(0)
        start = time.perf_counter()
        with subprocess.Popen(command, cwd=cwd, stdin=src, stdout=dst, stderr=subprocess.STDOUT) as child:
            child.wait()
            elapsed = time.perf_counter() - start
            handle = wintypes.HANDLE(int(child._handle))
            times = [FILETIME() for _ in range(4)]
            counters = COUNTERS(cb=ctypes.sizeof(COUNTERS))
            if not (kernel32.GetProcessTimes(handle, *[ctypes.byref(t) for t in times]) and
                    kernel32.K32GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb)):
                raise ValueError(f'{command}: no process counters (error {ctypes.get_last_error()})')
        dst.seek(0)
        output = dst.read().decode(errors='replace')
    if child.returncode:
        raise ValueError(f'{command} exited {child.returncode}\n{output[-2000:]}')
    if not ok(output):
        raise ValueError(f'{command} failed its output check\n{output[-2000:]}')
    cpu_100ns = sum((t.high << 32 | t.low) for t in times[2:])  # kernel and user time
    return elapsed * 1000, cpu_100ns / 10000, counters.PeakWorkingSetSize / 1048576


def measure(command, cwd, stdin, ok):
    if hasattr(os, 'wait4'):
        return releases.measure(command, cwd, stdin, ok)
    return measure_windows(command, cwd, stdin, ok)


def counters(command, cwd, stdin):
    """What SHEN_JIT_STATS reports for one run, as far as this release reports it."""
    env = dict(os.environ, SHEN_JIT_STATS='1')
    p = subprocess.run(command, cwd=cwd, input=stdin.encode(), stdout=subprocess.DEVNULL,
                       stderr=subprocess.PIPE, env=env)
    err = p.stderr.decode(errors='replace')
    found = {}
    for key, pattern in COUNTERS:
        m = re.search(pattern, err)
        if m:
            found[key] = int(m.group(1))
    return found


def kernel_of(exe, work):
    """The kernel a release was built from, as it reports it."""
    p = subprocess.run([str(exe), 'eval', '-e', '(value *version*)'], cwd=work, stdin=subprocess.DEVNULL,
                       capture_output=True, text=True)
    lines = [l.strip().strip('"') for l in p.stdout.splitlines() if l.strip()]
    return lines[-1] if p.returncode == 0 and lines else None


def history(entries, kernel, rounds, work):
    """Measures entries, a list of (label, executable), the last a repeat of the one before."""
    independent.prepare_kernel(kernel, [], work)
    jobs = releases.workloads(work)
    jobs['run numeric'] = (work, [], '', None)
    labels = [label for label, _ in entries]
    exes = dict(entries)
    stlibs = {label: exe.with_name(exe.name.replace('shen-jit', 'shen-jit-stlib', 1)) for label, exe in entries}
    programs = {label: work / f'numeric-{i}' for i, label in enumerate(labels)}
    checks = {}

    def ok_for(label, job_ok):
        if job_ok is not None:
            return job_ok

        def numeric_ok(output):
            values = releases.checks(output)
            if checks.setdefault(label, values) != values:
                raise ValueError(f'numeric results changed from {checks[label]} to {values}')
            return True
        return numeric_ok

    def command(name, label, program=None):
        if name == 'run numeric':
            return [str(programs[label])]
        exe = stlibs[label] if name.startswith('THORN') else exes[label]
        cmd = [str(exe)] + jobs[name][1]
        if name == 'build numeric':
            program = program or programs[label]
            program.unlink(missing_ok=True)
            cmd.append(str(program))
        return cmd

    results = {}
    for name, (cwd, _, stdin, job_ok) in jobs.items():
        samples = {label: [] for label in labels}
        missing = {}
        for label in labels:
            if name.startswith('THORN') and not stlibs[label].exists():
                missing[label] = 'no shen-jit-stlib beside the executable'
            elif name == 'run numeric' and 'build numeric' in results and \
                    'unavailable' in results['build numeric'][label]:
                missing[label] = 'no closed numeric program'
        for r in range(-1, rounds):  # One checked warm-up round, in which a failure is recorded.
            k = (r + 1) % len(labels)
            for label in labels[k:] + labels[:k]:
                if label in missing:
                    continue
                try:
                    row = measure(command(name, label), cwd, stdin, ok_for(label, job_ok))
                except ValueError as e:
                    if r >= 0:
                        raise
                    missing[label] = private(str(e), [work, exes[label].parent])[-500:]
                    continue
                if r >= 0:
                    samples[label].append(row)
            print(f'{name}: round {r + 1} of {rounds}', file=sys.stderr, flush=True)
        results[name] = {}
        for label in labels:
            if label in missing:
                results[name][label] = {'unavailable': missing[label]}
            else:
                results[name][label] = microseconds(releases.summary(samples[label]))
                if label != labels[-1]:
                    # The counted build writes elsewhere, to keep the program the timed runs built.
                    cmd = command(name, label, work / f'counted-{labels.index(label)}')
                    results[name][label]['counters'] = counters(cmd, cwd, stdin)
    return results, checks, {label: programs[label].stat().st_size for label in labels
                             if programs[label].exists()}


def microseconds(cell):
    """Times to the microsecond, which is as fine as the timers are."""
    for metric in ('wall_ms', 'cpu_ms'):
        if metric in cell:
            cell[metric] = {'median': round(cell[metric]['median'], 3),
                            'samples': [round(x, 3) for x in cell[metric]['samples']]}
    return cell


def private(text, folders):
    """A failure's text without the folders it ran in, the checkout or the home directory, which a
    run, being public, leaves out. The checkout's files are named from its root."""
    root = Path(__file__).resolve().parents[2]
    for folder in sorted({str(Path(f).resolve()) for f in folders} | {str(Path(f)) for f in folders}, key=len,
                         reverse=True):
        text = text.replace(folder, '...')
    text = text.replace(str(root) + os.sep, '').replace(str(root), '.')
    return text.replace(str(Path.home()), '~')


def plan(merged, versions, full, harness, kernel):
    """What a run measures: ('full', versions, []) for every release, ('append', references,
    missing) for the releases the machine's series lacks, beside its newest and oldest on
    record, or ('none', [], [])."""
    if full or merged is None:
        return 'full', versions, []
    if merged['harness']['sha256'] != harness or merged['harness']['kernel'] != kernel:
        raise ValueError("the workloads changed since this machine's series began: measure every release "
                         "again with --full (make perf-history FULL=1)")
    known = [r['version'] for r in merged['releases']]
    missing = [v for v in versions if v not in known]
    if not missing:
        return 'none', [], []
    return 'append', [known[-1]] + ([known[0]] if known[0] != known[-1] else []), missing


def run_id(runs, today):
    """Today's date, with -2, -3 and so on if a run on record already has it."""
    taken = {rid for _, rid in runs}
    n = 1
    while (today + ('' if n == 1 else f'-{n}')) in taken:
        n += 1
    return today + ('' if n == 1 else f'-{n}')


def measure_command(args):
    versions = sorted({version_of(v) for v in args.versions}, key=version_key)
    plat = host_platform()
    slug = re.sub(r'[^a-z0-9]+', '-', args.machine.lower()).strip('-')
    folder = args.dir / f'{slug}-{plat}'
    recorded = perf_history.runs_of(str(folder)) if folder.is_dir() else []
    merged = perf_history.series(recorded)
    kernel = args.kernel.resolve()
    kind, refs, missing = plan(merged, versions, args.full, harness_hash(), read_kernel_version(kernel))
    if kind == 'none':
        print(f'{folder}: every release is on record', file=sys.stderr)
        return
    if kind == 'append':
        versions = sorted(set(refs) | set(missing), key=version_key)
        print(f'measuring {", ".join(missing)} beside {" and ".join(refs)}, on record', file=sys.stderr)
    cache = args.cache.resolve()
    entries = [(v, executable(v, plat, cache).resolve()) for v in versions]
    repeat = versions[-1] + ' again'
    entries.append((repeat, entries[-1][1]))
    for key in list(os.environ):  # Each release with its own libraries and default settings.
        if key.startswith('SHEN_JIT_'):
            del os.environ[key]
    with tempfile.TemporaryDirectory(prefix='shen-jit-history-') as tmp:
        work = Path(tmp)
        kernels = {v: kernel_of(exe, work) for v, exe in entries[:-1]}
        results, checks, closed = history(entries, kernel, args.rounds, work)
    today = datetime.date.today().isoformat()
    rid = run_id(recorded, today)
    report = {
        'format': 1,
        'date': today,
        'id': rid,
        'kind': kind,
        'series': rid if kind == 'full' else merged['series'],
        'references': refs if kind == 'append' else [],
        'machine': {'name': args.machine, 'cpu': cpu(), 'os': operating_system(), 'platform': plat},
        'harness': {'sha256': harness_hash(), 'kernel': read_kernel_version(kernel), 'rounds': args.rounds},
        'memory': 'peak working set' if sys.platform == 'win32' else 'peak resident set',
        'releases': [{'version': v, 'kernel': kernels[v], 'bytes': exe.stat().st_size,
                      'sha256': hashlib.sha256(exe.read_bytes()).hexdigest(),
                      'closed_bytes': closed.get(v), 'numeric_checks': checks.get(v)}
                     for v, exe in entries[:-1]],
        'repeat': {'label': repeat, 'of': versions[-1]},
        'workloads': results,
    }
    if sys.platform == 'linux' and Path('/bin/true').exists():
        report['launcher_rss_mib'] = measure(['/bin/true'], None, '', lambda s: True)[2]
    if kind == 'append':
        problems = perf_history.drift(merged, report)
        if problems:
            rejected = cache / f'rejected-{today}-{slug}-{plat}.json'
            rejected.write_text(perf_history.dumps(report))
            raise ValueError('the releases on record moved, so this machine no longer measures as it did:\n  '
                             + '\n  '.join(problems) + f'\nThe run is in {rejected}, not kept. Measure every '
                             'release again with --full (make perf-history FULL=1).')
        report['check'] = perf_history.compare(merged['workloads'], report)[1]
    files = {folder / name: doc for name, doc in perf_history.run_files(report).items()}
    for path in files:
        if path.exists():
            raise ValueError(f'{path} is on record already, and a run never replaces one')
    for path, doc in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(perf_history.dumps(doc))
        print(path)


def read_kernel_version(kernel):
    try:
        return (kernel / 'VERSION').read_text().strip()
    except OSError:
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    cache = REPO / 'build' / 'history-cache'
    m = sub.add_parser('measure', help='time the releases on this machine')
    m.add_argument('versions', nargs='+')
    m.add_argument('--machine', required=True, help='what the runs call this machine, in public')
    m.add_argument('--full', action='store_true',
                   help='measure every release, starting another series, instead of only those not on record')
    m.add_argument('--rounds', type=int, default=7, help='timed runs per release and workload (default 7)')
    m.add_argument('--kernel', type=Path, default=REPO / '.deps/kernel')
    m.add_argument('--cache', type=Path, default=cache)
    m.add_argument('--dir', type=Path, default=REPO / 'perf-history' / 'runs')
    s = sub.add_parser('sizes', help="record the releases' archive and executable sizes")
    s.add_argument('versions', nargs='+')
    s.add_argument('--cache', type=Path, default=cache)
    s.add_argument('--out', type=Path, default=REPO / 'perf-history' / 'sizes.json')
    args = parser.parse_args()
    try:
        if args.command == 'measure':
            if args.rounds < 1:
                parser.error('rounds must be positive')
            measure_command(args)
        else:
            sizes(sorted({version_of(v) for v in args.versions}, key=version_key), args.cache.resolve(), args.out)
    except (OSError, ValueError, subprocess.CalledProcessError) as e:
        sys.exit(str(e))


if __name__ == '__main__':
    main()
