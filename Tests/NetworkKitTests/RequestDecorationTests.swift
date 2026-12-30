//
//  RequestDecorationTests.swift
//  NetworkKitTests
//

import CoreKit
import Foundation
import Testing
@testable import NetKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Fixtures

/// Reports what it was offered by putting it back in the headers, so a test can assert on the
/// request itself. No shared mutable state, so the decorator stays a plain `Sendable` value.
private struct EchoDecorator: RequestDecorating {
    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        var echoed = ["X-Seen-Method": request.method, "X-Seen-Path": request.path]
        if let query = request.query { echoed["X-Seen-Query"] = query }
        if let body = request.body { echoed["X-Seen-Body"] = body.base64EncodedString() }
        return echoed
    }
}

private struct FixedDecorator: RequestDecorating {
    var headersToAdd: [String: String]

    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        headersToAdd
    }
}

private struct FailingDecorator: RequestDecorating {
    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        throw NetworkError.unknown(RequestDecorationFailure(reason: "no device credential"))
    }
}

/// Adds a header only for one path, so registering it in the shared container cannot change a
/// request built by a test running at the same time.
private struct SentinelDecorator: RequestDecorating {
    let sentinelPath: String

    func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
        request.path == sentinelPath ? ["X-Container": "resolved"] : [:]
    }
}

/// A conformer whose decorator is pinned, so a test never has to write to the shared container.
private struct PinnedService: NetworkProtocol {
    let decorator: (any RequestDecorating)?

    func requestDecorator() -> (any RequestDecorating)? { decorator }

    func sendRequest<T: Decodable & Sendable>(endpoint: EndPoint) async throws -> T {
        throw NetworkError.invalidData
    }

    func sendRequest<T: Decodable>(endpoint: EndPoint, resultHandler: @escaping @Sendable (Result<T, NetworkError>) -> Void) {
        resultHandler(.failure(.invalidData))
    }
}

private struct Payload: Encodable, Sendable {
    let name: String
}

private struct TypedTestEndPoint: TypedEndPoint {
    var host: String = "api.example.com"
    var apiPath: String = "/api/v1"
    var path: String = "/users"
    var method: RequestMethod = .POST
    var header: [String: String]?
    var requestBody: Payload?
    var queryItems: [URLQueryItem] = []
}

// MARK: - Tests

@Suite("Request decoration — the network layer decorates what it sends")
struct RequestDecorationTests {

    // MARK: EndPoint path

    @Test("No decorator leaves the request exactly as the endpoint described it")
    func noDecoratorAddsNothing() throws {
        let request = try PinnedService(decorator: nil).createRequest(endPoint: TestEndPoint())
        #expect(request.allHTTPHeaderFields == ["Authorization": "Bearer token123"])
    }

    @Test("A decorator's headers reach the request")
    func decoratorHeadersAreApplied() throws {
        let sut = PinnedService(decorator: FixedDecorator(headersToAdd: ["X-Signature": "sig"]))
        let request = try sut.createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "X-Signature") == "sig")
    }

    @Test("Headers the endpoint set survive decoration")
    func endpointHeadersSurvive() throws {
        let sut = PinnedService(decorator: FixedDecorator(headersToAdd: ["X-Signature": "sig"]))
        let request = try sut.createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token123")
    }

    @Test("The decorator sees the bytes that will be sent, not the dictionary they came from")
    func decoratorSeesFinalBody() throws {
        var endPoint = TestEndPoint()
        endPoint.method = .POST
        endPoint.bodyFields = ["name": .string("laptop")]

        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: endPoint)

        let sent = try #require(request.httpBody)
        #expect(request.value(forHTTPHeaderField: "X-Seen-Body") == sent.base64EncodedString())
    }

    @Test("A request with no body offers nil, not empty data")
    func decoratorSeesNilBodyWhenThereIsNone() throws {
        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: TestEndPoint())
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "X-Seen-Body") == nil)
    }

    @Test("The path the decorator sees carries the apiPath prefix")
    func decoratorSeesPrefixedPath() throws {
        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "X-Seen-Path") == "/api/v1/users")
    }

    @Test("The query is offered, so a signature can bind it")
    func decoratorSeesQuery() throws {
        var endPoint = TestEndPoint()
        endPoint.queryFields = ["id": .string("42")]

        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: endPoint)

        #expect(request.value(forHTTPHeaderField: "X-Seen-Query") == "id=42")
    }

    @Test("No query means nil, not an empty string")
    func decoratorSeesNilQueryWhenThereIsNone() throws {
        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "X-Seen-Query") == nil)
    }

    @Test("The method is offered uppercase, as it appears on the request line")
    func decoratorSeesUppercaseMethod() throws {
        let request = try PinnedService(decorator: EchoDecorator()).createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "X-Seen-Method") == "GET")
    }

    @Test("A decorator that cannot sign stops the request — it is never sent unsigned")
    func decorationFailureRefusesToSend() {
        let sut = PinnedService(decorator: FailingDecorator())
        #expect(throws: NetworkError.self) {
            try sut.createRequest(endPoint: TestEndPoint())
        }
    }

    @Test("The refusal keeps the decorator's typed cause, so it is not just 'something failed'")
    func decorationFailureKeepsItsCause() {
        do {
            _ = try PinnedService(decorator: FailingDecorator()).createRequest(endPoint: TestEndPoint())
            Issue.record("the request was built despite the decorator failing")
        } catch {
            guard case .unknown(let cause) = error,
                  let decoration = cause as? RequestDecorationFailure
            else {
                Issue.record("expected .unknown carrying a RequestDecorationFailure, got \(error)")
                return
            }
            #expect(decoration.reason == "no device credential")
        }
    }

    @Test("A decorator header wins over an endpoint header of the same name")
    func decoratorOverridesEndpointHeader() throws {
        let sut = PinnedService(
            decorator: FixedDecorator(headersToAdd: ["Authorization": "Signature keyid=abc"]))
        let request = try sut.createRequest(endPoint: TestEndPoint())
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Signature keyid=abc")
    }

    @Test("NoRequestDecoration adds nothing")
    func noOpDecoratorAddsNothing() throws {
        let request = try PinnedService(decorator: NoRequestDecoration())
            .createRequest(endPoint: TestEndPoint())
        #expect(request.allHTTPHeaderFields == ["Authorization": "Bearer token123"])
    }

    @Test("The default decorator comes from the CoreKit container")
    func containerSuppliesTheDefault() throws {
        let sentinel = "/container-probe-\(UUID().uuidString)"
        Container.default.registerInstance(
            SentinelDecorator(sentinelPath: sentinel) as any RequestDecorating,
            for: (any RequestDecorating).self)
        defer { Container.default.remove((any RequestDecorating).self) }

        var endPoint = TestEndPoint()
        endPoint.apiPath = ""
        endPoint.path = sentinel

        let request = try NetworkService().createRequest(endPoint: endPoint)

        #expect(request.value(forHTTPHeaderField: "X-Container") == "resolved")
    }

    // MARK: TypedEndPoint path
    //
    // Typed endpoints are built by a second, separate method. A seam applied to only one of the
    // two would leave TypedNetworkClient sending undecorated — for a signature, unsigned —
    // requests, and nothing in the untyped tests above would notice.

    @Test("A typed endpoint request is decorated too")
    func typedRequestIsDecorated() throws {
        let sut = PinnedService(decorator: FixedDecorator(headersToAdd: ["X-Signature": "sig"]))
        let request = try sut.createRequest(typedEndPoint: TypedTestEndPoint())
        #expect(request.value(forHTTPHeaderField: "X-Signature") == "sig")
    }

    @Test("A typed endpoint offers the encoded body, not the value it came from")
    func typedRequestOffersEncodedBody() throws {
        var endPoint = TypedTestEndPoint()
        endPoint.requestBody = Payload(name: "laptop")

        let request = try PinnedService(decorator: EchoDecorator())
            .createRequest(typedEndPoint: endPoint)

        let sent = try #require(request.httpBody)
        #expect(request.value(forHTTPHeaderField: "X-Seen-Body") == sent.base64EncodedString())
    }

    @Test("A typed endpoint offers its path and query")
    func typedRequestOffersPathAndQuery() throws {
        var endPoint = TypedTestEndPoint()
        endPoint.queryItems = [URLQueryItem(name: "id", value: "42")]

        let request = try PinnedService(decorator: EchoDecorator())
            .createRequest(typedEndPoint: endPoint)

        #expect(request.value(forHTTPHeaderField: "X-Seen-Path") == "/api/v1/users")
        #expect(request.value(forHTTPHeaderField: "X-Seen-Query") == "id=42")
    }

    @Test("A typed request is refused when it cannot be signed")
    func typedRequestRefusedWhenDecorationFails() {
        let sut = PinnedService(decorator: FailingDecorator())
        #expect(throws: NetworkError.self) {
            try sut.createRequest(typedEndPoint: TypedTestEndPoint())
        }
    }
}
