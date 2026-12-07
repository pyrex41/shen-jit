# Programmable fault-injection proxy

A single-binary local fault-injection proxy built over Shen/JIT's public socket, clock, JSON, and file I/O libraries (`socket`, `clock`, `bytes`, `buffer`, `json`, `io/file` and `http`, for its header syntax) with no C adapter. Covers **UDP** datagrams, **TCP** byte streams, and **HTTP/1.1** pass-through traffic.

## Building

From the repository root (requires a shared-capable Shen/JIT build):

```sh
make fault-proxy
```

Or directly:

```sh
build/shen-jit build example-apps/fault-proxy/fault-proxy.shenmod -o build/fault-proxy
```

## Quick CLI usage

UDP proxy:

```sh
build/fault-proxy udp 127.0.0.1:8080 127.0.0.1:9000 \
  --dir c2u --drop 0.1 --delay 40 --seed 1 --control 127.0.0.1:0
```

TCP proxy:

```sh
build/fault-proxy tcp 127.0.0.1:8080 127.0.0.1:9000 \
  --dir u2c --trickle 4:10 --reset-after 64 --control 127.0.0.1:0
```

HTTP/1.1 pass-through proxy:

```sh
build/fault-proxy http 127.0.0.1:8080 127.0.0.1:9000 \
  --method POST --path /pay --delay 100 --set-header X-Fault:delayed --control 127.0.0.1:0
```

Bind port `0` selects an ephemeral port and prints a JSON startup line to stdout immediately:

```json
{"event":"listening","protocol":"http","listen":"127.0.0.1:54321","upstream":"127.0.0.1:9000","control":"127.0.0.1:54322"}
```

CLI flags for `udp`:

| Flag | Meaning |
| --- | --- |
| `--dir c2u\|u2c\|both` | Direction faults apply to (default `both`) |
| `--drop P` | Drop probability in `0..1` using the seeded PRNG |
| `--delay MS` | Fixed delay in milliseconds |
| `--jitter MIN-MAX` | Uniform random delay in `MIN..MAX` ms |
| `--duplicate N` | Send `N` copies of each packet |
| `--duplicate-gap MS` | Milliseconds between duplicate copies (default `0`) |
| `--reorder` | Swap adjacent packets in a direction |
| `--reorder-hold MS` | Max hold time for a trailing reordered packet (default `200`) |
| `--corrupt AT:BYTE` | Overwrite byte at offset `AT` with `BYTE` (`0..255`); repeatable |
| `--truncate N` | Truncate payloads to at most `N` bytes |
| `--seed N` | Deterministic xorshift32 PRNG seed (default `1`) |
| `--max-sessions N` | Max active client sessions before LRU eviction (default `256`) |
| `--idle-ms N` | Evict idle client sessions after `N` ms (default `30000`) |
| `--max-queue N` | Max pending delayed packets (default `4096`) |

CLI flags for `tcp`:

| Flag | Meaning |
| --- | --- |
| `--dir c2u\|u2c\|both` | Direction faults apply to (default `both`) |
| `--delay MS` | Initial delay before forwarding in milliseconds |
| `--jitter MIN-MAX` | Uniform random initial delay in `MIN..MAX` ms |
| `--trickle BYTES:MS` | Forward at most `BYTES` every `MS` milliseconds (`TCP_NODELAY` enabled) |
| `--close-after N` | Half-close (`FIN`) after forwarding `N` bytes |
| `--reset-after N` | Abort with TCP `RST` (`SO_LINGER` 0) after forwarding `N` bytes |
| `--corrupt AT:BYTE` | Overwrite stream byte at cumulative offset `AT` with `BYTE`; repeatable |
| `--seed N` | Deterministic xorshift32 PRNG seed (default `1`) |
| `--max-connections N` | Max concurrent TCP connections (default `64`) |
| `--max-buffer N` | Max buffered bytes per direction before backpressure (default `262144`) |
| `--shutdown-grace MS` | Graceful drain window on stop (default `1000`) |

CLI flags for `http`:

| Flag | Meaning |
| --- | --- |
| `--method METHOD` | Match HTTP method (e.g. `GET`, `POST`) |
| `--path PATH` | Match exact request path (without query string) |
| `--path-prefix PREFIX` | Match request path prefix |
| `--respond CODE:BODY` | Reply directly with synthetic HTTP status and body (skips upstream) |
| `--set-status CODE` | Rewrite upstream response status code |
| `--set-header NAME:VAL` | Add or replace a response header; repeatable |
| `--remove-header NAME` | Remove a response header; repeatable |
| `--delay MS`, `--jitter MIN-MAX` | Delay response forwarding in milliseconds |
| `--trickle BYTES:MS` | Trickle response bytes (`TCP_NODELAY` enabled) |
| `--close-after N`, `--reset-after N` | Half-close (`FIN`) or abort (`RST`) after `N` response bytes |
| `--corrupt AT:BYTE` | Overwrite response byte at offset `AT` with `BYTE`; repeatable |
| `--seed N` | Deterministic xorshift32 PRNG seed (default `1`) |
| `--max-connections N`, `--max-head N` | Max concurrent connections (default `64`) and head bytes (default `65536`) |
| `--shutdown-grace MS` | Graceful drain window on stop (default `1000`) |

Common flags (`udp`, `tcp`, `http`, and `run`):

| Flag | Meaning |
| --- | --- |
| `--control HOST:PORT` | TCP control endpoint (`status` / `stop` or HTTP `GET /status`, `POST /stop`) |
| `--log FILE` | Write per-event NDJSON to `FILE` instead of stdout |
| `--quiet` | Suppress per-event NDJSON output (startup line still prints on stdout) |

IPv6 addresses use bracket notation: `[::1]:8080`.

## Scenario files

For stateful multi-rule scenarios, pass a plain Shen file with `run` (see `example-udp.shen`, `example-tcp.shen`, and `example-http.shen`):

```shen
(proxy.http "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 1]
   [max-connections 32]
   [rules
     [(proxy.on-http (proxy.post "/pay") (proxy.nth-in [1 2]) (proxy.reset-after 24))
      (proxy.on-http (proxy.post "/pay") (proxy.nth 3)
        (proxy.chain [(proxy.delay 60) (proxy.set-header "X-Fault" "delayed")]))
      (proxy.on-http (proxy.get "/flaky") (proxy.nth 1) (proxy.respond 503 "overloaded"))
      (proxy.on-http (proxy.any-http) (proxy.always) (proxy.pass))]]])
```

```sh
build/fault-proxy run example-apps/fault-proxy/example-http.shen \
  --listen 127.0.0.1:0 --upstream 127.0.0.1:9000 --control 127.0.0.1:0
```

Available matchers:
- General: `(proxy.always)`, `(proxy.nth N)`, `(proxy.nth-in [N ...])`, `(proxy.every N)`, `(proxy.after N)`, `(proxy.prob P)`, `(proxy.min-bytes N)`, `(proxy.max-bytes N)`, `(proxy.prefix Str)`, `(proxy.all [...])`, `(proxy.pred Fn)`.
- HTTP routes (with per-route hit counters): `(proxy.any-http)`, `(proxy.method M)`, `(proxy.path P)`, `(proxy.path-prefix P)`, `(proxy.header Name Val)`, `(proxy.get P)`, `(proxy.post P)`, `(proxy.put P)`, `(proxy.delete P)`, `(proxy.http-all [...])`.

Available actions:
- Shared: `(proxy.pass)`, `(proxy.drop)`, `(proxy.delay Ms)`, `(proxy.jitter Min Max)`, `(proxy.corrupt-byte At Byte)`, `(proxy.truncate N)`, `(proxy.chain [...])`.
- UDP: `(proxy.duplicate Count GapMs)`, `(proxy.reorder)`.
- TCP & HTTP: `(proxy.trickle ChunkBytes IntervalMs)`, `(proxy.close-after N)`, `(proxy.reset-after N)`.
- HTTP only: `(proxy.respond Status Body)`, `(proxy.respond-with Status Headers Body)`, `(proxy.set-status Status Reason)`, `(proxy.set-header Name Val)`, `(proxy.remove-header Name)`, `(proxy.set-req-header Name Val)`, `(proxy.remove-req-header Name)`.

`(proxy.pred Fn)` holds when `(Fn Dir Seq Client Payload)` is true: `Dir` is `client->upstream` or `upstream->client`, `Seq` the count `proxy.nth` would see, and `Client` and `Payload` the client's address and the datagram for UDP, the request's path and no bytes for HTTP, and `""` and no bytes for TCP. A predicate that raises is logged as a `rule_error` event, and the traffic passes.

A UDP rule matches a datagram, a TCP rule a connection, with its action applied to each direction's stream, and an HTTP rule a request, with its action applied to the response. So `proxy.prefix`, `proxy.min-bytes` and `proxy.max-bytes`, which read a datagram, are for UDP alone, and `proxy.drop` drops a datagram, resets a TCP connection at once, and resets an HTTP connection before its response. Rules are checked as the proxy starts: one a protocol cannot do, such as `proxy.duplicate` over TCP, stops it with an error.

HTTP/1.1 pass-through preserves exact wire bytes (including header casing/order, chunk sizes, chunk extensions, and trailers), handles RFC 9112 §6.3 body framing (`HEAD`, `1xx` interim responses, `204`, `304`, `Content-Length`, `chunked`, and close-delimited bodies) over keep-alive connections, and falls back seamlessly to raw TCP forwarding if a fresh connection sends non-HTTP bytes. A request with `Expect: 100-continue` gets the upstream's `100` before its body is sent, and a synthetic response without it, after which the connection ends. After a `101 Switching Protocols`, bytes go both ways as they come. A kept upstream connection that the upstream has closed, or that has sent bytes unasked, is replaced before the next request.

## Log

Each event is a JSON object on a line, with `t_ms`, the milliseconds since the proxy started:

| Event | When |
| --- | --- |
| `listening` | The proxy is ready; always on stdout, even with `--log` or `--quiet` |
| `packet` | A UDP datagram, with its direction, sequence number, client, size and action |
| `connection`, `connection_closed` | A TCP connection with its actions; a TCP or HTTP connection's end, with its reason, whether it was reset, bytes or requests, and an error |
| `http_request`, `http_response` | An HTTP request with its action; its response, with the status the client saw, the bytes written and the outcome |
| `http_fallback` | A connection forwarded as raw TCP |
| `rejected` | A connection over `--max-connections` |
| `rule_error` | A rule that raised; the traffic passed |
| `queue_full`, `send_error`, `recv_error`, `upstream_error`, `accept_error` | What could not be delivered or received |

## Testing

```sh
make test-fault-proxy
```

Builds a standalone executable and runs an independent Python client/upstream suite covering UDP, TCP, and HTTP/1.1 fault primitives, seeded determinism, keep-alive and verbatim chunked pass-through, RFC 9112 framing, `Expect: 100-continue`, upgrades, upstreams that close kept connections, raw-TCP fallback, stateful multi-connection scenarios, rules checked at start, NDJSON logging, IPv6 loopback, and bounded heap execution.
