#!/usr/bin/env python3
"""Independent Python client/upstream oracle tests for example-apps/fault-proxy."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time


def parse_host_port(text):
    if text.startswith("["):
        end = text.index("]")
        return text[1:end], int(text[end + 2:])
    host, port = text.rsplit(":", 1)
    return host, int(port)


class UdpEchoServer:
    def __init__(self, family=socket.AF_INET, host="127.0.0.1"):
        self.family = family
        self.sock = socket.socket(family, socket.SOCK_DGRAM)
        self.sock.bind((host, 0))
        self.sock.settimeout(0.1)
        self.host, self.port = self.sock.getsockname()[:2]
        self.received = []
        self.lock = threading.Lock()
        self.stop_flag = False
        self.reply_fn = lambda data: data
        self.thread = threading.Thread(target=self._loop, daemon=True)
        self.thread.start()

    @property
    def addr_str(self):
        return f"[{self.host}]:{self.port}" if self.family == socket.AF_INET6 else f"{self.host}:{self.port}"

    def _loop(self):
        while not self.stop_flag:
            try:
                data, peer = self.sock.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                break
            with self.lock:
                self.received.append((time.monotonic(), data, peer))
            reply = self.reply_fn(data)
            if reply is not None:
                try:
                    self.sock.sendto(reply, peer)
                except OSError:
                    pass

    def snapshot(self):
        with self.lock:
            return list(self.received)

    def clear(self):
        with self.lock:
            self.received.clear()

    def close(self):
        self.stop_flag = True
        self.sock.close()
        self.thread.join(timeout=2.0)


class ProxyProcess:
    def __init__(self, cmd, env=None):
        full_env = os.environ.copy()
        if env:
            full_env.update(env)
        self.proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            env=full_env,
        )
        self.lines = []
        self._ready = threading.Event()
        self.ready_info = None
        self._reader = threading.Thread(target=self._read_stdout, daemon=True)
        self._reader.start()
        if not self._ready.wait(timeout=10.0) or self.ready_info is None:
            err = self.proc.stderr.read() if self.proc.stderr else ""
            self.kill()
            raise RuntimeError(f"proxy did not emit listening line; stdout={self.lines!r} stderr={err!r}")

    def _read_stdout(self):
        for raw in self.proc.stdout:
            line = raw.strip()
            if not line:
                continue
            self.lines.append(line)
            if not self._ready.is_set():
                try:
                    obj = json.loads(line)
                    if obj.get("event") == "listening":
                        self.ready_info = obj
                        self._ready.set()
                except json.JSONDecodeError:
                    pass
        if not self._ready.is_set():
            self._ready.set()

    def control(self, command, http=False):
        host, port = parse_host_port(self.ready_info["control"])
        with socket.create_connection((host, port), timeout=5.0) as s:
            if http:
                method, path = command.split(" ", 1)
                req = f"{method} {path} HTTP/1.1\r\nHost: {host}:{port}\r\nConnection: close\r\n\r\n"
                s.sendall(req.encode())
                chunks = []
                while True:
                    c = s.recv(4096)
                    if not c:
                        break
                    chunks.append(c)
                raw = b"".join(chunks).decode()
                head, body = raw.split("\r\n\r\n", 1)
                return head.splitlines()[0], json.loads(body)
            else:
                s.sendall((command + "\n").encode())
                chunks = []
                while True:
                    c = s.recv(4096)
                    if not c:
                        break
                    chunks.append(c)
                return json.loads(b"".join(chunks).decode())

    def stop(self, http=False):
        res = self.control("POST /stop" if http else "stop", http=http)
        rc = self.proc.wait(timeout=5.0)
        self._reader.join(timeout=2.0)
        stderr = self.proc.stderr.read()
        assert rc == 0, f"expected rc 0, got {rc}, stderr={stderr!r}"
        return res

    def kill(self):
        try:
            self.proc.kill()
            self.proc.wait(timeout=2.0)
        except Exception:
            pass


def udp_exchange(host, port, payload, timeout=2.0, family=socket.AF_INET):
    with socket.socket(family, socket.SOCK_DGRAM) as c:
        c.settimeout(timeout)
        t0 = time.monotonic()
        c.sendto(payload, (host, port))
        data, _ = c.recvfrom(65535)
        return data, (time.monotonic() - t0) * 1000.0


def test_passthrough_zero_byte_and_control(binary):
    up = UdpEchoServer()
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        # Normal packet
        reply, _ = udp_exchange(host, port, b"hello")
        assert reply == b"hello", reply
        # Zero-length datagram
        reply0, _ = udp_exchange(host, port, b"")
        assert reply0 == b"", reply0
        # Plain text status
        st = p.control("status")
        assert st["protocol"] == "udp"
        assert st["c2u"] == 2 and st["u2c"] == 2
        assert st["dropped"] == 0 and st["pending"] == 0
        # HTTP status
        status_line, st_http = p.control("GET /status", http=True)
        assert "200 OK" in status_line
        assert st_http["c2u"] == 2
        # HTTP stop
        stop_line, stop_body = p.stop(http=True)
        assert "200 OK" in stop_line and stop_body["stopping"] is True
        # Validate every stdout line is JSON
        events = [json.loads(line) for line in p.lines]
        pkt_events = [e for e in events if e.get("event") == "packet"]
        assert len(pkt_events) == 4, pkt_events
        assert [e["bytes"] for e in pkt_events] == [5, 5, 0, 0]
    finally:
        up.close()


def test_delay(binary):
    up = UdpEchoServer()
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                      "--dir", "c2u", "--delay", "70", "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        reply, rtt_ms = udp_exchange(host, port, b"slow")
        assert reply == b"slow"
        assert rtt_ms >= 55.0, f"expected >= 55 ms delay, got {rtt_ms:.1f} ms"
        st = p.control("status")
        assert st["delayed"] == 1
        p.stop()
        events = [json.loads(l) for l in p.lines if json.loads(l).get("event") == "packet"]
        c2u = [e for e in events if e["dir"] == "c2u"][0]
        assert c2u["action"] == "delay" and c2u["delay_ms"] == 70
    finally:
        up.close()


def test_seeded_drop_determinism(binary):
    def run_once():
        up = UdpEchoServer()
        up.reply_fn = lambda d: None  # one-way count
        p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                          "--dir", "c2u", "--drop", "0.5", "--seed", "12345",
                          "--control", "127.0.0.1:0", "--quiet"])
        try:
            host, port = parse_host_port(p.ready_info["listen"])
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                for i in range(20):
                    c.sendto(f"pkt-{i:02d}".encode(), (host, port))
                    time.sleep(0.003)
            time.sleep(0.05)
            st = p.control("status")
            p.stop()
            got = [d.decode() for _, d, _ in up.snapshot()]
            return got, st["dropped"]
        finally:
            up.close()

    got1, drop1 = run_once()
    got2, drop2 = run_once()
    assert got1 == got2, f"non-deterministic drop: {got1} vs {got2}"
    assert drop1 == drop2 and 0 < drop1 < 20, f"unexpected drop count: {drop1}"
    assert len(got1) + drop1 == 20


def test_duplicate(binary):
    up = UdpEchoServer()
    up.reply_fn = lambda d: None
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                      "--dir", "c2u", "--duplicate", "3", "--duplicate-gap", "20",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
            c.sendto(b"dup", (host, port))
        deadline = time.monotonic() + 2.0
        while len(up.snapshot()) < 3 and time.monotonic() < deadline:
            time.sleep(0.01)
        snap = up.snapshot()
        assert len(snap) == 3, f"expected 3 copies, got {len(snap)}"
        assert [d for _, d, _ in snap] == [b"dup", b"dup", b"dup"]
        span_ms = (snap[2][0] - snap[0][0]) * 1000.0
        assert span_ms >= 25.0, f"expected gap span >= 25 ms, got {span_ms:.1f} ms"
        st = p.control("status")
        assert st["duplicated"] == 1
        p.stop()
    finally:
        up.close()


def test_reorder(binary):
    up = UdpEchoServer()
    up.reply_fn = lambda d: None
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                      "--dir", "c2u", "--reorder", "--reorder-hold", "120",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
            c.sendto(b"first", (host, port))
            time.sleep(0.01)
            c.sendto(b"second", (host, port))
            deadline = time.monotonic() + 2.0
            while len(up.snapshot()) < 2 and time.monotonic() < deadline:
                time.sleep(0.01)
            pair = [d for _, d, _ in up.snapshot()]
            assert pair == [b"second", b"first"], f"expected swapped pair, got {pair}"
            # Trailing lone packet flushes after reorder-hold timeout
            t0 = time.monotonic()
            c.sendto(b"lonely", (host, port))
            deadline = time.monotonic() + 2.0
            while len(up.snapshot()) < 3 and time.monotonic() < deadline:
                time.sleep(0.01)
            elapsed_ms = (time.monotonic() - t0) * 1000.0
            assert len(up.snapshot()) == 3
            assert up.snapshot()[2][1] == b"lonely"
            assert elapsed_ms >= 90.0, f"expected hold flush >= 90 ms, got {elapsed_ms:.1f} ms"
        p.stop()
    finally:
        up.close()


def test_corrupt_and_truncate(binary):
    up = UdpEchoServer()
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                      "--dir", "c2u", "--corrupt", "0:88", "--truncate", "4",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        reply, _ = udp_exchange(host, port, b"abcdef")
        assert reply == b"Xbcd", reply
        st = p.control("status")
        assert st["mutated"] == 1
        p.stop()
    finally:
        up.close()


def test_multi_client_eviction_and_idle(binary):
    up = UdpEchoServer()
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str,
                      "--max-sessions", "2", "--idle-ms", "100",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        clients = [socket.socket(socket.AF_INET, socket.SOCK_DGRAM) for _ in range(3)]
        try:
            for i, c in enumerate(clients):
                c.settimeout(2.0)
                msg = f"client-{i}".encode()
                c.sendto(msg, (host, port))
                got, _ = c.recvfrom(128)
                assert got == msg, (i, got)
            st = p.control("status")
            assert st["sessions"] <= 2, f"expected <= 2 sessions, got {st['sessions']}"
            # Wait for idle eviction (loop wakes at most every 250 ms)
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                st = p.control("status")
                if st["sessions"] == 0:
                    break
                time.sleep(0.05)
            assert st["sessions"] == 0, f"expected idle eviction to 0, got {st['sessions']}"
        finally:
            for c in clients:
                c.close()
        p.stop()
    finally:
        up.close()


def test_scenario_file_and_log(binary):
    up = UdpEchoServer()
    with tempfile.TemporaryDirectory() as td:
        log_path = os.path.join(td, "events.ndjson")
        scenario = os.path.join(os.path.dirname(__file__), "example-udp.shen")
        p = ProxyProcess([binary, "run", scenario,
                          "--listen", "127.0.0.1:0",
                          "--upstream", up.addr_str,
                          "--control", "127.0.0.1:0",
                          "--log", log_path])
        try:
            host, port = parse_host_port(p.ready_info["listen"])
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                c.settimeout(1.0)
                # Packet 1: passes c2u; u2c #1 gets truncated to 3 bytes
                c.sendto(b"hello", (host, port))
                got1, _ = c.recvfrom(128)
                assert got1 == b"hel", f"expected u2c #1 truncated to b'hel', got {got1!r}"

                # Packet 2: dropped by (nth 2)
                c.sendto(b"dropme", (host, port))
                try:
                    unexpected, _ = c.recvfrom(128)
                    raise AssertionError(f"expected packet 2 dropped, got {unexpected!r}")
                except socket.timeout:
                    pass

                # Packet 3: delayed by 50 ms
                t0 = time.monotonic()
                c.sendto(b"delayed3", (host, port))
                got3, _ = c.recvfrom(128)
                dt_ms = (time.monotonic() - t0) * 1000.0
                assert got3 == b"delayed3", got3
                assert dt_ms >= 35.0, f"expected >= 35 ms delay on pkt 3, got {dt_ms:.1f} ms"

                # Packet 4: matches (prefix "VIP:") -> corrupt byte 4 to '!' (33)
                c.sendto(b"VIP:ok", (host, port))
                got4, _ = c.recvfrom(128)
                assert got4 == b"VIP:!k", got4

                # Packets 5 & 6: pkt 5 matches (nth 5) reorder, swapped with pkt 6!
                c.sendto(b"five", (host, port))
                time.sleep(0.01)
                c.sendto(b"six", (host, port))
                r5, _ = c.recvfrom(128)
                r6, _ = c.recvfrom(128)
                assert [r5, r6] == [b"six", b"five"], [r5, r6]
            p.stop()
            with open(log_path, "r") as f:
                logged = [json.loads(line) for line in f if line.strip()]
            assert len(logged) >= 10, f"expected logged events, got {len(logged)}"
            actions = [e["action"] for e in logged if e["dir"] == "c2u"]
            assert actions == ["pass", "drop", "delay", "corrupt", "reorder", "pass"], actions
        finally:
            up.close()


def test_ipv6_loopback(binary):
    try:
        up6 = UdpEchoServer(family=socket.AF_INET6, host="::1")
    except OSError:
        print("SKIP ipv6 loopback (unavailable on this host)")
        return
    p = ProxyProcess([binary, "udp", "[::1]:0", up6.addr_str,
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        reply, _ = udp_exchange(host, port, b"hello-v6", family=socket.AF_INET6)
        assert reply == b"hello-v6", reply
        p.stop()
    finally:
        up6.close()


def test_bounded_memory_and_cli_errors(binary):
    # CLI error cases
    for bad_args in [
        ["nope"],
        ["udp", "127.0.0.1:99999", "127.0.0.1:9000"],
        ["udp", "127.0.0.1:0", "127.0.0.1:9000", "--drop", "2.0"],
        ["udp", "127.0.0.1:0", "127.0.0.1:9000", "--corrupt", "bad"],
    ]:
        res = subprocess.run([binary] + bad_args, capture_output=True, text=True, timeout=5)
        assert res.returncode != 0, f"expected non-zero exit for {bad_args}"

    # 200 packets under a 32M heap cap
    up = UdpEchoServer()
    p = ProxyProcess(
        [binary, "udp", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"],
        env={"SHEN_JIT_MAX_HEAP": "32M"},
    )
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
            c.settimeout(2.0)
            for i in range(200):
                msg = f"burst-{i:04d}".encode()
                c.sendto(msg, (host, port))
                got, _ = c.recvfrom(128)
                assert got == msg
        st = p.control("status")
        assert st["c2u"] == 200 and st["u2c"] == 200
        p.stop()
    finally:
        up.close()


def main():
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} FAULT_PROXY_BIN", file=sys.stderr)
        sys.exit(2)
    binary = sys.argv[1]
    tests = [
        ("passthrough, zero-byte datagram, NDJSON & control", test_passthrough_zero_byte_and_control),
        ("delay fault", test_delay),
        ("seeded drop determinism", test_seeded_drop_determinism),
        ("duplicate fault", test_duplicate),
        ("reorder fault & hold timeout", test_reorder),
        ("corrupt-byte & truncate faults", test_corrupt_and_truncate),
        ("multi-client routing, session cap & idle eviction", test_multi_client_eviction_and_idle),
        ("Shen scenario file & NDJSON log file", test_scenario_file_and_log),
        ("IPv6 loopback UDP proxy", test_ipv6_loopback),
        ("bounded memory & CLI validation", test_bounded_memory_and_cli_errors),
    ]
    passed = 0
    for name, fn in tests:
        fn(binary)
        passed += 1
        print(f"PASS {name}")
    print(f"{passed} passed, 0 failed")


if __name__ == "__main__":
    main()
