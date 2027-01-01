import CoreKit
import Foundation

/// What a signature covers: one request, reduced to the bytes two parties must agree on.
///
/// Built from an ``OutgoingRequest`` by a decorator, and rebuilt from the received request by a
/// verifier. Keeping the fields together means a new one is added in a single place and enters
/// the signature everywhere, rather than being forgotten at one of the two call sites.
public struct RequestEnvelope: Sendable, Equatable {
    public let method: String
    public let path: String
    public let body: Data
    public let timestamp: Date
    public let nonce: String

    public init(method: String, path: String, body: Data, timestamp: Date, nonce: String) {
        self.method = method
        self.path = path
        self.body = body
        self.timestamp = timestamp
        self.nonce = nonce
    }
}

/// The byte sequence a request signature is computed over.
///
/// This type carries no key and performs no cryptography: it defines the *format* both ends of a
/// signed exchange must produce identically. The signing algorithm, the key and its custody
/// belong to the package that owns the identity — see ``SigningDecorator`` for the seam.
///
/// It lives here because the client that signs and the server that verifies must agree byte for
/// byte, and a second implementation on either side is a second chance to disagree. The failure
/// would present as an authentication bug rather than as the drift it is.
public enum CanonicalRequest {
    /// The separator between fields: a unit separator cannot appear in a method, a path, a hex
    /// digest, a decimal timestamp or a nonce, so no field can be made to impersonate two.
    public static let fieldSeparator = "\u{1F}"

    /// The exact bytes a signature covers, in a fixed order.
    ///
    /// Every field is load-bearing. Without the path a signature for one resource authorises
    /// another; without the body hash the body can be swapped; without the timestamp and the
    /// nonce yesterday's request still verifies.
    ///
    /// The query is deliberately absent: see ``OutgoingRequest/query`` for why binding it is a
    /// decision for the signer rather than a property of this format.
    public static func bytes(
        method: String, path: String, bodySHA256: String, timestamp: Date, nonce: String
    ) -> Data {
        let parts = [
            method.uppercased(), path, bodySHA256,
            String(Int(timestamp.timeIntervalSince1970)), nonce,
        ]
        return Data(parts.joined(separator: fieldSeparator).utf8)
    }

    /// The bytes covering `envelope`, with its body hashed by ``sha256Hex(_:)``.
    public static func bytes(for envelope: RequestEnvelope) -> Data {
        bytes(
            method: envelope.method, path: envelope.path, bodySHA256: sha256Hex(envelope.body),
            timestamp: envelope.timestamp, nonce: envelope.nonce)
    }

    /// SHA-256 of a body, lowercase hex.
    public static func sha256Hex(_ body: Data) -> String { ContentHash.sha256(body) }
}
