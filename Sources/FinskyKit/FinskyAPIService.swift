import Foundation

struct FinskyAPIService: Sendable {
    private let transport: any FinskyHTTPTransport
    private let endpoints: FinskyEndpoints

    init(
        transport: any FinskyHTTPTransport,
        endpoints: FinskyEndpoints = .production
    ) {
        self.transport = transport
        self.endpoints = endpoints
    }

    func latest(
        packageName: String,
        abi: String,
        credential: FinskyCredential
    ) async throws -> FinskyVersion {
        let request = try FinskyHTTPRequest(
            method: .get,
            url: endpoints.detailsURL.finskyAppendingQueryItems([
                URLQueryItem(name: "doc", value: packageName)
            ]),
            headers: FinskyHeaders.dfeHeaders(credential: credential, preferredABI: abi)
        )

        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(
            statusCode: response.statusCode,
            body: response.utf8Body,
            packageName: packageName
        )

        do {
            return try FinskyAPIService.parseVersion(
                from: response.body,
                packageName: packageName,
                abi: abi
            )
        } catch FinskyError.versionCodeMissing {
            do {
                return try await bulkLatest(
                    packageName: packageName,
                    abi: abi,
                    credential: credential
                )
            } catch FinskyError.versionCodeMissing {
                return try await deliveryLatest(
                    packageName: packageName,
                    abi: abi,
                    credential: credential
                )
            }
        }
    }

    private func bulkLatest(
        packageName: String,
        abi: String,
        credential: FinskyCredential
    ) async throws -> FinskyVersion {
        var entry = Finsky_DFE_BulkDetailsRequestEntry()
        entry.docid = packageName
        entry.includeDetails = true

        var body = Finsky_DFE_BulkDetailsRequest()
        body.entry = [entry]

        var headers = FinskyHeaders.dfeHeaders(
            credential: credential,
            preferredABI: abi,
            includeDeviceConfigToken: true
        )
        headers["Content-Type"] = "application/x-protobuf"

        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.bulkDetailsURL,
            headers: headers,
            body: try body.serializedData()
        )

        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(
            statusCode: response.statusCode,
            body: response.utf8Body,
            packageName: packageName
        )
        return try FinskyAPIService.parseVersion(
            from: response.body,
            packageName: packageName,
            abi: abi
        )
    }

    private func deliveryLatest(
        packageName: String,
        abi: String,
        credential: FinskyCredential
    ) async throws -> FinskyVersion {
        let request = try FinskyHTTPRequest(
            method: .get,
            url: endpoints.deliveryURL.finskyAppendingQueryItems([
                URLQueryItem(name: "doc", value: packageName),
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

        let wrapper = try Finsky_DFE_ResponseWrapper(serializedBytes: response.body.finskyDecompressedIfGzipped())
        guard let deliveryData = wrapper.payload?.deliveryResponse?.appDeliveryData,
              let versionCode = deliveryData.additionalFile.compactMap(\.versionCode).max() else {
            throw FinskyError.invalidResponse(
                "Finsky delivery response did not contain latest file versionCode. \(wrapper.finskyDiagnosticSummary)"
            )
        }
        return FinskyVersion(
            packageName: packageName,
            versionCode: Int(versionCode),
            versionName: nil,
            abi: abi
        )
    }

    static func parseVersion(
        from data: Data,
        packageName: String,
        abi: String
    ) throws -> FinskyVersion {
        let wrapper = try Finsky_DFE_ResponseWrapper(serializedBytes: data.finskyDecompressedIfGzipped())
        if let parsed = version(from: wrapper.payload?.detailsResponse?.docV2, fallbackPackageName: packageName, abi: abi) {
            return parsed
        }
        if let doc = wrapper.payload?.bulkDetailsResponse?.entry.compactMap(\.doc).first,
           let parsed = version(from: doc, fallbackPackageName: packageName, abi: abi) {
            return parsed
        }

        throw FinskyError.versionCodeMissing(
            "Finsky response did not contain appDetails.versionCode. \(wrapper.finskyDiagnosticSummary)"
        )
    }

    private static func version(
        from doc: Finsky_DFE_DocV2?,
        fallbackPackageName: String,
        abi: String
    ) -> FinskyVersion? {
        guard let doc,
              let appDetails = doc.details?.appDetails,
              let versionCode = appDetails.versionCode ?? appDetails.file.compactMap(\.versionCode).max() else {
            return nil
        }
        let parsedPackage = [
            appDetails.packageName,
            doc.docid,
            doc.backendDocid
        ].first { !$0.isEmpty } ?? fallbackPackageName
        return FinskyVersion(
            packageName: parsedPackage,
            versionCode: Int(versionCode),
            versionName: appDetails.versionString.isEmpty ? nil : appDetails.versionString,
            abi: abi
        )
    }
}
