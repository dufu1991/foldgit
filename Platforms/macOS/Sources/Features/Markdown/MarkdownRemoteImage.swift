import Foundation
import SwiftUI
import Synchronization

enum MarkdownImageFailure: Error, Equatable {
    case disabled, missing, accessDenied, timedOut, connection, webpage, tooLarge, invalidImage, download, unsupportedAddress

    var message: String {
        switch self {
        case .disabled: String(localized: "Remote images are disabled.")
        case .missing: String(localized: "The image was not found.")
        case .accessDenied: String(localized: "Access to the image was denied.")
        case .timedOut: String(localized: "The image request timed out.")
        case .connection: String(localized: "The image server could not be reached.")
        case .webpage: String(localized: "The image address returned a webpage.")
        case .tooLarge: String(localized: "The image is too large to preview.")
        case .invalidImage: String(localized: "The image could not be decoded.")
        case .download: String(localized: "The image download failed.")
        case .unsupportedAddress: String(localized: "The image address is unsupported.")
        }
    }
}

extension EnvironmentValues {
    @Entry var markdownImageSession = MarkdownRemoteImage.session
}

enum MarkdownRemoteImage {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, MarkdownRemoteImage.isHTTPS(url) else { return nil }
            return request
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State {
            var continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>?
            var response: HTTPURLResponse?
            var data = Data()
            var cancelled = false
        }

        private let state = Mutex(State())

        func start(task: URLSessionDataTask, continuation: CheckedContinuation<(HTTPURLResponse, Data), Error>) {
            let shouldResume = state.withLock { state -> Bool in
                if state.cancelled { return false }
                state.continuation = continuation
                return true
            }
            if shouldResume {
                task.resume()
            } else {
                continuation.resume(throwing: CancellationError())
            }
        }

        func cancel(task: URLSessionDataTask) {
            let continuation = state.withLock { state -> CheckedContinuation<(HTTPURLResponse, Data), Error>? in
                state.cancelled = true
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            task.cancel()
            continuation?.resume(throwing: CancellationError())
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, MarkdownRemoteImage.isHTTPS(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let failure: Error? = state.withLock { state in
                guard state.continuation != nil else { return CancellationError() }
                do {
                    let http = try validate(response)
                    state.response = http
                    if http.expectedContentLength > 0 {
                        state.data.reserveCapacity(Int(http.expectedContentLength))
                    }
                    return nil
                } catch {
                    return error
                }
            }
            if let failure {
                let continuation = state.withLock { state -> CheckedContinuation<(HTTPURLResponse, Data), Error>? in
                    let continuation = state.continuation
                    state.continuation = nil
                    return continuation
                }
                completionHandler(.cancel)
                continuation?.resume(throwing: failure)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let tooLargeContinuation = state.withLock { state -> CheckedContinuation<(HTTPURLResponse, Data), Error>? in
                guard state.continuation != nil else { return nil }
                if state.data.count + chunk.count > FileContentReader.maximumBytes {
                    let continuation = state.continuation
                    state.continuation = nil
                    return continuation
                }
                state.data.append(chunk)
                return nil
            }
            if let tooLargeContinuation {
                dataTask.cancel()
                tooLargeContinuation.resume(throwing: MarkdownImageFailure.tooLarge)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let completion = state.withLock { state -> (CheckedContinuation<(HTTPURLResponse, Data), Error>, HTTPURLResponse?, Data)? in
                guard let continuation = state.continuation else { return nil }
                state.continuation = nil
                return (continuation, state.response, state.data)
            }
            guard let (continuation, response, data) = completion else { return }
            if let error {
                continuation.resume(throwing: error)
            } else if let response {
                continuation.resume(returning: (response, data))
            } else {
                continuation.resume(throwing: MarkdownImageFailure.download)
            }
        }

        private func validate(_ response: URLResponse) throws -> HTTPURLResponse {
            guard let http = response as? HTTPURLResponse, let finalURL = http.url, MarkdownRemoteImage.isHTTPS(finalURL) else {
                throw MarkdownImageFailure.download
            }
            switch http.statusCode {
            case 200..<300: break
            case 401, 403: throw MarkdownImageFailure.accessDenied
            case 404, 410: throw MarkdownImageFailure.missing
            case 408, 504: throw MarkdownImageFailure.timedOut
            default: throw MarkdownImageFailure.download
            }
            guard http.expectedContentLength <= Int64(FileContentReader.maximumBytes) else {
                throw MarkdownImageFailure.tooLarge
            }
            let mimeType = http.mimeType?.lowercased()
            if mimeType == "text/html" || mimeType == "application/xhtml+xml" {
                throw MarkdownImageFailure.webpage
            }
            let genericType = MarkdownRemoteImage.isGenericMIME(mimeType)
            guard genericType || mimeType?.hasPrefix("image/") == true else {
                throw MarkdownImageFailure.invalidImage
            }
            return http
        }
    }

    static func url(for target: String) -> URL? {
        guard let url = URL(string: target.trimmingCharacters(in: .whitespacesAndNewlines)), isHTTPS(url) else { return nil }
        return url
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.isEmpty == false && url.user() == nil && url.password() == nil
    }

    private static func isGenericMIME(_ mimeType: String?) -> Bool {
        mimeType == nil || mimeType == "application/octet-stream" || mimeType == "binary/octet-stream"
    }

    static func load(_ url: URL, session: URLSession, reload: Bool = false) async -> Result<DiffImage, MarkdownImageFailure> {
        do {
            return .success(try await download(url, session: session, reload: reload))
        } catch let failure as MarkdownImageFailure {
            return .failure(failure)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: return .failure(.timedOut)
            case .userAuthenticationRequired: return .failure(.accessDenied)
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .failure(.connection)
            default: return .failure(.download)
            }
        } catch {
            return .failure(.download)
        }
    }

    private static func download(_ url: URL, session: URLSession, reload: Bool) async throws -> DiffImage {
        // A retry must fetch again if the CDN cached a previous error or sent undecodable data.
        let request = URLRequest(url: url, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)
        let delegate = DownloadDelegate()
        let task = session.dataTask(with: request)
        task.delegate = delegate
        let (response, data) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
        try Task.checkCancellation()
        let mimeType = response.mimeType?.lowercased()
        let finalURL = response.url ?? url
        let genericType = isGenericMIME(mimeType)
        do {
            if (mimeType == "image/svg+xml" || genericType || DiffImage.isSVG(path: finalURL.path)), DiffImage.looksLikeSVG(data) {
                return try DiffImage.decodeSVG(data, verifiedSVG: true)
            }
            return try DiffImage.decode(data, animates: true)
        } catch DiffImageError.tooLarge {
            throw MarkdownImageFailure.tooLarge
        } catch {
            throw MarkdownImageFailure.invalidImage
        }
    }
}
