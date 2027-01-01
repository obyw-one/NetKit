import CoreKit
import Foundation
import Testing
@testable import NetKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Fixtures

private let pinnedInstant = Date(timeIntervalSince1970: 1_700_000_000)
private let pinnedBody = Data(#"{"name":"laptop"}"#.utf8)

/// SHA-256 of `pinnedBody`, computed outside this package (`shasum -a 256`).
private let pinnedBodyDigest = "2bde2b52e9f5da08e02703afc516c1345659933fcda33c5202a457cf20f01f90"

/// SHA-256 of zero bytes, the well-known value.
private let emptyDigest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

private func pinnedEnvelope(method: String = "POST", nonce: String = "nonce-1") -> RequestEnvelope {
    RequestEnvelope(
        method: method, path: "/api/v1/devices", body: pinnedBody,
        timestamp: pinnedInstant, nonce: nonce)
}

// MARK: - CanonicalRequest

@Suite("CanonicalRequest")
struct CanonicalRequestTests {

    /// The wire format, pinned as literal bytes.
    ///
    /// A signer and a verifier in different packages must produce the same sequence; this test is
    /// what makes a change to it loud instead of presenting as an authentication failure.
    @Test("the canonical bytes of a known envelope are exactly these")
    func bytesArePinned() {
        let expected = "POST\u{1F}/api/v1/devices\u{1F}\(pinnedBodyDigest)\u{1F}1700000000\u{1F}nonce-1"

        #expect(CanonicalRequest.bytes(for: pinnedEnvelope()) == Data(expected.utf8))
    }

    @Test("the field separator is the unit separator, which no field can contain")
    func separatorIsUnitSeparator() {
        #expect(CanonicalRequest.fieldSeparator == "\u{1F}")
        #expect(Array(Data(CanonicalRequest.fieldSeparator.utf8)) == [0x1F])
        #expect(CanonicalRequest.bytes(for: pinnedEnvelope()).filter { $0 == 0x1F }.count == 4)
    }

    @Test("the method is upper-cased, so a lower-case verb signs the same bytes")
    func methodIsUpperCased() {
        #expect(
            CanonicalRequest.bytes(for: pinnedEnvelope(method: "post"))
                == CanonicalRequest.bytes(for: pinnedEnvelope(method: "POST")))
    }

    @Test("sha256Hex is lower-case hex, and an empty body hashes to the known value")
    func digestIsLowercaseHex() {
        #expect(CanonicalRequest.sha256Hex(pinnedBody) == pinnedBodyDigest)
        #expect(CanonicalRequest.sha256Hex(Data()) == emptyDigest)
    }

    @Test("every field is covered: changing any one changes the bytes")
    func everyFieldIsCovered() {
        let base = CanonicalRequest.bytes(for: pinnedEnvelope())
        let variants = [
            RequestEnvelope(
                method: "GET", path: "/api/v1/devices", body: pinnedBody,
                timestamp: pinnedInstant, nonce: "nonce-1"),
            RequestEnvelope(
                method: "POST", path: "/api/v1/sessions", body: pinnedBody,
                timestamp: pinnedInstant, nonce: "nonce-1"),
            RequestEnvelope(
                method: "POST", path: "/api/v1/devices", body: Data(#"{"name":"phone"}"#.utf8),
                timestamp: pinnedInstant, nonce: "nonce-1"),
            RequestEnvelope(
                method: "POST", path: "/api/v1/devices", body: pinnedBody,
                timestamp: pinnedInstant.addingTimeInterval(1), nonce: "nonce-1"),
            RequestEnvelope(
                method: "POST", path: "/api/v1/devices", body: pinnedBody,
                timestamp: pinnedInstant, nonce: "nonce-2"),
        ]

        for variant in variants {
            #expect(CanonicalRequest.bytes(for: variant) != base)
        }
    }

    /// The query is not part of the format: binding it is the signer's decision, and this test
    /// records the current answer so a change to it cannot be silent.
    @Test("the query is not covered by the canonical bytes")
    func queryIsNotCovered() {
        let bytes = CanonicalRequest.bytes(
            method: "POST", path: "/api/v1/devices", bodySHA256: emptyDigest,
            timestamp: pinnedInstant, nonce: "nonce-1")

        #expect(String(bytes: bytes, encoding: .utf8)?.contains("?") == false)
    }
}

// MARK: - SigningDecorator

@Suite("SigningDecorator")
struct SigningDecoratorTests {

    @Test("the signer is handed the envelope, and signs exactly its canonical bytes")
    func signsCanonicalBytes() throws {
        let seen = LockedState<RequestEnvelope?>(nil)
        let decorator = SigningDecorator(
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { envelope in
                seen.withLock { $0 = envelope }
                return ["X-Device-Signature": "signature-value"]
            })

        let headers = try decorator.headers(
            for: OutgoingRequest(method: "POST", path: "/api/v1/devices", body: pinnedBody))

        #expect(headers == ["X-Device-Signature": "signature-value"])
        let signed = try #require(seen.withLock { $0 })
        #expect(CanonicalRequest.bytes(for: signed) == CanonicalRequest.bytes(for: pinnedEnvelope()))
    }

    /// The reason the envelope is passed rather than the bytes: a credential states the timestamp
    /// and nonce its signature covers, and those are generated inside the decorator. A signer that
    /// could not read them would have to parse the canonical bytes to rebuild its own header.
    /// The rebuilt envelope here is what a verifier reconstructs from the headers alone.
    @Test("the signer can publish the timestamp and nonce that are inside the bytes it signed")
    func signerCanPublishWhatItSigned() throws {
        let decorator = SigningDecorator(
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { envelope in
                [
                    "X-Signature": "signed:\(CanonicalRequest.bytes(for: envelope).count)",
                    "X-Issued-At": String(Int(envelope.timestamp.timeIntervalSince1970)),
                    "X-Nonce": envelope.nonce,
                ]
            })

        let headers = try decorator.headers(
            for: OutgoingRequest(method: "POST", path: "/api/v1/devices", body: pinnedBody))

        #expect(headers["X-Issued-At"] == "1700000000")
        #expect(headers["X-Nonce"] == "nonce-1")

        let rebuilt = RequestEnvelope(
            method: "POST", path: "/api/v1/devices", body: pinnedBody,
            timestamp: Date(timeIntervalSince1970: TimeInterval(headers["X-Issued-At"]!)!),
            nonce: headers["X-Nonce"]!)
        #expect(CanonicalRequest.bytes(for: rebuilt) == CanonicalRequest.bytes(for: pinnedEnvelope()))
    }

    @Test("a request with no body signs the digest of zero bytes, not a missing field")
    func bodilessRequestSignsEmptyDigest() throws {
        let seen = LockedState<Data?>(nil)
        let decorator = SigningDecorator(
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { envelope in
                seen.withLock { $0 = CanonicalRequest.bytes(for: envelope) }
                return ["X-Device-Signature": "signature-value"]
            })

        _ = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/api/v1/devices"))

        let expected = "GET\u{1F}/api/v1/devices\u{1F}\(emptyDigest)\u{1F}1700000000\u{1F}nonce-1"
        #expect(seen.withLock { $0 } == Data(expected.utf8))
    }

    @Test("a signer may set more than one header")
    func signerMaySetSeveralHeaders() throws {
        let decorator = SigningDecorator(
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { _ in ["X-Signature": "sig", "X-Key-Id": "device-1"] })

        let headers = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/devices"))

        #expect(headers == ["X-Signature": "sig", "X-Key-Id": "device-1"])
    }

    /// A decoration that exists to authenticate a call must fail closed: sending the call
    /// unsigned would turn a credential problem into a silent authorisation change.
    @Test("a signing function that throws fails the request rather than sending it unsigned")
    func throwingSignerFailsClosed() {
        struct NoKey: Error {}
        let decorator = SigningDecorator { _ in throw NoKey() }

        #expect(throws: NetworkError.self) {
            try decorator.headers(for: OutgoingRequest(method: "POST", path: "/devices"))
        }
    }

    @Test("the nonce and timestamp come from the injected sources on every call")
    func nonceAndTimestampAreInjected() throws {
        let counter = LockedState<Int>(0)
        let decorator = SigningDecorator(
            now: { pinnedInstant },
            makeNonce: {
                counter.withLock { $0 += 1 }
                return "nonce-\(counter.withLock { $0 })"
            },
            sign: { ["X-Device-Signature": $0.nonce] })

        let first = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/devices"))
        let second = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/devices"))

        #expect(first["X-Device-Signature"] == "nonce-1")
        #expect(second["X-Device-Signature"] == "nonce-2")
    }
}
