import CoreKit
import Foundation
import Testing

@testable import NetKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("TypedEndPoint")
struct TypedEndPointTests {

    private struct CallBody: Codable, Sendable, Equatable {
        let name: String
        let arguments: [String: String]
    }

    private struct CallEndPoint: TypedEndPoint {
        let host = "mcp.example.com"
        let path = "/tools/call"
        let method = RequestMethod.POST
        let header: [String: String]? = ["Content-Type": "application/json"]
        let requestBody: CallBody?
    }

    private struct ListEndPoint: TypedEndPoint {
        let host = "mcp.example.com"
        let path = "/tools/list"
        let method = RequestMethod.GET
        let header: [String: String]? = nil
        let requestBody: NoRequestBody? = nil
    }

    private struct SearchEndPoint: TypedEndPoint {
        let host = "api.example.com"
        let path = "/search"
        let method = RequestMethod.GET
        let header: [String: String]? = nil
        let requestBody: NoRequestBody? = nil
        let queryItems: [URLQueryItem]
    }

    private struct Refusal: Error {}

    private struct Unencodable: Encodable, Sendable {
        func encode(to encoder: Encoder) throws {
            throw Refusal()
        }
    }

    private struct BrokenEndPoint: TypedEndPoint {
        let host = "mcp.example.com"
        let path = "/x"
        let method = RequestMethod.POST
        let header: [String: String]? = nil
        let requestBody: Unencodable? = Unencodable()
    }

    private let network = NetworkService()

    @Test("a typed body is encoded through the fleet codec into the request")
    func typedBodyIsEncoded() throws {
        let sent = CallBody(name: "search", arguments: ["q": "cats"])
        let request = try network.createRequest(typedEndPoint: CallEndPoint(requestBody: sent))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://mcp.example.com/tools/call")
        let decoded = try JSONCodec().decode(CallBody.self, from: try #require(request.httpBody))
        #expect(decoded == sent)
    }

    @Test("an endpoint with no body sends none")
    func noBodyIsNil() throws {
        let request = try network.createRequest(typedEndPoint: ListEndPoint())
        #expect(request.httpBody == nil)
        #expect(request.httpMethod == "GET")
    }

    @Test("an optional body left nil sends none")
    func nilBodyIsNil() throws {
        let request = try network.createRequest(typedEndPoint: CallEndPoint(requestBody: nil))
        #expect(request.httpBody == nil)
    }

    @Test("a body that cannot be encoded is a bodyEncodingFailed, never a dropped body")
    func unencodableBodyThrows() {
        #expect {
            _ = try network.createRequest(typedEndPoint: BrokenEndPoint())
        } throws: { error in
            guard case NetworkError.bodyEncodingFailed = error else { return false }
            return true
        }
    }

    @Test("query items are sent in the order given, percent-encoded")
    func queryItemsKeepOrderAndEncoding() throws {
        let items = [URLQueryItem(name: "q", value: "a b&c"), URLQueryItem(name: "page", value: "2")]
        let request = try network.createRequest(typedEndPoint: SearchEndPoint(queryItems: items))
        #expect(request.url?.absoluteString == "https://api.example.com/search?q=a%20b%26c&page=2")
    }

    @Test("an endpoint that declares no query items sends no query")
    func noQueryItemsSendsNoQuery() throws {
        let request = try network.createRequest(typedEndPoint: ListEndPoint())
        #expect(request.url?.query == nil)
    }
}
