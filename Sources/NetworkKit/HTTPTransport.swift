import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one seam between a typed NetKit client and the network: it returns the bytes and the response untouched and
/// leaves the judgement (status, decode) to the caller.
///
/// It has the same shape as ``PocketTransport``, so ``URLSessionPocketTransport`` and ``MockPocketTransport`` already
/// conform (below) and serve as the live implementation and the test stub; no sibling is added.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSessionPocketTransport: HTTPTransport {}
extension MockPocketTransport: HTTPTransport {}

/// The live transport for a typed client: a `URLSession`, injected so a test or a caller can swap it.
public typealias URLSessionHTTPTransport = URLSessionPocketTransport
