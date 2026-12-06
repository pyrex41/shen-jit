# Programmable fault-injection proxy

A single-binary local fault-injection proxy built over Shen/JIT's public socket, clock, JSON, and file I/O libraries (`socket`, `clock`, `bytes`, `buffer`, `json`, `io/file`) with no C adapter. Currently covers **UDP** (Slice 1); TCP and HTTP/1.1 slices build on the same core.

## Building

From the repository root (requires a shared-capable Shen/JIT build):

```sh
build/shen-jit build example-apps/fault-proxy/fault-proxy.shenmod -o build/fault-proxy
```

## Quick CLI usage

```sh
build/fault-proxy udp 127.0.0.1:8080 127.0.0.1:9000 \
  --dir c2u --drop 0.1 --delay 40 --seed 1 --control 127.0.0.1:0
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
| `--control HOST:PORT` | TCP control endpoint (`status` / `stop` or HTTP `GET /status`, `POST /stop`) |
| `--log FILE` | Write per-packet NDJSON events to `FILE` instead of stdout |
| `--quiet` | Suppress per-packet NDJSON events (startup line still prints on stdout) |

IPv6 addresses use bracket notation: `[::1]:8080`.

## Scenario files

For stateful multi-rule scenarios, pass a plain Shen file with `run`:

```shen
(proxy.udp "127.0.0.1:8080" "127.0.0.1:9000"
  [[seed 42]
   [reorder-hold-ms 150]
   [rules
     [(proxy.on client->upstream (proxy.nth 2) (proxy.drop))
      (proxy.on client->upstream (proxy.nth 3) (proxy.delay 50))
      (proxy.on client->upstream (proxy.prefix "VIP:") (proxy.corrupt-byte 4 33))
      (proxy.on client->upstream (proxy.nth 5) (proxy.reorder))
      (proxy.on upstream->client (proxy.nth 1) (proxy.truncate 3))
      (proxy.on any (proxy.always) (proxy.pass))]]])
```

```sh
build/fault-proxy run example-apps/fault-proxy/example-udp.shen \
  --listen 127.0.0.1:0 --upstream 127.0.0.1:9000 --control 127.0.0.1:0
```

Available matchers: `(proxy.always)`, `(proxy.nth N)`, `(proxy.nth-in [N ...])`, `(proxy.every N)`, `(proxy.after N)`, `(proxy.prob P)`, `(proxy.min-bytes N)`, `(proxy.max-bytes N)`, `(proxy.prefix Str)`, `(proxy.all [...])`, `(proxy.pred Fn)`.

Available actions: `(proxy.pass)`, `(proxy.drop)`, `(proxy.delay Ms)`, `(proxy.jitter Min Max)`, `(proxy.duplicate Count GapMs)`, `(proxy.reorder)`, `(proxy.corrupt-byte At Byte)`, `(proxy.truncate N)`, `(proxy.chain [...])`.

## Testing

```sh
sh example-apps/fault-proxy/test.sh build/shen-jit
```

The test script builds a standalone executable and runs an independent Python client/upstream suite covering pass-through, 0-byte datagrams, every fault primitive, seeded determinism, concurrent client routing, session eviction, scenario files, NDJSON logging, IPv6 loopback, and bounded heap execution.
