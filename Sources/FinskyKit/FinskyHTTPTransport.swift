import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum FinskyHTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
}

struct FinskyHTTPRequest: Sendable, Equatable {
    var method: FinskyHTTPMethod
    var url: URL
    var headers: [String: String]
    var body: Data?

    init(
        method: FinskyHTTPMethod,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    func urlRequest() -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        return request
    }
}

struct FinskyHTTPResponse: Sendable, Equatable {
    var statusCode: Int
    var headers: [String: String]
    var body: Data
    var bytesReceived: Int64?

    init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data = Data(),
        bytesReceived: Int64? = nil
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.bytesReceived = bytesReceived
    }

    var errorMessage: String? {
        guard let data = try? body.finskyDecompressedIfGzipped() else { return nil }
        if let wrapper = try? Finsky_DFE_ResponseWrapper(serializedBytes: data),
           let message = wrapper.commands?.displayErrorMessage, !message.isEmpty {
            return message
        }
        return data.isEmpty ? nil : String(data: data, encoding: .utf8)
    }

    var utf8Body: String? {
        guard !body.isEmpty else {
            return nil
        }
        return String(data: body, encoding: .utf8)
    }
}

private extension URLSessionConfiguration {
    static var finskyNoCache: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 2
        return configuration
    }
}

protocol FinskyHTTPTransport: Sendable {
    func send(_ request: FinskyHTTPRequest) async throws -> FinskyHTTPResponse

    func download(
        _ request: FinskyHTTPRequest,
        to outputURL: URL,
        progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    ) async throws -> FinskyHTTPResponse
}

extension FinskyHTTPTransport {
    func download(
        _ request: FinskyHTTPRequest,
        to outputURL: URL,
        progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    ) async throws -> FinskyHTTPResponse {
        let response = try await send(request)
        progress(Int64(response.body.count), Int64(response.body.count))
        if (200..<300).contains(response.statusCode) {
            try response.body.write(to: outputURL, options: [.atomic])
        }
        return response
    }
}

final class URLSessionFinskyHTTPTransport: FinskyHTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let downloadConfiguration: URLSessionConfiguration
    private let maxErrorBodyBytes = 64 * 1024

    init(
        session: URLSession = URLSession(configuration: .finskyNoCache),
        downloadConfiguration: URLSessionConfiguration = .finskyNoCache
    ) {
        self.session = session
        self.downloadConfiguration = downloadConfiguration
    }

    func send(_ request: FinskyHTTPRequest) async throws -> FinskyHTTPResponse {
        let (data, response) = try await session.data(for: request.urlRequest())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FinskyError.invalidResponse("URLSession response was not HTTP.")
        }
        return FinskyHTTPResponse(
            statusCode: httpResponse.statusCode,
            headers: httpResponse.finskyHeaders,
            body: data
        )
    }

    func download(
        _ request: FinskyHTTPRequest,
        to outputURL: URL,
        progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    ) async throws -> FinskyHTTPResponse {
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let reporter = FinskyDownloadProgressReporter(progress: progress)
        let heartbeat = reporter.startHeartbeat()
        defer { heartbeat.cancel() }

        let temporaryURL = outputURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(outputURL.lastPathComponent).\(UUID().uuidString).download", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        let maxErrorBodyBytes = maxErrorBodyBytes
        let downloadConfiguration = downloadConfiguration
        func attempt(_ urlRequest: URLRequest) async throws -> FinskyDataDownload {
            let delegate = FinskyDataDownloadDelegate(
                temporaryURL: temporaryURL,
                maxErrorBodyBytes: maxErrorBodyBytes,
                progress: { received, expected in
                    reporter.update(bytesReceived: received, totalBytesExpected: expected)
                }
            )
            let delegateQueue = OperationQueue()
            delegateQueue.name = "FinskyKit.DownloadDelegate"
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.qualityOfService = .utility
            let downloadSession = URLSession(
                configuration: downloadConfiguration,
                delegate: delegate,
                delegateQueue: delegateQueue
            )
            defer { downloadSession.invalidateAndCancel() }
            return try await delegate.download(request: urlRequest, session: downloadSession)
        }

        let download: FinskyDataDownload
        do {
            download = try await attempt(request.urlRequest())
        } catch let unanswered as FinskyUnansweredCacheServer {
            try Task.checkCancellation()
            download = try await attempt(unanswered.request)
        }
        let isSuccess = (200..<300).contains(download.response.statusCode)
        reporter.update(bytesReceived: download.bytesReceived, totalBytesExpected: download.expectedBytes)

        if isSuccess {
            try? FileManager.default.removeItem(at: outputURL)
            try FileManager.default.moveItem(at: temporaryURL, to: outputURL)
            return FinskyHTTPResponse(
                statusCode: download.response.statusCode,
                headers: download.response.finskyHeaders,
                bytesReceived: download.bytesReceived
            )
        }

        return FinskyHTTPResponse(
            statusCode: download.response.statusCode,
            headers: download.response.finskyHeaders,
            body: download.errorBody,
            bytesReceived: download.bytesReceived
        )
    }
}

private final class FinskyDownloadProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let progress: @Sendable (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    private var latestBytesReceived: Int64 = 0
    private var latestTotalBytesExpected: Int64?
    private var hasProgress = false

    init(progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void) {
        self.progress = progress
    }

    func update(bytesReceived: Int64, totalBytesExpected: Int64?) {
        lock.lock()
        latestBytesReceived = max(bytesReceived, 0)
        latestTotalBytesExpected = totalBytesExpected
        hasProgress = true
        let bytes = latestBytesReceived
        let total = latestTotalBytesExpected
        lock.unlock()

        progress(bytes, total)
    }

    func startHeartbeat() -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else {
                    return
                }

                let snapshot = snapshotForHeartbeat()
                guard let snapshot else {
                    continue
                }
                progress(snapshot.bytesReceived, snapshot.totalBytesExpected)
            }
        }
    }

    private func snapshotForHeartbeat() -> (bytesReceived: Int64, totalBytesExpected: Int64?)? {
        lock.lock()
        defer { lock.unlock() }

        guard hasProgress else {
            hasProgress = true
            return (0, nil)
        }
        return (latestBytesReceived, latestTotalBytesExpected)
    }
}

private struct FinskyUnansweredCacheServer: Error {
    let request: URLRequest
}

extension URL {
    var finskyFallbackCacheServerURL: URL? {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false),
              let host = components.host,
              let servers = components.queryItems?.first(where: { $0.name == "mn" })?.value?.split(separator: ","),
              let current = servers.first(where: { host.contains("---\($0).") }),
              let fallback = servers.first(where: { $0 != current }),
              [current, fallback].allSatisfy({ $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
            return nil
        }
        components.host = host.replacingOccurrences(of: "---\(current).", with: "---\(fallback).")
        return components.url
    }
}

private struct FinskyDataDownload: Sendable {
    var response: HTTPURLResponse
    var bytesReceived: Int64
    var expectedBytes: Int64?
    var errorBody: Data
}

private final class FinskyDataDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let temporaryURL: URL
    private let maxErrorBodyBytes: Int
    private let progress: @Sendable (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<FinskyDataDownload, Error>?
    private var response: HTTPURLResponse?
    private var fileHandle: FileHandle?
    private var dataTask: URLSessionDataTask?
    private var bytesReceived: Int64 = 0
    private var expectedBytes: Int64?
    private var errorBody = Data()
    private var storedError: Error?
    private var redirectTarget: URLRequest?

    init(
        temporaryURL: URL,
        maxErrorBodyBytes: Int,
        progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    ) {
        self.temporaryURL = temporaryURL
        self.maxErrorBodyBytes = maxErrorBodyBytes
        self.progress = progress
    }

    func download(request: URLRequest, session: URLSession) async throws -> FinskyDataDownload {
        FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
        fileHandle = try FileHandle(forWritingTo: temporaryURL)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                lock.lock()
                self.continuation = continuation
                dataTask = task
                let shouldCancel = storedError is CancellationError
                lock.unlock()

                if shouldCancel {
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse else {
            storeError(FinskyError.invalidResponse("URLSession response was not HTTP."))
            completionHandler(.cancel)
            return
        }

        lock.lock()
        self.response = httpResponse
        expectedBytes = httpResponse.expectedContentLength >= 0 ? httpResponse.expectedContentLength : nil
        let expected = expectedBytes
        lock.unlock()

        progress(0, expected)
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        do {
            try fileHandle?.write(contentsOf: data)
        } catch {
            storeError(error)
            dataTask.cancel()
            return
        }

        lock.lock()
        bytesReceived += Int64(data.count)
        let bytes = bytesReceived
        let expected = expectedBytes
        if response.map({ !(200..<300).contains($0.statusCode) }) == true,
           errorBody.count < maxErrorBodyBytes {
            errorBody.append(data.prefix(maxErrorBodyBytes - errorBody.count))
        }
        lock.unlock()

        progress(bytes, expected)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        try? fileHandle?.close()
        fileHandle = nil

        lock.lock()
        let continuation = continuation
        self.continuation = nil
        dataTask = nil
        let storedError = self.storedError
        let response = self.response
        let bytesReceived = self.bytesReceived
        let expectedBytes = self.expectedBytes
        let errorBody = self.errorBody
        lock.unlock()

        if let storedError {
            continuation?.resume(throwing: storedError)
            return
        }
        if let error {
            continuation?.resume(throwing: error)
            return
        }
        guard let response else {
            continuation?.resume(throwing: FinskyError.invalidResponse("URLSession response was not HTTP."))
            return
        }

        continuation?.resume(returning: FinskyDataDownload(
            response: response,
            bytesReceived: bytesReceived,
            expectedBytes: expectedBytes,
            errorBody: errorBody
        ))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirectTarget = request
        lock.unlock()
        completionHandler(request)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.switchServerIfUnanswered(for: request.url)
        }
    }

    private func switchServerIfUnanswered(for url: URL?) {
        lock.lock()
        var task: URLSessionDataTask?
        if response == nil, storedError == nil, continuation != nil,
           var retry = redirectTarget, retry.url == url,
           let fallbackURL = url?.finskyFallbackCacheServerURL {
            retry.url = fallbackURL
            storedError = FinskyUnansweredCacheServer(request: retry)
            task = dataTask
        }
        lock.unlock()
        task?.cancel()
    }

    private func storeError(_ error: Error) {
        lock.lock()
        if storedError == nil {
            storedError = error
        }
        lock.unlock()
    }

    private func cancel() {
        lock.lock()
        if storedError == nil {
            storedError = CancellationError()
        }
        let task = dataTask
        lock.unlock()

        task?.cancel()
    }
}

struct FinskyRetryingHTTPTransport: FinskyHTTPTransport {
    var base: any FinskyHTTPTransport
    var maxRetries: Int
    var initialDelayNanoseconds: UInt64

    init(
        base: any FinskyHTTPTransport,
        maxRetries: Int = 2,
        initialDelayNanoseconds: UInt64 = 100_000_000
    ) {
        self.base = base
        self.maxRetries = max(0, maxRetries)
        self.initialDelayNanoseconds = initialDelayNanoseconds
    }

    func send(_ request: FinskyHTTPRequest) async throws -> FinskyHTTPResponse {
        var attempt = 0
        var delay = initialDelayNanoseconds

        while true {
            do {
                let response = try await base.send(request)
                guard shouldRetry(request: request, response: response, attempt: attempt) else {
                    return response
                }
            } catch {
                guard shouldRetry(request: request, error: error, attempt: attempt) else {
                    throw error
                }
            }

            attempt += 1
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
                delay = min(delay * 2, 2_000_000_000)
            }
        }
    }

    private func shouldRetry(
        request: FinskyHTTPRequest,
        response: FinskyHTTPResponse,
        attempt: Int
    ) -> Bool {
        request.method == .get
            && attempt < maxRetries
            && (response.statusCode == 429 || (500...599).contains(response.statusCode))
    }

    private func shouldRetry(
        request: FinskyHTTPRequest,
        error: Error,
        attempt: Int
    ) -> Bool {
        guard request.method == .get, attempt < maxRetries else {
            return false
        }
        guard let urlError = error as? URLError else {
            return false
        }
        switch urlError.code {
        case .timedOut,
             .networkConnectionLost,
             .notConnectedToInternet,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .resourceUnavailable,
             .badServerResponse:
            return true
        default:
            return false
        }
    }
}

private extension HTTPURLResponse {
    var finskyHeaders: [String: String] {
        allHeaderFields.reduce(into: [:]) { partial, element in
            guard let key = element.key as? String else {
                return
            }
            partial[key] = String(describing: element.value)
        }
    }
}
