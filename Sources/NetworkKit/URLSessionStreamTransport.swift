//
//  URLSessionStreamTransport.swift
//  NetworkKit
//
//  The live conformances for `HTTPStreamTransport` and `HTTPDownloadTransport`.
//  This file and `URLSessionPocketTransport` are the only places in a fleet
//  repo that may name `URLSession`; everything else goes through the seams.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streams a response body with `URLSession.bytes(for:)`.
public struct URLSessionStreamTransport: HTTPStreamTransport {
    private let session: URLSession
    private let chunkBytes: Int

    /// - Parameters:
    ///   - session: defaults to `URLSession.shared`.
    ///   - chunkBytes: how many bytes to gather before yielding one chunk.
    ///     Larger trades latency for fewer continuation resumes.
    public init(session: URLSession = .shared, chunkBytes: Int = 4096) {
        self.session = session
        self.chunkBytes = max(1, chunkBytes)
    }

    public func open(_ request: URLRequest) async throws -> (HTTPByteStream, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        let chunkBytes = self.chunkBytes
        let stream = HTTPByteStream { continuation in
            let task = Task {
                var buffer = Data()
                buffer.reserveCapacity(chunkBytes)
                do {
                    for try await byte in bytes {
                        buffer.append(byte)
                        if buffer.count >= chunkBytes {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, response)
    }
}

/// Downloads to a file with `URLSession`, reporting progress and resuming.
public struct URLSessionDownloadTransport: HTTPDownloadTransport {
    private let configuration: URLSessionConfiguration

    /// - Parameter configuration: defaults to `.default`. A session is built
    ///   per call because a progress delegate belongs to one transfer.
    public init(configuration: URLSessionConfiguration = .default) {
        self.configuration = configuration
    }

    public func download(
        _ request: URLRequest,
        resumeData: Data? = nil,
        onProgress: @Sendable @escaping (HTTPDownloadProgress) -> Void
    ) async throws -> (URL, URLResponse) {
        let delegate = ProgressDelegate(onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (url, response) = try await {
                if let resumeData {
                    return try await session.download(resumeFrom: resumeData, delegate: nil)
                }
                return try await session.download(for: request, delegate: nil)
            }()
            return (url, response)
        } catch {
            let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            throw HTTPDownloadError.interrupted(resumeData: resume, underlying: error)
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
            onProgress(
                HTTPDownloadProgress(
                    receivedBytes: totalBytesWritten,
                    expectedBytes: totalBytesExpectedToWrite == NSURLSessionTransferSizeUnknown
                        ? nil
                        : totalBytesExpectedToWrite
                )
            )
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {}
    }
}
