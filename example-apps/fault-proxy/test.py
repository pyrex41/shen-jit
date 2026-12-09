#!/usr/bin/env python3
"""Independent Python client/upstream oracle tests for example-apps/fault-proxy."""

import base64
import json
import os
import socket
import struct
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
    # Every proxy started, which main kills after each case: one that a failed assertion skipped past would
    # run on, and on Windows hold its executable open, so that the next build cannot write it.
    started = []

    def __init__(self, cmd, env=None, stdin=None):
        full_env = os.environ.copy()
        if env:
            full_env.update(env)
        self.proc = subprocess.Popen(
            cmd,
            stdin=stdin,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            env=full_env,
        )
        ProxyProcess.started.append(self)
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
        ("tcp: delay, jitter & trickle faults", test_tcp_delay_and_trickle),
        ("tcp: --delay holds each byte, a pause and the end", test_tcp_delay_holds_each_byte),
        ("tcp: close-after (FIN) fault", test_tcp_close_after),
        ("tcp: reset-after N & immediate reset-after 0 (RST)", test_tcp_reset_after),
        ("tcp: stream-offset corrupt-byte across segments", test_tcp_stream_corrupt),
        ("tcp: stateful multi-connection Shen scenario", test_tcp_scenario_file),
        ("tcp: concurrency, max-connections cap, active-stop & bounded memory", test_tcp_concurrency_cap_and_memory),
        ("tcp/http: IPv6 loopback TCP and HTTP proxies", test_tcp_ipv6_loopback),
        ("http: pass-through, keep-alive, pipelining & verbatim chunked wire preservation", test_http_passthrough_keepalive_chunked),
        ("http: RFC 9112 HEAD/204/304, 100 Continue & close-delimited body", test_http_rfc9112_framing),
        ("http: CLI route matching, synthetic respond, status/header edits & trickle", test_http_cli_faults),
        ("http: stateful per-route Shen scenario (example-http.shen)", test_http_scenario_file),
        ("http: malformed non-HTTP raw-TCP fallback", test_http_raw_fallback),
        ("udp: only the upstream answers, eviction in the same round", test_udp_sources_and_same_round_eviction),
        ("tcp: reset-after toward the upstream resets it", test_tcp_reset_reaches_upstream),
        ("cli: rules and options checked at start, raising predicates, one error prefix", test_rules_checked_at_start_and_errors),
        ("tcp: upstream connect error logged", test_tcp_connect_error_logged),
        ("udp/http: idle control clients stall nothing", test_idle_control_clients),
        ("http: upstream closing an idle kept connection", test_http_upstream_idle_close),
        ("http: Expect 100-continue, 101 upgrade & response events", test_http_expect_upgrade_and_responses),
        ("tcp/http: acceptors outlive peers that reset and running out of descriptors", test_acceptors_survive_errors),
        ("tcp/http: an upstream's reset reaches the client", test_upstream_reset_passes_on),
        ("http: early responses and responses streamed with the body", test_http_early_and_streamed_responses),
        ("http: bad framing, empty lines, idle limit and client aborts", test_http_framing_idle_and_aborts),
        ("http: synthetic responses with edits, HEAD and 204; route counts", test_http_synthetic_edits_and_routes),
        ("udp: reorder with delay or duplicate, byte-bounded queue, eviction", test_udp_reorder_queue_and_eviction),
        ("tcp/http: the delay comes before a cap of zero bytes", test_delay_before_zero_cap),
        ("tcp/http: stop drains connections within the grace", test_stop_drains),
        ("udp/tcp/http: --stdin-stop", test_stdin_stop),
        ("cli: help, last value wins, names resolved at start, control reads whole requests", test_cli_and_control_requests),
        ("udp/tcp/http: a closed stdout stops the proxy", test_closed_stdout_stops),
        ("http: a head over --max-head gets 431, and what is not HTTP falls back", test_http_head_too_large),
        ("tcp/http: --trickle paces bytes, not the upstream's writes", test_trickle_across_chunks),
        ("tcp/http: --trickle keeps its rate when wake-ups come late", test_trickle_keeps_its_rate),
        ("udp: bursts wait in the receive buffers", test_udp_bursts_wait_in_the_buffer),
        ("udp: delayed datagrams leave in the order they are due", test_udp_queue_keeps_due_order),
        ("http: faults on the request with --dir c2u and proxy.request", test_http_request_faults),
        ("tcp: a direction waiting to write, or to end, does not spin", test_waiting_to_write_does_not_spin),
        ("tcp/http: a reset waits for a slow reader to take the bytes before it", test_reset_waits_for_slow_reader),
        ("udp: every, after, prob, all, max-bytes, jitter and --max-queue", test_udp_matchers_jitter_and_queue_limit),
        ("http: routes by method, header, put, delete and http-all; request headers", test_http_routes_and_request_headers),
        ("http: --transcript records each exchange before edits and faults", test_http_transcript),
        ("replay: a transcript's responses served again, in order, the last repeated", test_http_replay),
        ("replay: rules' edits and faults on replayed responses, their own responses", test_replay_rules),
        ("replay: requests with no recording go to --upstream, and to a transcript", test_replay_upstream),
        ("replay: --match-body keys by the body's data, read before the plan", test_replay_match_body),
        ("replay: rewind on the control port, plain and over HTTP", test_replay_rewind),
    ]
    passed = 0
    for name, fn in tests:
        try:
            fn(binary)
        finally:
            for p in ProxyProcess.started:
                p.kill()
            ProxyProcess.started.clear()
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

    # A jitter: a delay drawn in its range for each connection.
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str,
                      "--dir", "u2c", "--jitter", "60-120", "--control", "127.0.0.1:0", "--quiet"])
    try:
        times = []
        for _ in range(3):
            t0 = time.monotonic()
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"go")
                assert tcp_read_all(c) == b"0123456789"
            times.append(time.monotonic() - t0)
        slack = 0.08 if os.name == "nt" else 0.04
        assert all(0.055 <= dt <= 0.12 + slack for dt in times), [round(dt, 3) for dt in times]
        p.stop()
    finally:
        p.kill()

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


def test_tcp_delay_holds_each_byte(binary):
    """--delay over TCP holds each byte for as long, as a link's latency does: every round trip on a
    kept connection waits it, a pause in the stream stays as long, and the end follows the bytes."""
    up = TcpEchoServer()
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--dir", "u2c", "--delay", "70",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            for _ in range(3):
                t0 = time.monotonic()
                c.sendall(b"ping")
                got = b""
                while len(got) < 4:
                    got += c.recv(16)
                dt = time.monotonic() - t0
                assert got == b"ping" and dt >= 0.06, (got, dt)
        p.stop()
    finally:
        up.close()

    def two_parts(conn):
        try:
            conn.recv(64)
            conn.sendall(b"first")
            time.sleep(0.15)
            conn.sendall(b"second")
        finally:
            conn.close()

    up = TcpEchoServer(handler=two_parts)
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--dir", "u2c", "--delay", "70",
                      "--control", "127.0.0.1:0", "--quiet"])
    try:
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            t0 = time.monotonic()
            c.sendall(b"go")
            stamps = []
            while True:
                d = c.recv(64)
                stamps.append((time.monotonic() - t0, d))
                if not d:
                    break
        data = b"".join(d for _, d in stamps)
        first = next(t for t, d in stamps if d)
        second = next(t for t, d in stamps if b"second" in d)
        end = stamps[-1][0]
        assert data == b"firstsecond", stamps
        # Without a delay on each byte, "second" followed "first" by 80 ms and the end came with it.
        assert second - first >= 0.12 and end >= 0.2, stamps
        p.stop()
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
                conn.settimeout(5.0)
                data = conn.recv(65536)
                if data.startswith(b"GET "):
                    while b"\r\n\r\n" not in data:
                        data += conn.recv(65536)
                    conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nv6")
                    conn.recv(1)
                else:
                    conn.sendall(data + tcp_read_all(conn))
            except OSError:
                pass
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
        p = ProxyProcess([binary, "http", "[::1]:0", f"[::1]:{port6}", "--set-header", "X-Fault:v6",
                          "--control", "127.0.0.1:0", "--quiet"])
        assert p.ready_info["listen"].startswith("[::1]:"), p.ready_info
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
            h, b, _ = read_http_message(c)
            assert b"200 OK" in h and b"X-Fault: v6\r\n" in h and b == b"v6", (h, b)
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
                # A list is sent in parts, a pause between each.
                for i, part in enumerate(resp_bytes if isinstance(resp_bytes, list) else [resp_bytes]):
                    if i:
                        time.sleep(0.3)
                    conn.sendall(part)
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

    answers = {
        "/fixed": b"HTTP/1.1 200 OK\r\nX-Custom: KeepCase\r\nContent-Length: 5\r\n\r\nhello",
        "/chunked": b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + odd_chunked,
        "/after": b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone",
    }

    def router(method, target, headers, body):
        return answers.get(target, b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"), False

    req_chunked = b"4\r\nbody\r\n0\r\nX-Req-Trailer: yes\r\n\r\n"
    pipelined = (b"GET /fixed HTTP/1.1\r\nHost: test\r\n\r\n"
                 b"POST /chunked HTTP/1.1\r\nHost: test\r\nTransfer-Encoding: chunked\r\n\r\n" + req_chunked
                 + b"GET /after HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")

    def pipeline(p):
        """Sends the three requests in one write, and checks that the answers and the requests come in order."""
        seen = len(up.seen)
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(pipelined)
            got, reset = read_until_end(c)
        assert got == answers["/fixed"] + answers["/chunked"] + answers["/after"] and not reset, (got, reset)
        assert [(m, t, b) for m, t, _, b in up.seen[seen:]] == \
            [("GET", "/fixed", b""), ("POST", "/chunked", req_chunked), ("GET", "/after", b"")], up.seen[seen:]

    up = RawHttpUpstream(router)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0"])
    try:
        host, port = parse_host_port(p.ready_info["listen"])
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

        # 4. The three requests in one write, pipelined, and again with their bytes trickled to the upstream.
        pipeline(p)
        st = p.control("status")
        assert st["protocol"] == "http" and st["requests"] == 6 and st["fallbacks"] == 0
        p.stop()
        p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--dir", "c2u", "--trickle", "8:5",
                          "--control", "127.0.0.1:0", "--quiet"])
        pipeline(p)
        p.stop()
    finally:
        p.kill()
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

        # 3. The last of a flag given twice wins, a route's as a fault's.
        p3 = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str,
                           "--path", "/nowhere", "--path", "/health", "--delay", "400", "--delay", "100",
                           "--control", "127.0.0.1:0", "--quiet"])
        host, port = parse_host_port(p3.ready_info["listen"])
        with socket.create_connection((host, port), timeout=5.0) as c:
            c.settimeout(5.0)
            t0 = time.monotonic()
            c.sendall(b"GET /health HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n")
            h, _, _ = read_http_message(c)
            dt = (time.monotonic() - t0) * 1000.0
        assert h.startswith(b"HTTP/1.1 200 OK\r\n") and 80.0 <= dt < 350.0, (h, dt)
        p3.stop()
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

def in_parallel(fn, args):
    """Runs fn on each of args at once, each in a thread of its own, and raises the first failure."""
    errors = []

    def run(a):
        try:
            fn(a)
        except BaseException as e:
            errors.append(e)

    threads = [threading.Thread(target=run, args=(a,)) for a in args]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    if errors:
        raise errors[0]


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

    # One session at most, and the upstream's reply to A waiting when B's first datagram evicts A,
    # read in the same round or the same drain of the client-facing socket: the reply goes to A,
    # and the proxy goes on. A predicate holds the loop on A's second datagram while both arrive.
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


def start_scenario(binary, text):
    """A proxy running the scenario text, which it reads as it starts."""
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, "scenario.shen")
        with open(path, "w") as f:
            f.write(text)
        return ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0", "--quiet"])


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
        # Errors go to stderr, and stdout carries the JSON log alone.
        assert message in res.stderr and res.stderr.count("fault-proxy:") == 1, (rule, res.stderr)
        assert res.stdout == "", res.stdout

    # Options are checked as rules are: each one the protocol takes, with a value its flag would give.
    bad_options = [
        ("proxy.http", "[max-head 3]", "option max-head must be an integer in 64..1048576, not 3"),
        ("proxy.http", '[transcript-body "x"]', 'option transcript-body must be an integer in 0..16777216, not "x"'),
        ("proxy.http", "[idle-ms -5]", "option idle-ms must be an integer in 0..86400000, not -5"),
        ("proxy.http", "[max-conections 8]", "http takes no option max-conections"),
        ("proxy.tcp", "[max-sessions 8]", "tcp takes no option max-sessions"),
        ("proxy.udp", "[max-buffer 4096]", "udp takes no option max-buffer"),
        ("proxy.udp", "[quiet 1]", "option quiet must be true or false, not 1"),
        ("proxy.tcp", "[log 5]", "option log must be a string, not 5"),
        ("proxy.tcp", "[seed]", "an option is [Key Value], not [seed]"),
    ]
    for fn, option, message in bad_options:
        res = run_scenario(binary, f'({fn} "127.0.0.1:0" "127.0.0.1:9" [{option}])\n')
        assert res.returncode == 2 and message in res.stderr and res.stdout == "", (option, res)
    # And each option a protocol takes passes, at an end of its range.
    for fn, options in (("proxy.udp", "[max-sessions 1] [idle-ms 0] [max-queue 1] [max-queue-bytes 65536] "
                                      "[reorder-hold-ms 0] [seed 4294967295]"),
                        ("proxy.tcp", "[max-connections 1024] [max-buffer 1024] [shutdown-grace 0] [stdin-stop false]"),
                        ("proxy.http", "[max-connections 1] [max-head 64] [idle-ms 0] [shutdown-grace 0] "
                                       "[transcript-body 0]")):
        start_scenario(binary, f'({fn} "127.0.0.1:0" "127.0.0.1:9" [{options}])\n').stop()

    res = subprocess.run([binary, "udp", "127.0.0.1:99999", "127.0.0.1:9000"], capture_output=True, text=True,
                         timeout=5)
    assert res.returncode == 2 and res.stderr.count("fault-proxy:") == 1, res
    # An offset in a datagram is below 65536, and one in a stream need not be.
    res = subprocess.run([binary, "udp", "127.0.0.1:0", "127.0.0.1:9", "--corrupt", "70000:33"],
                         capture_output=True, text=True, timeout=5)
    assert res.returncode == 2 and "corrupt offset" in res.stderr, res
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


# ---------------------------------------------------------------------------
# Fixes after the second review.

# SO_LINGER, on and 0 seconds, so that a close resets: Windows' struct linger has two shorts.
LINGER_RESET = struct.pack("hh" if os.name == "nt" else "ii", 1, 0)


def rst_connect(addr):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, LINGER_RESET)
    s.settimeout(2.0)
    s.connect(addr)
    s.close()


def echo_once(addr, payload):
    with socket.create_connection(addr, timeout=3.0) as c:
        c.settimeout(3.0)
        c.sendall(payload)
        got = b""
        while len(got) < len(payload):
            d = c.recv(4096)
            if not d:
                break
            got += d
        return got


def read_until_end(sock):
    """What sock receives until it ends, and whether it ended with a reset."""
    got = b""
    try:
        while True:
            d = sock.recv(65536)
            if not d:
                return got, False
            got += d
    except ConnectionResetError:
        return got, True


def status_or_none(p):
    try:
        return p.control("status")
    except OSError:
        return None


def under_rosetta():
    """Whether this process is x86-64 code that Rosetta runs, as Docker on Apple silicon does."""
    try:
        with open("/proc/self/maps") as f:
            return "rosetta" in f.read()
    except OSError:
        return False


def test_acceptors_survive_errors(binary):
    up = TcpEchoServer()
    try:
        for mode in ("tcp", "http"):
            p = ProxyProcess([binary, mode, "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
            try:
                front = parse_host_port(p.ready_info["listen"])
                ctrl = parse_host_port(p.ready_info["control"])
                # macOS fails to set up a socket whose peer has reset already.
                for _ in range(30):
                    rst_connect(front)
                    rst_connect(ctrl)
                # A first line that is not HTTP goes to the upstream as it is, at once.
                assert echo_once(front, b"PING\r\n") == b"PING\r\n", mode
                assert p.control("status")["protocol"] == mode
                p.stop()
            finally:
                p.kill()
        # Rosetta, which runs x86-64 Linux in Docker on Apple silicon, opens /proc/cpuinfo as each
        # thread starts, and kills the process when it cannot.
        if os.name == "nt" or under_rosetta():
            return
        p = ProxyProcess(["/bin/sh", "-c", 'ulimit -n 64; exec "$0" "$@"', binary, "tcp", "127.0.0.1:0",
                          up.addr_str, "--control", "127.0.0.1:0"])
        try:
            front = parse_host_port(p.ready_info["listen"])
            conns = [socket.create_connection(front, timeout=3.0) for _ in range(40)]
            # Accept runs out first, or a connection's socket to the upstream does, as the threads go.
            ran_out = lambda: events(p, "accept_error") or [
                e for e in events(p, "connection_closed") if "Too many open files" in e.get("error", "")]
            assert wait_for(ran_out, 5.0), p.lines[-5:]
            for c in conns:
                c.close()
            assert wait_for(lambda: (status_or_none(p) or {}).get("active") == 0, 10.0)
            assert echo_once(front, b"again") == b"again"
            p.stop()
        finally:
            p.kill()
    finally:
        up.close()


def test_upstream_reset_passes_on(binary):
    def reset_after_partial(conn):
        try:
            conn.recv(4096)
            conn.sendall(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npartial")
            time.sleep(0.1)
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, LINGER_RESET)
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=reset_after_partial)
    try:
        for mode in ("tcp", "http"):
            p = ProxyProcess([binary, mode, "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0"])
            try:
                with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                    c.settimeout(5.0)
                    c.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
                    got, reset = read_until_end(c)
                    # Windows drops what a socket has not read when a reset comes.
                    assert reset and (got.endswith(b"partial") or os.name == "nt"), (mode, got, reset)
                closed = wait_for(lambda: events(p, "connection_closed"))
                assert closed[0]["reason"] == "upstream_reset" and closed[0]["reset"] is True, closed
                p.stop()
            finally:
                p.kill()
    finally:
        up.close()


def read_request_head(conn):
    buf = b""
    while b"\r\n\r\n" not in buf:
        d = conn.recv(65536)
        if not d:
            return None, b""
        buf += d
    i = buf.index(b"\r\n\r\n") + 4
    return buf[:i], buf[i:]


def test_http_early_and_streamed_responses(binary):
    def refuse(conn):
        try:
            if read_request_head(conn)[0] is not None:
                conn.sendall(b"HTTP/1.1 413 Payload Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                time.sleep(0.05)
        except OSError:
            pass
        finally:
            conn.close()

    def stream_echo(conn):
        try:
            head, rest = read_request_head(conn)
            n = int([l for l in head.split(b"\r\n") if l.lower().startswith(b"content-length:")][0].split(b":")[1])
            conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % n + rest)
            left = n - len(rest)
            while left > 0:
                d = conn.recv(65536)
                if not d:
                    break
                conn.sendall(d)
                left -= len(d)
        except OSError:
            pass
        finally:
            conn.close()

    size = 8 * 1024 * 1024
    for handler, check in ((refuse, "413"), (stream_echo, "echo")):
        up = TcpEchoServer(handler=handler)
        p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet"])
        try:
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"POST /up HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\n\r\n" % size)

                def send_body():
                    try:
                        for _ in range(size // 65536):
                            c.sendall(b"x" * 65536)
                    except OSError:
                        pass

                t = threading.Thread(target=send_body, daemon=True)
                t.start()
                if check == "413":
                    # The upstream answers before reading the body, and the client hears it.
                    head = b""
                    while b"\r\n\r\n" not in head:
                        d = c.recv(4096)
                        assert d, head
                        head += d
                    assert head.startswith(b"HTTP/1.1 413"), head
                else:
                    # The response comes as the body goes, which would block a proxy that sends the
                    # whole body first.
                    head, body, _ = read_http_message(c, "POST")
                    assert head.startswith(b"HTTP/1.1 200") and body == b"x" * size, (head, len(body))
                t.join(timeout=10.0)
            p.stop()
        finally:
            p.kill()
            up.close()


def test_http_framing_idle_and_aborts(binary):
    def router(method, target, headers, body):
        if target == "/badlen":
            return b"HTTP/1.1 200 OK\r\nContent-Length: +5\r\n\r\nhello", True
        return b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", False

    up = RawHttpUpstream(router)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--idle-ms", "300",
                      "--control", "127.0.0.1:0"])
    try:
        addr = parse_host_port(p.ready_info["listen"])
        # A Content-Length that is not one number frames no body: 400, and the connection ends.
        for value in (b"5, 5", b"+5", b"5\r\nContent-Length: 6"):
            with socket.create_connection(addr, timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: " + value + b"\r\n\r\nhello")
                got, _ = read_until_end(c)
                assert got.startswith(b"HTTP/1.1 400 "), (value, got)
        # An empty line before a request is skipped.
        with socket.create_connection(addr, timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n")
            head, body, _ = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 200") and body == b"ok", head
            # Kept idle, the connection ends at the idle limit.
            t0 = time.monotonic()
            assert c.recv(100) == b""
            assert 0.2 < time.monotonic() - t0 < 2.0
        # So does one that sends part of a head.
        with socket.create_connection(addr, timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET / HTTP/1.1\r\nHost")
            assert c.recv(100) == b""
        # A response whose Content-Length is not a number is malformed.
        with socket.create_connection(addr, timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /badlen HTTP/1.1\r\nHost: a\r\n\r\n")
            read_until_end(c)
        # A client that resets before sending anything has nothing to fall back with.
        rst_connect(addr)
        # A client that leaves within its body aborts the request.
        with socket.create_connection(addr, timeout=5.0) as c:
            c.sendall(b"POST /x HTTP/1.1\r\nHost: a\r\nContent-Length: 100\r\n\r\n0123456789")
            time.sleep(0.1)
        wait_for(lambda: "client_closed" in [e["reason"] for e in events(p, "connection_closed")], 3.0)
        reasons = [e["reason"] for e in events(p, "connection_closed")]
        assert reasons.count("malformed") == 3 and reasons.count("idle_timeout") == 2, reasons
        # macOS may fail to set that connection up instead, as its peer has reset.
        assert "client_reset" in reasons or events(p, "accept_error"), (reasons, p.lines)
        assert not events(p, "http_fallback"), p.lines
        outcomes = sorted(e["outcome"] for e in events(p, "http_response"))
        assert outcomes == ["client_closed", "ok", "upstream_malformed"], outcomes
        p.stop()
    finally:
        p.kill()
        up.close()


def test_http_synthetic_edits_and_routes(binary):
    up = RawHttpUpstream(lambda m, t, h, b: (b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\nupstream", False))
    with tempfile.TemporaryDirectory() as td:
        path = os.path.join(td, "edits.shen")
        with open(path, "w") as f:
            f.write(f'(proxy.http "127.0.0.1:0" "{up.addr_str}"\n'
                    '  [[rules [(proxy.on-http (proxy.path "/s") (proxy.always)\n'
                    '              (proxy.chain [(proxy.respond 503 "busy") (proxy.set-status 500 "Oops")\n'
                    '                            (proxy.set-header "X-Fault" "yes")]))\n'
                    '           (proxy.on-http (proxy.path "/empty") (proxy.always) (proxy.respond 204 "dropped"))\n'
                    '           (proxy.on-http (proxy.path-prefix "/a") (proxy.nth 1) (proxy.respond 201 "first"))\n'
                    '           (proxy.on-http (proxy.path "/a/b") (proxy.nth 2) (proxy.respond 202 "second"))]]])\n')
        p = ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0", "--quiet"])
    try:
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET /s HTTP/1.1\r\nHost: a\r\n\r\n")
            head, body, _ = read_http_message(c)
            assert head.startswith(b"HTTP/1.1 500 Oops\r\n") and b"X-Fault: yes" in head and body == b"busy", head
            # HEAD and 204 have no body, so the next response follows at once.
            c.sendall(b"HEAD /s HTTP/1.1\r\nHost: a\r\n\r\nGET /empty HTTP/1.1\r\nHost: a\r\n\r\n")
            head, _, rest = read_http_message(c, "HEAD")
            assert head.startswith(b"HTTP/1.1 500") and b"Content-Length: 4" in head, head
            buf = rest
            while b"\r\n\r\n" not in buf:
                buf += c.recv(4096)
            assert buf.startswith(b"HTTP/1.1 204 ") and buf.endswith(b"\r\n\r\n"), buf
            assert b"content-length" not in buf.lower(), buf
            # Each matching route counts the request, whether or not its rule acts.
            for want in (b"201", b"202"):
                c.sendall(b"GET /a/b HTTP/1.1\r\nHost: a\r\n\r\n")
                head, _, _ = read_http_message(c)
                assert head.startswith(b"HTTP/1.1 " + want), (want, head)
        p.stop()
    finally:
        p.kill()
        up.close()
    for flag in ("--respond", "--set-status"):
        res = subprocess.run([binary, "http", "127.0.0.1:0", "127.0.0.1:9", flag, "101"], capture_output=True,
                             text=True, timeout=5)
        assert res.returncode == 2 and "200..599" in res.stderr, res
    for pred, message in (("no-such-function", "is not a function"), ("cons", "must take Dir Seq Client Payload")):
        res = run_scenario(binary, f'(proxy.tcp "127.0.0.1:0" "127.0.0.1:9" '
                                   f'[[rules [(proxy.on any (proxy.pred {pred}) (proxy.drop))]]])\n')
        assert res.returncode == 2 and message in res.stderr, (pred, res)


def udp_arrivals(up, count, timeout=3.0):
    wait_for(lambda: len(up.snapshot()) >= count, timeout)
    return up.snapshot()


def test_udp_reorder_queue_and_eviction(binary):
    up = UdpEchoServer()
    up.reply_fn = lambda d: None
    try:
        for flags, want in ((["--delay", "300", "--reorder"], [b"two", b"one"]),
                            (["--duplicate", "3", "--reorder"], [b"two"] * 3 + [b"one"] * 3)):
            up.clear()
            p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--dir", "c2u", "--quiet",
                              "--control", "127.0.0.1:0"] + flags)
            try:
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                    t0 = time.monotonic()
                    for msg in (b"one", b"two"):
                        c.sendto(msg, parse_host_port(p.ready_info["listen"]))
                    got = udp_arrivals(up, len(want))
                    assert [d for _, d, _ in got] == want, (flags, got)
                    if "--delay" in flags:
                        assert got[0][0] - t0 >= 0.28, got[0][0] - t0
                p.stop()
            finally:
                p.kill()
        # The queue is bounded in bytes as well as in datagrams. The datagrams go in tens, as
        # Windows drops much of a burst of 200 before the proxy reads it.
        up.clear()
        p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--delay", "5000",
                          "--max-queue-bytes", "65536", "--quiet", "--control", "127.0.0.1:0"])
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                for i in range(200):
                    c.sendto(b"x" * 1000, parse_host_port(p.ready_info["listen"]))
                    if i % 10 == 9:
                        time.sleep(0.01)
            st = wait_for(lambda: (lambda s: s["c2u"] == 200 and s)(p.control("status")))
            assert st["pending"] <= 65 and st["queue_dropped"] >= 135, st
            p.kill()
        finally:
            p.kill()
        # A session evicted with datagrams queued counts and logs them; a queued send keeps a
        # session from going idle.
        up.clear()
        p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--delay", "500", "--max-sessions", "1",
                          "--idle-ms", "300", "--control", "127.0.0.1:0"])
        try:
            listen = parse_host_port(p.ready_info["listen"])
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as a, \
                 socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as b:
                a.sendto(b"from-a", listen)
                time.sleep(0.05)
                b.sendto(b"from-b", listen)
                got = udp_arrivals(up, 1)
                time.sleep(0.2)
                assert [d for _, d, _ in up.snapshot()] == [b"from-b"], up.snapshot()
            closed = wait_for(lambda: events(p, "session_closed"))
            assert closed[0]["reason"] == "max_sessions" and closed[0]["dropped"] == 1, closed
            st = p.control("status")
            assert st["queue_dropped"] == 1, st
            p.stop()
        finally:
            p.kill()
    finally:
        up.close()


def test_delay_before_zero_cap(binary):
    for mode in ("tcp", "http"):
        up = (TcpEchoServer() if mode == "tcp"
              else RawHttpUpstream(lambda m, t, h, b: (b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", False)))
        try:
            p = ProxyProcess([binary, mode, "127.0.0.1:0", up.addr_str, "--delay", "400", "--reset-after", "0",
                              "--control", "127.0.0.1:0", "--quiet"])
            try:
                with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                    c.settimeout(5.0)
                    t0 = time.monotonic()
                    c.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
                    got, reset = read_until_end(c)
                    assert got == b"" and reset and time.monotonic() - t0 >= 0.35, (mode, got, reset)
                p.stop()
            finally:
                p.kill()
        finally:
            up.close()


def test_stop_drains(binary):
    def slow(method, target, headers, body):
        if target == "/slow":
            time.sleep(0.4)
        return b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone", False

    up = RawHttpUpstream(slow)
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0"])
    try:
        addr = parse_host_port(p.ready_info["listen"])
        with socket.create_connection(addr, timeout=5.0) as idle, \
             socket.create_connection(addr, timeout=5.0) as busy:
            idle.settimeout(5.0)
            busy.settimeout(5.0)
            idle.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
            read_http_message(idle)
            busy.sendall(b"GET /slow HTTP/1.1\r\nHost: a\r\n\r\n")
            time.sleep(0.1)
            t0 = time.monotonic()
            p.control("stop")
            # The idle connection ends at once; the request under way is answered.
            assert idle.recv(100) == b"" and time.monotonic() - t0 < 0.5
            head, body, _ = read_http_message(busy)
            assert body == b"done", head
            assert busy.recv(100) == b""
        assert p.proc.wait(timeout=5.0) == 0
        reasons = sorted(e["reason"] for e in events(p, "connection_closed"))
        assert reasons == ["drained", "drained"], reasons
    finally:
        p.kill()
        up.close()
    up = TcpEchoServer()
    p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--dir", "u2c", "--delay", "300",
                      "--shutdown-grace", "800", "--control", "127.0.0.1:0"])
    try:
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"ping")
            time.sleep(0.05)
            p.control("stop")
            # What is under way arrives within the grace, and then the connection is stopped.
            assert c.recv(100) == b"ping"
            assert c.recv(100) == b""
        assert p.proc.wait(timeout=5.0) == 0
        assert events(p, "connection_closed")[0]["reason"] == "stopped", p.lines
    finally:
        p.kill()
        up.close()


def test_stdin_stop(binary):
    up = TcpEchoServer()
    try:
        for mode, end in (("udp", "close"), ("tcp", "stop"), ("http", "close")):
            p = ProxyProcess([binary, mode, "127.0.0.1:0", up.addr_str, "--stdin-stop", "--quiet"],
                             stdin=subprocess.PIPE)
            try:
                time.sleep(0.2)
                assert p.proc.poll() is None, mode
                if end == "stop":
                    p.proc.stdin.write("stop\n")
                    p.proc.stdin.flush()
                else:
                    p.proc.stdin.close()
                assert p.proc.wait(timeout=5.0) == 0, mode
            finally:
                p.kill()
    finally:
        up.close()


def test_cli_and_control_requests(binary):
    up = TcpEchoServer()
    try:
        # The last of a repeated option wins.
        p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--control", "nonsense",
                          "--control", "127.0.0.1:0", "--quiet"])
        try:
            # A request to the control port is read whole, so its answer is not lost to a reset.
            host, port = parse_host_port(p.ready_info["control"])
            with socket.create_connection((host, port), timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(b"GET /status HTTP/1.1\r\nHost: a\r\nX-Pad: " + b"p" * 3000 + b"\r\n\r\n")
                got, reset = read_until_end(c)
                assert got.startswith(b"HTTP/1.1 200") and not reset, (got[:40], reset)
            p.stop()
        finally:
            p.kill()
    finally:
        up.close()
    # Help goes to stdout, and with no arguments at all it is an error.
    for args, code in ((["--help"], 0), (["-h"], 0), (["help"], 0), ([], 2)):
        res = subprocess.run([binary] + args, capture_output=True, text=True, timeout=10)
        assert res.returncode == code and res.stderr == "" and res.stdout.startswith("usage:"), (args, res)
        assert all(f"fault-proxy {c} " in res.stdout for c in ("udp", "tcp", "http", "run")), res.stdout
    for args, message in ((["tcp", "127.0.0.1:0", "nohost.invalid:9"], "nohost.invalid"),
                          (["udp", "127.0.0.1:0"], "needs LISTEN and UPSTREAM"),
                          (["run"], "needs SCENARIO.shen")):
        res = subprocess.run([binary] + args, capture_output=True, text=True, timeout=10)
        assert res.returncode == 2 and message in res.stderr and res.stdout == "", (args, res)



def test_closed_stdout_stops(binary):
    udp_up = UdpEchoServer()
    tcp_up = TcpEchoServer()
    try:
        for mode, up in (("udp", udp_up), ("tcp", tcp_up), ("http", tcp_up)):
            proc = subprocess.Popen([binary, mode, "127.0.0.1:0", up.addr_str], stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True)
            try:
                info = json.loads(proc.stdout.readline())
                # As `| head -1` does: the reader goes once it has the listening line.
                proc.stdout.close()
                addr = parse_host_port(info["listen"])
                if mode == "udp":
                    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                        c.sendto(b"x", addr)
                else:
                    socket.create_connection(addr, timeout=5.0).close()
                # The next event it logs fails, and it stops.
                assert proc.wait(timeout=5.0) == 0, mode
                assert proc.stderr.read() == "", mode
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
    finally:
        udp_up.close()
        tcp_up.close()


def test_http_head_too_large(binary):
    up = TcpEchoServer()
    p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--max-head", "1024",
                      "--control", "127.0.0.1:0"])
    try:
        addr = parse_host_port(p.ready_info["listen"])
        for head in (b"GET / HTTP/1.1\r\nHost: a\r\nX-Pad: " + b"p" * 2000 + b"\r\n\r\n",
                     b"GET /" + b"p" * 2000 + b" HTTP/1.1\r\n\r\n"):
            with socket.create_connection(addr, timeout=5.0) as c:
                c.settimeout(5.0)
                c.sendall(head)
                got, reset = read_until_end(c)
                assert got.startswith(b"HTTP/1.1 431 ") and not reset, (got[:60], reset)
        # Text with no space or line end within the limit is no request, and goes to the upstream.
        assert echo_once(addr, b"x" * 2000) == b"x" * 2000
        reasons = sorted(e["reason"] for e in
                         wait_for(lambda: len(events(p, "connection_closed")) >= 3 and events(p, "connection_closed")))
        assert reasons == ["fallback", "head_too_large", "head_too_large"], reasons
        p.stop()
    finally:
        p.kill()
        up.close()


def test_trickle_across_chunks(binary):
    """--trickle lets BYTES go in each MS, however the upstream cuts the stream: an upstream that
    writes 60 bytes every 10 ms neither passes at its own pace nor gets one write per interval."""
    body = bytes(range(256)) * 6
    head = b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(body)

    def handler(conn):
        try:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            first = conn.recv(4096)
            out = head + body if first.startswith(b"GET ") else body
            # Each write is due 10 ms after the one before it, from the first, however long a
            # sleep took: macOS stretches sleeps in a throttled process, as on CI's runner, where
            # sleeps of 10 ms after each write made this upstream slower than the trickle.
            start = time.monotonic()
            for n, i in enumerate(range(0, len(out), 60)):
                conn.sendall(out[i:i + 60])
                pause = start + (n + 1) * 0.010 - time.monotonic()
                if pause > 0:
                    time.sleep(pause)
            time.sleep(0.5)
        except OSError:
            pass
        finally:
            conn.close()

    def one(mode):
        args = [binary, mode, "127.0.0.1:0", up.addr_str, "--trickle", "100:50",
                "--control", "127.0.0.1:0", "--quiet"]
        if mode == "tcp":
            args += ["--dir", "u2c"]
        want = head + body if mode == "http" else body
        p = ProxyProcess(args)
        try:
            addr = parse_host_port(p.ready_info["listen"])
            with socket.create_connection(addr, timeout=10.0) as c:
                c.settimeout(10.0)
                t0 = time.monotonic()
                c.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n" if mode == "http" else b"go")
                got = b""
                while len(got) < len(want):
                    d = c.recv(65536)
                    if not d:
                        break
                    got += d
                dt = time.monotonic() - t0
            assert got == want, (mode, len(got))
            # The upstream's own pace would take about a third of this, and one write per interval 1.8 times it.
            expect = (len(want) / 100 - 1) * 0.05
            assert 0.7 * expect <= dt <= 1.6 * expect, (mode, round(dt, 2), round(expect, 2))
            p.stop()
        finally:
            p.kill()

    up = TcpEchoServer(handler=handler)
    try:
        in_parallel(one, ("tcp", "http"))
    finally:
        up.close()


def test_trickle_keeps_its_rate(binary):
    """--trickle 10:20 over a body the upstream writes at once: an interval held back by the
    trickle follows on from the last, so that wake-ups that come late do not add up. The best
    of three tries counts: a busy machine can hold the proxy past a whole interval, which is
    not made up, while drift shows in every try. Windows wakes a wait at ticks 15.6 ms apart,
    so that one of 20 ms takes up to 33 ms; drift took 1.56 there, and a busy hour up to 1.26."""
    body = bytes(range(250)) * 2
    head = b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(body)

    def handler(conn):
        try:
            first = conn.recv(4096)
            conn.sendall(head + body if first.startswith(b"GET ") else body)
            time.sleep(0.5)
        except OSError:
            pass
        finally:
            conn.close()

    slack = 1.35 if os.name == "nt" else 1.1

    def one(mode):
        args = [binary, mode, "127.0.0.1:0", up.addr_str, "--trickle", "10:20",
                "--control", "127.0.0.1:0", "--quiet"]
        if mode == "tcp":
            args += ["--dir", "u2c"]
        want = head + body if mode == "http" else body
        due = (len(want) / 10 - 1) * 0.02
        times = []
        while len(times) < 3 and min(times, default=float("inf")) > slack * due:
            p = ProxyProcess(args)
            try:
                addr = parse_host_port(p.ready_info["listen"])
                with socket.create_connection(addr, timeout=10.0) as c:
                    c.settimeout(10.0)
                    t0 = time.monotonic()
                    c.sendall(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n" if mode == "http" else b"go")
                    got = b""
                    while len(got) < len(want):
                        d = c.recv(65536)
                        if not d:
                            break
                        got += d
                    times.append(time.monotonic() - t0)
                assert got == want, (mode, len(got))
                p.stop()
            finally:
                p.kill()
        assert 0.95 * due <= min(times) <= slack * due, (mode, [round(t, 3) for t in times], round(due, 3))
    up = TcpEchoServer(handler=handler)
    try:
        in_parallel(one, ("tcp", "http"))
    finally:
        up.close()


def test_udp_bursts_wait_in_the_buffer(binary):
    """A burst of 1000 datagrams of 1000 bytes, from the client and from the upstream, waits in
    the socket's receive buffer while a rule holds the loop up, and none is lost."""
    if sys.platform.startswith("linux"):
        return  # Linux takes no more than net.core.rmem_max, 208 KB by default.
    n = 1000
    up = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    up.bind(("127.0.0.1", 0))
    up.settimeout(0.1)
    done = threading.Event()

    def answer():
        while not done.is_set():
            try:
                data, peer = up.recvfrom(65535)
            except socket.timeout:
                continue
            except OSError:
                return
            if data == b"go":
                for _ in range(n):
                    up.sendto(b"y" * 1000, peer)

    th = threading.Thread(target=answer, daemon=True)
    th.start()
    hold = ("(proxy.pred (/. D S C P (do (if (= S 1) (channel.wait-any [(channel.new 1)] 500) skip)"
            " false)))")
    try:
        with tempfile.TemporaryDirectory() as td:
            path = os.path.join(td, "hold.shen")
            with open(path, "w") as f:
                f.write(f'(proxy.udp "127.0.0.1:0" "127.0.0.1:{up.getsockname()[1]}"\n'
                        f'  [[rules [(proxy.on client->upstream {hold} (proxy.drop))\n'
                        f'           (proxy.on upstream->client {hold} (proxy.drop))]]])\n')
            p = ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0", "--quiet"])
        try:
            front = parse_host_port(p.ready_info["listen"])
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                # The first datagram each way holds the loop for 500 ms, while the rest arrive. A
                # status asked for meanwhile can wait past the control port's 200 ms, and be refused.
                for _ in range(n + 1):
                    c.sendto(b"x" * 1000, front)
                assert wait_for(lambda: (status_or_none(p) or {}).get("c2u") == n + 1, 5.0), status_or_none(p)
                c.sendto(b"go", front)
                assert wait_for(lambda: (status_or_none(p) or {}).get("u2c") == n, 5.0), status_or_none(p)
            p.stop()
        finally:
            p.kill()
    finally:
        done.set()
        up.close()
        th.join(2.0)


def test_udp_queue_keeps_due_order(binary):
    """Datagrams delayed by their first bytes leave in the order they are due, those due together in
    the order they came: the queue takes them early and late, and ties."""
    up = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    up.bind(("127.0.0.1", 0))
    up.settimeout(2.0)
    rules = " ".join('(proxy.on client->upstream (proxy.prefix "d%d-") (proxy.delay %d))' % (ms, ms)
                     for ms in (50, 100, 300, 350, 400, 500))
    ties = lambda ms: ["d%d-%d" % (ms, i) for i in range(10)]
    sent = ["d300-1", "d400-2", "d350-3", "d100-4", "d100-5"] + ties(50) + ties(500)
    want = ties(50) + ["d100-4", "d100-5", "d300-1", "d350-3", "d400-2"] + ties(500)
    try:
        with tempfile.TemporaryDirectory() as td:
            path = os.path.join(td, "order.shen")
            with open(path, "w") as f:
                f.write(f'(proxy.udp "127.0.0.1:0" "127.0.0.1:{up.getsockname()[1]}" [[rules [{rules}]]])\n')
            p = ProxyProcess([binary, "run", path, "--control", "127.0.0.1:0", "--quiet"])
        try:
            front = parse_host_port(p.ready_info["listen"])
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                for d in sent:
                    c.sendto(d.encode(), front)
                got = [up.recvfrom(100)[0].decode() for _ in sent]
            assert got == want, got
            p.stop()
        finally:
            p.kill()
    finally:
        up.close()


def test_http_request_faults(binary):
    """--dir c2u sends the delays, trickles, caps and corrupted bytes to the request, head and body,
    on its way to the upstream, while the response passes; an upstream that answers as a slow
    request comes is heard; proxy.request takes only those."""
    body = bytes(range(48, 58)) * 50
    req = b"POST /up HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\n\r\n" % len(body) + body
    ok = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
    seen = []

    def record(conn):
        """Reads the request whole, or until the client ends it, then answers 200, or 400 when
        it ended early; seen gets [bytes, seconds the first took, seconds the rest took, reset]."""
        t0 = time.monotonic()
        got, first, reset = b"", None, False
        try:
            conn.settimeout(10.0)
            while len(got) < len(req):
                d = conn.recv(65536)
                if not d:
                    break
                if first is None:
                    first = time.monotonic() - t0
                got += d
            conn.sendall(ok if got == req else
                         b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        except ConnectionResetError:
            reset = True
        except OSError:
            pass
        finally:
            seen.append([got, first, time.monotonic() - t0 - (first or 0), reset])
            conn.close()

    def exchange(args, early=None):
        seen.clear()
        p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--quiet", "--control", "127.0.0.1:0"]
                         + args)
        try:
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=10.0) as c:
                c.settimeout(10.0)
                t0 = time.monotonic()
                c.sendall(req)
                got, reset = read_until_end_or(c, ok)
                dt = time.monotonic() - t0
            assert wait_for(lambda: seen, 5.0)
            p.stop()
            return got, reset, dt, seen[0]
        finally:
            p.kill()

    up = TcpEchoServer(handler=record)
    try:
        # 568 bytes at 100 every 50 ms: 0.25 s due.
        got, reset, dt, (upgot, first, rest, _) = exchange(["--dir", "c2u", "--trickle", "100:50"])
        assert got == ok and upgot == req and 0.22 <= rest <= 0.4, (got, len(upgot), rest)
        got, reset, dt, (upgot, first, rest, _) = exchange(["--dir", "c2u", "--delay", "150"])
        assert got == ok and upgot == req and 0.14 <= dt <= 0.35, (got, dt)
        # The response alone, by default, and both with both.
        got, reset, dt, (upgot, first, rest, _) = exchange(["--delay", "150"])
        assert got == ok and upgot == req and first < 0.1 and dt >= 0.14, (first, dt)
        got, reset, dt, _ = exchange(["--dir", "both", "--delay", "150"])
        assert got == ok and dt >= 0.29, dt
        at = len(req) - len(body) + 3
        got, reset, dt, (upgot, _, _, _) = exchange(["--dir", "c2u", "--corrupt", "%d:88" % at])
        assert upgot == req[:at] + b"X" + req[at + 1:] and got.startswith(b"HTTP/1.1 400"), (upgot[at - 2:at + 2], got)
        # A close leaves the upstream to answer what came; a reset ends both sides.
        got, reset, dt, (upgot, _, _, upreset) = exchange(["--dir", "c2u", "--close-after", "60"])
        assert upgot == req[:60] and got.startswith(b"HTTP/1.1 400") and not reset, (upgot, got, reset)
        got, reset, dt, (upgot, _, _, upreset) = exchange(["--dir", "c2u", "--reset-after", "60"])
        assert upgot == req[:60] and upreset and reset and got == b"", (upgot, upreset, reset, got)
    finally:
        up.close()

    # An upstream that answers at once, and closes, while the trickle holds the body back.
    def early(conn):
        try:
            conn.recv(100)
            conn.sendall(b"HTTP/1.1 413 Content Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        except OSError:
            pass
        finally:
            conn.close()

    up = TcpEchoServer(handler=early)
    try:
        p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--dir", "c2u", "--trickle", "10:200",
                          "--control", "127.0.0.1:0"])
        try:
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=10.0) as c:
                c.settimeout(10.0)
                t0 = time.monotonic()
                c.sendall(req)
                got, reset = read_until_end(c)
                # The whole request would take 11 s.
                assert got.startswith(b"HTTP/1.1 413") and time.monotonic() - t0 < 2.0, (got, reset)
            assert wait_for(lambda: events(p, "http_request"), 2.0)
            assert events(p, "http_request")[0]["action"] == "request(trickle)", events(p, "http_request")
            p.stop()
        finally:
            p.kill()
    finally:
        up.close()

    for action, message in (('(proxy.request (proxy.set-status 500 "x"))', "proxy.request takes delays"),
                            ("(proxy.request (proxy.request (proxy.delay 1)))", "proxy.request takes delays")):
        with tempfile.TemporaryDirectory() as td:
            path = os.path.join(td, "bad.shen")
            with open(path, "w") as f:
                f.write('(proxy.http "127.0.0.1:0" "127.0.0.1:9" [[rules [(proxy.on-http (proxy.any-http) '
                        '(proxy.always) %s)]]])\n' % action)
            res = subprocess.run([binary, "run", path], capture_output=True, text=True, timeout=10)
        assert res.returncode == 2 and message in res.stderr, (action, res.stderr)


def read_until_end_or(sock, whole):
    """What sock receives until it ends or has given whole, and whether it ended with a reset."""
    got = b""
    try:
        while got != whole:
            d = sock.recv(65536)
            if not d:
                return got, False
            got += d
        return got, False
    except ConnectionResetError:
        return got, True


def cpu_seconds(pid):
    """The CPU time process pid has used, or None where this cannot tell."""
    try:
        with open(f"/proc/{pid}/stat") as f:
            fields = f.read().rsplit(")", 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
    except OSError:
        pass
    if sys.platform == "darwin":
        out = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout
        total = 0.0
        for part in out.strip().split(":"):
            total = total * 60 + float(part)
        return total
    return None


def test_waiting_to_write_does_not_spin(binary):
    """A TCP direction whose client has stopped reading waits for its socket, with --trickle or
    --delay too, rather than for a time already past, and so does one whose sender has ended while
    bytes wait for an upstream that does not read: its end is due only once they are sent."""
    def flood(conn):
        try:
            conn.settimeout(10.0)
            for _ in range(200):
                conn.sendall(b"x" * 65536)
        except OSError:
            pass
        finally:
            conn.close()

    released = threading.Event()

    def hold(conn):
        released.wait(10.0)
        conn.close()

    if cpu_seconds(os.getpid()) is None:
        return
    up = TcpEchoServer(handler=flood)
    held = TcpEchoServer(handler=hold)
    procs, clients = [], []
    try:
        for extra in (["--trickle", "65536:5"], ["--delay", "20"]):
            p = ProxyProcess([binary, "tcp", "127.0.0.1:0", up.addr_str, "--dir", "u2c",
                              "--control", "127.0.0.1:0", "--quiet"] + extra)
            procs.append((extra, p))
            c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
            c.connect(parse_host_port(p.ready_info["listen"]))
            clients.append(c)
        # A buffer that takes all the client sends, more than the sockets to the upstream hold unread:
        # Linux lets the proxy's grow to 4 MB.
        extra = ["--max-buffer", "8388608"]
        p = ProxyProcess([binary, "tcp", "127.0.0.1:0", held.addr_str, "--control", "127.0.0.1:0", "--quiet"] + extra)
        procs.append((extra + ["half-closed"], p))
        c = socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=10.0)
        clients.append(c)
        c.sendall(b"x" * (6 << 20))
        c.shutdown(socket.SHUT_WR)
        # Both sides' buffers fill, and then each proxy has only to wait: a spin takes all of a CPU.
        time.sleep(0.3)
        before = [cpu_seconds(p.proc.pid) for _, p in procs]
        time.sleep(0.5)
        used = [(extra, cpu_seconds(p.proc.pid) - b) for (extra, p), b in zip(procs, before)]
        assert all(u < 0.05 for _, u in used), used
        for c in clients:
            c.close()
        for _, p in procs:
            p.stop()
    finally:
        released.set()
        for _, p in procs:
            p.kill()
        up.close()
        held.close()


def test_reset_waits_for_slow_reader(binary):
    """--reset-after N gives a reader that has not read for a while all N bytes before the reset, over
    TCP, on an HTTP response and on an HTTP request: a reset drops what its socket has yet to send,
    so the proxy waits until the other end has acknowledged them. N is a little more than the reader's
    buffer, which macOS makes about 320 KB whatever it is asked for, so that bytes wait in the proxy's
    socket while the reader waits. Windows does not say, and the proxy waits 15 ms there, which
    loopback takes but a reader that is not reading does not."""
    if os.name == "nt":
        return
    n = 384 * 1024
    data = bytes(range(256)) * 4096 * 2
    head = b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(data)
    req = b"POST /up HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\n\r\n" % len(data) + data

    def slow_read(sock):
        """What a reader with a small buffer that waits 0.3 s before reading gets, and whether a reset ends it."""
        time.sleep(0.3)
        sock.settimeout(10.0)
        return read_until_end(sock)

    def serve(conn):
        try:
            if conn.recv(1) == b"T":
                conn.sendall(data)
            else:
                read_request_head(conn)
                conn.sendall(head + data)
            conn.recv(1)
        except OSError:
            pass
        finally:
            conn.close()

    def to_client(mode):
        p = ProxyProcess([binary, mode, "127.0.0.1:0", up.addr_str, "--reset-after", str(n),
                          "--control", "127.0.0.1:0", "--quiet"] + (["--dir", "u2c"] if mode == "tcp" else []))
        try:
            c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
            c.connect(parse_host_port(p.ready_info["listen"]))
            with c:
                c.sendall(b"T" if mode == "tcp" else b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
                got, reset = slow_read(c)
            want = data[:n] if mode == "tcp" else (head + data)[:n]
            assert got == want and reset, (mode, len(got), reset)
            p.stop()
        finally:
            p.kill()

    def to_upstream():
        # An upstream with a small buffer that waits before reading the request.
        lst = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        lst.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
        lst.bind(("127.0.0.1", 0))
        lst.listen(1)
        lst.settimeout(10.0)
        p = ProxyProcess([binary, "http", "127.0.0.1:0", "127.0.0.1:%d" % lst.getsockname()[1], "--dir", "c2u",
                          "--reset-after", str(n), "--control", "127.0.0.1:0", "--quiet"])
        try:
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=10.0) as c:
                def send():
                    try:
                        c.sendall(req)
                    except OSError:
                        pass
                sender = threading.Thread(target=send, daemon=True)
                sender.start()
                conn, _ = lst.accept()
                with conn:
                    got, reset = slow_read(conn)
                try:
                    c.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                sender.join(10.0)
            assert got == req[:n] and reset, (len(got), reset)
            p.stop()
        finally:
            p.kill()
            lst.close()

    up = TcpEchoServer(handler=serve)
    try:
        in_parallel(lambda f: f(), (lambda: to_client("tcp"), lambda: to_client("http"), to_upstream))
    finally:
        up.close()


def test_udp_matchers_jitter_and_queue_limit(binary):
    """Matchers that only a scenario gives, each in a proxy of its own, all at once: every, after, prob,
    all and max-bytes; a jitter, in a scenario and as --jitter, drawn for each datagram; and --max-queue,
    past which delayed datagrams are dropped."""
    msgs = [b"m%d" % i for i in range(1, 10)]
    results = {}

    def run(case):
        name, rule, payloads = case
        up = UdpEchoServer()
        up.reply_fn = lambda d: None
        if isinstance(rule, str):
            p = start_scenario(binary, f'(proxy.udp "127.0.0.1:0" "{up.addr_str}" [[seed 7] [rules [{rule}]]])\n')
        else:
            p = ProxyProcess([binary, "udp", "127.0.0.1:0", up.addr_str, "--dir", "c2u", "--seed", "7",
                              "--control", "127.0.0.1:0", "--quiet"] + rule)
        try:
            sent = {}
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as c:
                for m in payloads:
                    sent[m] = time.monotonic()
                    c.sendto(m, parse_host_port(p.ready_info["listen"]))
                time.sleep(0.8)
            results[name] = ([(d, a - sent[d]) for a, d, _ in up.snapshot()], p.control("status"))
            p.stop()
        finally:
            p.kill()
            up.close()

    in_parallel(run, [
        ("every", "(proxy.on c2u (proxy.every 3) (proxy.drop))", msgs),
        ("after", "(proxy.on c2u (proxy.after 5) (proxy.drop))", msgs),
        ("prob", "(proxy.on c2u (proxy.prob 0.5) (proxy.drop))", msgs),
        ("prob again", "(proxy.on c2u (proxy.prob 0.5) (proxy.drop))", msgs),
        ("all", "(proxy.on c2u (proxy.all [(proxy.every 2) (proxy.max-bytes 2)]) (proxy.drop))",
         [b"a", b"bb", b"ccc", b"dd", b"e", b"ffff"]),
        ("jitter", "(proxy.on c2u (proxy.always) (proxy.jitter 100 600))", msgs[:5]),
        ("--jitter", ["--jitter", "100-600"], msgs[:5]),
        ("--max-queue", ["--delay", "300", "--max-queue", "3"], msgs[:6]),
    ])

    def came(name):
        return [d for d, _ in results[name][0]]

    assert came("every") == [b"m1", b"m2", b"m4", b"m5", b"m7", b"m8"], came("every")
    assert came("after") == msgs[:5], came("after")
    # Seeded, so the same datagrams each time: some, not all.
    assert came("prob") == came("prob again") and 0 < len(came("prob")) < 9, (came("prob"), came("prob again"))
    assert came("all") == [b"a", b"ccc", b"e", b"ffff"], came("all")
    # Each drawn on its own, so they spread wider than a wait on Windows' timer stretches, 33 ms at most.
    slack = 0.08 if os.name == "nt" else 0.04
    for name in ("jitter", "--jitter"):
        delays = [dt for _, dt in results[name][0]]
        assert sorted(came(name)) == msgs[:5] and all(0.095 <= dt <= 0.6 + slack for dt in delays), \
            (name, [round(dt, 3) for dt in delays])
        assert max(delays) - min(delays) >= 0.06, (name, [round(dt, 3) for dt in delays])
    assert came("--max-queue") == msgs[:3] and results["--max-queue"][1]["queue_dropped"] == 3, \
        (came("--max-queue"), results["--max-queue"][1])


def test_http_routes_and_request_headers(binary):
    """Routes that only a scenario gives: by method, in either case, by header, put, delete and
    http-all; respond-with's headers; request headers set and removed; and a jitter on a route."""
    def router(method, target, headers, body):
        return b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", False

    up = RawHttpUpstream(router)
    p = start_scenario(binary, f'(proxy.http "127.0.0.1:0" "{up.addr_str}" [[rules [\n'
                       '  (proxy.on-http (proxy.put "/p") (proxy.always) (proxy.respond 201 "put"))\n'
                       '  (proxy.on-http (proxy.delete "/p") (proxy.always) (proxy.respond 202 "deleted"))\n'
                       '  (proxy.on-http (proxy.header "X-Test" "yes") (proxy.always)\n'
                       '    (proxy.respond-with 418 [["X-A" "b"]] "tea"))\n'
                       '  (proxy.on-http (proxy.http-all [(proxy.method "get") (proxy.path-prefix "/req")])\n'
                       '    (proxy.always)\n'
                       '    (proxy.chain [(proxy.set-req-header "X-Added" "1") (proxy.remove-req-header "X-Gone")]))\n'
                       '  (proxy.on-http (proxy.path "/j") (proxy.always) (proxy.jitter 100 200))]]])\n')
    try:
        addr = parse_host_port(p.ready_info["listen"])

        def ask(head):
            with socket.create_connection(addr, timeout=5.0) as c:
                c.settimeout(5.0)
                t0 = time.monotonic()
                c.sendall(head + b"Host: a\r\nContent-Length: 0\r\n\r\n")
                h, b, _ = read_http_message(c)
                return int(h.split(b" ", 2)[1]), h, b, time.monotonic() - t0

        def upstream_headers(head):
            n = len(up.seen)
            status, _, b, _ = ask(head)
            assert status == 200 and b == b"ok" and len(up.seen) == n + 1, (head, status, b)
            return {k: v for k, v in up.seen[n][2].items() if k.startswith("x-")}

        for head, want in ((b"PUT /p HTTP/1.1\r\n", (201, b"put")), (b"DELETE /p HTTP/1.1\r\n", (202, b"deleted")),
                           (b"GET /p HTTP/1.1\r\n", (200, b"ok"))):
            got = ask(head)[::2]
            assert got == want, (head, got)
        status, h, b, _ = ask(b"GET /x HTTP/1.1\r\nx-test: yes\r\n")
        assert status == 418 and b"\r\nX-A: b\r\n" in h and b == b"tea", (status, h, b)
        status = ask(b"GET /x HTTP/1.1\r\nX-Test: no\r\n")[0]
        assert status == 200, status
        # Set and removed on a GET under /req, and left alone on a POST.
        got = upstream_headers(b"GET /req/1 HTTP/1.1\r\nX-Gone: 1\r\nX-Keep: 1\r\n")
        assert got == {"x-keep": "1", "x-added": "1"}, got
        got = upstream_headers(b"POST /req/1 HTTP/1.1\r\nX-Gone: 1\r\n")
        assert got == {"x-gone": "1"}, got
        slack = 0.08 if os.name == "nt" else 0.05
        times = [ask(b"GET /j HTTP/1.1\r\n")[3] for _ in range(3)]
        assert all(0.095 <= dt <= 0.2 + slack for dt in times), [round(dt, 3) for dt in times]
        p.stop()
    finally:
        p.kill()
        up.close()


def test_http_transcript(binary):
    """--transcript writes each exchange as a line: the request as the client sent it and the response
    as the upstream or the proxy made it, before edits and faults, bodies as framed, as text where they
    are UTF-8 and in base64 where not, and cut at --transcript-body without splitting a character."""
    binbody = b"\xff\x00" + bytes(range(256))
    text = "héllo wörld".encode()

    def router(method, target, headers, body):
        answer = {"/bin": binbody, "/text": text}.get(target, body)
        return b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(answer) + answer, False

    def exchange(p, requests):
        got = []
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            for r in requests:
                c.sendall(r)
                got.append(read_http_message(c)[:2])
        return got

    def records(path):
        with open(path, encoding="utf-8") as f:
            return [json.loads(line) for line in f]

    up = RawHttpUpstream(router)
    try:
        with tempfile.TemporaryDirectory() as td:
            ta, tb, tc, td_ = (os.path.join(td, n) for n in ("a", "b", "c", "d"))
            # A response edit, and whole bodies: a chunked request, binary and text.
            chunked = b"4\r\nbody\r\n0\r\n\r\n"
            echo_head = b"POST /echo HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"
            p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet",
                              "--set-header", "X-Fault:yes", "--transcript", ta])
            try:
                got = exchange(p, [echo_head + chunked, b"GET /bin HTTP/1.1\r\nHost: a\r\n\r\n",
                                   b"GET /text HTTP/1.1\r\nHost: a\r\n\r\n"])
                assert all(b"\r\nX-Fault: yes\r\n" in h for h, _ in got) and got[1][1] == binbody, got
                p.stop()
            finally:
                p.kill()
            rs = records(ta)
            assert [(r["conn"], r["req"], r["action"], r["outcome"]) for r in rs] == \
                [(1, n, "set-header", "ok") for n in (1, 2, 3)], rs
            assert all(r["t_ms"] >= r["elapsed_ms"] >= 0 for r in rs), rs
            echo, binr, textr = rs
            assert echo["request"] == {"head": echo_head.decode(), "body": chunked.decode(),
                                       "body_bytes": len(chunked)}, echo
            assert echo["response"] == {"head": "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(chunked),
                                        "body": chunked.decode(), "body_bytes": len(chunked)}, echo
            assert base64.b64decode(binr["response"]["body_base64"]) == binbody and "body" not in binr["response"] \
                and binr["response"]["body_bytes"] == len(binbody) and "body_truncated" not in binr["response"], binr
            assert textr["response"]["body"] == text.decode(), textr

            # A scenario's request edit and own response, run with a limit that cuts the 'ö' of the text.
            scenario = os.path.join(td, "s.shen")
            with open(scenario, "w") as f:
                f.write(f'(proxy.http "127.0.0.1:0" "{up.addr_str}" [[rules [\n'
                        '  (proxy.on-http (proxy.path "/fake") (proxy.always) (proxy.respond 503 "down"))\n'
                        '  (proxy.on-http (proxy.path-prefix "/") (proxy.always)\n'
                        '    (proxy.set-req-header "X-Added" "1"))]]])\n')
            p = ProxyProcess([binary, "run", scenario, "--control", "127.0.0.1:0", "--quiet", "--transcript", tb,
                              "--transcript-body", "9"])
            try:
                got = exchange(p, [b"GET /text HTTP/1.1\r\nHost: b\r\n\r\n",
                                   b"POST /fake HTTP/1.1\r\nHost: b\r\nContent-Length: 3\r\n\r\nabc"])
                assert [b for _, b in got] == [text, b"down"] and up.seen[-1][2].get("x-added") == "1", \
                    (got, up.seen[-1])
                p.stop()
            finally:
                p.kill()
            textr, fake = records(tb)
            assert textr["request"]["head"] == "GET /text HTTP/1.1\r\nHost: b\r\n\r\n", textr
            assert (textr["response"]["body"], textr["response"]["body_bytes"], textr["response"]["body_truncated"]) \
                == ("héllo w", len(text), True), textr
            assert fake["action"] == "respond" and fake["request"]["body"] == "abc", fake
            assert fake["response"]["head"].startswith("HTTP/1.1 503 ") and fake["response"]["body"] == "down" \
                and fake["response"]["synthetic"] is True, fake

            # A cap: the client gets 60 bytes, and the transcript what the proxy read of the upstream's.
            p = ProxyProcess([binary, "http", "127.0.0.1:0", up.addr_str, "--control", "127.0.0.1:0", "--quiet",
                              "--dir", "u2c", "--close-after", "60", "--transcript", tc])
            try:
                with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                    c.settimeout(5.0)
                    c.sendall(b"GET /bin HTTP/1.1\r\nHost: c\r\n\r\n")
                    got, _ = read_until_end(c)
                assert len(got) == 60, got
                p.stop()
            finally:
                p.kill()
            [cut] = records(tc)
            body = base64.b64decode(cut["response"]["body_base64"])
            # A response read to its end is whole, though the cap kept part of it from the client.
            assert cut["outcome"] == "closed" and 20 <= len(body) == cut["response"]["body_bytes"] \
                and binbody.startswith(body) \
                and cut["response"].get("incomplete") is (True if len(body) < len(binbody) else None), cut

            # Only an HTTP proxy writes one.
            res = run_scenario(binary, '(proxy.tcp "127.0.0.1:0" "127.0.0.1:9" [])', "--transcript", td_)
            assert res.returncode != 0 and "tcp takes no option transcript" in res.stderr and not os.path.exists(td_), \
                (res.returncode, res.stderr)
    finally:
        up.close()


def test_http_replay(binary):
    """replay answers each request with the next response a transcript holds for its method and target,
    as the upstream sent it, then the last of them again, or a 404; it leaves out the proxy's own
    responses and those cut short, and a response that ended its connection ends it again."""
    binbody = b"\xff\x00" + bytes(range(256))
    chunked = b"3\r\nabc\r\n0\r\nX-T: 1\r\n\r\n"
    count = [0]

    def router(method, target, headers, body):
        if target == "/count":
            count[0] += 1
            answer = b"n=%d" % count[0]
        elif target == "/chunk":
            return b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + chunked, False
        elif target == "/close":
            return b"HTTP/1.1 200 OK\r\n\r\nuntil the end", True
        elif target == "/connclose":
            return b"HTTP/1.1 201 Created\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok", True
        elif target == "/slow":
            return [b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n" + b"x" * 10, b"x" * 90], False
        else:
            answer = {"/bin": binbody}.get(target, body)
        return b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(answer) + answer, False

    def get(target):
        return b"GET %s HTTP/1.1\r\nHost: r\r\n\r\n" % target

    def exchange(p, requests):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            got = []
            for r in requests:
                c.sendall(r)
                got.append(read_http_message(c)[:2])
            return got

    def ended(p, request):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(request)
            return read_until_end(c)

    up = RawHttpUpstream(router)
    try:
        with tempfile.TemporaryDirectory() as td:
            t = os.path.join(td, "t")
            scenario = os.path.join(td, "s.shen")
            with open(scenario, "w") as f:
                f.write(f'(proxy.http "127.0.0.1:0" "{up.addr_str}" [[rules [\n'
                        '  (proxy.on-http (proxy.path "/fake") (proxy.always) (proxy.respond 503 "down"))\n'
                        '  (proxy.on-http (proxy.path "/slow") (proxy.always) (proxy.close-after 45))]]])\n')
            p = ProxyProcess([binary, "run", scenario, "--control", "127.0.0.1:0", "--quiet", "--transcript", t])
            try:
                recorded = exchange(p, [get(b"/count"), get(b"/count"), get(b"/count"), get(b"/chunk"),
                                        get(b"/bin"),
                                        b"POST /post HTTP/1.1\r\nHost: r\r\nContent-Length: 5\r\n\r\nhello",
                                        get(b"/fake")])
                assert [b for _, b in recorded] == [b"n=1", b"n=2", b"n=3", chunked, binbody, b"hello", b"down"], \
                    recorded
                assert ended(p, get(b"/close")) == (b"HTTP/1.1 200 OK\r\n\r\nuntil the end", False)
                assert ended(p, get(b"/connclose"))[0].endswith(b"\r\n\r\nok")
                assert len(ended(p, get(b"/slow"))[0]) == 45
                p.stop()
            finally:
                p.kill()

            # The upstream is gone: what it said comes from the transcript.
            q = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0"])
            try:
                info = q.ready_info
                assert (info["protocol"], info["transcript"], info["responses"], info["skipped"],
                        info["skipped_reasons"]) == ("replay", t, 8, 2, {"synthetic": 1, "incomplete": 1}) \
                    and "upstream" not in info, info
                got = exchange(q, [get(b"/count")] * 4 + [
                    get(b"/chunk"), get(b"/bin"),
                    b"POST /post HTTP/1.1\r\nHost: r\r\nContent-Length: 3\r\n\r\nxyz",
                    get(b"/missing"), get(b"/fake"), get(b"/slow"), get(b"/count")])
                assert got[:7] == recorded[:3] + [recorded[2]] + recorded[3:6], got
                assert [h.split(b"\r\n")[0] for h, _ in got[7:10]] == [b"HTTP/1.1 404 Not Found"] * 3 \
                    and got[7][1] == b"no recording for GET /missing\n" and got[10][1] == b"n=3", got
                assert ended(q, get(b"/close")) == (b"HTTP/1.1 200 OK\r\n\r\nuntil the end", False)
                assert ended(q, get(b"/connclose")) == \
                    (b"HTTP/1.1 201 Created\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok", False)
                status = q.control("status")
                assert (status["requests"], status["responses"], status["completed"]) == (13, 8, 3), status
                q.stop()
            finally:
                q.kill()
            sources = [(e["target"], e["action"], e["source"]) for e in events(q, "http_request")]
            assert sources[6:10] == [("/post", "pass", "recording"), ("/missing", "pass", "none"),
                                     ("/fake", "pass", "none"), ("/slow", "pass", "none")], sources

            # Records come as exchanges end, so a key's responses go out in the order of their requests;
            # bodies in base64 are decoded.
            hand = os.path.join(td, "hand")
            with open(hand, "w", newline="\n") as f:
                for req, field in ((2, '"body":"second"'), (1, '"body_base64":"Zmlyc3Q="')):
                    f.write('{"req":%d,"request":{"head":"GET /o HTTP/1.1\\r\\n\\r\\n"},"response":{"head":'
                            '"HTTP/1.1 200 OK\\r\\nContent-Length: %d\\r\\n\\r\\n",%s}}\n\n'
                            % (req, 6 if req == 2 else 5, field))
                f.write("\r\n")
            q = ProxyProcess([binary, "replay", "127.0.0.1:0", hand, "--control", "127.0.0.1:0", "--quiet"])
            try:
                assert [b for _, b in exchange(q, [get(b"/o")] * 3)] == [b"first", b"second", b"second"]
                q.stop()
            finally:
                q.kill()

            # Each exchange left out is counted under why: no response, one cut at the body limit, a 101.
            kinds = os.path.join(td, "kinds")
            with open(kinds, "w", newline="\n") as f:
                f.write('{"req":1,"request":{"head":"GET /n HTTP/1.1\\r\\n\\r\\n"}}\n'
                        '{"req":2,"request":{"head":"GET /t HTTP/1.1\\r\\n\\r\\n"},"response":{"head":'
                        '"HTTP/1.1 200 OK\\r\\nContent-Length: 9\\r\\n\\r\\n","body":"abc","body_bytes":9,'
                        '"body_truncated":true}}\n'
                        '{"req":3,"request":{"head":"GET /u HTTP/1.1\\r\\n\\r\\n"},"response":{"head":'
                        '"HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: x\\r\\nConnection: Upgrade\\r\\n\\r\\n",'
                        '"body":""}}\n'
                        '{"req":4,"request":{"head":"GET /o HTTP/1.1\\r\\n\\r\\n"},"response":{"head":'
                        '"HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\n\\r\\n","body":"ok"}}\n')
            q = ProxyProcess([binary, "replay", "127.0.0.1:0", kinds, "--control", "127.0.0.1:0", "--quiet"])
            try:
                info = q.ready_info
                assert (info["responses"], info["skipped"], info["skipped_reasons"]) == \
                    (1, 3, {"no_response": 1, "body_truncated": 1, "upgrade": 1}), info
                assert q.control("status")["skipped_reasons"] == info["skipped_reasons"]
                q.stop()
            finally:
                q.kill()

            # A transcript that cannot be read stops replay before it listens, naming the line.
            with open(os.path.join(td, "bad"), "w", newline="\n") as f:
                f.write(open(hand, newline="").read() + '{"req":3,\n')
            for args, message in (([os.path.join(td, "none")], "cannot read " + os.path.join(td, "none")),
                                  ([os.path.join(td, "bad")], "transcript line 6: json: byte 9: unexpected end"),
                                  ([], "replay needs LISTEN and TRANSCRIPT")):
                res = subprocess.run([binary, "replay", "127.0.0.1:0"] + args, capture_output=True, text=True,
                                     timeout=10)
                assert res.returncode != 0 and message in res.stderr and res.stdout == "", (args, res.stderr)
    finally:
        up.close()


def write_transcript(path, exchanges):
    """A transcript of (method, target, response head, response body) exchanges, in order."""
    with open(path, "w", newline="\n") as f:
        for n, (method, target, head, body) in enumerate(exchanges, 1):
            f.write(json.dumps({"conn": 1, "req": n, "request": {"head": f"{method} {target} HTTP/1.1\r\nHost: r\r\n\r\n",
                                                                "body": "", "body_bytes": 0},
                                "response": {"head": head, "body": body, "body_bytes": len(body)}}) + "\n")


def test_replay_rules(binary):
    """A replay takes an HTTP proxy's rules: their edits and faults act on the response it sends, recorded or
    not, and their own response answers in its place, leaving the recordings as they are."""
    def ok(body):
        return "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(body)

    def get(p, target, conn=None):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET %s HTTP/1.1\r\nHost: r\r\n\r\n" % target)
            return read_until_end(c)[0] if target == b"/cap" else read_http_message(c)[:2]

    with tempfile.TemporaryDirectory() as td:
        t = os.path.join(td, "t")
        write_transcript(t, [("GET", "/a", ok("one"), "one"), ("GET", "/a", ok("two"), "two"),
                             ("GET", "/cap", ok("x" * 100), "x" * 100)])
        scenario = (f'(proxy.replay "127.0.0.1:0" "{t}" [[rules [\n'
                    '  (proxy.on-http (proxy.get "/a") (proxy.nth 2) (proxy.respond 503 "busy"))\n'
                    '  (proxy.on-http (proxy.get "/a") (proxy.always) (proxy.set-header "X-Replayed" "yes"))\n'
                    '  (proxy.on-http (proxy.get "/cap") (proxy.always) (proxy.close-after 45))\n'
                    '  (proxy.on-http (proxy.get "/none") (proxy.always) (proxy.set-status 410 "Gone"))]]])\n')
        p = start_scenario(binary, scenario)
        try:
            got = [get(p, b"/a") for _ in range(4)]
            assert [b for _, b in got] == [b"one", b"busy", b"two", b"two"], got
            assert [b"X-Replayed: yes" in h for h, _ in got] == [True, False, True, True] \
                and got[1][0].startswith(b"HTTP/1.1 503 "), got
            assert get(p, b"/cap") == (ok("x" * 100).encode() + b"x" * 5)
            head, body = get(p, b"/none")
            assert head.startswith(b"HTTP/1.1 410 Gone\r\n") and body == b"no recording for GET /none\n", (head, body)
            p.stop()
        finally:
            p.kill()

        # The same through flags: the route's responses wait, the others do not.
        p = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0", "--path", "/a",
                          "--delay", "300", "--set-header", "X-Fault:delayed"])
        try:
            t0 = time.monotonic()
            head, body = get(p, b"/a")
            waited = time.monotonic() - t0
            assert body == b"one" and b"X-Fault: delayed" in head and waited >= 0.28, (head, body, waited)
            t0 = time.monotonic()
            assert get(p, b"/none")[1] == b"no recording for GET /none\n" and time.monotonic() - t0 < 0.25
            p.stop()
        finally:
            p.kill()
        assert [(e["target"], e["action"], e["source"]) for e in events(p, "http_request")] == \
            [("/a", "set-header+delay", "recording"), ("/none", "pass", "none")], p.lines
        res = run_scenario(binary, f'(proxy.replay "127.0.0.1:0" "{t}" [[max-buffer 1024]])')
        assert res.returncode != 0 and "replay takes no option max-buffer" in res.stderr, res.stderr


def test_replay_upstream(binary):
    """With an upstream, a replay sends it the requests it has no recording for, under the rules, and its
    transcript records them as the upstream answered, so that it and the transcript replayed make one."""
    def router(method, target, headers, body):
        answer = b"live " + target.encode() + b" " + body + b" " + headers.get("x-via", "").encode()
        return b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(answer) + answer, False

    def exchange(p, requests):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            got = []
            for r in requests:
                c.sendall(r)
                got.append(read_http_message(c)[1])
            return got

    requests = [b"GET /a HTTP/1.1\r\nHost: r\r\n\r\n", b"GET /b HTTP/1.1\r\nHost: r\r\n\r\n",
                b"POST /c HTTP/1.1\r\nHost: r\r\nContent-Length: 3\r\n\r\nxyz", b"GET /a HTTP/1.1\r\nHost: r\r\n\r\n"]
    up = RawHttpUpstream(router)
    try:
        with tempfile.TemporaryDirectory() as td:
            t, t2, merged = (os.path.join(td, n) for n in ("t", "t2", "merged"))
            write_transcript(t, [("GET", "/a", "HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\n", "recorded")])
            scenario = os.path.join(td, "s.shen")
            with open(scenario, "w") as f:
                f.write(f'(proxy.replay "127.0.0.1:0" "{t}" [[upstream "{up.addr_str}"] [rules [\n'
                        '  (proxy.on-http (proxy.any-http) (proxy.always) (proxy.set-req-header "X-Via" "replay"))]]])\n')
            p = ProxyProcess([binary, "run", scenario, "--control", "127.0.0.1:0", "--transcript", t2])
            try:
                info = p.ready_info
                assert (info["transcript"], info["upstream"], info["responses"]) == (t, up.addr_str, 1), info
                assert exchange(p, requests) == [b"recorded", b"live /b  replay", b"live /c xyz replay", b"recorded"]
                assert [s[1] for s in up.seen] == ["/b", "/c"], up.seen
                assert p.control("status")["upstream"] == up.addr_str
                p.stop()
            finally:
                p.kill()
            assert [e["source"] for e in events(p, "http_request")] == ["recording", "upstream", "upstream", "recording"]
            with open(t2, encoding="utf-8") as f:
                rs = [json.loads(line) for line in f]
            assert [(r["req"], r["response"].get("synthetic")) for r in rs] == [(1, True), (2, None), (3, None), (4, True)], rs

            # The two transcripts together answer all four with no upstream; the replayed lines are left out.
            with open(merged, "w", newline="\n") as f:
                f.write(open(t, newline="").read() + open(t2, newline="").read())
            q = ProxyProcess([binary, "replay", "127.0.0.1:0", merged, "--control", "127.0.0.1:0", "--quiet"])
            try:
                assert (q.ready_info["responses"], q.ready_info["skipped"]) == (3, 2) and "upstream" not in q.ready_info, \
                    q.ready_info
                assert exchange(q, requests) == [b"recorded", b"live /b  replay", b"live /c xyz replay", b"recorded"]
                q.stop()
            finally:
                q.kill()

            res = subprocess.run([binary, "replay", "127.0.0.1:0", t, "--transcript", t], capture_output=True, text=True,
                                 timeout=10)
            assert res.returncode != 0 and "would write over the transcript replay reads" in res.stderr \
                and open(t).read().count("\n") == 1, res.stderr
    finally:
        up.close()


def test_replay_match_body(binary):
    """With --match-body a replay keys a request by its body's data too, however it was chunked, read before
    its plan as far as a byte past the longest recorded, with --max-head bytes more for chunked framing; a
    longer body is a miss, drained or sent on whole to an upstream."""
    def post(body, chunked=False, expect=False, sizes=None, ext=b"", trailer=b""):
        framed = body
        if chunked:
            parts, at = [], 0
            for n in sizes or [len(body)]:
                parts.append(b"%x%s\r\n%s\r\n" % (n, ext, body[at:at + n]))
                at += n
            framed = b"".join(parts) + b"0\r\n" + trailer + b"\r\n"
        head = b"POST /rpc HTTP/1.1\r\nHost: r\r\n" + (b"Transfer-Encoding: chunked\r\n" if chunked
                                                       else b"Content-Length: %d\r\n" % len(body))
        return head + (b"Expect: 100-continue\r\n" if expect else b"") + b"\r\n", framed

    def line(n, request, resp_body, truncated=False):
        head, framed = request
        req = {"head": head.decode(), "body": framed[:5 if truncated else None].decode(), "body_bytes": len(framed)}
        if truncated:
            req["body_truncated"] = True
        return json.dumps({"conn": 1, "req": n, "request": req,
                           "response": {"head": "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(resp_body),
                                        "body": resp_body, "body_bytes": len(resp_body)}}) + "\n"

    def exchange(p, requests):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            got = []
            for head, framed in requests:
                c.sendall(head + framed)
                got.append(read_http_message(c, "HEAD" if head.startswith(b"HEAD") else "GET")[1])
            return got

    a, b, d = b'{"m":"a"}', b'{"m":"b"}', b'{"m":"d"}'
    get_x = (b"GET /x HTTP/1.1\r\nHost: r\r\n\r\n", b"")
    with tempfile.TemporaryDirectory() as td:
        t = os.path.join(td, "t")
        with open(t, "w", newline="\n") as f:
            f.write(line(1, post(a), "A1") + line(2, post(b), "B") + line(3, post(a), "A2") + line(4, get_x, "X")
                    + line(5, post(b'{"m":"c"}'), "C", truncated=True) + line(6, post(d, chunked=True), "CH"))

        p = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0", "--quiet", "--match-body"])
        try:
            assert (p.ready_info["responses"], p.ready_info["skipped"], p.ready_info["skipped_reasons"]) == \
                (5, 1, {"request_body": 1}), p.ready_info
            miss = b"no recording for POST /rpc with that body\n"
            got = exchange(p, [post(b), post(a), post(a, chunked=True, sizes=[1] * 9), post(a), get_x,
                               post(b'{"m":"zz"}'), post(b"y" * 1000),
                               post(d, chunked=True, sizes=[3, 6], ext=b";x=1", trailer=b"T: 1\r\n"), post(d),
                               post(b'{"m":"c"}'), get_x])
            assert got == [b"B", b"A1", b"A2", b"A2", b"X", miss, miss, b"CH", b"CH", miss, b"X"], got
            # A client that waits for a 100 before its body gets one, then its answer.
            with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                c.settimeout(5.0)
                head, framed = post(b, expect=True)
                c.sendall(head)
                assert c.recv(25) == b"HTTP/1.1 100 Continue\r\n\r\n"
                c.sendall(framed)
                assert read_http_message(c)[1] == b"B"
            p.stop()
        finally:
            p.kill()

        # Chunked framing past --max-head is a miss, and the body is drained.
        p = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0", "--quiet", "--match-body",
                          "--max-head", "1024"])
        try:
            got = exchange(p, [post(a, chunked=True, sizes=[1] * 9, ext=b";" + b"e" * 200), get_x])
            assert got == [b"no recording for POST /rpc with that body\n", b"X"], got
            p.stop()
        finally:
            p.kill()

        # Without --match-body, the body plays no part.
        p = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0", "--quiet"])
        try:
            assert (p.ready_info["responses"], p.ready_info["skipped"], p.ready_info["skipped_reasons"]) == \
                (6, 0, {}), p.ready_info
            assert exchange(p, [post(b), post(b)]) == [b"A1", b"B"]
            p.stop()
        finally:
            p.kill()

        # A miss goes to the upstream whole, what was read before the plan and the rest, and the transcript
        # has all of it.
        def router(method, target, headers, body):
            lead = b"HTTP/1.1 100 Continue\r\n\r\n" if headers.get("expect") == "100-continue" else b""
            return lead + b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%d" % (len(str(len(body))), len(body)), False

        up = RawHttpUpstream(router)
        t2 = os.path.join(td, "t2")
        try:
            p = ProxyProcess([binary, "replay", "127.0.0.1:0", t, "--control", "127.0.0.1:0", "--quiet", "--match-body",
                              "--max-head", "1024", "--upstream", up.addr_str, "--transcript", t2])
            try:
                long_chunked = post(b"z" * 2000, chunked=True)
                got = exchange(p, [post(b"y" * 1000), long_chunked, post(a), post(b'{"m":"q"}')])
                assert got == [b"1000", str(len(long_chunked[1])).encode(), b"A1", b"9"], got
                assert [s[3] for s in up.seen] == [b"y" * 1000, long_chunked[1], b'{"m":"q"}'], \
                    [len(s[3]) for s in up.seen]
                # A client that waited for the proxy's 100 gets no second one from the upstream, which is not
                # asked for it.
                with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
                    c.settimeout(5.0)
                    head, framed = post(b"w" * 30, expect=True)
                    c.sendall(head)
                    assert c.recv(25) == b"HTTP/1.1 100 Continue\r\n\r\n"
                    c.sendall(framed)
                    rest = read_http_message(c)
                    assert rest[0].startswith(b"HTTP/1.1 200 OK\r\n") and rest[1] == b"30", rest
                assert "expect" not in up.seen[-1][2] and up.seen[-1][3] == b"w" * 30, up.seen[-1]
                # An expectation the replay did not answer goes on.
                head, framed = post(b"v" * 31)
                got = exchange(p, [(head.replace(b"\r\n\r\n", b"\r\nExpect: x-y\r\n\r\n"), framed)])
                assert got == [b"31"] and up.seen[-1][2].get("expect") == "x-y", (got, up.seen[-1])
                p.stop()
            finally:
                p.kill()
        finally:
            up.close()
        with open(t2, encoding="utf-8") as f:
            rs = [json.loads(l) for l in f]
        assert [r["request"]["body_bytes"] for r in rs] == [1000, len(long_chunked[1]), 9, 9, 30, 31] \
            and rs[1]["request"]["body"] == long_chunked[1].decode(), rs


def test_replay_rewind(binary):
    """The control port's rewind sends each key's responses from the first again, plain or over HTTP, and logs
    it; the rules keep their counts, and a proxy that is not a replay refuses it."""
    def ok(body):
        return "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(body)

    def get(p, target):
        with socket.create_connection(parse_host_port(p.ready_info["listen"]), timeout=5.0) as c:
            c.settimeout(5.0)
            c.sendall(b"GET %s HTTP/1.1\r\nHost: r\r\n\r\n" % target)
            return read_http_message(c)[1]

    with tempfile.TemporaryDirectory() as td:
        t = os.path.join(td, "t")
        write_transcript(t, [("GET", "/a", ok("a1"), "a1"), ("GET", "/a", ok("a2"), "a2"),
                             ("GET", "/b", ok("b1"), "b1")])
        scenario = os.path.join(td, "scenario.shen")
        with open(scenario, "w") as f:
            f.write(f'(proxy.replay "127.0.0.1:0" "{t}" [[rules [\n'
                    '  (proxy.on-http (proxy.get "/a") (proxy.nth 3) (proxy.respond 503 "busy"))]]])\n')
        p = ProxyProcess([binary, "run", scenario, "--control", "127.0.0.1:0"])
        try:
            assert [get(p, x) for x in [b"/a", b"/a", b"/a", b"/b", b"/a"]] == [b"a1", b"a2", b"busy", b"b1", b"a2"]
            assert p.control("rewind") == {"rewound": True}
            assert [get(p, x) for x in [b"/a", b"/b", b"/a", b"/a"]] == [b"a1", b"b1", b"a2", b"a2"]
            assert p.control("POST /rewind", http=True) == ("HTTP/1.1 200 OK", {"rewound": True})
            assert get(p, b"/a") == b"a1"
            assert len(events(p, "rewind")) == 2, p.lines
            p.stop()
        finally:
            p.kill()

    for args in (["http", "127.0.0.1:0", "127.0.0.1:9"], ["udp", "127.0.0.1:0", "127.0.0.1:9"]):
        p = ProxyProcess([binary] + args + ["--control", "127.0.0.1:0", "--quiet"])
        try:
            assert p.control("rewind") == {"error": "only a replay rewinds"}, args
            if args[0] == "http":
                assert p.control("POST /rewind", http=True) == \
                    ("HTTP/1.1 400 Bad Request", {"error": "only a replay rewinds"})
            p.stop()
        finally:
            p.kill()


if __name__ == "__main__":
    main()
