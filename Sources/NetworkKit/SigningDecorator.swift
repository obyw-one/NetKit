import Foundation

/// Signs every outgoing request with a caller-supplied function, over ``CanonicalRequest`` bytes.
///
/// The network layer owns the bytes and never the key: `sign` receives the canonical bytes and
/// returns the header value, so the key, the algorithm and the custody stay in the package that
/// owns the identity. That is what lets this ship without a cryptography dependency, and it is
/// also the reason a key cannot leak into a networking type by accident.
///
/// Pair it with ``RequestDecorationChain`` to run beside other decorators.
public struct SigningDecorator: RequestDecorating {
    /// The header field the credential is presented in.
    public let headerField: String

    private let sign: @Sendable (Data) throws -> String
    private let now: @Sendable () -> Date
    private let makeNonce: @Sendable () -> String

    /// - Parameters:
    ///   - headerField: the field the returned credential is set on.
    ///   - now: injected so a test can pin the timestamp the signature covers.
    ///   - makeNonce: injected for the same reason. A fresh value per request is what lets a
    ///     verifier's replay ledger reject a second use.
    ///   - sign: receives the canonical bytes and returns the header value. Throwing fails the
    ///     request closed rather than sending it unsigned.
    public init(
        headerField: String,
        now: @escaping @Sendable () -> Date = { Date() },
        makeNonce: @escaping @Sendable () -> String = { UUID().uuidString },
        sign: @escaping @Sendable (Data) throws -> String
    ) {
        self.headerField = headerField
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
            return [headerField: try sign(CanonicalRequest.bytes(for: envelope))]
        } catch {
            throw .unknown(RequestDecorationFailure(reason: "\(error)"))
        }
    }
}
