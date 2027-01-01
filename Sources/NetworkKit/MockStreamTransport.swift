//
//  MockStreamTransport.swift
//  NetworkKit
//
//  Test doubles for the streaming seams, so a suite never reaches the network.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Replays a scripted body, in the chunks the test declares.
///
/// Chunk boundaries are part of the fixture: a caller that re-assembles lines
/// or SSE events must be provable against a split that falls mid-token, which
/// is the case a live server produces and a single-chunk stub never does.
public struct MockStreamTransport: HTTPStreamTransport {
    private let chunks: [Data]
    private let response: URLResponse
    private let failAfter: Int?
    private let error: (any Error)?

    /// - Parameters:
    ///   - chunks: yielded in order.
    ///   - response: returned before any chunk, so status can be judged first.
    ///   - failAfter: yield this many chunks, then throw. nil finishes normally.
    ///   - error: what to throw; ignored when `failAfter` is nil.
    public init(
        chunks: [Data],
        response: URLResponse? = nil,
        failAfter: Int? = nil,
        error: (any Error)? = nil
    ) {
        self.chunks = chunks
        self.response = response ?? URLResponse.unremarkablePlaceholder
        self.failAfter = failAfter
        self.error = error
    }

    public func open(_ request: URLRequest) async throws -> (HTTPByteStream, URLResponse) {
        let chunks = self.chunks
        let failAfter = self.failAfter
        let error = self.error
        let stream = HTTPByteStream { continuation in
            for (index, chunk) in chunks.enumerated() {
                if let failAfter, index >= failAfter {
                    continuation.finish(throwing: error ?? URLError(.networkConnectionLost))
                    return
                }
                continuation.yield(chunk)
            }
            if let failAfter, failAfter <= chunks.count, error != nil {
                continuation.finish(throwing: error ?? URLError(.networkConnectionLost))
                return
            }
            continuation.finish()
        }
        return (stream, response)
    }
}

/// Reports a scripted progress sequence and produces a file of known contents.
public struct MockDownloadTransport: HTTPDownloadTransport {
    private let body: Data
    private let steps: [HTTPDownloadProgress]
    private let response: URLResponse
    private let failure: HTTPDownloadError?

    /// - Parameters:
    ///   - body: written to the produced file.
    ///   - steps: handed to `onProgress` in order before the file is produced.
    ///   - response: returned alongside the file.
    ///   - failure: thrown instead of producing a file. Use
    ///     `.interrupted(resumeData:underlying:)` to exercise a resume.
    public init(
        body: Data = Data(),
        steps: [HTTPDownloadProgress] = [],
        response: URLResponse? = nil,
        failure: HTTPDownloadError? = nil
    ) {
        self.body = body
        self.steps = steps
        self.response = response ?? URLResponse.unremarkablePlaceholder
        self.failure = failure
    }

    public func download(
        _ request: URLRequest,
        resumeData: Data? = nil,
        onProgress: @Sendable @escaping (HTTPDownloadProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        for step in steps { onProgress(step) }
        if let failure { throw failure }
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "mock-download-\(UUID().uuidString)")
        try body.write(to: url)
        return (url, response)
    }
}

/// The response a mock returns when the test says nothing about it.
///
/// Built with the non-failable `URLResponse` initialiser rather than
/// `HTTPURLResponse()`: swift-corelibs-foundation declares no no-argument
/// initialiser, so the convenient spelling compiles on Darwin and fails on
/// Linux. A test that cares about the status passes its own `HTTPURLResponse`.
private extension URLResponse {
    static let unremarkablePlaceholder = URLResponse(
        url: FileManager.default.temporaryDirectory,
        mimeType: nil,
        expectedContentLength: -1,
        textEncodingName: nil
    )
}
