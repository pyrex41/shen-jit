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
        ("udp: passthrough, zero-byte datagram, NDJSON & control", test_passthrough_zero_byte_and_control),
        ("udp: delay fault", test_delay),
        ("udp: seeded drop determinism", test_seeded_drop_determinism),
        ("udp: duplicate fault", test_duplicate),
        ("udp: reorder fault & hold timeout", test_reorder),
        ("udp: corrupt-byte & truncate faults", test_corrupt_and_truncate),
        ("udp: multi-client routing, session cap & idle eviction", test_multi_client_eviction_and_idle),
        ("udp: Shen scenario file & NDJSON log file", test_scenario_file_and_log),
        ("udp: IPv6 loopback UDP proxy", test_ipv6_loopback),
        ("udp: bounded memory & CLI validation", test_bounded_memory_and_cli_errors),
        ("tcp: passthrough, half-close, 512 KiB backpressure & control", test_tcp_passthrough_half_close_and_large),
        ("tcp: delay & trickle faults", test_tcp_delay_and_trickle),
        ("tcp: close-after (FIN) fault", test_tcp_close_after),
        ("tcp: reset-after N & immediate reset-after 0 (RST)", test_tcp_reset_after),
        ("tcp: stream-offset corrupt-byte across segments", test_tcp_stream_corrupt),
        ("tcp: stateful multi-connection Shen scenario", test_tcp_scenario_file),
        ("tcp: concurrency, max-connections cap, active-stop & bounded memory", test_tcp_concurrency_cap_and_memory),
        ("tcp: IPv6 loopback TCP proxy", test_tcp_ipv6_loopback),
        ("http: pass-through, keep-alive & verbatim chunked wire preservation", test_http_passthrough_keepalive_chunked),
        ("http: RFC 9112 HEAD/204/304, 100 Continue & close-delimited body", test_http_rfc9112_framing),
        ("http: CLI route matching, synthetic respond, status/header edits & trickle", test_http_cli_faults),
        ("http: stateful per-route Shen scenario (example-http.shen)", test_http_scenario_file),
        ("http: malformed non-HTTP raw-TCP fallback", test_http_raw_fallback),
        ("udp: only the upstream answers, eviction in the same round", test_udp_sources_and_same_round_eviction),
        ("tcp: reset-after toward the upstream resets it", test_tcp_reset_reaches_upstream),
        ("cli: rules checked at start, raising predicates, one error prefix", test_rules_checked_at_start_and_errors),
        ("tcp: upstream connect error logged", test_tcp_connect_error_logged),
        ("udp/http: idle control clients stall nothing", test_idle_control_clients),
        ("http: upstream closing an idle kept connection", test_http_upstream_idle_close),
        ("http: Expect 100-continue, 101 upgrade & response events", test_http_expect_upgrade_and_responses),
    ]
    passed = 0
    for name, fn in tests:
        fn(binary)
        passed += 1
        print(f"PASS {name}")
    print(f"{passed} passed, 0 failed")


# ---------------------------------------------------------------------------
# TCP upstream fixture & tests (Slice 2).

class TcpEchoServer:
    def __init__(self, handler=None, host="127.0.0.1"):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind((host, 0))
        self.sock.listen(64)
        self.sock.settimeout(0.1)
        self.host, self.port = self.sock.getsockname()
        self.handler = handler or self._default_echo
        self.stop_flag = False
        self.threads = []
        self.accept_thread = threading.Thread(target=self._accept_loop, daemon=True)
        self.accept_thread.start()

    @property
    def addr_str(self):
        return f"{self.host}:{self.port}"

    def _default_echo(self, conn):
        try:
            while True:
                data = conn.recv(16384)
                if not data:
                    break
                conn.sendall(data)
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def _accept_loop(self):
        while not self.stop_flag:
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            conn.settimeout(5.0)
            t = threading.Thread(target=self.handler, args=(conn,), daemon=True)
            t.start()
            self.threads.append(t)

    def close(self):
        self.stop_flag = True
        self.sock.close()
        self.accept_thread.join(timeout=2.0)
        for t in self.threads:
            t.join(timeout=1.0)


def tcp_read_all(sock):
    chunks = []
    while True:
        data = sock.recv(16384)
        if not data:
            break
        chunks.append(data)
    return b"".join(chunks)


def test_tcp_passthrough_half_close_and_large(binary):
    # Upstream reads until client EOF (half-close), then replies with the reversed/echoed payload.
    def read_then_reply(conn):
        try:
            got = tcp_read_all(conn)
            conn.sendall(got)
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=read_then_reply)
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--max-buffer", "32768", "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        # Half-close test
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"half-close-payload")
            c.shutdown(socket.SHUT_WR)
            got = tcp_read_all(c)
            assert got == b"half-close-payload", got

        # Large 512 KiB transfer (> 32 KiB max-buffer, exercises backpressure)
        big = bytes((i % 251) for i in range(512 * 1024))
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(10.0)
            c.sendall(big)
            c.shutdown(socket.SHUT_WR)
            got_big = tcp_read_all(c)
            assert got_big == big, f"size mismatch: {len(got_big)} vs {len(big)}"

        # Wait briefly for last connection to be reaped
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            st = p.control("status")
            if st["completed"] >= 2 and st["active"] == 0:
                break
            time.sleep(0.02)
        assert st["protocol"] == "tcp"
        assert st["accepted"] == 2 and st["completed"] == 2 and st["active"] == 0
        assert st["bytes_c2u"] == len(b"half-close-payload") + len(big)
        assert st["bytes_u2c"] == len(b"half-close-payload") + len(big)

        p.stop(http=True)
        events = [json.loads(l) for l in p.lines]
        closed = [e for e in events if e.get("event") == "connection_closed"]
        assert len(closed) == 2
    finally:
        up.close()


def test_tcp_delay_and_trickle(binary):
    def send_ten(conn):
        try:
            conn.recv(64)
            conn.sendall(b"0123456789")
        finally:
            conn.close()

    up = TcpEchoServer(handler=send_ten)
    # Delay test
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--dir", "u2c", "--delay", "70", "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"go")
            got = tcp_read_all(c)
        dt_ms = (time.monotonic() - t0) * 1000.0
        assert got == b"0123456789", got
        assert dt_ms >= 55.0, f"expected >= 55 ms delay, got {dt_ms:.1f} ms"
        p.stop()
    finally:
        pass

    # Trickle test: 2 bytes every 15 ms -> 5 chunks -> >= 4 gaps -> >= 50 ms
    p2 = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                       "--dir", "u2c", "--trickle", "2:15", "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p2.ready_info["listen"])
        t0 = time.monotonic()
        reads = []
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"go")
            while True:
                chunk = c.recv(64)
                if not chunk:
                    break
                reads.append(chunk)
        dt_ms = (time.monotonic() - t0) * 1000.0
        assert b"".join(reads) == b"0123456789", reads
        assert len(reads) >= 3, f"expected trickled chunks, got {reads}"
        assert dt_ms >= 45.0, f"expected trickle span >= 45 ms, got {dt_ms:.1f} ms"
        p2.stop()
    finally:
        up.close()


def test_tcp_close_after(binary):
    def send_ten(conn):
        try:
            conn.recv(64)
            conn.sendall(b"0123456789")
        finally:
            conn.close()

    up = TcpEchoServer(handler=send_ten)
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--dir", "u2c", "--close-after", "5", "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"go")
            c.shutdown(socket.SHUT_WR)
            got = tcp_read_all(c)
        assert got == b"01234", f"expected clean FIN after 5 bytes, got {got!r}"
        st = p.control("status")
        assert st["resets"] == 0
        p.stop()
    finally:
        up.close()


def test_tcp_reset_after(binary):
    def send_twenty(conn):
        try:
            conn.recv(64)
            conn.sendall(b"0123456789abcdefghij")
            time.sleep(0.2)
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=send_twenty)
    # Mid-stream reset-after 5
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--dir", "u2c", "--reset-after", "5", "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        got = b""
        saw_reset = False
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"go")
            try:
                while True:
                    chunk = c.recv(64)
                    if not chunk:
                        break
                    got += chunk
            except ConnectionResetError:
                saw_reset = True
        assert got == b"01234", f"expected 5 bytes before RST, got {got!r}"
        assert saw_reset, "expected ConnectionResetError on client"
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            st = p.control("status")
            if st["resets"] >= 1:
                break
            time.sleep(0.02)
        assert st["resets"] == 1, st
        p.stop()
    finally:
        pass

    # Immediate reset-after 0 (no data needed)
    p0 = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                       "--dir", "u2c", "--reset-after", "0", "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p0.ready_info["listen"])
        saw_reset = False
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            try:
                data = c.recv(64)
                assert data == b"", f"expected no data before immediate RST, got {data!r}"
            except ConnectionResetError:
                saw_reset = True
        assert saw_reset, "expected ConnectionResetError on reset-after 0"
        p0.stop()
    finally:
        up.close()


def test_tcp_stream_corrupt(binary):
    up = TcpEchoServer()
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--dir", "c2u", "--corrupt", "5:88", "--corrupt", "12:89",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            c.sendall(b"01234")
            time.sleep(0.02)
            c.sendall(b"56789abcdef")
            c.shutdown(socket.SHUT_WR)
            got = tcp_read_all(c)
        assert got == b"01234X6789abYdef", got
        p.stop()
    finally:
        up.close()


def test_tcp_scenario_file(binary):
    def send_payload(conn):
        try:
            conn.recv(64)
            conn.sendall(b"abcdefgh")
            time.sleep(0.1)
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=send_payload)
    scenario = os.path.join(os.path.dirname(__file__), "example-tcp.shen")
    p = ProxyProcess([binary, "run", scenario,
                      "--listen", "127.0.0.1:0",
                      "--upstream", up.addr_str,
                      "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])

        # Conn 1: reset-after 4
        got1 = b""
        saw_rst = False
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"1")
            try:
                while True:
                    d = c.recv(64)
                    if not d:
                        break
                    got1 += d
            except ConnectionResetError:
                saw_rst = True
        assert got1 == b"abcd" and saw_rst, (got1, saw_rst)

        # Conn 2: delay 50 ms + corrupt byte 2 to '!' (33)
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"2")
            c.shutdown(socket.SHUT_WR)
            got2 = tcp_read_all(c)
        dt2 = (time.monotonic() - t0) * 1000.0
        assert got2 == b"ab!defgh", got2
        assert dt2 >= 35.0, dt2

        # Conn 3: trickle 2 bytes every 10 ms (4 chunks -> >= 25 ms)
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"3")
            c.shutdown(socket.SHUT_WR)
            got3 = tcp_read_all(c)
        dt3 = (time.monotonic() - t0) * 1000.0
        assert got3 == b"abcdefgh", got3
        assert dt3 >= 25.0, dt3

        # Conn 4: pass
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"4")
            c.shutdown(socket.SHUT_WR)
            got4 = tcp_read_all(c)
        assert got4 == b"abcdefgh", got4

        p.stop()
    finally:
        up.close()


def test_tcp_concurrency_cap_and_memory(binary):
    hold_ev = threading.Event()

    def hold_or_echo(conn):
        try:
            first = conn.recv(16)
            if first == b"HOLD":
                hold_ev.wait(timeout=3.0)
                conn.sendall(b"HELD")
            elif first:
                conn.sendall(first)
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=hold_or_echo)
    p = ProxyProcess(
        [binary, "tcp", "127.0.0.1:0", up.addr_str,
         "--max-connections", "2", "--control", "127.0.0.1:0", "--quiet"],
        env={"SHEN_JIT_MAX_HEAP": "32M"},
    )
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        # Open 2 held connections (fills cap = 2)
        c1 = socket.create_connection((host, port), timeout=5.0)
        c2 = socket.create_connection((host, port), timeout=5.0)
        c1.sendall(b"HOLD")
        c2.sendall(b"HOLD")
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            st = p.control("status")
            if st["active"] == 2:
                break
            time.sleep(0.02)
        assert st["active"] == 2, st

        # 3rd connection must be rejected immediately
        with socket.create_connection((host, port), timeout=5.0) as c3:
            c3.settimeout(2.0)
            try:
                data = c3.recv(16)
                assert data == b"", data
            except ConnectionResetError:
                pass
        st = p.control("status")
        assert st["rejected"] >= 1, st

        # Release the 2 held connections
        hold_ev.set()
        assert tcp_read_all(c1) == b"HELD"
        assert tcp_read_all(c2) == b"HELD"
        c1.close()
        c2.close()

        # Wait for active to return to 0
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            st = p.control("status")
            if st["active"] == 0:
                break
            time.sleep(0.02)
        assert st["active"] == 0, st

        # 40 sequential short connections under 32M heap cap
        for i in range(40):
            msg = f"seq-{i:03d}".encode()
            with socket.create_connection((host, port), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(msg)
                c.shutdown(socket.SHUT_WR)
                assert tcp_read_all(c) == msg

        # Stop cleanly while an active idle connection is still open
        idle_c = socket.create_connection((host, port), timeout=5.0)
        try:
            p.stop()
        finally:
            idle_c.close()
    finally:
        hold_ev.set()
        up.close()


def test_tcp_ipv6_loopback(binary):
    try:
        s6 = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        s6.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s6.bind(("::1", 0))
        s6.listen(8)
        s6.settimeout(0.1)
    except OSError:
        print("SKIP tcp ipv6 loopback (unavailable on this host)")
        return
    port6 = s6.getsockname()[1]
    stop_flag = False

    def serve6():
        while not stop_flag:
            try:
                conn, _ = s6.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                data = tcp_read_all(conn)
                conn.sendall(data)
            finally:
                conn.close()

    t = threading.Thread(target=serve6, daemon=True)
    t.start()
    p = ProxyProcess([binary, "tcp", "[::1]:0", f"[::1]:{port6}",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"tcp-v6")
            c.shutdown(socket.SHUT_WR)
            assert tcp_read_all(c) == b"tcp-v6"
        p.stop()
    finally:
        stop_flag = True
        s6.close()
        t.join(timeout=2.0)


# ---------------------------------------------------------------------------
# HTTP/1.1 upstream fixture & tests (Slice 3).

def read_http_message(sock, req_method="GET"):
    """Read one raw HTTP/1.1 response (head + body) from sock, returning (head_bytes, body_bytes)."""
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(4096)
        if not chunk:
            raise EOFError(f"EOF while reading head: {buf!r}")
        buf += chunk
    idx = buf.index(b"\r\n\r\n") + 4
    head, rest = buf[:idx], buf[idx:]
    lines = head.decode("latin1").split("\r\n")
    status = int(lines[0].split(" ", 2)[1])
    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    if 100 <= status < 200 or req_method == "HEAD" or status in (204, 304):
        return head, b"", rest
    if "chunked" in headers.get("transfer-encoding", "").lower():
        # Read raw chunked framing until terminating 0\r\n[trailers]\r\n
        body = rest
        while True:
            pos = 0
            done = False
            while True:
                eol = body.find(b"\r\n", pos)
                if eol < 0:
                    break
                size_str = body[pos:eol].split(b";", 1)[0].strip()
                sz = int(size_str, 16)
                pos = eol + 2
                if sz == 0:
                    # Trailers end with \r\n (or empty line immediately)
                    if body[pos:pos + 2] == b"\r\n":
                        pos += 2
                        done = True
                    else:
                        end_tr = body.find(b"\r\n\r\n", pos)
                        if end_tr >= 0:
                            pos = end_tr + 4
                            done = True
                    break
                if len(body) < pos + sz + 2:
                    break
                pos += sz + 2
            if done:
                return head, body[:pos], body[pos:]
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError(f"EOF inside chunked body: {body!r}")
            body += chunk
    if "content-length" in headers:
        cl = int(headers["content-length"])
        body = rest
        while len(body) < cl:
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError(f"EOF inside fixed body: got {len(body)}/{cl}")
            body += chunk
        return head, body[:cl], body[cl:]
    # Close-delimited
    body = rest + tcp_read_all(sock)
    return head, body, b""


class RawHttpUpstream:
    """Minimal raw HTTP/1.1 server supporting keep-alive, chunked, 100 Continue, HEAD/204/304."""

    def __init__(self, router):
        self.router = router
        self.seen = []
        self.lock = threading.Lock()
        self.server = TcpEchoServer(handler=self._handle)

    @property
    def addr_str(self):
        return self.server.addr_str

    def _handle(self, conn):
        buf = b""
        try:
            while True:
                while b"\r\n\r\n" not in buf:
                    chunk = conn.recv(4096)
                    if not chunk:
                        return
                    buf += chunk
                idx = buf.index(b"\r\n\r\n") + 4
                raw_head, buf = buf[:idx], buf[idx:]
                lines = raw_head.decode("latin1").split("\r\n")
                method, target, ver = lines[0].split(" ", 2)
                headers = {}
                for line in lines[1:]:
                    if ":" in line:
                        k, v = line.split(":", 1)
                        headers[k.strip().lower()] = v.strip()
                body = b""
                if "chunked" in headers.get("transfer-encoding", "").lower():
                    while True:
                        pos = 0
                        done = False
                        while True:
                            eol = buf.find(b"\r\n", pos)
                            if eol < 0:
                                break
                            sz = int(buf[pos:eol].split(b";", 1)[0].strip(), 16)
                            pos = eol + 2
                            if sz == 0:
                                if buf[pos:pos + 2] == b"\r\n":
                                    pos += 2
                                    done = True
                                else:
                                    end_tr = buf.find(b"\r\n\r\n", pos)
                                    if end_tr >= 0:
                                        pos = end_tr + 4
                                        done = True
                                break
                            if len(buf) < pos + sz + 2:
                                break
                            pos += sz + 2
                        if done:
                            body, buf = buf[:pos], buf[pos:]
                            break
                        chunk = conn.recv(4096)
                        if not chunk:
                            return
                        buf += chunk
                elif "content-length" in headers:
                    cl = int(headers["content-length"])
                    while len(buf) < cl:
                        chunk = conn.recv(4096)
                        if not chunk:
                            return
                        buf += chunk
                    body, buf = buf[:cl], buf[cl:]
                with self.lock:
                    self.seen.append((method, target, headers, body))
                resp_bytes, close_after = self.router(method, target, headers, body)
                conn.sendall(resp_bytes)
                if close_after or headers.get("connection", "").lower() == "close":
                    return
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def close(self):
        self.server.close()


def test_http_passthrough_keepalive_chunked(binary):
    odd_chunked = b"3;ext=1\r\nabc\r\n2\r\nde\r\n0\r\nX-Trailer: ok\r\n\r\n"

    def router(method, target, headers, body):
        if target == "/fixed":
            return b"HTTP/1.1 200 OK\r\nX-Custom: KeepCase\r\nContent-Length: 5\r\n\r\nhello", False
        if target == "/chunked":
            return b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + odd_chunked, False
        if target == "/after":
            return b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone", False
        return b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", False

    up = RawHttpUpstream(router)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        req_chunked = b"4\r\nbody\r\n0\r\nX-Req-Trailer: yes\r\n\r\n"
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            # 1. Fixed Content-Length
            c.sendall(b"GET /fixed HTTP/1.1\r\nHost: test\r\n\r\n")
            h1, b1, r1 = read_http_message(c)
            assert b"X-Custom: KeepCase\r\n" in h1 and b1 == b"hello" and r1 == b""

            # 2. Chunked request & odd chunked response (verbatim wire preservation)
            c.sendall(b"POST /chunked HTTP/1.1\r\nHost: test\r\nTransfer-Encoding: chunked\r\n\r\n" + req_chunked)
            h2, b2, r2 = read_http_message(c)
            assert b2 == odd_chunked, f"chunked wire bytes altered: {b2!r}"
            assert r2 == b""

            # 3. Third request on SAME keep-alive connection after chunked exchange
            c.sendall(b"GET /after HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            h3, b3, _ = read_http_message(c)
            assert b3 == b"done", b3

        # Verify upstream received verbatim chunked request body including trailer
        assert up.seen[1][3] == req_chunked, up.seen[1][3]
        st = p.control("status")
        assert st["protocol"] == "http" and st["requests"] == 3 and st["fallbacks"] == 0
        p.stop()
    finally:
        up.close()


def test_http_rfc9112_framing(binary):
    def router(method, target, headers, body):
        if method == "HEAD":
            return b"HTTP/1.1 200 OK\r\nContent-Length: 9999\r\n\r\n", False
        if target == "/204":
            return b"HTTP/1.1 204 No Content\r\n\r\n", False
        if target == "/304":
            return b"HTTP/1.1 304 Not Modified\r\nETag: \"abc\"\r\n\r\n", False
        if target == "/continue":
            return b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", False
        if target == "/close-body":
            return b"HTTP/1.1 200 OK\r\n\r\nuntil-eof", True
        return b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n", False

    up = RawHttpUpstream(router)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"HEAD /info HTTP/1.1\r\nHost: test\r\n\r\n")
            h, b, _ = read_http_message(c, req_method="HEAD")
            assert b"200 OK" in h and b == b""

            c.sendall(b"GET /204 HTTP/1.1\r\nHost: test\r\n\r\n")
            h, b, _ = read_http_message(c)
            assert b"204 No Content" in h and b == b""

            c.sendall(b"GET /304 HTTP/1.1\r\nHost: test\r\n\r\n")
            h, b, _ = read_http_message(c)
            assert b"304 Not Modified" in h and b == b""

            c.sendall(b"POST /continue HTTP/1.1\r\nHost: test\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\nhi")
            # Read 100 interim + 200 final
            buf = b""
            while buf.count(b"\r\n\r\n") < 2 or not buf.endswith(b"ok"):
                chunk = c.recv(4096)
                if not chunk:
                    break
                buf += chunk
            assert buf.startswith(b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n") and buf.endswith(b"ok"), buf

        # Close-delimited body (no Content-Length, no Transfer-Encoding)
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /close-body HTTP/1.1\r\nHost: test\r\n\r\n")
            h, b, _ = read_http_message(c)
            assert b == b"until-eof", b

        p.stop()
    finally:
        up.close()


def test_http_cli_faults(binary):
    def router(method, target, headers, body):
        return b"HTTP/1.1 200 OK\r\nX-Secret: hide\r\nContent-Length: 2\r\n\r\nok", False

    up = RawHttpUpstream(router)
    # 1. Path-prefix + status rewrite + header add/remove + delay
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str,
                      "--method", "GET", "--path-prefix", "/api/",
                      "--set-status", "503", "--set-header", "X-Injected:yes",
                      "--remove-header", "X-Secret", "--delay", "60",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            # Non-matching route passes untouched & fast
            c.sendall(b"GET /other HTTP/1.1\r\nHost: test\r\n\r\n")
            h1, b1, _ = read_http_message(c)
            assert h1.startswith(b"HTTP/1.1 200 OK\r\n") and b"X-Secret: hide" in h1 and b1 == b"ok"

            # Matching route gets 503, X-Injected, X-Secret removed, delayed >= 45 ms
            t0 = time.monotonic()
            c.sendall(b"GET /api/items?x=1 HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            h2, b2, _ = read_http_message(c)
            dt = (time.monotonic() - t0) * 1000.0
            assert h2.startswith(b"HTTP/1.1 503 Service Unavailable\r\n"), h2
            assert b"X-Injected: yes\r\n" in h2, h2
            assert b"X-Secret" not in h2, h2
            assert b2 == b"ok" and dt >= 45.0, (b2, dt)
        p.stop()
    finally:
        pass

    # 2. Synthetic --respond + --trickle (must NOT hit upstream!)
    seen_before = len(up.seen)
    p2 = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str,
                       "--path", "/health", "--respond", "503:busy",
                       "--trickle", "16:10",
                       "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p2.ready_info["listen"])
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /health HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            h, b, _ = read_http_message(c)
        dt = (time.monotonic() - t0) * 1000.0
        assert h.startswith(b"HTTP/1.1 503 Service Unavailable\r\n") and b == b"busy", (h, b)
        assert dt >= 20.0, dt
        assert len(up.seen) == seen_before, "synthetic respond should not contact upstream"
        p2.stop()
    finally:
        up.close()


def test_http_scenario_file(binary):
    def router(method, target, headers, body):
        if target == "/pay":
            return b"HTTP/1.1 200 OK\r\nContent-Length: 20\r\n\r\n0123456789abcdefghij", False
        if target == "/flaky":
            return b"HTTP/1.1 200 OK\r\nX-Upstream: 1\r\nContent-Length: 4\r\n\r\ngood", False
        return b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nother", False

    up = RawHttpUpstream(router)
    scenario = os.path.join(os.path.dirname(__file__), "example-http.shen")
    p = ProxyProcess([binary, "run", scenario,
                      "--listen", "127.0.0.1:0",
                      "--upstream", up.addr_str,
                      "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])

        # Unrelated GET /other must not perturb POST /pay count
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /other HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            _, b, _ = read_http_message(c)
            assert b == b"other"

        # 1st & 2nd POST /pay: reset after 24 bytes
        for attempt in (1, 2):
            got = b""
            saw_rst = False
            with socket.create_connection((host, port), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"POST /pay HTTP/1.1\r\nHost: test\r\nContent-Length: 3\r\n\r\n100")
                try:
                    while True:
                        d = c.recv(1024)
                        if not d:
                            break
                        got += d
                except ConnectionResetError:
                    saw_rst = True
            assert len(got) == 24 and saw_rst, (attempt, len(got), saw_rst)

        # 3rd POST /pay: delayed >= 45 ms + X-Fault: delayed
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"POST /pay HTTP/1.1\r\nHost: test\r\nContent-Length: 3\r\nConnection: close\r\n\r\n100")
            h3, b3, _ = read_http_message(c)
        dt3 = (time.monotonic() - t0) * 1000.0
        assert b"X-Fault: delayed\r\n" in h3 and b3 == b"0123456789abcdefghij" and dt3 >= 45.0, (h3, b3, dt3)

        # 4th POST /pay: passes cleanly without X-Fault
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"POST /pay HTTP/1.1\r\nHost: test\r\nContent-Length: 3\r\nConnection: close\r\n\r\n100")
            h4, b4, _ = read_http_message(c)
        assert b"X-Fault" not in h4 and b4 == b"0123456789abcdefghij"

        # 1st GET /flaky: synthetic 503 "overloaded"; 2nd GET /flaky: 202 Accepted without X-Upstream
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /flaky HTTP/1.1\r\nHost: test\r\n\r\n")
            hf1, bf1, _ = read_http_message(c)
            assert hf1.startswith(b"HTTP/1.1 503 Service Unavailable\r\n") and bf1 == b"overloaded"

            c.sendall(b"GET /flaky HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            hf2, bf2, _ = read_http_message(c)
            assert hf2.startswith(b"HTTP/1.1 202 Accepted\r\n") and b"X-Upstream" not in hf2 and bf2 == b"good"

        st = p.control("status")
        assert st["resets"] == 2 and st["requests"] == 7, st
        p.stop()
    finally:
        up.close()


def test_http_raw_fallback(binary):
    # Raw TCP echo upstream (not HTTP at all)
    up = TcpEchoServer()
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            # Bare LF triggers malformed HTTP head -> seamless fallback to raw TCP
            c.sendall(b"PING raw-protocol\n")
            c.shutdown(socket.SHUT_WR)
            got = tcp_read_all(c)
        assert got == b"PING raw-protocol\n", got
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            st = p.control("status")
            if st["fallbacks"] >= 1:
                break
            time.sleep(0.02)
        assert st["fallbacks"] == 1, st
        p.stop()
    finally:
        up.close()


# ---------------------------------------------------------------------------
# Regressions: sources, eviction, resets, rule checks, the CLI, HTTP reuse, Expect and upgrades.

def wait_for(pred, timeout=2.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = pred()
        if value:
            return value
        time.sleep(0.02)
    return pred()


def events(p, name):
    out = []
    for line in p.lines:
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            continue
        if obj.get("event") == name:
            out.append(obj)
    return out


def test_udp_sources_and_same_round_eviction(binary):
    up = UdpEchoServer()
    p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c, \
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as stranger:
            c.settimeout(2.0)
            c.sendto(b"hello", (host, port))
            assert c.recvfrom(128)[0] == b"hello"
            session_port = up.snapshot()[-1][2][1]
            # Only the upstream may answer through a session's socket.
            stranger.sendto(b"injected", ("127.0.0.1", session_port))
            c.settimeout(0.3)
            try:
                got, _ = c.recvfrom(128)
                raise AssertionError(f"a stranger's datagram reached the client: {got!r}")
            except socket.timeout:
                pass
        assert p.control("status")["u2c"] == 1
        p.stop()
    finally:
        up.close()

    # One session at most, and the upstream's reply to A ready in the same round as B's first
    # datagram, which evicts A: the reply goes to A, and the proxy goes on. A predicate holds the
    # loop on A's second datagram while both arrive.
    up = UdpEchoServer()
    up.reply_fn = lambda data: None
    hold = ("(proxy.pred (/. D S C P (do (if (= S 2) (channel.wait-any [(channel.new 1)] 300) skip)"
            " false)))")
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, "hold.shen")
        with open(path, "w") as f:
            f.write(f'(proxy.udp "127.0.0.1:0" "{up.addr_str}"\n'
                    f'  [[max-sessions 1] [rules [(proxy.on client->upstream {hold} (proxy.drop))]]])\n')
        p = ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as a, \
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as b:
            a.settimeout(2.0)
            a.sendto(b"from A", (host, port))
            peer_a = wait_for(lambda: [r[2] for r in up.snapshot() if r[1] == b"from A"])[0]
            a.sendto(b"hold", (host, port))
            time.sleep(0.1)
            up.sock.sendto(b"reply to A", peer_a)
            b.sendto(b"from B", (host, port))
            assert a.recvfrom(128)[0] == b"reply to A"
            assert wait_for(lambda: [r for r in up.snapshot() if r[1] == b"from B"])
        st = p.control("status")
        assert st["sessions"] == 1 and st["c2u"] == 3 and st["u2c"] == 1, st
        p.stop()
    finally:
        p.kill()
        up.close()


def test_tcp_reset_reaches_upstream(binary):
    seen = {}
    done = threading.Event()

    def read_until_end(conn):
        got = b""
        try:
            while True:
                data = conn.recv(64)
                if not data:
                    seen["end"] = "fin"
                    break
                got += data
        except ConnectionResetError:
            seen["end"] = "reset"
        except OSError as e:
            seen["end"] = repr(e)
        finally:
            seen["got"] = got
            conn.close()
            done.set()

    up = TcpEchoServer(handler=read_until_end)
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--dir", "c2u", "--reset-after", "4",
                      "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.sendall(b"0123456789")
            assert done.wait(5.0), "upstream connection did not end"
        assert seen["end"] == "reset", seen
        assert seen["got"] == b"0123"[:len(seen["got"])], seen
        closed = wait_for(lambda: events(p, "connection_closed"))
        assert closed[0]["reset"] is True and closed[0]["reason"] == "reset", closed
        p.stop()
    finally:
        up.close()


def run_scenario(binary, text, *args, timeout=10):
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, "scenario.shen")
        with open(path, "w") as f:
            f.write(text)
        return subprocess.run([binary, "run", path] + list(args), capture_output=True, text=True,
                              timeout=timeout)


def test_rules_checked_at_start_and_errors(binary):
    bad = [
        ("proxy.tcp", "(proxy.on any (proxy.always) (proxy.duplicate 2 0))", "not supported on TCP"),
        ("proxy.http", "(proxy.on-http (proxy.any-http) (proxy.always) (proxy.reorder))", "not supported on HTTP"),
        ("proxy.udp", "(proxy.on any (proxy.always) (proxy.trickle 1 10))", "not supported on UDP"),
        ("proxy.tcp", "(proxy.on any (proxy.prefix \"GET\") (proxy.drop))", "looks at a datagram"),
        ("proxy.http", "(proxy.on-http (proxy.any-http) (proxy.min-bytes 1) (proxy.drop))", "looks at a datagram"),
    ]
    for fn, rule, message in bad:
        res = run_scenario(binary, f'({fn} "127.0.0.1:0" "127.0.0.1:9" [[rules [{rule}]]])\n')
        assert res.returncode == 2, (rule, res)
        assert message in res.stdout and res.stdout.count("fault-proxy:") == 1, (rule, res.stdout)
        assert "listening" not in res.stdout, res.stdout

    res = subprocess.run([binary, "udp", "127.0.0.1:99999", "127.0.0.1:9000"], capture_output=True, text=True,
                         timeout=5)
    assert res.returncode == 2 and res.stdout.count("fault-proxy:") == 1, res
    # An offset in a datagram is below 65536, and one in a stream need not be.
    res = subprocess.run([binary, "udp", "127.0.0.1:0", "127.0.0.1:9", "--corrupt", "70000:33"],
                         capture_output=True, text=True, timeout=5)
    assert res.returncode == 2 and "corrupt offset" in res.stdout, res
    ProxyProcess([binary, "tcp", "127.0.0.1:0", "127.0.0.1:9", "--corrupt", "70000:33",
                  "--control", "127.0.0.1:0", "--quiet"]).stop()

    # A predicate that raises is logged, and the connection passes.
    up = TcpEchoServer()
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, "raising.shen")
        with open(path, "w") as f:
            f.write(f'(proxy.tcp "127.0.0.1:0" "{up.addr_str}"\n'
                    '  [[rules [(proxy.on any (proxy.pred (/. D S C P (error "boom"))) (proxy.drop))]]])\n')
        p = ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0"])
        try:
            host, port = parse_host_port(p.ready_info["listen"])
            with socket.create_connection((host, port), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"ping")
                c.shutdown(socket.SHUT_WR)
                assert tcp_read_all(c) == b"ping"
            errors = wait_for(lambda: events(p, "rule_error"))
            assert errors and "boom" in errors[0]["error"], p.lines
            p.stop()
            # Everything a scenario run writes to stdout is the JSON log.
            for line in p.lines:
                json.loads(line)
        finally:
            p.kill()
            up.close()


def test_tcp_connect_error_logged(binary):
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    dead = s.getsockname()[1]
    s.close()
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", f"127.0.0.1:{dead}", "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            assert tcp_read_all(c) == b""
        closed = wait_for(lambda: events(p, "connection_closed"))
        error = closed[0].get("error", "")
        assert closed[0]["reason"] == "error" and error.startswith("socket: connect: "), closed
        if os.name != "nt":
            assert "refused" in error.lower(), error
        p.stop()
    finally:
        p.kill()


def test_idle_control_clients(binary):
    up = UdpEchoServer()
    hup = RawHttpUpstream(lambda m, t, h, b: (b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", False))
    pu = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    ph = ProxyProcess([binary, "http", "127.0.0.1:0", hup.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    idle = []
    try:
        for p in (pu, ph):
            chost, cport = parse_host_port(p.ready_info["control"])
            idle += [socket.create_connection((chost, cport), timeout=5.0) for _ in range(20)]
        host, port = parse_host_port(pu.ready_info["listen"])
        reply, ms = udp_exchange(host, port, b"through")
        assert reply == b"through" and ms < 1000, ms
        host, port = parse_host_port(ph.ready_info["listen"])
        t0 = time.monotonic()
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET / HTTP/1.1\r\nHost: test\r\n\r\n")
            head, body, _ = read_http_message(c)
        assert body == b"ok" and time.monotonic() - t0 < 1.0, time.monotonic() - t0
        for s in idle:
            s.close()
        idle = []
        pu.stop()
        ph.stop()
    finally:
        for s in idle:
            s.close()
        pu.kill()
        ph.kill()
        up.close()
        hup.close()


def test_http_upstream_idle_close(binary):
    accepted = []

    def idle_closing(conn):
        accepted.append(1)
        conn.settimeout(0.3)
        buf = b""
        try:
            while True:
                while b"\r\n\r\n" not in buf:
                    data = conn.recv(4096)
                    if not data:
                        return
                    buf += data
                buf = buf[buf.index(b"\r\n\r\n") + 4:]
                conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=idle_closing)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            for i in range(2):
                c.sendall(b"GET / HTTP/1.1\r\nHost: test\r\n\r\n")
                head, body, _ = read_http_message(c)
                assert head.startswith(b"HTTP/1.1 200") and body == b"ok", (i, head)
                time.sleep(0.6)
        assert len(accepted) == 2, accepted
        p.stop()
    finally:
        up.close()


def test_http_expect_upgrade_and_responses(binary):
    def handler(conn):
        buf = b""
        try:
            while b"\r\n\r\n" not in buf:
                data = conn.recv(4096)
                if not data:
                    return
                buf += data
            head, rest = buf.split(b"\r\n\r\n", 1)
            if b"upgrade: test" in head.lower():
                conn.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\n")
                while True:
                    data = conn.recv(4096)
                    if not data:
                        return
                    conn.sendall(b"echo:" + data)
            if b"expect: 100-continue" in head.lower():
                conn.sendall(b"HTTP/1.1 100 Continue\r\n\r\n")
            while len(rest) < 5:
                data = conn.recv(4096)
                if not data:
                    return
                rest += data
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\n" + rest[:5])
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=handler)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--path", "/busy", "--respond", "503:busy",
                      "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
        expect = b"Host: test\r\nContent-Length: 5\r\nExpect: 100-continue\r\n\r\n"
        # The upstream's 100 comes through before the body is sent.
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(0.8)
            c.sendall(b"POST /up HTTP/1.1\r\n" + expect)
            head, _, _ = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 100"), head
            c.settimeout(5.0)
            c.sendall(b"hello")
            head, body, _ = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 200") and body == b"hello", (head, body)
        # Answered by the proxy at once, without the body, and the connection ends.
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(0.8)
            c.sendall(b"POST /busy HTTP/1.1\r\n" + expect)
            head, body, rest = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 503") and body == b"busy", head
            assert rest + tcp_read_all(c) == b""
        # After a 101, bytes go both ways as they come.
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /ws HTTP/1.1\r\nHost: test\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\n")
            head, _, rest = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 101") and rest == b"", head
            c.sendall(b"\x81\x02hi")
            assert c.recv(100) == b"echo:\x81\x02hi"
        responses = wait_for(lambda: len(events(p, "http_response")) >= 3 and events(p, "http_response"))
        got = sorted((e["status"], e["outcome"]) for e in responses)
        assert got == [(101, "upgraded"), (200, "closed"), (503, "closed")], got
        p.stop()
    finally:
        up.close()


if __name__ == "__main__":
    main()
