#!/usr/bin/env python3
"""tools/http-echo.shen as docs/http.md runs it: one connection, a health check and an echoed body.
A static build, which cannot load the socket library, skips it."""
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
STATIC = b"this static build cannot load libraries"


def exchange(executable, directory, request):
    """Serves one connection with the page's one-request.shen on a free port, sends it Request, and gives
    the response, or None where the build is static."""
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    program = directory / "one-request.shen"
    program.write_text(f'''(let Listener (socket.listen "127.0.0.1" {port})
     Peer (socket.closing-on-error Listener (freeze (socket.accept Listener)))
     _ (socket.close Listener)
  (http-echo.serve (io.socket Peer "HTTP peer") [[body-limit 65536]]))
''')
    command = [str(executable), "eval", "-m", "tools/http-echo.shenmod", "-l", str(program)]
    process = subprocess.Popen(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        ready = time.monotonic() + 10
        while True:
            try:
                peer = socket.create_connection(("127.0.0.1", port), timeout=2)
                break
            except OSError:
                if process.poll() is not None:
                    output, errors = process.communicate()
                    if STATIC in output + errors:
                        return None
                    raise AssertionError((output + errors).decode(errors="replace")[-2000:])
                if time.monotonic() >= ready:
                    raise AssertionError("http-echo did not start listening")
                time.sleep(0.02)
        with peer:
            peer.settimeout(5)
            peer.sendall(request)
            response = b""
            while chunk := peer.recv(4096):
                response += chunk
        output, errors = process.communicate(timeout=10)
        assert process.returncode == 0, (output + errors).decode(errors="replace")[-2000:]
        return response
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)


def main():
    executable = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/shen-jit").resolve()
    with tempfile.TemporaryDirectory() as name:
        directory = Path(name)
        health = exchange(executable, directory,
                          b"GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        if health is None:
            print("http-echo: skipped (a static build cannot load libraries)")
            return
        assert health.startswith(b"HTTP/1.1 200 ") and health.endswith(b"\r\n\r\nok"), health
        echo = exchange(executable, directory,
                        b"POST /anything HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n"
                        b"Connection: close\r\n\r\nhello")
        assert echo.startswith(b"HTTP/1.1 200 ") and echo.endswith(b"\r\n\r\nhello"), echo
    print("2 passed, 0 failed (http-echo)")


if __name__ == "__main__":
    main()
