import CoreKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An endpoint whose request body is a typed `Encodable` value instead of a `[String: Any]` dictionary.
///
/// It shares the route description with ``EndPoint`` through ``RequestDescribing`` and adds the typed body and the query items;
/// ``NetworkProtocol/createRequest(typedEndPoint:)`` (sent by ``TypedNetworkClient``) encodes it through the fleet codec, and a value that cannot be
/// encoded is `NetworkError.bodyEncodingFailed`, never a silently dropped body.
public protocol TypedEndPoint: RequestDescribing {
    associatedtype RequestBody: Encodable & Sendable
    var requestBody: RequestBody? { get }
    /// The query items, in the order they are sent; none by default.
    var queryItems: [URLQueryItem] { get }
}

public extension TypedEndPoint {
    var queryItems: [URLQueryItem] { [] }
}

/// The body type of an endpoint that sends none.
public struct NoRequestBody: Encodable, Sendable {
    public init() {}
}

public extension NetworkProtocol {
    /// The request for a typed endpoint; the body goes through the fleet codec and a body that cannot be encoded is
    /// `NetworkError.bodyEncodingFailed`.
    func createRequest(typedEndPoint: some TypedEndPoint) throws(NetworkError) -> URLRequest {
        var urlComponents = URLComponents()
        urlComponents.scheme = typedEndPoint.scheme
        urlComponents.host = typedEndPoint.host
        urlComponents.port = typedEndPoint.port
        urlComponents.path = typedEndPoint.apiPath + typedEndPoint.path
        if !typedEndPoint.queryItems.isEmpty {
            urlComponents.queryItems = typedEndPoint.queryItems
        }
        guard let url = urlComponents.url else {
            throw .invalidURL(description: "scheme '\(typedEndPoint.scheme)', host '\(typedEndPoint.host)', path '\(typedEndPoint.apiPath + typedEndPoint.path)'")
        }
        var request = URLRequest(url: url)
        request.httpMethod = typedEndPoint.method.rawValue
        request.allHTTPHeaderFields = typedEndPoint.header
        if let value = typedEndPoint.requestBody {
            do {
                request.httpBody = try JSONCodec().encode(value)
            } catch {
                throw .bodyEncodingFailed(error)
            }
        }
        return try decorating(
            request, path: urlComponents.path, query: urlComponents.percentEncodedQuery)
    }
}
