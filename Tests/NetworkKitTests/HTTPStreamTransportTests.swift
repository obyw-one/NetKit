import class CoreKit.LockedState
import Foundation
import Testing
@testable import NetKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("HTTPStreamTransport — the body arrives in pieces, and the pieces are the hard part")
struct HTTPStreamTransportTests {

    private func collect(_ stream: HTTPByteStream) async throws -> Data {
        var out = Data()
        for try await chunk in stream { out.append(chunk) }
        return out
    }

    private var request: URLRequest {
        URLRequest(url: URL(string: "https://example.test")!)
    }

    @Test("the chunks re-assemble to the whole body, in order")
    func reassembles() async throws {
        let sut = MockStreamTransport(chunks: [Data("hel".utf8), Data("lo w".utf8), Data("orld".utf8)])
        let (stream, _) = try await sut.open(request)
        #expect(try await collect(stream) == Data("hello world".utf8))
    }

    @Test("a token split across two chunks is still one token once re-assembled")
    func splitMidToken() async throws {
        let sut = MockStreamTransport(chunks: [Data("data: {\"del".utf8), Data("ta\":\"hi\"}\n".utf8)])
        let (stream, _) = try await sut.open(request)
        let text = String(bytes: try await collect(stream), encoding: .utf8)
        #expect(text == "data: {\"delta\":\"hi\"}\n")
    }

    @Test("the response is available before any chunk is consumed")
    func responseFirst() async throws {
        let expected = HTTPURLResponse(
            url: URL(string: "https://example.test")!,
            statusCode: 429,
            httpVersion: nil,
            headerFields: nil
        )!
        let sut = MockStreamTransport(chunks: [Data("ignored".utf8)], response: expected)
        let (_, response) = try await sut.open(request)
        #expect((response as? HTTPURLResponse)?.statusCode == 429)
    }

    @Test("a mid-stream failure throws after the chunks that did arrive")
    func failsMidStream() async throws {
        let sut = MockStreamTransport(
            chunks: [Data("one".utf8), Data("two".utf8), Data("three".utf8)],
            failAfter: 2,
            error: URLError(.networkConnectionLost)
        )
        let (stream, _) = try await sut.open(request)
        var received = Data()
        var threw = false
        do {
            for try await chunk in stream { received.append(chunk) }
        } catch {
            threw = true
        }
        #expect(threw)
        #expect(received == Data("onetwo".utf8))
    }

    @Test("an empty body finishes without yielding a chunk")
    func emptyBody() async throws {
        let sut = MockStreamTransport(chunks: [])
        let (stream, _) = try await sut.open(request)
        #expect(try await collect(stream).isEmpty)
    }
}

@Suite("HTTPDownloadTransport — progress, and what happens when it stops part-way")
struct HTTPDownloadTransportTests {

    private var request: URLRequest {
        URLRequest(url: URL(string: "https://example.test")!)
    }

    @Test("progress steps arrive in order and the file holds the body")
    func reportsProgress() async throws {
        let steps = [
            HTTPDownloadProgress(receivedBytes: 5, expectedBytes: 10),
            HTTPDownloadProgress(receivedBytes: 10, expectedBytes: 10),
        ]
        let seen = LockedState<[HTTPDownloadProgress]>([])
        let sut = MockDownloadTransport(body: Data("payload".utf8), steps: steps)
        let (url, _) = try await sut.download(
            request,
            resumeData: nil,
            onProgress: { progress in seen.withLock { $0.append(progress) } }
        )
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(seen.withLock { $0 } == steps)
        #expect(try Data(contentsOf: url) == Data("payload".utf8))
    }

    @Test("an unknown total yields no fraction rather than zero")
    func unknownTotal() {
        #expect(HTTPDownloadProgress(receivedBytes: 7, expectedBytes: nil).fraction == nil)
        #expect(HTTPDownloadProgress(receivedBytes: 7, expectedBytes: 0).fraction == nil)
    }

    @Test("fraction is clamped to 1 when more arrives than was promised")
    func clampsFraction() {
        #expect(HTTPDownloadProgress(receivedBytes: 30, expectedBytes: 10).fraction == 1)
    }

    @Test("an interrupted download carries the resume data back")
    func interruptedCarriesResume() async throws {
        let sut = MockDownloadTransport(
            failure: .interrupted(resumeData: Data("partial".utf8), underlying: URLError(.timedOut))
        )
        var carried: Data?
        do {
            _ = try await sut.download(request, resumeData: nil, onProgress: { _ in })
        } catch HTTPDownloadError.interrupted(let resumeData, _) {
            carried = resumeData
        }
        #expect(carried == Data("partial".utf8))
    }
}
