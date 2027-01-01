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

    @Test("the decorator signs exactly the canonical bytes of the request it is given")
    func signsCanonicalBytes() throws {
        let seen = LockedState<Data?>(nil)
        let decorator = SigningDecorator(
            headerField: "X-Device-Signature",
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { bytes in
                seen.withLock { $0 = bytes }
                return "signature-value"
            })

        let headers = try decorator.headers(
            for: OutgoingRequest(method: "POST", path: "/api/v1/devices", body: pinnedBody))

        #expect(headers == ["X-Device-Signature": "signature-value"])
        #expect(seen.withLock { $0 } == CanonicalRequest.bytes(for: pinnedEnvelope()))
    }

    @Test("a request with no body signs the digest of zero bytes, not a missing field")
    func bodilessRequestSignsEmptyDigest() throws {
        let seen = LockedState<Data?>(nil)
        let decorator = SigningDecorator(
            headerField: "X-Device-Signature",
            now: { pinnedInstant },
            makeNonce: { "nonce-1" },
            sign: { bytes in
                seen.withLock { $0 = bytes }
                return "signature-value"
            })

        _ = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/api/v1/devices"))

        let expected = "GET\u{1F}/api/v1/devices\u{1F}\(emptyDigest)\u{1F}1700000000\u{1F}nonce-1"
        #expect(seen.withLock { $0 } == Data(expected.utf8))
    }

    /// A decoration that exists to authenticate a call must fail closed: sending the call
    /// unsigned would turn a credential problem into a silent authorisation change.
    @Test("a signing function that throws fails the request rather than sending it unsigned")
    func throwingSignerFailsClosed() {
        struct NoKey: Error {}
        let decorator = SigningDecorator(headerField: "X-Device-Signature") { _ in throw NoKey() }

        #expect(throws: NetworkError.self) {
            try decorator.headers(for: OutgoingRequest(method: "POST", path: "/devices"))
        }
    }

    @Test("the nonce and timestamp come from the injected sources on every call")
    func nonceAndTimestampAreInjected() throws {
        let counter = LockedState<Int>(0)
        let decorator = SigningDecorator(
            headerField: "X-Device-Signature",
            now: { pinnedInstant },
            makeNonce: {
                counter.withLock { $0 += 1 }
                return "nonce-\(counter.withLock { $0 })"
            },
            sign: { String(bytes: $0, encoding: .utf8) ?? "" })

        let first = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/devices"))
        let second = try decorator.headers(for: OutgoingRequest(method: "GET", path: "/devices"))

        #expect(first["X-Device-Signature"]?.hasSuffix("nonce-1") == true)
        #expect(second["X-Device-Signature"]?.hasSuffix("nonce-2") == true)
    }
}
