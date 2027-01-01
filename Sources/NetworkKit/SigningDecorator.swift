import Foundation

/// Signs every outgoing request with a caller-supplied function, over ``CanonicalRequest`` bytes.
///
/// The network layer owns the bytes and never the key: `sign` receives the ``RequestEnvelope``
/// and returns the headers to set, so the key, the algorithm and the custody stay in the package
/// that owns the identity. That is what lets this ship without a cryptography dependency, and it
/// is also the reason a key cannot leak into a networking type by accident.
///
/// The whole envelope is handed over, not only the bytes, because a credential usually has to
/// state the timestamp and nonce that are inside the signature. Those are generated here, so a
/// signer given only the bytes would have to parse them back out of the canonical format — which
/// is the coupling this type exists to remove. For the same reason the signer returns a header
/// set rather than one value: a scheme that sends a key id or an algorithm alongside the
/// signature needs more than one field.
///
/// Pair it with ``RequestDecorationChain`` to run beside other decorators.
public struct SigningDecorator: RequestDecorating {
    private let sign: @Sendable (RequestEnvelope) throws -> [String: String]
    private let now: @Sendable () -> Date
    private let makeNonce: @Sendable () -> String

    /// - Parameters:
    ///   - now: injected so a test can pin the timestamp the signature covers.
    ///   - makeNonce: injected for the same reason. A fresh value per request is what lets a
    ///     verifier's replay ledger reject a second use.
    ///   - sign: receives the envelope being signed and returns the headers to set. Sign
    ///     ``CanonicalRequest/bytes(for:)`` of that envelope, and read the timestamp and nonce
    ///     from it for whatever the credential has to carry. Throwing fails the request closed
    ///     rather than sending it unsigned.
    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        makeNonce: @escaping @Sendable () -> String = { UUID().uuidString },
        sign: @escaping @Sendable (RequestEnvelope) throws -> [String: String]
    ) {
        self.now = now
        self.makeNonce = makeNonce
        self.sign = sign
    }

    public func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        let envelope = RequestEnvelope(
            method: request.method,
            path: request.path,
            body: request.body ?? Data(),
            timestamp: now(),
            nonce: makeNonce())
        do {
            return try sign(envelope)
        } catch {
            throw .unknown(RequestDecorationFailure(reason: "\(error)"))
        }
    }
}
