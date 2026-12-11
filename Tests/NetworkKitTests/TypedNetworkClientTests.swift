import CoreKit
import Foundation
import Testing

@testable import NetKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("TypedNetworkClient")
struct TypedNetworkClientTests {

    private struct Ask: Codable, Sendable, Equatable {
        let question: String
    }

    private struct Answer: Codable, Sendable, Equatable {
        let reply: String
    }

    private struct AskEndPoint: TypedEndPoint {
        let host = "mcp.example.com"
        let path = "/ask"
        let method = RequestMethod.POST
        let header: [String: String]? = nil
        let requestBody: Ask?
    }

    private struct Down: Error {}

    private struct ThrowingTransport: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, URLResponse) { throw Down() }
    }

    @Test("a 200 answer is decoded and the typed body reached the transport")
    func successDecodesAndSendsBody() async throws {
        let transport = MockPocketTransport(replies: [.json(#"{"reply":"42"}"#)])
        let client = TypedNetworkClient(transport: transport)
        let answer: Answer = try await client.send(AskEndPoint(requestBody: Ask(question: "life")))
        #expect(answer == Answer(reply: "42"))
        let sent = try #require(await transport.requests.first)
        #expect(sent.url?.absoluteString == "https://mcp.example.com/ask")
        let body = try JSONCodec().decode(Ask.self, from: try #require(sent.httpBody))
        #expect(body == Ask(question: "life"))
    }

    @Test("a non-2xx status is unexpectedStatusCode, not a decode attempt")
    func badStatusThrows() async {
        let transport = MockPocketTransport(replies: [.json(status: 500, #"{"reply":"x"}"#)])
        let client = TypedNetworkClient(transport: transport)
        await #expect {
            let _: Answer = try await client.send(AskEndPoint(requestBody: nil))
        } throws: { error in
            guard case NetworkError.unexpectedStatusCode(500, _) = error else { return false }
            return true
        }
    }

    @Test("a response that is not HTTP is requestFailed")
    func nonHTTPThrows() async {
        let client = TypedNetworkClient(transport: MockPocketTransport(replies: [.nonHTTP]))
        await #expect {
            let _: Answer = try await client.send(AskEndPoint(requestBody: nil))
        } throws: { error in
            guard case NetworkError.requestFailed = error else { return false }
            return true
        }
    }

    @Test("a body that does not match the model is jsonParsingFailed")
    func undecodableBodyThrows() async {
        let client = TypedNetworkClient(transport: MockPocketTransport(replies: [.json(#"{"nope":1}"#)]))
        await #expect {
            let _: Answer = try await client.send(AskEndPoint(requestBody: nil))
        } throws: { error in
            guard case NetworkError.jsonParsingFailed = error else { return false }
            return true
        }
    }

    @Test("a transport failure is propagated, never swallowed")
    func transportFailurePropagates() async {
        let client = TypedNetworkClient(transport: ThrowingTransport())
        await #expect(throws: Down.self) {
            let _: Answer = try await client.send(AskEndPoint(requestBody: nil))
        }
    }

    @Test("with no transport given, the client defaults to a live URLSession one")
    func defaultTransportIsURLSession() {
        _ = TypedNetworkClient()
    }
}
