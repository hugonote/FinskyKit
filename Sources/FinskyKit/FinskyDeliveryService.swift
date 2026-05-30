import Foundation

struct FinskyHTTPCookie: Sendable, Equatable {
    var name: String
    var value: String

    init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    var headerValue: String {
        "\(name)=\(value)"
    }
}

struct FinskyDeliveryFile: Sendable, Equatable {
    var kind: FinskyAPK.Kind
    var splitName: String?
    var downloadURL: URL
    var sizeBytes: Int64?
    var sha256: String?
    var downloadAuthCookie: FinskyHTTPCookie?
    var isGzipped: Bool

    init(
        kind: FinskyAPK.Kind,
        splitName: String?,
        downloadURL: URL,
        sizeBytes: Int64? = nil,
        sha256: String? = nil,
        downloadAuthCookie: FinskyHTTPCookie? = nil,
        isGzipped: Bool = false
    ) {
        self.kind = kind
        self.splitName = splitName
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.downloadAuthCookie = downloadAuthCookie
        self.isGzipped = isGzipped
    }

    var needsUnnamedSplitIndex: Bool {
        kind == .split && safeSplitName == nil
    }

    func outputFileName(packageName: String, versionCode: Int, unnamedSplitIndex: Int? = nil) -> String {
        let safePackage = packageName.finskySafeFileComponent
        switch kind {
        case .base:
            return "\(safePackage)-\(versionCode)-base.apk"
        case .split:
            if let split = safeSplitName {
                return "\(safePackage)-\(versionCode)-split-\(split).apk"
            }
            let split = unnamedSplitIndex.map { String($0) } ?? "split"
            return "\(safePackage)-\(versionCode)-split-\(split).apk"
        }
    }

    private var safeSplitName: String? {
        guard let splitName, !splitName.isEmpty else {
            return nil
        }
        let safe = splitName.finskySafeFileComponent
        return safe.isEmpty ? nil : safe
    }
}

struct FinskyDeliveryService: Sendable {
    private let transport: any FinskyHTTPTransport
    private let endpoints: FinskyEndpoints

    init(
        transport: any FinskyHTTPTransport,
        endpoints: FinskyEndpoints = .production
    ) {
        self.transport = transport
        self.endpoints = endpoints
    }

    func checkDownloadAccess(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential
    ) async throws {
        _ = try await deliveryFiles(
            packageName: packageName,
            versionCode: versionCode,
            abi: abi,
            credential: credential
        )
    }

    func deliveryFiles(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential
    ) async throws -> [FinskyDeliveryFile] {
        let request = try FinskyHTTPRequest(
            method: .get,
            url: endpoints.deliveryURL.finskyAppendingQueryItems([
                URLQueryItem(name: "doc", value: packageName),
                URLQueryItem(name: "vc", value: String(versionCode)),
                URLQueryItem(name: "ot", value: "1"),
                URLQueryItem(name: "fdcf", value: "1"),
                URLQueryItem(name: "fdcf", value: "2")
            ]),
            headers: FinskyHeaders.dfeHeaders(credential: credential, preferredABI: abi)
        )

        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(
            statusCode: response.statusCode,
            body: response.utf8Body,
            packageName: packageName
        )

        return try FinskyDeliveryService.parseDelivery(
            from: response.body,
            packageName: packageName
        )
    }

    static func parseDelivery(
        from data: Data,
        packageName: String
    ) throws -> [FinskyDeliveryFile] {
        if let text = String(data: data, encoding: .utf8),
           let entitlementError = FinskyError.entitlementError(in: text, packageName: packageName) {
            throw entitlementError
        }

        let wrapper = try Finsky_DFE_ResponseWrapper(serializedBytes: data.finskyDecompressedIfGzipped())
        guard let response = wrapper.payload?.deliveryResponse else {
            throw FinskyError.invalidResponse(
                "Finsky response did not contain deliveryResponse. \(wrapper.finskyDiagnosticSummary)"
            )
        }
        if let status = response.status, status != 1 {
            if status == 2, response.appDeliveryData == nil {
                throw FinskyError.noEntitlement(packageName: packageName)
            }
            throw FinskyError.unavailable(
                packageName: packageName,
                message: "\(wrapper.finskyDiagnosticSummary)"
            )
        }
        guard let deliveryData = response.appDeliveryData else {
            throw FinskyError.unavailable(
                packageName: packageName,
                message: "\(wrapper.finskyDiagnosticSummary)"
            )
        }

        let files = try parseDeliveryData(deliveryData)

        let ordered = files.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind == .base
            }
            return (lhs.splitName ?? "") < (rhs.splitName ?? "")
        }

        guard !ordered.isEmpty else {
            throw FinskyError.invalidResponse("Delivery response did not contain base or split APK URLs.")
        }
        guard ordered.contains(where: { $0.kind == .base }) else {
            throw FinskyError.invalidResponse("Delivery response did not contain base APK URL.")
        }

        return ordered
    }

    private static func parseDeliveryData(_ deliveryData: Finsky_DFE_AndroidAppDeliveryData) throws -> [FinskyDeliveryFile] {
        var files: [FinskyDeliveryFile] = []
        let cookie = deliveryData.downloadAuthCookie.first.flatMap(FinskyHTTPCookie.init)
        let baseDownload = selectedDownload(
            downloadURL: deliveryData.downloadURL,
            gzippedDownloadURL: deliveryData.gzippedDownloadURL,
            downloadSize: deliveryData.downloadSize,
            gzippedDownloadSize: deliveryData.gzippedDownloadSize
        )
        if let baseDownload {
            files.append(FinskyDeliveryFile(
                kind: .base,
                splitName: nil,
                downloadURL: baseDownload.url,
                sizeBytes: baseDownload.sizeBytes,
                sha256: deliveryData.signature.isEmpty ? nil : deliveryData.signature,
                downloadAuthCookie: cookie,
                isGzipped: baseDownload.isGzipped
            ))
        }

        for split in deliveryData.splitDeliveryData {
            guard let splitDownload = selectedDownload(
                downloadURL: split.downloadURL,
                gzippedDownloadURL: split.gzippedDownloadURL,
                downloadSize: split.downloadSize,
                gzippedDownloadSize: split.gzippedDownloadSize
            ) else {
                continue
            }
            files.append(FinskyDeliveryFile(
                kind: .split,
                splitName: split.id.isEmpty ? nil : split.id,
                downloadURL: splitDownload.url,
                sizeBytes: splitDownload.sizeBytes,
                sha256: split.signature.isEmpty ? nil : split.signature,
                downloadAuthCookie: cookie,
                isGzipped: splitDownload.isGzipped
            ))
        }
        return files
    }

    private static func selectedDownload(
        downloadURL: String,
        gzippedDownloadURL: String,
        downloadSize: Int64?,
        gzippedDownloadSize: Int64?
    ) -> (url: URL, sizeBytes: Int64?, isGzipped: Bool)? {
        if !gzippedDownloadURL.isEmpty, let url = URL(string: gzippedDownloadURL) {
            return (url, gzippedDownloadSize ?? downloadSize, true)
        }
        guard !downloadURL.isEmpty, let url = URL(string: downloadURL) else {
            return nil
        }
        return (url, downloadSize, false)
    }
}

private extension FinskyHTTPCookie {
    init?(_ cookie: Finsky_DFE_HTTPCookie) {
        guard !cookie.name.isEmpty else {
            return nil
        }
        self.init(name: cookie.name, value: cookie.value)
    }
}
