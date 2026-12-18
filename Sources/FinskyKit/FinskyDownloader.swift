import CryptoKit
import Foundation

struct FinskyDownloader: Sendable {
    private let transport: any FinskyHTTPTransport

    init(transport: any FinskyHTTPTransport) {
        self.transport = transport
    }

    func download(
        packageName: String,
        versionCode: Int,
        files: [FinskyDeliveryFile],
        outputDirectory: URL,
        device: FinskyDeviceState? = nil,
        progress: @Sendable @escaping (FinskyDownloadProgress) -> Void
    ) async throws -> [FinskyAPK] {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let totalExpected = files.reduce(Int64(0)) { partial, file in
            guard let size = file.sizeBytes else {
                return partial
            }
            return partial + size
        }
        let knownTotalExpected = files.allSatisfy { $0.sizeBytes != nil } ? totalExpected : nil

        var completedBytes: Int64 = 0
        var apks: [FinskyAPK] = []
        let progressMetrics = FinskyDownloadProgressMetrics()
        var unnamedSplitCount = 0
        var replacements: [(staged: URL, final: URL)] = []
        defer {
            for item in replacements {
                try? FileManager.default.removeItem(at: item.staged)
            }
        }

        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let unnamedSplitIndex: Int?
            if file.needsUnnamedSplitIndex {
                unnamedSplitIndex = unnamedSplitCount
                unnamedSplitCount += 1
            } else {
                unnamedSplitIndex = nil
            }
            let fileName = file.outputFileName(
                packageName: packageName,
                versionCode: versionCode,
                unnamedSplitIndex: unnamedSplitIndex
            )
            let outputURL = outputDirectory.appendingPathComponent(fileName, isDirectory: false)
            let completedBeforeFile = completedBytes
            let fileSize: Int64
            if let cached = try file.verifiedSize(at: outputURL) {
                fileSize = cached
            } else {
                let stagedURL = outputDirectory.appendingPathComponent(".\(fileName).\(UUID().uuidString).staged")
                let downloadURL = file.isGzipped ? stagedURL.appendingPathExtension("gz") : stagedURL
                var pendingReplacement = false
                defer {
                    if file.isGzipped { try? FileManager.default.removeItem(at: downloadURL) }
                    if !pendingReplacement { try? FileManager.default.removeItem(at: stagedURL) }
                }

                let request = FinskyHTTPRequest(
                    method: .get,
                    url: file.downloadURL,
                    headers: downloadHeaders(file: file, device: device)
                )
                progress(progressMetrics.annotate(FinskyDownloadProgress(
                    packageName: packageName,
                    fileName: fileName,
                    bytesReceived: 0,
                    totalBytesReceived: completedBeforeFile,
                    totalBytesExpected: knownTotalExpected ?? file.sizeBytes.map { completedBeforeFile + $0 },
                    completedFiles: index,
                    totalFiles: files.count
                )))

                let response = try await transport.download(request, to: downloadURL) { received, expected in
                    let current = max(received, 0)
                    progress(progressMetrics.annotate(FinskyDownloadProgress(
                        packageName: packageName,
                        fileName: fileName,
                        bytesReceived: current,
                        totalBytesReceived: completedBeforeFile + current,
                        totalBytesExpected: knownTotalExpected ?? expected.map { completedBeforeFile + $0 },
                        completedFiles: index,
                        totalFiles: files.count
                    )))
                }
                try FinskyError.throwIfNeeded(response, packageName: packageName)
                try Task.checkCancellation()
                fileSize = file.isGzipped
                    ? try FinskyGzip.decompressFile(at: downloadURL, to: stagedURL)
                    : try FileManager.default.finskyFileSize(at: stagedURL)
                if file.sha256 != nil, try file.verifiedSize(at: stagedURL) == nil {
                    throw FinskyError.invalidResponse("Downloaded \(fileName) does not match its SHA-256.")
                }
                try Task.checkCancellation()
                if FileManager.default.fileExists(atPath: outputURL.path) {
                    replacements.append((stagedURL, outputURL))
                    pendingReplacement = true
                } else {
                    try FileManager.default.moveItem(at: stagedURL, to: outputURL)
                }
            }

            let receivedBytes = file.sizeBytes ?? fileSize
            completedBytes += receivedBytes
            progress(progressMetrics.annotate(FinskyDownloadProgress(
                packageName: packageName,
                fileName: fileName,
                bytesReceived: receivedBytes,
                totalBytesReceived: completedBytes,
                totalBytesExpected: knownTotalExpected,
                completedFiles: index + 1,
                totalFiles: files.count
            )))

            let apk = FinskyAPK(
                kind: file.kind,
                splitName: file.splitName,
                fileName: fileName,
                fileURL: outputURL,
                sizeBytes: fileSize,
                sha256: file.sha256
            )
            apks.append(apk)
        }

        for item in replacements {
            _ = try FileManager.default.replaceItemAt(item.final, withItemAt: item.staged)
        }
        return apks
    }

    private func downloadHeaders(file: FinskyDeliveryFile, device: FinskyDeviceState?) -> [String: String] {
        var headers = [
            "Accept-Encoding": "identity",
            "User-Agent": FinskyHeaders.downloadUserAgent(device: device)
        ]
        if let downloadAuthCookie = file.downloadAuthCookie {
            headers["Cookie"] = downloadAuthCookie.headerValue
        }
        return headers
    }
}

private extension FinskyDeliveryFile {
    func verifiedSize(at url: URL) throws -> Int64? {
        guard let sha256,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        let encoded = Data(hash.finalize()).base64EncodedString()
        let expected = sha256.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return encoded.replacingOccurrences(of: "=", with: "") == expected ? size : nil
    }
}

private extension FileManager {
    func finskyFileSize(at url: URL) throws -> Int64 {
        let attributes = try attributesOfItem(atPath: url.path)
        if let size = attributes[.size] as? NSNumber {
            return size.int64Value
        }
        throw FinskyError.invalidResponse("Downloaded file size was unavailable: \(url.path)")
    }
}

private final class FinskyDownloadProgressMetrics: @unchecked Sendable {
    private let minimumSpeedSampleInterval: TimeInterval = 1
    private let speedSmoothingFactor = 0.25
    private let lock = NSLock()
    private var windowStartDate: Date?
    private var windowStartBytes: Int64 = 0
    private var lastProgressBytes: Int64?
    private var lastSpeedBytesPerSecond: Double?
    private var lastETASeconds: Double?

    func annotate(_ progress: FinskyDownloadProgress, now: Date = Date()) -> FinskyDownloadProgress {
        lock.lock()
        defer { lock.unlock() }

        var annotated = progress
        if windowStartDate == nil || progress.totalBytesReceived < windowStartBytes {
            windowStartDate = now
            windowStartBytes = progress.totalBytesReceived
            lastProgressBytes = progress.totalBytesReceived
            lastSpeedBytesPerSecond = nil
            lastETASeconds = nil
            return annotated
        }

        if progress.totalBytesReceived == lastProgressBytes {
            annotated.speedBytesPerSecond = lastSpeedBytesPerSecond
            annotated.etaSeconds = lastETASeconds
            return annotated
        }
        lastProgressBytes = progress.totalBytesReceived

        guard let windowStartDate else {
            return annotated
        }

        let elapsed = now.timeIntervalSince(windowStartDate)
        let bytesDelta = progress.totalBytesReceived - windowStartBytes
        guard elapsed >= minimumSpeedSampleInterval, bytesDelta > 0 else {
            annotated.speedBytesPerSecond = lastSpeedBytesPerSecond
            annotated.etaSeconds = lastETASeconds
            return annotated
        }

        let sampledSpeed = Double(bytesDelta) / elapsed
        let speed: Double
        if let lastSpeedBytesPerSecond {
            speed = lastSpeedBytesPerSecond * (1 - speedSmoothingFactor) + sampledSpeed * speedSmoothingFactor
        } else {
            speed = sampledSpeed
        }
        annotated.speedBytesPerSecond = speed
        if let total = progress.totalBytesExpected, total > progress.totalBytesReceived, speed > 1 {
            annotated.etaSeconds = Double(total - progress.totalBytesReceived) / speed
        }
        lastSpeedBytesPerSecond = annotated.speedBytesPerSecond
        lastETASeconds = annotated.etaSeconds
        self.windowStartDate = now
        windowStartBytes = progress.totalBytesReceived
        return annotated
    }
}
