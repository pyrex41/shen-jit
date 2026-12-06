# Programmable fault-injection proxy

A single-binary local fault-injection proxy built over Shen/JIT's public socket, clock, JSON, and file I/O libraries (`socket`, `clock`, `bytes`, `buffer`, `grammar`, `json`, `io/file`) with no C adapter. Covers **UDP** datagrams and **TCP** byte streams; HTTP/1.1 pass-through framing builds on the same core.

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

Bind port `0` selects an ephemeral port and prints a JSON startup line to stdout immediately:

```json
{"event":"listening","protocol":"udp","listen":"127.0.0.1:54321","upstream":"127.0.0.1:9000","control":"127.0.0.1:54322"}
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

Common flags (`udp`, `tcp`, and `run`):

| Flag | Meaning |
| --- | --- |
| `--control HOST:PORT` | TCP control endpoint (`status` / `stop` or HTTP `GET /status`, `POST /stop`) |
| `--log FILE` | Write per-event NDJSON to `FILE` instead of stdout |
| `--quiet` | Suppress per-event NDJSON output (startup line still prints on stdout) |

IPv6 addresses use bracket notation: `[::1]:8080`.

## Scenario files

For stateful multi-rule scenarios, pass a plain Shen file with `run` (see `example-udp.shen` and `example-tcp.shen`):

```shen
(proxy.tcp "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 7]
   [max-connections 32]
   [rules
     [(proxy.on upstream->client (proxy.nth 1) (proxy.reset-after 4))
      (proxy.on upstream->client (proxy.nth 2)
        (proxy.chain [(proxy.delay 50) (proxy.corrupt-byte 2 33)]))
      (proxy.on upstream->client (proxy.nth 3) (proxy.trickle 2 10))
      (proxy.on any (proxy.always) (proxy.pass))]]])
```

```sh
build/fault-proxy run example-apps/fault-proxy/example-tcp.shen \
  --listen 127.0.0.1:0 --upstream 127.0.0.1:9000 --control 127.0.0.1:0
```

Available matchers: `(proxy.always)`, `(proxy.nth N)`, `(proxy.nth-in [N ...])`, `(proxy.every N)`, `(proxy.after N)`, `(proxy.prob P)`, `(proxy.min-bytes N)`, `(proxy.max-bytes N)`, `(proxy.prefix Str)`, `(proxy.all [...])`, `(proxy.pred Fn)`.

Available actions:
- Shared: `(proxy.pass)`, `(proxy.drop)`, `(proxy.delay Ms)`, `(proxy.jitter Min Max)`, `(proxy.corrupt-byte At Byte)`, `(proxy.truncate N)`, `(proxy.chain [...])`.
- UDP: `(proxy.duplicate Count GapMs)`, `(proxy.reorder)`.
- TCP: `(proxy.trickle ChunkBytes IntervalMs)`, `(proxy.close-after N)`, `(proxy.reset-after N)`.

## Testing

```sh
make test-fault-proxy
```

Builds a standalone executable and runs an independent Python client/upstream suite covering both UDP and TCP fault primitives, seeded determinism, half-close and backpressure, stateful multi-connection scenarios, NDJSON logging, IPv6 loopback, and bounded heap execution.
