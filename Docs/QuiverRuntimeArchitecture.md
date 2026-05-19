# Quiver Runtime Architecture

Status: implementation seed
Runtime contract version: 0.1.0-dev
Swift tools: 6.2+
Primary target: Swift 6.3.x on Linux, with compatibility layers for existing Quiver packages

## Purpose

`quiver-runtime` is the runtime-first foundation for Quiver networking. It defines Quiver-owned contracts for async I/O, buffers, clocks, timers, lifecycle, and future reactor backends without exposing SwiftNIO types through the core API.

The first implementation slice is intentionally conservative: it creates public contracts, a Linux epoll reactor, and a Linux IPv4 UDP backend before adapting `quiver-quic`. This gives `quiver-quic` a stable target to bridge toward while preserving the current SwiftNIO path.

## Goals

- Provide a public, `Sendable`, async/await-native runtime contract for Quiver packages.
- Keep public runtime APIs free of `EventLoop`, `EventLoopGroup`, `ByteBuffer`, `Channel`, `Glibc`, and raw pointers.
- Make packet buffers a Quiver-owned abstraction so QUIC can migrate away from direct NIO `ByteBuffer` exposure.
- Support runtime conformance tests that every backend must pass.
- Stage native Linux I/O through epoll first, then io_uring after memory-ordering and fallback behavior are tested.
- Keep SwiftNIO as a compatibility backend during migration.

## Non-Goals For The First Slice

- No replacement of Swift's task scheduler.
- No direct dependency on Swift async task memory layout.
- No public unsafe pointer API.
- No immediate removal of NIO from Vapor, Hummingbird, or Alt-Svc compatibility surfaces.
- No custom allocator requirement.

## Package Layout

```text
quiver-runtime/
├── Sources/
│   ├── _QuiverRuntimeCSyscall/ Private C syscall shim
│   ├── QuiverRuntimeCore/      Public contracts and value types
│   ├── QuiverRuntime/          Default runtime facade
│   └── QuiverRuntimeTesting/   In-memory conformance backend
├── Tests/
│   └── QuiverRuntimeTests/
└── Docs/
    └── QuiverRuntimeArchitecture.md
```

Planned native backend targets:

```text
Sources/
├── _QuiverRuntimeLinux/        Internal epoll/io_uring/syscall implementation
├── QuiverRuntimeNIO/           SwiftNIO compatibility backend
└── QuiverRuntimeConformance/   Shared backend test harness, if split from tests
```

Platform socket constants and option descriptors live in `QuiverRuntime` for now. They may later move into an internal platform target once Linux, Darwin, Windows, and Android backends have enough shared surface to justify the split.

## Public Contract

The first public surface is built around these types:

- `QuiverRuntime`: creates runtime-backed transports and exposes a runtime clock.
- `RuntimeClock`: wraps time and sleep behavior without binding to Foundation timers or NIO scheduled tasks.
- `DatagramTransport`: async UDP-like transport for QUIC and future datagram protocols.
- `PacketBuffer`: Quiver-owned packet storage abstraction.
- `RuntimeSocketAddress`: runtime-owned socket address model.
- `RuntimeReactor`: readiness reactor contract with registration, reregistration, deregistration, lifecycle, and event stream.
- `RuntimeSocketPlatform`: runtime-owned platform capability and socket option construction layer.

These contracts are designed so `quiver-quic` can add a `RuntimeQUICSocket` while keeping `NIOQUICSocket` available.

`RuntimeSocketPlatform` deliberately represents platform substrate, not QUIC policy. It can describe whether ECN receive options or DF are available, but QUIC remains responsible for deciding when those features are required for RFC 9000 ECN validation or DPLPMTUD.

## Buffer Model

`PacketBuffer` is the migration key. Today it owns bytes in a safe Swift array. Future implementations can add specialized internal storage while preserving the same public API.

The buffer contract must support:

- readable byte count
- safe byte access through `withUnsafeReadableBytes`
- copy-out to `Data` for compatibility
- eventual wrapping of NIO `ByteBuffer` in a compatibility backend
- eventual native storage for recvmmsg/io_uring receives

The public type must not expose ownership of raw pointers. Backend-specific zero-copy details stay internal.

## Ownership Model

Runtime resources that represent unique kernel ownership should be move-only. `OwnedFileDescriptor` is the first runtime resource using this rule:

- it is `~Copyable`, so it cannot be copied accidentally;
- borrowing methods expose the raw descriptor only for the dynamic extent of a closure;
- explicit close is `consuming`, which ends use of the descriptor owner;
- `deinit` closes any still-open descriptor as a final safety net;
- reactor registration has a move-only `ReactorRegistration` handle so one registration has one deregistration owner.

Raw `Int32` registration APIs remain for low-level tests and internal migration, but new runtime-owned APIs should prefer borrowing an owned descriptor and returning a consuming registration handle.

## Datagram Model

`DatagramTransport` uses `AsyncStream<IncomingDatagram>` for the first migration step because Quiver already uses this shape in its UDP stack. A later backend may replace the implementation with a lower-level queue, but the contract remains stream-based until QUIC is adapted.

Required backend behavior:

- `start()` binds resources exactly once.
- `stop()` is idempotent and finishes `incomingDatagrams`.
- `sendBatch(_:)` must preserve order for datagrams sent to the same destination.
- ECN metadata must be preserved when the platform supports it.
- backpressure behavior must be explicit through `receiveQueueLimit`.

Current native Linux behavior:

- IPv4 UDP sockets are implemented with direct Glibc socket calls.
- `DefaultQuiverRuntime` can create a native datagram transport when backed by `LinuxEpollReactor`.
- socket options are constructed by `RuntimeSocketPlatform` instead of being hard-coded in the transport.
- `recvfrom` and `sendto` retry through `waitReadable` and `waitWritable` on `EAGAIN`/`EWOULDBLOCK`.
- Incoming packets are copied into `PacketBuffer` values for safety in the first backend.
- IPv6, ECN control messages, multicast, `recvmmsg`/`sendmmsg`, and packet buffer pooling are deferred.

## Platform Backend Strategy

The runtime should be system-agnostic at the public API boundary and platform-specific internally. It should not flatten every platform into Unix file descriptors.

Backend ownership model by platform:

| Platform | Reactor primitive | Socket ownership primitive | Status |
| --- | --- | --- | --- |
| Linux / Glibc | epoll + eventfd | `OwnedFileDescriptor` / raw fd transport state | implemented for IPv4 UDP |
| Linux / Musl | epoll + eventfd | `OwnedFileDescriptor` / raw fd transport state | planned validation |
| Android / Bionic | epoll + eventfd | `OwnedFileDescriptor` / raw fd transport state | planned validation |
| Darwin | kqueue | file descriptor owner | planned |
| Windows | IOCP | move-only Winsock `SOCKET` owner | planned |

Windows requires a separate backend shape. Winsock sockets are not POSIX `Int32` file descriptors, shutdown uses `closesocket`, errors come from `WSAGetLastError`, process setup requires `WSAStartup`, and the scalable readiness/completion primitive is IOCP. The runtime should introduce a move-only socket-handle owner for that backend rather than stretching `OwnedFileDescriptor` across platforms.

## Reactor Strategy

Native Linux support is staged around an epoll reactor first:

1. implemented: C syscall shim for `epoll_create1`, `epoll_ctl`, `epoll_pwait`, and `eventfd2`.
2. implemented: `LinuxEpollReactor` with eventfd wakeup, tokenized readiness, packed epoll event buffers, and a runtime-owned I/O thread for the blocking `epoll_pwait` loop.
3. implemented: pipe-readiness test proving a registered fd yields a readable reactor event.
4. implemented: readiness wait APIs for direct async I/O operations.
5. implemented: IPv4 UDP sockets on top of the reactor.
6. next: per-shard reactor pools and explicit CPU affinity configuration.
7. next: timer integration on the same reactor loop.
8. later: io_uring capability probe with required feature checks.
9. later: io_uring backend after SQ/CQ memory ordering tests exist.

The runtime should always provide a fallback path when io_uring is unavailable or lacks required features.

## Scheduler And Threading Strategy

The runtime does not replace Swift's executor. Quiver should first own I/O readiness, buffers, timers, and lifecycle. Custom executor work is deferred until there is a stable public Swift API path or a separate experimental target with crash-safety tests.

The Linux epoll backend now owns the thread that blocks in `epoll_pwait`. `RuntimeIOThread` creates a dedicated pthread for the reactor loop, and `LinuxEpollReactor.stop()` wakes that loop through eventfd before joining the thread. This prevents the blocking kernel wait from occupying a Swift cooperative executor worker.

The attached Tokio-style draft's direct `TaskHeader` and async context layout assumptions are research-only for now. They must not be part of the production runtime contract until they can be proven against stable Swift runtime APIs.

## Quiver Migration Path

1. Add `quiver-runtime` as a standalone package.
2. Add a NIO compatibility backend so current behavior can be tested through the new contracts.
3. Add `RuntimeQUICSocket` in `quiver-quic` beside `NIOQUICSocket`.
4. Introduce a bridge between `PacketBuffer` and existing QUIC packet parsing.
5. Remove direct `ByteBuffer` exposure from core QUIC packet types.
6. Move NIO-only UDP and adapter behavior behind explicit compatibility targets.
7. Keep HTTP/3 protocol actors mostly unchanged.
8. Keep Alt-Svc, Vapor, and Hummingbird as NIO/framework compatibility surfaces.

## Backend Conformance Checklist

Every backend must prove:

- datagram lifecycle: initial, started, stopped
- send before start fails
- double start fails
- stop completes receive stream
- inbound datagrams preserve bytes, address, timestamp, and ECN
- batch send preserves order
- receive queue honors configured buffering behavior
- cancellation while awaiting receive does not corrupt transport state
- shutdown while tasks are awaiting I/O completes cleanly
- timers fire in deadline order within documented tolerance

## Benchmark Plan

The first benchmark executable is `QuiverRuntimeBenchmarks`.

```bash
swift run -c release QuiverRuntimeBenchmarks --iterations 100000 --warmup 10000
```

Implemented benchmark:

- `reactor-ping-pong`: pipe write, epoll readability, reactor event delivery, pipe drain.
- `reactor-wait-ping-pong`: pipe write, `waitReadable`, pipe drain.
- `nio-pipe-ping-pong`: pipe write, NIO `PipeChannel` readability, `ChannelInboundHandler` signal delivery.

Reported metrics:

- total nanoseconds
- average nanoseconds per event
- min, p50, p90, p99, max latency
- events per second

This baseline intentionally measures the current delivery path through `AsyncStream`. Future benchmarks should add:

- raw C epoll baseline with no Swift async delivery;
- direct readiness registry and task wakeup benchmark;
- SwiftNIO socket readiness baseline;
- UDP send/receive throughput once the runtime UDP backend exists.

Local comparison result from a 100000 iteration Linux x86_64 release run:

| Benchmark | p50 ns | p90 ns | p99 ns | events/sec |
| --- | ---: | ---: | ---: | ---: |
| `reactor-ping-pong` | 3970 | 5370 | 34309 | 204215 |
| `nio-pipe-ping-pong` | 59659 | 75619 | 110899 | 15807 |

Interpret this as a reactor-path comparison only. The NIO baseline includes `PipeChannel` and `ChannelPipeline` delivery; Quiver currently includes `AsyncStream` delivery. The next fairer low-level benchmark is a raw C epoll baseline plus a Quiver readiness registry that bypasses `AsyncStream`.

`waitReadable`/`waitWritable` now exist and use reactor-owned tokens with `EPOLLONESHOT` rearming. This is the API shape that UDP/TCP should use. The current implementation is intentionally safe and simple: it stores a `CheckedContinuation` per wait. Future optimization should replace that with a lower-level waiter cell and direct task wakeup path.

## Current Implementation Status

Implemented:

- package skeleton
- public core contracts
- readiness reactor contracts
- Linux epoll reactor backed by a private C syscall shim
- Linux IPv4 UDP datagram transport
- safe packet buffer
- continuous runtime clock
- default runtime facade
- in-memory testing backend
- initial unit tests
- runtime socket platform capability and option descriptors

Next:

- shared conformance test suite
- runtime timer wheel or timer queue integrated with reactor wakeups
- IPv6, ECN, multicast, and batched syscall support for Linux UDP
- Musl and Android validation of the Linux-family socket layer
- Darwin kqueue datagram backend or compatibility backend
- Windows Winsock/IOCP backend skeleton with move-only socket ownership
- NIO compatibility backend
- `RuntimeQUICSocket` adapter in `quiver-quic`
