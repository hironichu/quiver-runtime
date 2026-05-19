# quiver-runtime

Runtime-first async I/O contracts for Quiver.

This package is the seed of Quiver's low-level runtime layer. It currently provides public contracts, packet buffer types, clock abstractions, a Linux epoll reactor backed by a private C syscall shim and a runtime-owned I/O thread, a Linux IPv4 UDP datagram transport, an in-memory testing backend, and the initial architecture document.

## Runtime I/O Thread

`LinuxEpollReactor` runs its blocking `epoll_pwait` loop on a runtime-owned pthread through `RuntimeIOThread`. The reactor is no longer parked on a Swift cooperative executor worker while waiting for kernel readiness. Shutdown still uses eventfd wakeup, then joins the I/O thread before completing reactor cleanup.

## Linux Datagram Transport

`DefaultQuiverRuntime.makeDatagramTransport(configuration:)` now returns a native Linux transport when the runtime is backed by `LinuxEpollReactor`. The first backend is deliberately scoped to IPv4 UDP:

- nonblocking `SOCK_DGRAM` sockets with close-on-exec;
- direct `bind`, `getsockname`, `recvfrom`, and `sendto` calls through Glibc;
- runtime-owned socket option descriptors for reuse, buffer sizes, and ECN capability;
- reactor-driven readable and writable waits on `EAGAIN`/`EWOULDBLOCK`;
- `AsyncStream<IncomingDatagram>` delivery using Quiver-owned `PacketBuffer` values.

Deferred work includes IPv6, ECN control messages, multicast, `recvmmsg`/`sendmmsg` batching, and packet buffer pooling.

## Platform Socket Layer

`RuntimeSocketPlatform` centralizes platform capability detection and socket option construction. It is the runtime-owned home for reusable platform substrate that used to live near QUIC policy: socket option levels, reuse options, buffer sizing, ECN receive options, and capability flags for native datagram support, DF, MTU query, GRO, and GSO.

Current backend status:

| Platform family | Runtime status |
| --- | --- |
| Linux / Glibc | Native epoll + IPv4 UDP backend implemented |
| Linux / Musl | Constants are staged through conditional imports; backend validation still pending |
| Android / Bionic | Planned Linux-family backend; import/constant validation still pending |
| Darwin | Planned kqueue or compatibility backend |
| Windows | Planned Winsock + IOCP backend with socket-handle ownership |

See [Docs/QuiverRuntimeArchitecture.md](Docs/QuiverRuntimeArchitecture.md) for the runtime plan and migration strategy.

## Benchmarks

Run the current raw reactor benchmark in release mode:

```bash
swift run -c release QuiverRuntimeBenchmarks --iterations 100000 --warmup 10000
```

Run the direct SwiftNIO pipe-channel baseline:

```bash
swift run -c release QuiverRuntimeBenchmarks --benchmark nio-pipe-ping-pong --iterations 100000 --warmup 10000
```

Run the direct readiness-wait benchmark:

```bash
swift run -c release QuiverRuntimeBenchmarks --benchmark reactor-wait-ping-pong --iterations 100000 --warmup 10000
```

The first benchmark is `reactor-ping-pong`. It registers a pipe read descriptor with `LinuxEpollReactor`, writes one byte to the pipe, waits for a readable reactor event, drains the byte, and records latency percentiles. This measures the current path:

```text
epoll_pwait -> LinuxEpollReactor -> AsyncStream<ReactorEvent> -> async iterator
```

It is useful as a baseline for future optimization work. It does not represent the final Tokio-style target path, which should eventually replace `AsyncStream` delivery with a readiness registry and direct task wakeups.

On one local Linux x86_64 smoke run with 100000 iterations:

| Benchmark | p50 ns | p90 ns | p99 ns | events/sec |
| --- | ---: | ---: | ---: | ---: |
| `reactor-ping-pong` | 3970 | 5370 | 34309 | 204215 |
| `nio-pipe-ping-pong` | 59659 | 75619 | 110899 | 15807 |

This is a narrow comparison. `reactor-ping-pong` measures Quiver's raw epoll readiness path. `nio-pipe-ping-pong` measures NIO's pipe channel plus pipeline handler delivery path. It is useful for estimating framework overhead, but it is not a complete comparison against all SwiftNIO networking behavior.

The `reactor-wait-ping-pong` benchmark measures the newer `waitReadable` path. It is the correct API shape for async I/O, but the first implementation still pays for checked continuation setup and epoll one-shot rearming on each operation. Optimize this path before using it as the final performance ceiling.
