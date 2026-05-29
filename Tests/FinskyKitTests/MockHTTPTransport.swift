import Foundation
@testable import FinskyKit

actor MockHTTPTransport: FinskyHTTPTransport {
    private var responses: [FinskyHTTPResponse] = []
    private var downloadResponses: [QueuedDownloadResponse] = []
    private var requests: [FinskyHTTPRequest] = []

    func enqueue(_ response: FinskyHTTPResponse) {
        responses.append(response)
    }

    func enqueueDownload(
        _ response: FinskyHTTPResponse,
        progressSteps: [MockDownloadProgressStep]? = nil
    ) {
        downloadResponses.append(QueuedDownloadResponse(response: response, progressSteps: progressSteps))
    }

    func recordedRequests() -> [FinskyHTTPRequest] {
        requests
    }

    func send(_ request: FinskyHTTPRequest) async throws -> FinskyHTTPResponse {
        requests.append(request)
        guard !responses.isEmpty else {
            throw MockHTTPTransportError.missingResponse
        }
        return responses.removeFirst()
    }

    func download(
        _ request: FinskyHTTPRequest,
        to outputURL: URL,
        progress: @Sendable @escaping (_ bytesReceived: Int64, _ totalBytesExpected: Int64?) -> Void
    ) async throws -> FinskyHTTPResponse {
        requests.append(request)
        guard !downloadResponses.isEmpty else {
            throw MockHTTPTransportError.missingDownloadResponse
        }
        let queued = downloadResponses.removeFirst()
        if let progressSteps = queued.progressSteps {
            for step in progressSteps {
                if step.delayNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: step.delayNanoseconds)
                }
                progress(step.bytesReceived, step.totalBytesExpected)
            }
        } else {
            progress(Int64(queued.response.body.count), Int64(queued.response.body.count))
        }
        if (200..<300).contains(queued.response.statusCode) {
            try queued.response.body.write(to: outputURL, options: [.atomic])
            var response = queued.response
            response.body = Data()
            response.bytesReceived = Int64(queued.response.body.count)
            return response
        }
        return queued.response
    }
}

private struct QueuedDownloadResponse: Sendable {
    var response: FinskyHTTPResponse
    var progressSteps: [MockDownloadProgressStep]?
}

struct MockDownloadProgressStep: Sendable {
    var bytesReceived: Int64
    var totalBytesExpected: Int64?
    var delayNanoseconds: UInt64

    init(
        bytesReceived: Int64,
        totalBytesExpected: Int64?,
        delayNanoseconds: UInt64 = 0
    ) {
        self.bytesReceived = bytesReceived
        self.totalBytesExpected = totalBytesExpected
        self.delayNanoseconds = delayNanoseconds
    }
}

enum MockHTTPTransportError: Error {
    case missingResponse
    case missingDownloadResponse
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [FinskyDownloadProgress] = []

    func append(_ value: FinskyDownloadProgress) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [FinskyDownloadProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
