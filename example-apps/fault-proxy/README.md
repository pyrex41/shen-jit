# Programmable fault-injection proxy

A single-binary local fault-injection proxy built over Shen/JIT's public socket, clock, JSON, and file I/O libraries (`socket`, `clock`, `bytes`, `buffer`, `json`, `io/file` and `http`, for its header syntax) with no C adapter. Covers **UDP** datagrams, **TCP** byte streams, and **HTTP/1.1** pass-through traffic, and serves the HTTP responses it recorded again, without their upstream.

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

Replay of the responses a transcript recorded, with no upstream ([Replay](#replay)):

```sh
build/fault-proxy replay 127.0.0.1:8080 recorded.ndjson \
  --path /pay --delay 200 --control 127.0.0.1:0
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
| `--max-queue-bytes N` | Max bytes of pending delayed packets (default `8388608`) |

Each UDP socket asks the system for a 4 MB receive buffer, so that a burst waits for the proxy rather than being
dropped before its rules see it. Linux grants at most `net.core.rmem_max`, 208 KB by default: raise it, as with
`sysctl -w net.core.rmem_max=4194304`, for bursts larger than that.

CLI flags for `tcp`:

| Flag | Meaning |
| --- | --- |
| `--dir c2u\|u2c\|both` | Direction faults apply to (default `both`) |
| `--delay MS` | Hold each byte `MS` milliseconds, as a link's latency would |
| `--jitter MIN-MAX` | The same, for a time drawn in `MIN..MAX` ms for each connection |
| `--trickle BYTES:MS` | Forward at most `BYTES` every `MS` milliseconds (`TCP_NODELAY` enabled) |
| `--close-after N` | Half-close (`FIN`) after forwarding `N` bytes |
| `--reset-after N` | Abort with TCP `RST` (`SO_LINGER` 0) after forwarding `N` bytes |
| `--corrupt AT:BYTE` | Overwrite stream byte at cumulative offset `AT` with `BYTE`; repeatable |
| `--seed N` | Deterministic xorshift32 PRNG seed (default `1`) |
| `--max-connections N` | Max concurrent TCP connections (default `64`) |
| `--max-buffer N` | Max buffered bytes per direction before backpressure (default `262144`) |
| `--shutdown-grace MS` | Time open connections get to end on stop (default `1000`) |

CLI flags for `http`:

| Flag | Meaning |
| --- | --- |
| `--method METHOD` | Match HTTP method (e.g. `GET`, `POST`) |
| `--path PATH` | Match exact request path (without query string) |
| `--path-prefix PREFIX` | Match request path prefix |
| `--respond CODE:BODY` | Reply directly with status `CODE` (`200..599`) and `BODY` (skips upstream) |
| `--set-status CODE` | Rewrite the response status code (`200..599`) |
| `--set-header NAME:VAL` | Add or replace a response header; repeatable |
| `--remove-header NAME` | Remove a response header; repeatable |
| `--dir c2u\|u2c\|both` | Whether the six flags below act on the request, the response (default `u2c`) or both |
| `--delay MS`, `--jitter MIN-MAX` | Delay forwarding in milliseconds |
| `--trickle BYTES:MS` | Forward at most `BYTES` bytes every `MS` milliseconds (`TCP_NODELAY` enabled) |
| `--close-after N`, `--reset-after N` | Half-close (`FIN`) or abort (`RST`) after `N` bytes |
| `--corrupt AT:BYTE` | Overwrite the byte at offset `AT`, from the start of the head, with `BYTE`; repeatable |
| `--seed N` | Deterministic xorshift32 PRNG seed (default `1`) |
| `--max-connections N`, `--max-head N` | Max concurrent connections (default `64`) and head bytes (default `65536`; a request over it gets a `431`) |
| `--idle-ms N` | Close a connection that sends no complete request head for `N` ms, `0` for never (default `60000`) |
| `--shutdown-grace MS` | Time requests under way get to end on stop (default `1000`) |
| `--transcript FILE` | Write each request and its response to `FILE`, a line of JSON each ([Transcript](#transcript)) |
| `--transcript-body N` | Bytes of each body the transcript keeps (default `65536`, at most 16 MB) |

`replay` takes the flags of `http`, which act on the responses it sends, `--upstream HOST:PORT`, where the requests it has no recording for go in place of a `404`, and `--match-body`, which matches a request's body as well as its method and target ([Replay](#replay)).

Common flags (`udp`, `tcp`, `http`, `replay` and `run`):

| Flag | Meaning |
| --- | --- |
| `--control HOST:PORT` | TCP control endpoint (`status` / `stop` / `rewind` or HTTP `GET /status`, `POST /stop`, `POST /rewind`; `rewind` is a replay's, [Replay](#replay)) |
| `--log FILE` | Write per-event NDJSON to `FILE` instead of stdout |
| `--quiet` | Suppress per-event NDJSON output (startup line still prints on stdout) |
| `--stdin-stop` | Stop when stdin ends or reads a line `stop`, so that a proxy started by a test ends with it |

IPv6 addresses use bracket notation: `[::1]:8080`. When an option is given twice, the last one wins. Errors go to stderr, with exit status 2, and stdout carries the JSON log alone; the upstream's name is resolved as the proxy starts.

On `stop`, the proxy takes no more connections and gives those open `--shutdown-grace` to end: an HTTP connection ends as soon as it waits for its next request, and a TCP connection when either side ends it. Those left are then stopped. The proxy stops the same way when its stdout is closed, at the next event it logs there, as when it is piped into `head -1`: a log that no one reads leaves a proxy that no one controls.

On Windows, a wait ends at a tick of the system's timer, and ticks come 15.6 ms apart, so a wait of 20 ms takes up to 33 ms, and a delay there comes up to a tick late. A trickle makes a late interval up in the next, so `--trickle 10:20` has kept within 2% of its rate there, as macOS and Linux do, but on a busy machine it has taken up to a quarter longer.

## Scenario files

For rules that differ by datagram, connection or request, pass a plain Shen file to `run` (see `example-udp.shen`, `example-tcp.shen`, and `example-http.shen`). Its forms are evaluated in order, so it may define functions for `proxy.pred` first, and its last starts the proxy, `(proxy.udp LISTEN UPSTREAM OPTIONS)`, `(proxy.tcp ...)`, `(proxy.http ...)` or `(proxy.replay LISTEN TRANSCRIPT OPTIONS)`, which returns when the proxy stops:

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

`OPTIONS` is a list of `[Key Value]`. `run` takes `--listen`, `--upstream` (for a replay, where requests with no recording go), `--seed`, `--transcript`, `--transcript-body`, `--match-body` (for a replay) and the common flags, which win over the file's options. Options are checked as the proxy starts, as its rules are: one its protocol does not take, as a misspelled key, or a value its flag would refuse, as `[max-head 3]`, stops it with an error.

| Key | For | Value |
| --- | --- | --- |
| `rules` | All | The rules, in order: the first that matches acts, and with none the traffic passes |
| `seed` | All | The PRNG's seed, as `--seed` gives it |
| `control`, `log` | All | Strings, as `--control` and `--log` give them |
| `quiet`, `stdin-stop` | All | `true`, as `--quiet` and `--stdin-stop` |
| `listen`, `upstream` | All | Addresses that replace the form's own, as `run`'s `--listen` and `--upstream` do |
| `max-sessions`, `idle-ms`, `max-queue`, `max-queue-bytes` | `udp` | As the flags of those names |
| `reorder-hold-ms` | `udp` | As `--reorder-hold` |
| `max-connections`, `max-buffer`, `shutdown-grace` | `tcp` | As the flags of those names |
| `max-connections`, `max-head`, `idle-ms`, `shutdown-grace` | `http` | As the flags of those names |
| `transcript`, `transcript-body` | `http` | As the flags of those names |
| `max-connections`, `max-head`, `idle-ms`, `shutdown-grace`, `transcript`, `transcript-body` | `replay` | As for `http`; `upstream`, which is optional, is where requests with no recording go |
| `match-body` | `replay` | `true`, as `--match-body` |

A UDP or TCP rule is `(proxy.on Dir Matcher Action)`, where `Dir` is `client->upstream` or `c2u`, `upstream->client` or `u2c`, or `any` or `both`. Over UDP its matcher counts the datagrams in that direction, or in both for `any`, across the proxy's sessions, and over TCP the connections. An HTTP rule is `(proxy.on-http Route Matcher Action)`: the route says which requests it is for, and its matcher counts those.

Available matchers:
- General: `(proxy.always)`, `(proxy.nth N)`, `(proxy.nth-in [N ...])`, `(proxy.every N)`, `(proxy.after N)`, `(proxy.prob P)`, `(proxy.min-bytes N)`, `(proxy.max-bytes N)`, `(proxy.prefix Str)`, `(proxy.all [...])`, `(proxy.pred Fn)`.
- HTTP routes (with per-route hit counters): `(proxy.any-http)`, `(proxy.method M)`, `(proxy.path P)`, `(proxy.path-prefix P)`, `(proxy.header Name Val)`, `(proxy.get P)`, `(proxy.post P)`, `(proxy.put P)`, `(proxy.delete P)`, `(proxy.http-all [...])`.

Available actions:
- Shared: `(proxy.pass)`, `(proxy.drop)`, `(proxy.delay Ms)`, `(proxy.jitter Min Max)`, `(proxy.corrupt-byte At Byte)`, `(proxy.truncate N)`, `(proxy.chain [...])`.
- UDP: `(proxy.duplicate Count GapMs)`, `(proxy.reorder)`.
- TCP & HTTP: `(proxy.trickle ChunkBytes IntervalMs)`, `(proxy.close-after N)`, `(proxy.reset-after N)`.
- HTTP only: `(proxy.respond Status Body)`, `(proxy.respond-with Status Headers Body)`, `(proxy.set-status Status Reason)`, `(proxy.set-header Name Val)`, `(proxy.remove-header Name)`, `(proxy.set-req-header Name Val)`, `(proxy.remove-req-header Name)`, `(proxy.request Action)`.

`(proxy.pred Fn)` holds when `(Fn Dir Seq Client Payload)` is true, `Fn` being a lambda, `(/. D S C P ...)`, or `(fn Name)` for a function the file defines: `Dir` is `client->upstream` or `upstream->client`, `Seq` the count `proxy.nth` would see, and `Client` and `Payload` the client's address and the datagram for UDP, the request's path and no bytes for HTTP, and `""` and no bytes for TCP. A predicate that raises is logged as a `rule_error` event, and the traffic passes.

A UDP rule matches a datagram, a TCP rule a connection, with its action applied to each direction's stream, where a delay holds each byte, and the end of the stream, for as long, and a direction that holds at most `--max-buffer` bytes carries at most that many in each delay, and an HTTP rule a request, with its action applied to the response, apart from what is inside `proxy.request`, which acts on the request's bytes on their way to the upstream: delays, trickles, caps and corrupted bytes. A request cut short by a cap ends its connection once the response is over, and `proxy.reset-after` resets both sides. Each HTTP route a request matches counts it, whether or not its rule acts, so `(proxy.nth 2)` on a route means the second request on that route. So `proxy.prefix`, `proxy.min-bytes` and `proxy.max-bytes`, which read a datagram, are for UDP alone, and `proxy.drop` drops a datagram, resets a TCP connection at once, and resets an HTTP connection before its response. Rules are checked as the proxy starts: one a protocol cannot do, such as `proxy.duplicate` over TCP, stops it with an error.

HTTP/1.1 pass-through preserves exact wire bytes (including header casing/order, chunk sizes, chunk extensions, and trailers), handles RFC 9112 §6.3 body framing (`HEAD`, `1xx` interim responses, `204`, `304`, `Content-Length`, `chunked`, and close-delimited bodies) over keep-alive connections, and falls back seamlessly to raw TCP forwarding if a fresh connection's first line, or first bytes, are not HTTP. Empty lines before a request are skipped. A request whose `Content-Length` is not one number gets a `400`, and one whose head is over `--max-head` a `431`; the connection then ends.

A request's body goes to the upstream while its response is awaited, so an upstream that answers before reading the body, as with a `413`, or that answers as the body comes, is heard; a response that ends before the body ends the connection. A request with `Expect: 100-continue` gets the upstream's `100`, and a synthetic response without the body, after which the connection ends. A synthetic response takes `set-status`, `set-header` and `remove-header` too, and has no body for `HEAD`, `204` or `304`. After a `101 Switching Protocols`, bytes go both ways as they come. A kept upstream connection that the upstream has closed, or that has sent bytes unasked, is replaced before the next request.

A reset is passed on: when one side of a TCP connection resets, or its socket fails, the proxy resets both sides, and an upstream that resets an HTTP response resets the client. `--reset-after` resets both sides too, whichever direction it counts. A reset drops what its socket has yet to send, so one after bytes waits until the other end has acknowledged them, for a second at most, as a reader slow to take them would otherwise lose them; Windows does not say, and there it waits 15 ms, which loopback takes. A delay comes before a cap of zero bytes, so `--delay 500 --reset-after 0` resets after 500 ms.

## Log

Each event is a JSON object on a line, with `t_ms`, the milliseconds since the proxy started:

| Event | When |
| --- | --- |
| `listening` | The proxy is ready; always on stdout, even with `--log` or `--quiet` |
| `packet` | A UDP datagram, with its direction, sequence number, client, size and action |
| `connection`, `connection_closed` | A TCP connection with its actions; a TCP or HTTP connection's end, with its reason (such as `closed`, `reset`, `client_reset`, `upstream_reset`, `client_closed`, `idle_timeout`, `drained` or `stopped`), whether it was reset, bytes or requests, and an error |
| `session_closed` | A UDP session evicted, as idle or over `--max-sessions`, with the delayed datagrams it dropped; what its upstream had sent already goes on to the client first |
| `http_request`, `http_response` | An HTTP request with its action; its response, with the status the client saw, the bytes written and the outcome |
| `http_fallback` | A connection forwarded as raw TCP |
| `rejected` | A connection over `--max-connections` |
| `rule_error` | A rule that raised; the traffic passed |
| `queue_full`, `send_error`, `recv_error`, `upstream_error`, `accept_error` | What could not be delivered or received |

## Transcript

With `--transcript FILE`, an HTTP proxy writes each exchange to `FILE` as a line of JSON, as the exchange ends: the request as the client sent it and the response as the upstream sent it, before the rule's edits and faults. The log says what the proxy did, and the transcript what each side said. A response is read no further than its faults let it go, so after `--close-after` its body holds what had come by the cap. Interim `1xx` responses, what goes both ways after a `101`, and connections forwarded as raw TCP are left out. Only an HTTP proxy writes a transcript. A line, broken here to fit:

```json
{"t_ms":9,"conn":1,"req":5,"action":"respond","outcome":"ok","elapsed_ms":0,
 "request":{"head":"POST /fake HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\n","body":"abc","body_bytes":3},
 "response":{"head":"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 4\r\n\r\n","body":"down",
             "body_bytes":4,"synthetic":true}}
```

| Field | What |
| --- | --- |
| `t_ms` | When the exchange ended, as in the log |
| `conn`, `req`, `action`, `outcome` | As in the request's `http_request` and `http_response` events |
| `elapsed_ms` | How long the exchange took, from its request's head |
| `request`, `response` | The two messages; an exchange that got no response has no `response` |

| Message field | What |
| --- | --- |
| `head` or `head_base64` | The head's bytes: as text where they are UTF-8, and in base64 where they are not |
| `body` or `body_base64` | The body's bytes as framed, a chunked body's sizes and trailers included, the same way |
| `body_bytes` | How many bytes of the body the proxy read |
| `body_truncated` | `true` when the body was cut at `--transcript-body`; a character the cut would split is left out |
| `incomplete` | `true` for a response whose body the proxy did not read to its end, as when a fault or the client ended the exchange before the upstream had sent it all |
| `synthetic` | `true` for a response the proxy made itself, as by `proxy.respond`, recorded as it went out |

## Replay

`fault-proxy replay LISTEN TRANSCRIPT` answers as the upstream a transcript recorded did, without it: each request gets the next response the transcript holds for its method and target, such as `GET /a?b=1`, in the order of their requests, and once those are used, the last of them again. A request with none goes to `--upstream`, when there is one, or gets a `404` whose body says `no recording for` its method and target. A response goes out as it was recorded, its head and body the bytes the upstream sent, and one that ended its connection, as a close-delimited body or `Connection: close` does, ends it again. A request's body is read and dropped, unless `--match-body` asks for it to be matched. Left out are exchanges without a response, the proxy's own responses (`synthetic`), those cut short (`incomplete`, or `body_truncated`, a body longer than `--transcript-body` kept, so record with one above the longest body a replay should send), and `101`s. The listening line and the status give the transcript, how many responses it kept, how many exchanges it left out and how many for each reason (`no_response`, `synthetic`, `incomplete`, `body_truncated`, `upgrade`, and with `--match-body`, `request_body`), and the upstream when there is one:

```json
{"event":"listening","protocol":"replay","listen":"127.0.0.1:54321","transcript":"recorded.ndjson","responses":8,"skipped":2,"skipped_reasons":{"synthetic":1,"body_truncated":1}}
```

The log's `http_request` events say where the response came from, as `source`: `recording`, `rule` for a rule's own response, `upstream`, or `none` for the `404`; its `http_response` events are an HTTP proxy's. A transcript that cannot be read, or a line that is not an exchange, stops the replay before it listens, with the line's number and, for JSON, the byte within the line. A replay takes an HTTP proxy's rules and flags, and their edits and faults act on the response it sends, recorded or not. A rule's own response, as `proxy.respond` gives, answers in its place and leaves the recordings as they are, as the upstream would not have seen the request: under `(proxy.nth 2)`, the second request gets the rule's response and the third the second recording. Faults on the request act on what goes to the upstream.

A replay's `--transcript` records the responses it replays as its own, `synthetic`, and those of the upstream as they came. A key that has a recording never goes to the upstream, as its last response is sent again, so the two transcripts never answer the same request, and the one written after the other can follow it in one file: `cat recorded.ndjson more.ndjson > both.ndjson` makes a transcript that answers both sets of requests. `--transcript` cannot be the transcript the replay reads, which it would write over.

With `--match-body`, a request's body is part of its key: a recording answers a request with the same method, target and body data, the data of a chunked body once its chunks are joined, its extensions and trailers left out, so a body matches however it was chunked, or sent with `Content-Length`. The proxy reads the body before it asks for the request's plan, as far as a byte past the longest body recorded, and for a chunked body, as many bytes again as `--max-head` allows a head for its framing; a client that sent `Expect: 100-continue` gets its `100` first, and the upstream, if the request goes there, gets the request without that header, so it sends no second one. A longer body, or one whose framing takes more, matches nothing: it goes to the upstream whole, or is read and dropped under the `404`, whose body then says `with that body`. Exchanges whose request body the transcript does not hold whole, as when it cut it at its limit (`body_truncated`), are left out, as their key is not known.

The control port's `rewind`, or HTTP `POST /rewind`, starts each key's responses from the first again, as when the replay started, so a suite of tests can run again against the same replay; it answers `{"rewound":true}` and logs a `rewind` event. The rules keep their counts and their seed's sequence. A proxy that is not a replay answers `{"error":"only a replay rewinds"}`, over HTTP with a `400`.

## Testing

```sh
make test-fault-proxy
```

Builds a standalone executable and runs an independent Python client/upstream suite covering UDP, TCP, and HTTP/1.1 fault primitives, every matcher and action, seeded determinism, keep-alive, pipelining and verbatim chunked pass-through, RFC 9112 framing, `Expect: 100-continue`, upgrades, upstreams that close kept connections, early and streamed responses, faults on requests, resets passed on and resets that wait for slow readers, idle limits, draining on stop, `--stdin-stop`, acceptors that outlive failed accepts, raw-TCP fallback, stateful multi-connection scenarios, rules checked at start, NDJSON logging, transcripts and their replay, IPv6 loopback, and bounded heap execution.
