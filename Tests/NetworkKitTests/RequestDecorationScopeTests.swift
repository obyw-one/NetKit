import CoreKit
import Foundation
import Testing

@testable import NetKit

@Suite("RequestDecorationChain and host scope")
struct RequestDecorationScopeTests {

    private struct FixedDecorator: RequestDecorating {
        let field: String
        let value: String
        func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
            [field: value]
        }
    }

    private struct FailingDecorator: RequestDecorating {
        func headers(for request: OutgoingRequest) throws(NetworkError) -> [String: String] {
            throw NetworkError.unknown(RequestDecorationFailure(reason: "no device credential"))
        }
    }

    private func request(host: String?) -> OutgoingRequest {
        OutgoingRequest(method: "get", path: "/api/x", host: host)
    }

    @Test("T-1 — a chain applies every decorator, in order, instead of the last one winning")
    func chainAppliesAll() throws {
        let chain = RequestDecorationChain([
            FixedDecorator(field: "X-A", value: "1"),
            FixedDecorator(field: "X-B", value: "2"),
        ])

        let headers = try chain.headers(for: request(host: "home.test"))

        #expect(headers == ["X-A": "1", "X-B": "2"])
    }

    @Test("T-2 — two decorators setting one header is refused, not silently resolved")
    func collisionFailsClosed() {
        let chain = RequestDecorationChain([
            FixedDecorator(field: "X-Same", value: "first"),
            FixedDecorator(field: "X-Same", value: "second"),
        ])

        #expect(throws: NetworkError.self) {
            try chain.headers(for: request(host: "home.test"))
        }
    }

    @Test("T-3 — the collision check is case-insensitive, as HTTP field names are")
    func collisionIsCaseInsensitive() {
        let chain = RequestDecorationChain([
            FixedDecorator(field: "X-Same", value: "first"),
            FixedDecorator(field: "x-same", value: "second"),
        ])

        #expect(throws: NetworkError.self) {
            try chain.headers(for: request(host: "home.test"))
        }
    }

    @Test("T-4 — a failing decorator fails the whole chain rather than being skipped")
    func chainFailsClosed() {
        let chain = RequestDecorationChain([
            FixedDecorator(field: "X-A", value: "1"),
            FailingDecorator(),
        ])

        #expect(throws: NetworkError.self) {
            try chain.headers(for: request(host: "home.test"))
        }
    }

    @Test("T-5 — an empty chain adds nothing and does not throw")
    func emptyChainIsNoop() throws {
        #expect(try RequestDecorationChain([]).headers(for: request(host: "home.test")).isEmpty)
    }

    @Test("T-6 — a host-scoped decorator signs its own host")
    func scopedDecoratorSignsItsHost() throws {
        let scoped = HostScopedDecoration(
            hosts: ["home.test"],
            wrapping: FixedDecorator(field: "X-Device-Signature", value: "sig"))

        let headers = try scoped.headers(for: request(host: "home.test"))

        #expect(headers["X-Device-Signature"] == "sig")
    }

    @Test("T-7 — a Umami request carries no X-Device-Signature")
    func thirdPartyRequestIsNotSigned() throws {
        let scoped = HostScopedDecoration(
            hosts: ["home.test"],
            wrapping: FixedDecorator(field: "X-Device-Signature", value: "sig"))

        let headers = try scoped.headers(for: request(host: "umami.example.test"))

        #expect(headers["X-Device-Signature"] == nil)
        #expect(headers.isEmpty)
    }

    @Test("T-8 — a request with no host is not signed either")
    func unknownHostIsNotSigned() throws {
        let scoped = HostScopedDecoration(
            hosts: ["home.test"],
            wrapping: FixedDecorator(field: "X-Device-Signature", value: "sig"))

        #expect(try scoped.headers(for: request(host: nil)).isEmpty)
    }

    @Test("T-9 — host matching ignores case on both sides")
    func hostMatchIsCaseInsensitive() throws {
        let scoped = HostScopedDecoration(
            hosts: ["Home.Test"],
            wrapping: FixedDecorator(field: "X-S", value: "sig"))

        #expect(try scoped.headers(for: request(host: "HOME.TEST")).count == 1)
    }

    @Test("T-10 — off-host, a failing decorator is never consulted")
    func offHostDoesNotConsultWrapped() throws {
        let scoped = HostScopedDecoration(hosts: ["home.test"], wrapping: FailingDecorator())

        #expect(try scoped.headers(for: request(host: "umami.example.test")).isEmpty)
    }

    // MARK: Through the real builder

    private struct ScopedService: NetworkProtocol {
        let decorator: (any RequestDecorating)?
        func requestDecorator() -> (any RequestDecorating)? { decorator }
        func sendRequest<T: Decodable & Sendable>(endpoint: EndPoint) async throws -> T {
            throw NetworkError.invalidData
        }

        func sendRequest<T: Decodable>(
            endpoint: EndPoint,
            resultHandler: @escaping @Sendable (Result<T, NetworkError>) -> Void
        ) { resultHandler(.failure(.invalidData)) }
    }

    @Test("T-13 — end to end, a third-party endpoint gets no signature header")
    func endToEndThirdPartyUnsigned() throws {
        let signer = HostScopedDecoration(
            hosts: ["home.test"],
            wrapping: FixedDecorator(field: "X-Device-Signature", value: "sig"))
        let service = ScopedService(decorator: signer)

        let umami = try service.createRequest(endPoint: TestEndPoint(host: "umami.example.test"))
        let home = try service.createRequest(endPoint: TestEndPoint(host: "home.test"))

        #expect(umami.value(forHTTPHeaderField: "X-Device-Signature") == nil)
        #expect(home.value(forHTTPHeaderField: "X-Device-Signature") == "sig")
    }

    @Test("T-11 — the builder puts the request's host on OutgoingRequest")
    func builderCarriesHost() {
        let outgoing = OutgoingRequest(method: "POST", path: "/p", host: "API.Example.Test")

        #expect(outgoing.host == "api.example.test")
        #expect(outgoing.method == "POST")
    }
}
