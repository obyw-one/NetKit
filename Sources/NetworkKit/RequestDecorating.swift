import CoreKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One request as it will go on the wire, offered to a decorator before it is sent.
///
/// The values are final: `body` is the encoded bytes the request will carry, not the dictionary
/// they came from, and `path` already has the endpoint's `apiPath` prefix applied. A decorator
/// that signs a request must see exactly what the server will receive, or the signature it
/// produces covers something else.
public struct OutgoingRequest: Sendable, Equatable {
    /// Uppercase HTTP method, as it appears on the request line.
    public let method: String

    /// Absolute path, `apiPath` prefix included, without scheme, host or query.
    public let path: String

    /// Percent-encoded query string without the leading `?`, or `nil` when there is none.
    ///
    /// Offered separately because a signature over `path` alone does not bind the query: the
    /// same signature then authorises `?id=1` and `?id=2`. A decorator that needs that binding
    /// must cover this field; one that does not can ignore it.
    public let query: String?

    /// The exact bytes of the body, or `nil` for a request without one.
    public let body: Data?

    /// Host the request is addressed to, lowercased, or `nil` when the URL carries none.
    ///
    /// Present so a decorator can refuse to act off its own origin. A credential is scoped to the
    /// party it authenticates to; without the host a decorator cannot tell the home node from a
    /// third-party analytics or auth endpoint, and a global decorator would hand that party a
    /// device signature it has no business holding.
    public let host: String?

    public init(
        method: String, path: String, query: String? = nil, body: Data? = nil, host: String? = nil
    ) {
        self.method = method.uppercased()
        self.path = path
        self.query = query
        self.body = body
        self.host = host?.lowercased()
    }
}

/// Supplies headers that are a function of the request itself.
///
/// This is the seam for anything a caller would otherwise have to remember beside every call —
/// device signatures above all. A signature built next to the request is a signature that can be
/// forgotten, built from the wrong bytes, or built from a body that is later re-encoded; putting
/// it here means the network layer signs what it sends, and a caller cannot get it wrong by
/// omission.
///
/// Conformers must be pure with respect to the request: given the same ``OutgoingRequest`` they
/// may return different headers (a timestamp and nonce change every call) but must not mutate
/// anything the request depends on.
public protocol RequestDecorating: Sendable {
    /// Headers to add to the request, keyed by field name.
    ///
    /// - Throws: ``NetworkError/unknown(_:)`` carrying a ``RequestDecorationFailure`` when the
    ///   headers cannot be produced. The request is then NOT sent: a decoration that exists to
    ///   authenticate a call must fail closed, because sending the call unsigned would turn a
    ///   credential problem into a silent authorisation change. The cause stays typed inside
    ///   `.unknown` rather than becoming a new `NetworkError` case, which would break every
    ///   exhaustive switch in the fleet for one error.
    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String]
}

/// Why a decorator could not produce headers. Carried as the cause of
/// ``NetworkError/unknown(_:)``.
public struct RequestDecorationFailure: Error, CustomStringConvertible, Sendable, Equatable {
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public var description: String { "request decoration failed: \(reason)" }
}

/// The decorator used when a deployment registers none: adds nothing.
///
/// Returning no headers rather than being absent keeps the unconfigured path on the same code
/// path as the configured one, so the "no decorator" case is exercised by the same tests.
public struct NoRequestDecoration: RequestDecorating {
    public init() {}

    public func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] { [:] }
}

/// Applies several decorators in declared order.
///
/// The container holds one instance per type, so registering a second decorator REPLACES the
/// first rather than adding to it — a deployment that registered a device signer silently lost
/// whatever else was decorating its requests. Composition is therefore explicit: the composition
/// root builds the chain in the order it wants and registers that.
///
/// Two decorators setting the same header field is a configuration error, not a precedence
/// question. The chain refuses rather than picking a winner: whichever rule it picked would be
/// wrong half the time, and the losing decorator would appear to work. The comparison is
/// case-insensitive, as HTTP field names are — two decorators disagreeing only in case is the
/// same collision wearing a disguise.
public struct RequestDecorationChain: RequestDecorating {
    public let decorators: [any RequestDecorating]

    public init(_ decorators: [any RequestDecorating]) {
        self.decorators = decorators
    }

    public func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        var merged: [String: String] = [:]
        for decorator in decorators {
            let added = try decorator.headers(for: request)
            for (field, value) in added {
                let existing = merged.first { $0.key.lowercased() == field.lowercased() }
                if let existing {
                    throw NetworkError.unknown(
                        RequestDecorationFailure(
                            reason: """
                                two decorators set the header '\(field)': \
                                '\(existing.value)' then '\(value)'
                                """))
                }
                merged[field] = value
            }
        }
        return merged
    }
}

/// Restricts a decorator to the hosts it is a credential for.
///
/// A decorator resolved from the container applies to EVERY request the app makes, including the
/// ones that go to other people's servers. Wrapping is how a credential stays where it belongs:
/// off its hosts this adds nothing, so the third party never sees the header at all rather than
/// receiving one it is expected to ignore.
///
/// A request with NO host adds nothing either. That fails closed: an unparsed URL is the case
/// where the decorator cannot prove it is talking to its own server.
public struct HostScopedDecoration: RequestDecorating {
    public let hosts: Set<String>
    public let wrapped: any RequestDecorating

    public init(hosts: Set<String>, wrapping wrapped: any RequestDecorating) {
        self.hosts = Set(hosts.map { $0.lowercased() })
        self.wrapped = wrapped
    }

    public func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        guard let host = request.host, hosts.contains(host) else { return [:] }
        return try wrapped.headers(for: request)
    }
}

extension NetworkProtocol {
    /// Applies the decorator to a request both builders have finished assembling.
    ///
    /// Shared rather than written at each call site: ``EndPoint`` and ``TypedEndPoint`` build
    /// requests separately, and a decoration applied to only one of them is a path that silently
    /// sends undecorated requests — which, for a signature, is a path that sends unsigned ones.
    func decorating(_ request: URLRequest, path: String, query: String?) throws(NetworkError) -> URLRequest {
        guard let decorator = requestDecorator() else { return request }
        let outgoing = OutgoingRequest(
            method: request.httpMethod ?? RequestMethod.GET.rawValue,
            path: path,
            query: query,
            body: request.httpBody,
            host: request.url?.host)
        let added = try decorator.headers(for: outgoing)
        var decorated = request
        for (field, value) in added {
            decorated.setValue(value, forHTTPHeaderField: field)
        }
        return decorated
    }
}
