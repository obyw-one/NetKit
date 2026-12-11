import CoreKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends a ``TypedEndPoint`` over an injected ``HTTPTransport`` and decodes the answer.
///
/// Both collaborators are protocol-typed constructor parameters with a resolving default (a live `URLSession`
/// transport and the stock ``NetworkService``); a test passes a ``MockPocketTransport`` and never touches the network.
public struct TypedNetworkClient: Sendable {
    private let transport: any HTTPTransport
    private let network: any NetworkProtocol

    public init(
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        network: any NetworkProtocol = NetworkService()
    ) {
        self.transport = transport
        self.network = network
    }

    /// Builds the request, sends it, requires a 2xx/3xx status, and decodes the body into `Response`.
    public func send<Response: Decodable & Sendable>(_ endPoint: some TypedEndPoint) async throws -> Response {
        let request = try network.createRequest(typedEndPoint: endPoint)
        let (data, response) = try await transport.send(request)
        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.requestFailed(description: "Unexpected HTTP answer")
        }
        guard 200..<400 ~= http.statusCode else {
            throw NetworkError.unexpectedStatusCode(
                http.statusCode,
                headers: http.allHeaderFields.map(String.init(describing:)).joined(separator: "\n"))
        }
        return try network.decodeResponse(data)
    }
}
