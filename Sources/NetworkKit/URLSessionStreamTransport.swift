//
//  URLSessionStreamTransport.swift
//  NetworkKit
//
//  The live conformances for `HTTPStreamTransport` and `HTTPDownloadTransport`.
//  This file and `URLSessionPocketTransport` are the only places in a fleet
//  repo that may name `URLSession`; everything else goes through the seams.
//
//  Both are built on `URLSessionDataDelegate` / `URLSessionDownloadDelegate`
//  and a continuation, NOT on `session.bytes(for:)` or `session.download(for:)`.
//  Those two conveniences are Darwin-only: swift-corelibs-foundation has
//  neither, nor `NSURLSessionDownloadTaskResumeData`. Measured on
//  swift:6.3-jammy, the image CI builds with. The delegate APIs exist on both
//  platforms, so ONE implementation serves both — which also means the code
//  Linux runs is the code macOS runs, rather than a second path nobody
//  exercises locally.
//

import CoreKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streams a response body as the network delivers it.
public struct URLSessionStreamTransport: HTTPStreamTransport {
    private let configuration: URLSessionConfiguration

    /// - Parameter configuration: defaults to `.default`. A session is built
    ///   per call because a delegate belongs to one transfer.
    public init(configuration: URLSessionConfiguration = .default) {
        self.configuration = configuration
    }

    /// Opens `request` and returns its body as it arrives.
    ///
    /// - Parameter request: what to send.
    /// - Returns: the body stream, and the response. The response is resolved
    ///   BEFORE any chunk reaches the stream, so a caller can refuse a 4xx
    ///   without consuming it. Chunks that arrive before the caller begins
    ///   iterating are replayed, not dropped.
    /// - Throws: the transport's error when the transfer fails before a
    ///   response arrives.
    public func open(_ request: URLRequest) async throws -> (HTTPByteStream, URLResponse) {
        let delegate = ByteStreamDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let stream = HTTPByteStream { continuation in
            delegate.attach(continuation)
            continuation.onTermination = { _ in session.invalidateAndCancel() }
        }
        let task = session.dataTask(with: request)
        task.resume()
        let response = try await delegate.awaitResponse()
        return (stream, response)
    }

}

/// Bridges `URLSessionDataDelegate` callbacks into an `HTTPByteStream`.
private final class ByteStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var continuation: HTTPByteStream.Continuation?
        var responseWaiter: CheckedContinuation<URLResponse, any Error>?
        var response: URLResponse?
        var failure: (any Error)?
        var pending: [Data] = []
        var finished = false
    }

    private let state = LockedState(State())

    /// What `attach` must replay and settle once the lock is released.
    private struct Handover {
        var drain: [Data]
        var failure: (any Error)?
        var finished: Bool
    }

    /// Who must be released when the transfer ends.
    private struct Settlement {
        var continuation: HTTPByteStream.Continuation?
        var waiter: CheckedContinuation<URLResponse, any Error>?
    }

    func attach(_ continuation: HTTPByteStream.Continuation) {
        let handover = state.withLock { s -> Handover in
            s.continuation = continuation
            let pending = s.pending
            s.pending = []
            return Handover(drain: pending, failure: s.failure, finished: s.finished)
        }
        for chunk in handover.drain { continuation.yield(chunk) }
        if handover.finished { continuation.finish(throwing: handover.failure) }
    }

    func awaitResponse() async throws -> URLResponse {
        try await withCheckedThrowingContinuation { waiter in
            let resolved = state.withLock { s -> Result<URLResponse, any Error>? in
                if let response = s.response { return .success(response) }
                if let failure = s.failure { return .failure(failure) }
                s.responseWaiter = waiter
                return nil
            }
            switch resolved {
            case .success(let response): waiter.resume(returning: response)
            case .failure(let error): waiter.resume(throwing: error)
            case nil: break
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let waiter = state.withLock { s -> CheckedContinuation<URLResponse, any Error>? in
            s.response = response
            defer { s.responseWaiter = nil }
            return s.responseWaiter
        }
        waiter?.resume(returning: response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let continuation = state.withLock { s -> HTTPByteStream.Continuation? in
            if s.continuation == nil { s.pending.append(data) }
            return s.continuation
        }
        continuation?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let settlement = state.withLock { s -> Settlement in
            s.failure = error
            s.finished = true
            defer { s.responseWaiter = nil }
            return Settlement(
                continuation: s.continuation,
                waiter: s.response == nil ? s.responseWaiter : nil
            )
        }
        settlement.continuation?.finish(throwing: error)
        if let waiter = settlement.waiter {
            waiter.resume(throwing: error ?? URLError(.badServerResponse))
        }
        session.finishTasksAndInvalidate()
    }
}

/// Downloads to a file, reporting progress, and resumes where it can.
public struct URLSessionDownloadTransport: HTTPDownloadTransport {
    /// The key `URLSession` files resume data under. Spelled here because
    /// `NSURLSessionDownloadTaskResumeData` is not declared on Linux.
    private static let resumeDataKey = "NSURLSessionDownloadTaskResumeData"

    private let configuration: URLSessionConfiguration

    /// - Parameter configuration: defaults to `.default`.
    public init(configuration: URLSessionConfiguration = .default) {
        self.configuration = configuration
    }

    /// Fetches `request` to a file, reporting progress as bytes arrive.
    ///
    /// - Parameters:
    ///   - request: what to fetch.
    ///   - resumeData: from a previous interrupted attempt, or nil.
    ///   - onProgress: called as bytes arrive. `expectedBytes` is nil when the
    ///     server sends no `Content-Length`.
    /// - Returns: a file the CALLER owns and must move or delete, and the
    ///   response. The file is moved out of `URLSession`'s temporary location
    ///   before this returns, because that location is deleted as soon as the
    ///   session's handler returns.
    /// - Throws: ``HTTPDownloadError/interrupted(resumeData:underlying:)``,
    ///   carrying resume data when the server supports continuing.
    public func download(
        _ request: URLRequest,
        resumeData: Data? = nil,
        onProgress: @Sendable @escaping (HTTPDownloadProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        let delegate = ProgressDelegate(onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                let handler: @Sendable (URL?, URLResponse?, (any Error)?) -> Void = { url, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let url, let response else {
                        continuation.resume(throwing: HTTPDownloadError.noFileProduced)
                        return
                    }
                    let kept = URL(fileURLWithPath: NSTemporaryDirectory())
                        .appending(path: "netkit-download-\(UUID().uuidString)")
                    do {
                        try FileManager.default.moveItem(at: url, to: kept)
                        continuation.resume(returning: (kept, response))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                let task = resumeData.map { session.downloadTask(withResumeData: $0, completionHandler: handler) }
                    ?? session.downloadTask(with: request, completionHandler: handler)
                task.resume()
            }
        } catch let error as HTTPDownloadError {
            throw error
        } catch {
            throw HTTPDownloadError.interrupted(
                resumeData: (error as NSError).userInfo[Self.resumeDataKey] as? Data,
                underlying: error
            )
        }
    }

    /// Forwards `URLSession`'s byte counts as `HTTPDownloadProgress`.
    private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
        private let onProgress: @Sendable (HTTPDownloadProgress) -> Void

        init(onProgress: @Sendable @escaping (HTTPDownloadProgress) -> Void) {
            self.onProgress = onProgress
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let expected = totalBytesExpectedToWrite == NSURLSessionTransferSizeUnknown
                ? nil
                : totalBytesExpectedToWrite
            onProgress(HTTPDownloadProgress(receivedBytes: totalBytesWritten, expectedBytes: expected))
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {}
    }
}
