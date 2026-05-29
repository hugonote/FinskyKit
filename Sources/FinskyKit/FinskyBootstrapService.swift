import Foundation

struct FinskyBootstrapService: Sendable {
    private let transport: any FinskyHTTPTransport
    private let endpoints: FinskyEndpoints

    init(
        transport: any FinskyHTTPTransport,
        endpoints: FinskyEndpoints = .production
    ) {
        self.transport = transport
        self.endpoints = endpoints
    }

    func bootstrap(credential: FinskyCredential) async throws -> FinskyCredential {
        if credential.device.isDFEBootstrapped {
            return credential
        }

        var device = credential.device
        var prepared = credential
        try await fetchUserSettings(credential: prepared)

        var toc = try await fetchToc(credential: prepared)
        if !toc.cookie.isEmpty {
            device.dfeTocCookie = toc.cookie
            prepared.device = device
        }

        if toc.requiresUploadDeviceConfig == true
            || !device.dfeDeviceConfigToken.finskyIsNonEmpty
            || device.deviceConfigProfileVersion < FinskyDeviceConfiguration.profileVersion {
            let uploadToken = try await uploadDeviceConfig(credential: prepared)
            device.dfeDeviceConfigToken = uploadToken
            device.deviceConfigProfileVersion = FinskyDeviceConfiguration.profileVersion
            prepared.device = device

            toc = try await fetchToc(credential: prepared)
            if !toc.cookie.isEmpty {
                device.dfeTocCookie = toc.cookie
                prepared.device = device
            }
        }

        if !toc.tosToken.isEmpty {
            try await acceptTos(token: toc.tosToken, credential: prepared)
        }

        return prepared
    }

    private func fetchUserSettings(credential: FinskyCredential) async throws {
        let request = FinskyHTTPRequest(
            method: .get,
            url: endpoints.userSettingsURL,
            headers: FinskyHeaders.dfeHeaders(credential: credential)
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)
    }

    private func fetchToc(credential: FinskyCredential) async throws -> Finsky_DFE_TocResponse {
        let request = FinskyHTTPRequest(
            method: .get,
            url: endpoints.tocURL,
            headers: FinskyHeaders.dfeHeaders(
                credential: credential,
                includeDeviceConfigToken: true
            )
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)

        let wrapper = try Finsky_DFE_ResponseWrapper(
            serializedBytes: response.body.finskyDecompressedIfGzipped()
        )
        guard let toc = wrapper.payload?.tocResponse else {
            throw FinskyError.invalidResponse(
                "Finsky response did not contain tocResponse. \(wrapper.finskyDiagnosticSummary)"
            )
        }
        return toc
    }

    private func uploadDeviceConfig(credential: FinskyCredential) async throws -> String {
        let requestBody = try makeUploadDeviceConfigRequest(device: credential.device).serializedData()
        var headers = FinskyHeaders.dfeHeaders(
            credential: credential,
            includeDeviceConfigToken: true
        )
        headers["Content-Type"] = "application/x-protobuf"

        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.uploadDeviceConfigURL,
            headers: headers,
            body: requestBody
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)

        let wrapper = try Finsky_DFE_ResponseWrapper(
            serializedBytes: response.body.finskyDecompressedIfGzipped()
        )
        guard let token = wrapper.payload?.uploadDeviceConfigResponse?.uploadDeviceConfigToken,
              !token.isEmpty else {
            throw FinskyError.invalidResponse(
                "Finsky response did not contain uploadDeviceConfigToken. \(wrapper.finskyDiagnosticSummary)"
            )
        }
        return token
    }

    private func acceptTos(token: String, credential: FinskyCredential) async throws {
        var headers = FinskyHeaders.dfeHeaders(credential: credential)
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.acceptTosURL,
            headers: headers,
            body: FinskyForm.encode([
                ("toscme", "false"),
                ("tost", token)
            ])
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)
    }

    private func makeUploadDeviceConfigRequest(device: FinskyDeviceState) -> Finsky_DFE_UploadDeviceConfigRequest {
        var short = Finsky_DFE_ShortDescription()
        short.brand = device.manufacturer
        short.fingerprint = device.buildFingerprint
        short.userCount = 1
        short.manufacturer = device.manufacturer

        var request = Finsky_DFE_UploadDeviceConfigRequest()
        request.deviceConfiguration = FinskyDeviceConfiguration.proto(from: device)
        request.manufacturer = device.manufacturer
        request.dataServiceSubscriber = Finsky_DFE_DataServiceSubscriber()
        request.shortDescription = short
        return request
    }
}
