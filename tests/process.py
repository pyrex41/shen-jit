#!/usr/bin/env python3
"""Independent subprocess fixtures and byte oracles. No network or shell interpretation."""
import os
from pathlib import Path
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
BINARY = b"a\0\r\n\x1a\xff"
ARGUMENTS = ["", "one two", "a'b\"d", "tail\\", "\\\\\"", "café λ",
             "$HOME; $(exit 9)", "line\ntwo"]


def string(value):
    return '"' + ''.join(
        chr(byte) if 32 <= byte < 127 and byte not in [34, 99] else f"c#{byte};"
        for byte in str(value).encode('utf-8')
    ) + '"'


def run(args, **kwargs):
    env = {**os.environ, 'SHEN_PROCESS_PARENT_FIXTURE': 'parent-value'}
    env.update(kwargs.pop('env', {}))
    result = subprocess.run(
        args, cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True,
        errors='backslashreplace', timeout=120, env=env, **kwargs,
    )
    assert result.returncode == 0 and 'uncaught error' not in result.stderr, (
        result.stdout[-7000:], result.stderr,
    )
    return result


def process_state(pid):
    """PID's state, which starts with Z for a zombie, or '' where there is none: read from /proc on Linux,
    where a container may have no ps, and from ps elsewhere."""
    if sys.platform.startswith('linux'):
        try:
            return Path(f'/proc/{pid}/stat').read_text().rsplit(') ', 1)[1][0]
        except (FileNotFoundError, ProcessLookupError):
            # Gone, or reaped between opening the file and reading it.
            return ''
    return subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()


def checks(result):
    lines = re.findall(r'^\d+ passed, 0 failed$', result.stdout, re.M)
    assert lines and 'FAIL ' not in result.stdout, result.stdout[-7000:]
    for line in lines:
        print(line, flush=True)


def command(executable, adapter):
    return [str(executable), 'eval', '-m', 'socket', '-s', 'process.*adapter-files*', '[' + string(adapter) + ']',
            '-m', 'process/io', '-l', 'tests/result_helpers.shen']


def oracle(root, data):
    expected = struct.pack('<I', len(ARGUMENTS))
    for arg in ARGUMENTS:
        encoded = arg.encode('utf-8')
        expected += struct.pack('<I', len(encoded)) + encoded
    assert (root / 'arguments.bin').read_bytes() == expected, 'argument bytes differ'
    assert (root / 'redirect.bin').read_bytes() == BINARY, 'redirected binary bytes differ'
    prefix = bytes(i % 251 for i in range(262144))
    hash_value = 2166136261
    for byte in data:
        hash_value = ((hash_value ^ byte) * 16777619) & 0xffffffff
    assert (root / 'duplex-out.bin').read_bytes() == prefix + struct.pack('<QI', len(data), hash_value)
    assert (root / 'duplex-err.bin').read_bytes() == bytes(byte ^ 255 for byte in prefix)
    if os.name != 'nt':
        assert (root / 'raw-argument.bin').read_bytes() == struct.pack('<II', 1, 1) + b'\xff'
        pid = struct.unpack('<I', (root / 'descendant.pid').read_bytes())[0]
        state = process_state(pid)
        assert not state or state.startswith('Z'), f'descendant still running: {pid} {state}'
    else:
        import ctypes
        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        kernel.OpenProcess.restype = ctypes.c_void_p
        kernel.OpenProcess.argtypes = [ctypes.c_ulong, ctypes.c_int, ctypes.c_ulong]
        kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        kernel.CloseHandle.argtypes = [ctypes.c_void_p]
        pid = struct.unpack('<I', (root / 'descendant.pid').read_bytes())[0]
        handle = kernel.OpenProcess(0x100000, False, pid)
        if handle:
            try:
                assert kernel.WaitForSingleObject(handle, 0) == 0, 'job descendant still running'
            finally:
                kernel.CloseHandle(handle)
    count = 5 if os.name == 'nt' else 6
    print(f'{count} passed, 0 failed (independent argv, binary transfer and descendant cleanup oracles)', flush=True)


def documentation(args, helper, root):
    reference = ROOT / 'docs/processes.md'
    if not reference.exists():
        return
    source = root / 'examples.shen'
    source.write_text('\n'.join(re.findall(r'```shen\n(.*?)```', reference.read_text(), re.S)))
    check = '(let Filter (example.filter ' + string(helper) + ' ["echo"]) '
    check += 'Pipeline (example.pipeline ' + string(helper) + ' ["echo"]) '
    check += '(if (and (example.success? Filter) '
    check += '(= (buffer.string (process.output-bytes (fixture.success Filter))) "hello") '
    check += '(= (buffer.string (process.output-bytes (hd (tl (fixture.success Pipeline))))) "pipeline bytes")) '
    check += '(do (output "3 passed, 0 failed~%") true) (error "process reference examples failed")))'
    checks(run(args + ['-l', str(source), '-e', check]))


def filter_application(executable, args, helper, root):
    output = root / 'filtered.bin'
    output.write_bytes(b'old output')
    command_line = ['tools/process-filter.shen', root / 'large-input.bin', output, helper, 'echo']
    argv = '[' + ' '.join(map(string, command_line)) + ']'
    base = args
    result = run(base + ['-s', '*argv*', argv, '-m', 'tools/process-filter.shenmod'],
                 env={'SHEN_JIT_SEMISPACE': '4M', 'SHEN_JIT_MAX_HEAP': '16M'})
    assert 'Filtered 2097152 bytes' in result.stdout, result.stdout[-3000:]
    assert output.read_bytes() == (root / 'large-input.bin').read_bytes()
    before = output.read_bytes()
    command_line = ['tools/process-filter.shen', root / 'input.bin', output, helper, 'fail-filter']
    argv = '[' + ' '.join(map(string, command_line)) + ']'
    result = subprocess.run(base + ['-s', '*argv*', argv, '-m', 'tools/process-filter.shenmod'],
                            cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                            errors='backslashreplace', timeout=30)
    assert 'child exited with code 17' in result.stdout + result.stderr, (result.stdout[-2000:], result.stderr)
    assert output.read_bytes() == before, 'failed filter replaced the destination'
    assert not any(p.name.startswith('.shen-') for p in root.iterdir())
    print('4 passed, 0 failed (bounded filter application and safe replacement)', flush=True)


def saved_image(executable, args, root):
    image = root / 'process.img'
    run([str(executable), '--save', str(image)] + args[1:] + [
        '-l', 'tests/process_gc_helpers.shen',
        '-e', '(do (set process-image.child (fixture.success (process.spawn (value process-test.helper) ["exit" "0"] '
              '[[stdin pipe] [stdout pipe] [stderr pipe]]))) true)',
        '-e', '(process.wait (value process-image.child) 2000)',
        '-e', '(do (set process-image.report (fixture.success (process.run (value process-test.helper) '
              '["echo"] (buffer.from-string "saved") []))) true)',
    ])
    env = {'SHEN_JIT_IMAGE': str(image)}
    restored = run([str(executable), 'eval', '-e',
        '(output "restored: ~A ~A~%" '
        '(trap-error (do (process.poll (value process-image.child)) false) (/. X true)) '
        '(buffer.string (process.output-bytes (value process-image.report))))'], env=env)
    assert 'restored: true saved' in restored.stdout, restored.stdout[-2000:]
    stressed = run([str(executable), 'eval', '-e',
        '(do (process-gc.run (value process-test.helper)) (output "process gc ok~%") true)'],
        env={**env, 'SHEN_JIT_GC_STRESS': '1'})
    assert 'process gc ok' in stressed.stdout, stressed.stdout[-3000:]
    print('3 passed, 0 failed', flush=True)


def alive(pid):
    """Whether PID runs: an orphan's zombie counts as ended, as a container's first process may not reap it."""
    state = process_state(pid)
    return bool(state) and not state.startswith('Z')


def forwarded_signals(args, helper, root):
    """A child in a group of its own gets the SIGHUP, SIGINT and SIGTERM that reach its parent, which
    still ends by the signal; a signal the parent ignores stays ignored, and is not passed on."""
    if os.name == 'nt':
        return
    def start(name, ignore=None):
        pid_file = root / f'forward-{name}.pid'
        program = ('(let Child (fixture.success (process.spawn ' + string(helper) + ' ["hold" "30000"] [[group true]])) '
                   '_ (io.write-file ' + string(pid_file) + ' (buffer.from-string (str (process.pid Child)))) '
                   '(process.wait Child 60000))')
        parent = subprocess.Popen(args + ['-e', program], cwd=ROOT, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                                  preexec_fn=(lambda: signal.signal(ignore, signal.SIG_IGN)) if ignore else None)
        for _ in range(600):
            if pid_file.exists() and pid_file.read_text():
                return parent, int(pid_file.read_text())
            assert parent.poll() is None, parent.communicate()[1][-3000:]
            time.sleep(0.05)
        parent.kill()
        raise AssertionError('the parent did not start its child')
    def ended(parent, child, sig):
        try:
            assert parent.wait(timeout=10) == -sig, (parent.returncode, parent.communicate()[1][-3000:])
            for _ in range(100):
                if not alive(child):
                    return
                time.sleep(0.05)
            raise AssertionError(f'a grouped child outlived its parent\'s {signal.Signals(sig).name}')
        finally:
            parent.kill()
            if alive(child):
                os.kill(child, signal.SIGKILL)
    passed = 0
    for sig in [signal.SIGHUP, signal.SIGINT, signal.SIGTERM]:
        parent, child = start(sig.name)
        os.kill(parent.pid, sig)
        ended(parent, child, sig)
        passed += 1
    parent, child = start('ignored', signal.SIGHUP)
    os.kill(parent.pid, signal.SIGHUP)
    time.sleep(0.5)
    assert parent.poll() is None and alive(child), 'an ignored SIGHUP ended the parent or its child'
    os.kill(parent.pid, signal.SIGTERM)
    ended(parent, child, signal.SIGTERM)
    print(f'{passed + 1} passed, 0 failed (signals passed on to grouped children)', flush=True)


def main():
    executable, adapter, helper, fs_adapter = (Path(arg).resolve() for arg in sys.argv[1:5])
    # Windows CI may put its system temporary directory on another drive.
    parent = ROOT if os.name == 'nt' else None
    with tempfile.TemporaryDirectory(prefix='shen-process-', dir=parent) as directory:
        root = Path(directory).resolve()
        (root / 'bin').mkdir()
        shutil.copy2(helper, root / 'bin' / ('process-child.exe' if os.name == 'nt' else 'process-child'))
        shutil.copy2(helper, root / ('process-λ.exe' if os.name == 'nt' else 'process-λ'))
        (root / 'input.bin').write_bytes(BINARY)
        data = bytes(range(256)) * 8192
        (root / 'large-input.bin').write_bytes(data)
        args = command(executable, adapter) + [
            '-s', 'process-test.helper', string(helper),
            '-s', 'process-test.root', string(root),
            '-s', 'fs.*adapter-files*', '[' + string(fs_adapter) + ']',
        ]
        checks(run(args + ['-l', 'tests/process.shen', '-l', 'tests/process_stream.shen', '-l', 'tests/process_platform.shen']))
        oracle(root, data)
        typed = '(do (output "~A~%" (if (process-typed.run ' + string(helper)
        typed += ') "4 passed, 0 failed" "0 passed, 1 failed")) true)'
        checks(run(args + ['-e', '(tc +)', '-l', 'tests/process_typed.shen', '-e', typed]))
        pressure = run(args + ['-l', 'tests/process_pressure.shen'])
        matched = re.search(r'process pressure ok (\d+)', pressure.stdout)
        assert matched, pressure.stdout[-3000:]
        print('process backpressure: ' + matched[1] + ' of 8388608 bytes produced while the sink was held', flush=True)
        print('1 passed, 0 failed', flush=True)
        for size in [8 * 1024**2, 64 * 1024**2]:
            memory = run(args + ['-s', 'process-memory.size', str(size), '-l', 'tests/process_memory.shen'],
                         env={'SHEN_JIT_SEMISPACE': '4M', 'SHEN_JIT_MAX_HEAP': '16M', 'SHEN_JIT_STATS': '1'})
            chunk = re.search(rf'process stream memory ok {size} (\d+)', memory.stdout)
            assert chunk and 0 < int(chunk[1]) <= 4096, memory.stdout[-3000:]
            live = int(re.search(r'live heap (\d+) KB', memory.stderr)[1])
            assert int(re.search(r'semispace (\d+) KB', memory.stderr)[1]) <= 16384
            print(f'process stream: {size} bytes with a 16 MiB heap cap; live heap {live} KiB', flush=True)
        print('2 passed, 0 failed', flush=True)
        saved_image(executable, args, root)
        filter_application(executable, args, helper, root)
        forwarded_signals(args, helper, root)
        documentation(args, helper, root)


if __name__ == '__main__':
    main()
