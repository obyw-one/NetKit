//
//  HTTPStreamTransport.swift
//  NetworkKit
//
//  The streaming counterparts to `HTTPTransport`.
//
//  `HTTPTransport.send` returns `(Data, URLResponse)` — the whole body, once it
//  has all arrived. Two jobs cannot be expressed that way: reading a response
//  while it is still being written (server-sent events), and fetching a file
//  too large to hold in memory while reporting how far it has got. Callers that
//  needed either reached for `URLSession` directly, which is what these two
//  protocols exist to stop.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A response body delivered in the chunks the network produced, in order.
///
/// Chunks carry no framing: a line, an SSE event or a JSON document may arrive
/// split across two of them, or several may arrive in one. Re-assembly belongs
/// to the caller, which is the only layer that knows the format.
public typealias HTTPByteStream = AsyncThrowingStream<Data, any Error>

/// How much of a download has arrived.
///
/// `expectedBytes` is nil when the server sent no `Content-Length`, which is
/// normal for a chunked response — a caller showing a bar must handle it rather
/// than assume zero.
public struct HTTPDownloadProgress: Sendable, Equatable {
    public let receivedBytes: Int64
    public let expectedBytes: Int64?

    public init(receivedBytes: Int64, expectedBytes: Int64?) {
        self.receivedBytes = receivedBytes
        self.expectedBytes = expectedBytes
    }

    /// Fraction received, 0...1, or nil when the total is unknown.
    public var fraction: Double? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return min(1, Double(receivedBytes) / Double(expectedBytes))
    }
}

/// Sends one `URLRequest` and hands back the body as it arrives.
///
/// The status is resolved from the `URLResponse` BEFORE any body chunk is
/// yielded, so a caller can refuse a 4xx without consuming the stream.
public protocol HTTPStreamTransport: Sendable {
    func open(_ request: URLRequest) async throws -> (HTTPByteStream, URLResponse)
}

/// Fetches a `URLRequest` to a file, reporting progress, and can resume.
public protocol HTTPDownloadTransport: Sendable {
    /// - Parameters:
    ///   - request: what to fetch.
    ///   - resumeData: from a previous interrupted attempt, or nil to start over.
    ///   - onProgress: called as bytes arrive; not called on a resumed attempt's
    ///     already-received prefix.
    /// - Returns: the temporary file the body was written to, and the response.
    ///   The caller owns the file and must move or delete it.
    /// - Throws: `HTTPDownloadError.interrupted` carrying resume data when the
    ///   transfer fails part-way and the server supports resuming.
    func download(
        _ request: URLRequest,
        resumeData: Data?,
        onProgress: @Sendable @escaping (HTTPDownloadProgress) -> Void
    ) async throws -> (URL, URLResponse)
}

/// What went wrong mid-download.
public enum HTTPDownloadError: Error, Sendable {
    /// The transfer stopped part-way. `resumeData`, when present, can be passed
    /// back to `download(_:resumeData:onProgress:)` to continue it.
    case interrupted(resumeData: Data?, underlying: any Error)
    /// The transfer finished but produced no file.
    case noFileProduced
}
