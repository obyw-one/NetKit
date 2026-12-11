//
//  NetworkProtocol+Implementations.swift
//  NetworkKit
//
//  Extracted from WabiSabi — Created by Jeoffrey Thirot on 12/02/2024.
//

import CoreKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public extension NetworkProtocol {
    @concurrent func sendRequest<T: Decodable & Sendable>(endpoint: EndPoint) async throws -> T {
        let urlRequest = try createRequest(endPoint: endpoint)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.requestFailed(description: "Unexpected HTTP answer")
        }
        guard 200..<400 ~= httpResponse.statusCode else {
            throw NetworkError.unexpectedStatusCode(httpResponse.statusCode, headers: httpResponse.allHeaderFields.map(String.init(describing:)).joined(separator: "\n"))
        }

        AppLog.network.debug("Request success: \(httpResponse.url?.debugDescription ?? "[no url]")")
        AppLog.network.debug("Response data: \((try? data.prettyJSON()) ?? "[Json invalid]")")

        return try decodeResponse(data)
    }

    /// The decode step of the `async` `sendRequest`: the injected decoder when there is one,
    /// otherwise the PocketBase date strategy.
    internal func decodeResponse<T: Decodable>(_ data: Data) throws -> T {
        do {
            let decoder: JSONDecoder
            if let injected = injectedDecoder() {
                decoder = injected
            } else {
                // swiftlint:disable:next json_primitive_outside_the_codec
                decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .custom(decoder.pocketbaseDateDecodingStrategy())
            }
            return try decoder.decode(T.self, from: data)
        } catch let error as DecodingError {
            throw NetworkError.jsonParsingFailed(error)
        } catch {
            throw NetworkError.unknown(error)
        }
    }

    func sendRequest<T: Decodable & Sendable>(endpoint: EndPoint, resultHandler: @escaping @Sendable (Result<T, NetworkError>) -> Void) {
        let urlRequest: URLRequest
        do {
            urlRequest = try createRequest(endPoint: endpoint)
        } catch {
            resultHandler(.failure(error))
            return
        }
        let urlTask = URLSession.shared.dataTask(with: urlRequest) { data, response, error in
            if let error {
                resultHandler(.failure(.unknown(error)))
                return
            }
            guard let response = response as? HTTPURLResponse else {
                resultHandler(.failure(.requestFailed(description: "Unexpected HTTP answer")))
                return
            }
            guard 200..<400 ~= response.statusCode else {
                resultHandler(.failure(.unexpectedStatusCode(response.statusCode)))
                return
            }
            guard let data = data else {
                resultHandler(.failure(.invalidData))
                return
            }

            do {
                // swiftlint:disable:next json_primitive_outside_the_codec
                let decodedResponse = try (injectedDecoder() ?? JSONDecoder()).decode(T.self, from: data)
                resultHandler(.success(decodedResponse))
            } catch let error as DecodingError {
                resultHandler(.failure(NetworkError.jsonParsingFailed(error)))
            } catch {
                resultHandler(.failure(NetworkError.unknown(error)))
            }
        }
        urlTask.resume()
    }
}
