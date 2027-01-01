# Changelog

All notable changes to NetKit are documented here. This project follows
[Semantic Versioning](https://semver.org/).

## 3.9.0 (2027-01-01): streaming and download seams

Additive: nothing existing changes.

- `HTTPStreamTransport`: a response body as an async sequence of chunks. The status is known before the first chunk; chunks carry no framing, so a consumer that splits on tokens must handle a token across two chunks.
- `HTTPDownloadTransport`: a download with progress; `fraction` is `nil`, not zero, when the server sends no Content-Length.
- Live `URLSession` conformances for both, built on Linux too (FoundationNetworking), and two mocks that take chunk boundaries as a fixture (#57).

## 3.8.0 (2027-01-01): one signing decorator, and NetKit's locks are CoreKit's

### Changed

- **Source break on a 3.7.0 type, no adopters:** released as a minor on purpose (operator ruling); no repo in the fleet used `SigningDecorator` yet. If you did, drop `headerField` and return your headers from the signer.

- **`SigningDecorator` hands the signer the `RequestEnvelope` and takes a header set back** (#55). The
  signer reads the timestamp and nonce that are inside the bytes it signs, and may set more than
  one header. `headerField` is gone: the signer names its own fields.

- **NetKit's lock primitives are CoreKit `LockedState`** (#56): DLNA, SSDP and the S3 transport tests drop `OSAllocatedUnfairLock`/`NSLock`. DLNA media URLs now compose through `URL.appending(path:)`, so an item id is percent-encoded instead of pasted raw.

## 3.7.0 (2027-01-01): a signature covers the exact bytes, and only on its own hosts

Minor. Every change is additive: `OutgoingRequest.init` gains a defaulted `host:` parameter, so existing call sites compile unchanged.

### Fixed

- **NetworkKit builds on Linux again.** `RequestDecorating.swift` (3.6.0) used `URLRequest` without importing `FoundationNetworking`, so 3.6.0 did not compile on Linux.
- **Decorators compose instead of replacing each other.** `RequestDecorationChain` applies an ordered list; two decorators setting the same header are refused, not silently resolved.
- **A credential stays on its own hosts.** `OutgoingRequest` carries the request's `host`, and `HostScopedDecoration` confines a decorator to the hosts it is a credential for. A request with no host is not decorated (fails closed), so a device signature never reaches a third-party endpoint.

### Added

- **`CanonicalRequest`: the byte sequence a request signature covers.** `RequestEnvelope`,
  `CanonicalRequest.bytes(...)` and `CanonicalRequest.sha256Hex(...)`. The client that signs and
  the server that verifies must agree byte for byte, and a second implementation on either side
  is a second chance to disagree — the failure then presents as an authentication bug rather than
  as the drift it is. The format carries no key and performs no cryptography, so it ships without
  a cryptography dependency. A test pins the exact bytes of a known envelope.
- **`SigningDecorator`: a `RequestDecorating` that signs with a caller-supplied function.** The
  network layer owns the bytes and never the key: the closure receives the canonical bytes and
  returns the header value, so the algorithm and the key's custody stay in the package that owns
  the identity. A signing function that throws fails the request closed rather than sending it
  unsigned.

## 3.6.0 (2026-12-30): the network layer signs what it sends

Minor. Nothing was removed and no existing case, type or signature changed, so
an exhaustive `switch` over `NetworkError` still compiles.

### Added: one request-decoration seam

`NetworkProtocol` now applies a decoration step when it turns an endpoint into
a `URLRequest`. A `RequestDecorating` receives the final method, path, query and
body as an `OutgoingRequest` and returns headers to add.

```swift
public protocol RequestDecorating: Sendable {
    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String]
}
```

This exists to delete a shape rather than to add a capability. A caller that
needed a signed request previously built the credential beside the call, which
could be forgotten at the next call site, computed over a path the network layer
then prefixed with `apiPath`, or computed over a body that was re-encoded
afterwards. The bytes offered to a decorator are the bytes that go on the wire.

The default resolves from the CoreKit container, so a deployment registers one
decorator and every endpoint is covered without touching a call site. **With
nothing registered, requests are byte-identical to 3.5.0.**

Applied by *both* request builders. `EndPoint` and `TypedEndPoint` assemble
requests in separate methods, and they now share one internal helper rather than
a copy each. A seam on only the untyped path would have left `TypedNetworkClient`
sending undecorated — for a signature, unsigned — requests.

A decorator that throws stops the request. The refusal is
`NetworkError.unknown` carrying a typed `RequestDecorationFailure`, deliberately
not a new enum case: a new case would break every exhaustive `switch` in the
fleet and force a major for one error.

`OutgoingRequest` carries `query` separately from `path`. Nothing consumes it
yet; a signature over the path alone does not bind the query, and the value is
there so that can be closed without changing the protocol again.

### Changed: the JSON body crash guard

`jsonBody` validated its dictionary with `JSONSerialization.isValidJSONObject`.
It now uses a closed-set Swift check. Behaviour is unchanged — the same bodies
are accepted and the same ones throw `bodyEncodingFailed` — and nested objects
are matched with an explicit string-key test, which is stricter than the
validator it replaces.

### Also

`RequestDecorationTests` is registered in the broad `NetKitTests` scope as well
as its own, floor 138 → 156. #48 declared only the narrow scope; the seam touches
three files under `Sources/`, so the broad scope has them in its blast radius.

## 3.5.0 (2026-12-24): one lock primitive for the fleet, and a shrink-only ratchet

Minor. Nothing was removed from the public surface; one internal type was, and it
moved to CoreKit rather than disappearing.

Spec 610d808a W2 (`one-lock-primitive-locked-state-in-corekit`). W1 moved
NetKit's own `LockedState` into CoreKit and released it as **0.19.0**; this
release is NetKit consuming that copy and deleting its own, so the fleet never
carries two declarations of the same lock box (BR-LS-02).

### Removed: `Sources/NetworkKit/Platform/LockedState.swift`

`internal`, so no consumer could reference it — this is not a source break.
It was the fleet's best lock box and it was in the one package most of the
fleet does not depend on. CoreKit's copy is the same design, `public`, and
`rethrows`.

With it goes the last file under `Sources/NetworkKit/Platform/`. That subtree
remains the one place in the portable target where a platform condition may
appear (spec c8fa126c BR-L-03) and `NetKitPortabilityRatchetTests` still
excludes it by path, so a future platform primitive has a home.

### Changed: CoreKit floor is 0.19.0

Raised from `0.18.0`. 0.19.0 is the release that carries `LockedState`.

### Changed: `MDNSBrowser` no longer reaches for the platform lock directly

It held `OSAllocatedUnfairLock` itself, which is what made `import os` necessary
in that file. It now takes CoreKit's `LockedState` — the same lock underneath on
Apple platforms, `Synchronization.Mutex` off them — and the import is gone.

### Fixed: `SystemBonjourResolver` could resume one continuation twice

`ResolveHandler` implemented "the continuation is consumed exactly once" as a
`guard let` followed by an assignment to `nil`: check-then-act on an
unsynchronised `var`, while `NetService` may report success and failure from its
own RunLoop. Both callbacks could pass the guard and resume the same
continuation, which traps. Read-and-clear now happens in one critical section.

This was found by removing an `@unchecked Sendable`, not by a crash report —
which is the argument for the ratchet below.

### Added: a shrink-only `@unchecked Sendable` ratchet (BR-LS-05 / BR-LS-06)

`UncheckedSendableRatchetTests`, registered in the **`NetKitTests`** scope so the
package's declared gate runs it. NetKit went from **6 real conformances to 3**:

| remedy | type | what changed |
|---|---|---|
| no lock needed | `BrowserDelegateAdapter` | one `let` of a `Sendable` type — the attribute guarded nothing |
| no lock needed | `SendEndPoint` (tests) | stored `[String: Any]?` became computed `nil`, the shape `MockEndPoint` already had |
| lock | `MockBonjourBrowser` (tests) | counters behind one `LockedState`; they really were written on one task and read on another |

The 3 that remain are `SystemBonjourBrowser`, `ResolveHandler` and
`PublishDelegate` — all `NSObject` + a Foundation delegate protocol, which is one
of the three reasons the spec admits. They are **named allowances by path**, each
with its reason and a retirement route, not a bare count. Two of them had
unguarded mutable state behind the attribute; that state is now locked, because
an irreducible conformance is not permission to leave the state unguarded.

The ratchet checks itself: `T-US-06` runs both of its rules over its own source
and requires zero hits. W1's first version matched its own text and shipped 4/5.

## 3.4.0 (2026-12-21): typed query items, a DLNA crash fix, and Swift 6.2

Minor. The public surface only grows; nothing was removed and no existing conformer changes.

### Added: `TypedEndPoint` query items (#40)

`TypedEndPoint` now takes `queryItems: [URLQueryItem]` with an empty default, and
`createRequest(typedEndPoint:)` puts them on the URL in the order given, percent-encoded.
An endpoint with a query no longer needs the untyped `EndPoint`. Conformers that declare
none are unchanged.

### Fixed: a DLNA live-stream crash (#42)

Sharing a live stream over DLNA crashed the app, because a live stream's duration is
infinite or not a number. A new internal `usableDuration` is nil when the duration is
missing, infinite, not a number, negative or over 1000 hours, and both the DIDL text sent
to the TV and the JSON at `/media/{id}/metadata.json` use it. `DLNAServer` now writes that
JSON with CoreKit's `JSONCodec`, injected with a default.

### Changed: Swift 6.2 (#32)

NetKit moves to Swift 6.2 (spec 4179a346 W3): `swift-tools-version: 6.2`, Swift 6 language
mode, `NonisolatedNonsendingByDefault` and `InferIsolatedConformances` on all targets, and
`@concurrent` on the async entry points that must leave the caller's actor. A consumer now
needs a Swift 6.2 toolchain, like CoreKit 0.21.0.

## 3.3.0 (2026-12-11): typed request bodies, an injected transport, and the Linux Bonjour fix

Minor. The public surface grows; nothing was removed and no existing `EndPoint` conformer changes.

### Added: `TypedEndPoint`, a request body that is an `Encodable` value (#34)

`EndPoint` could only carry a `[String: Any]` body, which the fleet lint bans. A new
`RequestDescribing` base protocol holds the route (host, path, method, header and the
scheme/port defaults); `EndPoint` extends it with its untyped body and query, exactly as
before, and `TypedEndPoint` extends it with a typed `requestBody`. `NoRequestBody` is the
body type of an endpoint that sends none. `createRequest(typedEndPoint:)` encodes the body
through CoreKit's `JSONCodec`; a value that cannot be encoded is
`NetworkError.bodyEncodingFailed`, never a silently dropped body.

### Added: `TypedNetworkClient` over an injected `HTTPTransport` (#35, folded into #34)

`HTTPTransport` is the seam `PocketTransport` already was: `URLSessionPocketTransport` is the
live implementation and `MockPocketTransport` the test stub, and both now conform, so no
sibling type was added. `TypedNetworkClient(transport:network:)` takes both collaborators as
protocol-typed parameters with resolving defaults, sends a `TypedEndPoint`, requires a 2xx/3xx
status (`NetworkError.unexpectedStatusCode`) and decodes the answer.

### Fixed: the Bonjour files compile away on Linux (#33)

The Apple-only Bonjour files in `NetKitApple` are now conditionally compiled, so
`main`'s `linux-build` goes green again.

## 3.2.0 (2026-12-02): the portable target, Bonjour, and CoreKit 0.18.0

Minor. The public surface grows; nothing was removed.

### Added: a portable NetKit target with its own ratchet (#26)

`NetworkKit` is the portable target and now carries a ratchet of its own, so an
Apple-only import cannot drift into it unnoticed. Reachability is marked
deprecated here in favour of CoreKit's `ReachabilityProviding` — one protocol in
the portable target with `NWPathReachability` on Apple and
`GetifaddrsReachability` on POSIX, chosen by `CoreKitPlatformAssembly`.

A static-musl cross-build gate runs on the Mac agent, with no Linux runner.

### Added: Bonjour / mDNS (#27)

`BonjourNetworkBrowsing`, `BonjourNetworkBrowsingDelegate` and
`BonjourServiceResolving` as plain protocols in `NetKitApple`, with
`MDNSNWBrowser` and `MDNSAdvertiser` over `NWBrowser` as the Apple conformances.

**There is deliberately no Avahi arm.** Nothing on Linux discovers a service
today, and an implementation with no caller passes every unit test while
shipping nothing. When a Linux consumer needs mDNS, the protocols lift into
`NetworkKit` and an `AvahiBrowser` joins them behind the same seam — the shape
CoreKit 0.18.0 established for logging and reachability.

### Changed: CoreKit floor is 0.18.0

Raised from `0.16.0`. 0.18.0 is the release that carries the other half of spec
c8fa126c — `LoggingProviding`, `ReachabilityProviding` and the capacity probers
— which this target's own deprecation notes already refer to.

**This matters to consumers more than it looks.** The previously released
`v2.4.0` pins `FJ-Studios/CoreKit from: "0.1.0"`, and because
`FJ-Studios/CoreKit` is a GitHub transfer redirect to `obyw-one/CoreKit`, SwiftPM
saw two identities for one package and warned `'netkit': Conflicting identity for
corekit`. Any consumer still resolving `2.4.x` carries that warning; moving to
`3.2.0` clears it.

### Fixed: the logger subsystem is `one.obyw.netkit` (#27 review)

`MDNSAdvertiser` and `MDNSNWBrowser` used `com.fj-studios.netkit`, which matches
neither fleet convention — decision `fec0c02c` sets `eu.fj-studios.shikki.*` for
FJ-Studios and `one.obyw.<product>.*` for OBYW-ONE, and that string was `com.`.
Both now reference `NetKitQueueLabel.prefix`, the constant that already held the
correct value, rather than a third literal.

### Gate

`swift test --skip Live` at `d885715`, the commit this tag carries:

```
283 tests in 39 suites   PASSED
```

The live PocketBase suites are skipped: they require `NETKIT_POCKETBASE_URL` and
a running server via `scripts/pocketbase-live.sh`.

## [Unreleased]

## [3.1.0] — 2026-11-13

### Added

- **`NetworkService(decoder:)` and `NetworkService(decoderFactory:)` — the
  injectable decoder is back, additively.** 2.1.0 let a caller hand `NetworkService`
  a `JSONDecoder`; 2.4.0 dropped it and 3.0.0 decoded with a fixed PocketBase date
  strategy only. A consumer that decodes a snake_case API (fuzzy-swift's
  `.convertFromSnakeCase`) had no way left to say so. `NetworkService()` is
  unchanged. `JSONDecoder` is not `Sendable`, so `init(decoder:)` keeps a snapshot
  of its key, date, data and non-conforming-float strategies and builds a fresh
  decoder per request (`userInfo` is not carried; use `init(decoderFactory:)`).
- **`NetworkProtocol.injectedDecoder() -> JSONDecoder?`**, a requirement with a
  default of `nil`: existing conformers compile and behave as before. The `async`,
  closure and (in `NetKitApple`) Combine forms of `sendRequest` use it when set.

## [3.0.0] — 2026-11-11

One release for the four PRs merged since 2.4.0: the PocketBase client and config
endpoint with the Linux split (#18), `URLSessionS3Transport` (#20), the umami read
endpoints (#21) and the Apache-2.0 relicence (#19).

**Major, because it breaks source:** `NetworkProtocol.createRequest(endPoint:)` now
throws and `NetworkError` gains two cases (see "`createRequest` no longer crashes"),
and DLNA / SSDP / `NetworkMonitor` / the Combine `sendRequest` move to the new
`NetKitApple` product (see "Linux and the `NetKitApple` split"). A consumer on
`from: "2.x"` does not pick this up by itself; each change below says what to edit.

### Added

- **`PocketEndPoint` and `PocketClient` — a generic PocketBase client, beside
  `UmamiEndPoint`.** Records (list with filter / sort / expand / fields /
  `skipTotal`, view, create, update, delete), password login, token refresh,
  password reset (request + confirm) and custom routes, over an injected
  `PocketConfig` and `PocketTransport`.

  - **No default URL.** `PocketConfig` is validated at construction; a missing
    endpoint is `PocketConfigError.missingEndpoint`, never a fallback. It is not
    `Codable` (it can hold a credential) and redacts it from its descriptions.
  - **One typed error, with the server's own body.** `PocketError` keeps
    PocketBase's `{status, message, data}` error body and the raw bytes.
    `NetworkProtocol.sendRequest` cannot do this: it throws on a non-2xx status
    before returning the body. 401/403, and a 400 from a login or refresh, are
    `.authentication`. Nothing is swallowed.
  - **Typed models only.** `PocketListContainer`, `PocketAuthResponse`,
    `PocketErrorBody`, `PocketPayload` (over `CoreKit.JSONValue`),
    `PocketQuery`. PocketBase dates go through the fleet strategy.
  - **`PocketFilter.literal(_:)`** for a safe filter value. Interpolating a raw
    value is a filter injection (measured: `x' || title != '` matches every
    record). A backslash is refused: PocketBase 0.25.9 and 0.40.6 disagree on
    what it means.
  - **`decodePocketDateIfPresent(forKey:)`.** PocketBase serialises an unset
    date as `""`, which the fleet date strategy rejects, so a plain `Date?`
    fails the whole record.
  - **`MockPocketTransport`**, a scripted actor for tests of anything built on
    the client. A request with no queued reply fails loudly.
  - `PocketEndPoint` is also an `EndPoint`, so a consumer that calls
    `networkService.sendRequest(endpoint:)` keeps that call shape.

  Requests are built without `NetworkProtocol.createRequest`'s hazards: path
  segments and query values are percent-encoded, `..` and empty segments are
  refused, bodies carry `Content-Type: application/json` (the shared builder
  sends none, so URLSession labels the JSON `application/x-www-form-urlencoded`
  and PocketBase answers "Cannot be blank"), and an update is a PATCH (PocketBase
  has no PUT route for records: it answers 404).

  Verified against a real PocketBase (0.25.9, then 0.40.6) started by
  `scripts/pocketbase-live.sh -- kagami test --all --strict`.

- **`PocketConfigEndpoint` — CoreKit's `ConfigEndpoint` over PocketBase.**
  Fetches the server-driven `AppConfig` from a PocketBase collection (one
  record per app and environment, filtered with `PocketFilter.literal`),
  decoding `PocketListContainer<AppConfig>` from the snake_case record, throwing
  `ConfigEndpointError.notFound` when there is none and every other failure
  unchanged as a `PocketError`. The collection is injected; the bearer token is
  asked for on each fetch, so a refreshed login is picked up. Runs CoreKit's
  `ConfigEndpointConformance` over a fake server (offline) and over a real
  PocketBase 0.25.9 (live scope), and drives CoreKit's `AppConfigService`.

- **`URLSessionS3Transport`** — the `URLSession` transport for CoreKit's
  `S3ObjectStoreClient`, moved here from CoreKit (spec d3f8a1b2). CoreKit keeps
  `S3Transport`, `AWSSignatureV4` and the request/response types and ships no
  transport; the caller injects this one. Its two ends are pure functions
  (`urlRequest(for:)`, `response(data:response:operation:)`) and the loader is
  injected, so it is tested by return value, not by intercepting the network.
  New public type.

- **The umami READ endpoints**, extracted from the standalone UmamiKit
  (`shikki-io/UmamiKit`, which has no consumer and cannot build outside one
  machine). Reading an event back is what lets "did it land?" be asserted by a
  test instead of by a dashboard visit — a `200` from `/api/send` proves
  nothing, since umami answers `200 {"beep":"boop"}` when its bot filter
  discards an event.
  - `UmamiReadConfig` — endpoint, website id and an INJECTED bearer token. No URL
    is baked in. The token is redacted from `description`, `debugDescription`
    and `dump`.
  - `UmamiReadEndPoint` — `stats`, `pageViews`, `metrics`, `events`,
    `eventSeries`, `active`. Every case is a `GET` carrying the bearer.
  - `UmamiReadClient` — typed calls over any `NetworkProtocol`, plus
    `eventCount(named:in:)`.
  - `UmamiMetricRow`, `UmamiReadStats`, `UmamiEventPage` and friends.
  - Named `UmamiRead*` so nothing collides with `UmamiEndPoint`, `UmamiConfig`
    or `UmamiAnswer`.
- The send path is untouched and stays unauthenticated (BR-UMA-04):
  `UmamiEndPoint.track` accepts only a `UmamiConfig`, which a read token cannot
  be put into.

Not extracted from UmamiKit, on purpose: dashboards, A/B experiments, revenue,
attribution, the provisioner and `CMSClient` are product surface, not a network
kit's job.

### Changed

- **CoreKit is `https://github.com/obyw-one/CoreKit.git` from `0.16.0`** (was the
  `FJ-Studios` URL from `0.1.0`). `ConfigEndpoint` and its conformance suite shipped
  in 0.14.0; 0.16.0 is the first release without CoreKit's own
  `URLSessionS3Transport`. The test target gains `CoreKitTestSupport`. The one
  caller of the deprecated `Data.prettyJson` (a debug log line) now uses
  `prettyJSON()`.
- **Platforms: visionOS 1 added.** Whatever builds for iOS builds for visionOS;
  the macOS gate builds the package for macOS and the visionOS Simulator too.
- **Dispatch queue labels are `one.obyw.netkit.*`** (were `net.netkit.*`), from one
  `NetKitQueueLabel` enum instead of five literals.
- **The TypeScript sibling is `@obyw-one/netkit-web`, Apache-2.0** (was
  `@fj-studios/netkit-web`, MIT; never published under either name).
- **The macOS gate is one `kagami test --all --strict`** under
  `scripts/pocketbase-live.sh`, which now runs the official PocketBase binary
  (default 0.40.6, checksum-pinned) with no container and no system temp
  directory.
- **`UmamiEndPoint` and `UmamiReadEndPoint` are checked `Sendable`**, no longer
  `@unchecked`: every associated value is `Sendable`, so the compiler now proves it
  instead of being told to skip the check.
- **Licence: Apache-2.0** (was AGPL-3.0, #19). Libraries other people link are
  Apache-2.0; the copyright holder is OBYW.one SASU. See `NOTICE`.

### `createRequest` no longer crashes or drops a body (API change)

`NetworkProtocol.createRequest(endPoint:)` is now `throws(NetworkError)`.

- Before: a host/path that forms no URL hit `preconditionFailure` and crashed the
  app at runtime (nothing forces an endpoint to be well formed: the protocol has a
  default implementation), and a body that failed to encode was `try?`'d away, so the
  request went out WITHOUT its body. That is how a PocketBase login got a 400 "Cannot
  be blank" with no local error.
- Now: `NetworkError.invalidURL(description:)` names scheme, host and path (never the
  query), and `NetworkError.bodyEncodingFailed(_:)` carries the cause. A body that
  `JSONSerialization` would raise an Objective-C exception for (a `Date`, `NaN`) is
  checked first and reported the same way, instead of crashing. Nothing is sent.
- Every caller propagates it: the `async` and closure `sendRequest` (the closure gets
  `.failure`), `MockNetworkService` (nothing is captured), the Combine publisher
  (`Fail`), and so the Umami use case (`TrackUseCaseError.networkError`).
- `WebSocketClient`'s reconnect no longer reconnects after its sleep is cancelled.

**API break, listed:**
1. A direct caller of `createRequest(endPoint:)` must now write `try`.
2. `NetworkError` gains two cases (`invalidURL`, `bodyEncodingFailed`), so an
   exhaustive `switch` over it needs them (or a `default`).
3. An external conformer that implemented the old non-throwing `createRequest` still
   compiles (a non-throwing function satisfies a throwing requirement) but keeps
   its old behaviour; only the default implementation changed.

### Linux and the `NetKitApple` split

NetKit now builds on Linux. The Apple-only code moved to a second product,
**`NetKitApple`** (the way CoreKit keeps `CoreKitUI` apart): DLNA / SSDP
(`DLNABrowser`, `DLNAServer`, `SSDPAdvertiser`, `SSDPSearchResponder`,
`SSDPBrowser`, `ContentDirectory`, `DLNAMediaItem`, `SSDPMessage`),
`NetworkMonitor`, and the Combine publisher form of `sendRequest`. Every source
is wrapped in `#if canImport(Network)` / `canImport(Combine)`, so the module is
empty off Apple. The `NetKit` product (EndPoint, `NetworkProtocol`,
`NetworkService`, `MockNetworkService`, Umami, PocketBase, the config endpoint,
WebSocket) is platform-neutral. `.woodpecker/linux-build.yml` runs the build and
the offline suites on `swift:6.3-jammy`.

**What changes for an Apple consumer**

- Using DLNA, SSDP or `NetworkMonitor`: add the `NetKitApple` product to the
  target's dependencies and `import NetKitApple` (no other source change).
- Using the Combine form `sendRequest(endpoint:type:) -> AnyPublisher`: it is no
  longer a `NetworkProtocol` requirement but an extension in `NetKitApple`;
  `import NetKitApple`. A custom conformer that implemented it keeps compiling
  (it is now an ordinary method), but a call through `any NetworkProtocol` runs
  the extension's URLSession implementation.
- `DLNAServer.onReady` is now `@Sendable` (it is called from the server's queue).
- Added: `MockNetworkService.response(for:)`, `ContentDirectory.isEmpty`.
- Everything else is source-compatible.

### Concurrency

No `@unchecked Sendable` remains in `Sources/`.

- `MockNetworkService`, `ContentDirectory`, `SSDPAdvertiser`,
  `SSDPSearchResponder`, `SSDPBrowser`, `DLNABrowser`, `DLNAServer`: mutable
  state is one value behind the platform's own Sendable lock
  (`OSAllocatedUnfairLock`; `Synchronization.Mutex` off Apple for the mock), so
  the compiler checks the claim. Delegates and callbacks are called outside the
  lock. These classes were racy before: `start()`, `stop()`, `servers` and `port`
  touched state from the caller's thread while the Network callbacks wrote it on
  a queue. Restarting now cancels the previous connection or listener instead of
  leaking it.
- `DLNAServer.ChunkState` is gone: the byte count left to send travels by value
  through each chunk's completion handler.
- `UmamiEndPoint` never needed `@unchecked`: its payload is `UmamiConfig` and
  `[String: String]`, both Sendable.

### Notes

- `EndPoint.swift`, `WebSocketClient.swift` and the tests import
  `FoundationNetworking` where `URLRequest` is used.
- The PocketBase files and the whole core build and pass their offline tests on
  Linux (Swift 6.3).

## [2.4.0] — 2026-10-28

### Added

- **`UmamiAnswer.beep` and `UmamiAnswer.acceptance`** — a 2xx is not a
  delivery.

  umami answers HTTP **200** with `{"beep":"boop"}` when its bot filter
  DISCARDS an event. Before this release that body decoded to the same all-nil
  `UmamiAnswer` as a genuine acceptance, so **no consumer could tell them
  apart** — the information was destroyed at decode, and no amount of
  consumer-side policy could recover it.

  `acceptance` returns `.accepted` / `.botRejected` / `.unrecognised`.
  Rejection is checked first, so a discard can never read as delivered because
  some other key happened to be present.

### Fixed

- **The v2.2.1 header was wrong, and it was the most expensive sentence in the
  file.** It said `/api/send` answering with a bare token, `{}` or an empty
  body meant "every one of those … the event was ACCEPTED". A consumer
  following this type's own documentation would ack a bot-rejection and delete
  the payload. That is exactly what shikki did (shikki#1862), losing a
  telemetry buffer before the cause was found on 2026-10-28.

### Notes

- **Additive and non-breaking.** `beep` defaults to `nil`, so every pre-2.4.0
  caller compiles unchanged and classifies as it did. `T-ACC-07` pins that.
- Extracted from shikki#1864 at the operator's direction: what a body MEANS is
  the wire contract and is identical for every consumer, so it belongs here —
  WabiSabi uses this primitive too. What to DO about it (ack a journal, keep a
  payload) stays the consumer's policy, which this type's header has always
  reserved correctly.
- Measured against a live umami on 2026-10-28, six User-Agent variants: every
  one lacking an OS token came back `{"beep":"boop"}` with HTTP 200.

## [2.3.0] — 2026-10-28

### Added

- **`UmamiEndPoint.track(name:)`** — an optional top-level `name`, emitted only
  when set. This is the key that promotes a `/api/send` row from a PAGEVIEW to
  a named CUSTOM EVENT, and it is what umami's Events view groups by. Until
  now there was no parameter to emit it: `body` wrote `title` and `url` and
  nothing else that could carry an event name.

  That shape is right for a mobile app — a screen IS a page — and wrong for a
  CLI, where the verb is the event and every invocation otherwise lands as an
  unnamed pageview no funnel can group.

  Measured against a live umami, 2026-10-28, the same payload twice one key
  apart: with `"name"` it is accepted and appears under Events; without, the
  same answer and the same session, and it stays a pageview. So `name` is a
  documented top-level key and does NOT provoke the HTTP 500 that `os` and
  `browser` do there — which is why those two keep their regression comments
  in `body` and this one needs none.

  Additive and non-breaking: every pre-2.3.0 caller is byte-identical.
  `T-NAME-02` asserts the key is absent by default, because emitting an empty
  name would silently reclassify every existing screen view as a custom event.
  `T-NAME-03` asserts adding a name adds exactly one key and removes none.

  Found by shikki spec `9e1c4a77` W3 (shikki-io/shikki#1864), which could name
  its own events and then had nowhere to put the name on the wire. The gap had
  been there since v1.0.0 — zero occurrences of a top-level `name` in any tag
  `v1.0.0..v2.2.1`. Reported upstream rather than forked or vendored.

### Added

- **Umami primitive** (`Sources/NetworkKit/Umami/`): upstreamed the umami wire
  contract from WabiSabi. The new API is Foundation-only — the app-specific
  helpers (`Env.current.trackingHost`, `DeviceInfo.*`) are gone; every value
  is injected by the caller (BR-UMA-01, BR-UMA-02).
  - `UmamiConfig` — validated at `init` (scheme `https`, or `http` with an
    explicit `allowInsecureHTTP: true`; non-empty host). Invalid endpoints
    throw `UmamiConfigError` at construction rather than silently killing
    telemetry at flush time (BR-UMA-03).
  - `UmamiEndPoint.track(config:url:title:referrer:tag:params:)` — the
    endpoint carries its config, so the enum has no global state.
    `Authorization` is opt-in via `UmamiConfig.authorization`; `/api/send`
    sends none by default (BR-UMA-04). `os` and `browser` remain OUT of the
    top-level payload (kept as a regression test — umami returns HTTP 500).
  - `UmamiAnswer` — typed response (`cache`, `sessionId`, `visitId`).
  - `UmamiTrackUseCase(networkService:config:)` — routes through the
    injected `NetworkProtocol` and maps any `NetworkError` to
    `TrackUseCaseError.networkError`.
  - `TrackUseCaseProtocol` / `TrackInfoProtocol` / `TrackUseCaseError` —
    the test seam consumers use (single HTTP protocol, no second one).

### Notes

- No changes to existing types. `NetKit` product membership is unchanged;
  the new sources are added to the same `NetKit` target.
- Existing consumers stay on the `EndPoint` / `NetworkProtocol` surface;
  the umami primitive is additive.

## Prior history

See git log for changes before the CHANGELOG was introduced.
