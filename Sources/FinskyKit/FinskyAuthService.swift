import Foundation

struct FinskyAuthTokens: Sendable, Equatable {
    var email: String?
    var masterToken: String
    var authCookie: String

    init(email: String?, masterToken: String, authCookie: String = "") {
        self.email = email
        self.masterToken = masterToken
        self.authCookie = authCookie
    }
}

struct FinskyAuthService: Sendable {
    private let transport: any FinskyHTTPTransport
    private let endpoints: FinskyEndpoints

    init(
        transport: any FinskyHTTPTransport,
        endpoints: FinskyEndpoints = .production
    ) {
        self.transport = transport
        self.endpoints = endpoints
    }

    func exchangeAccessToken(
        accessToken: String,
        fallbackEmail: String?,
        device: FinskyDeviceState
    ) async throws -> FinskyAuthTokens {
        let app = "com.google.android.gsf"
        let body = authBody(
            token: accessToken,
            email: fallbackEmail,
            service: "ac2dm",
            app: app,
            clientSignature: "61ed377e85d386a8dfee6b864bd85b0bfaa5af81",
            device: device,
            isAccessToken: true
        )

        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.authURL,
            headers: FinskyHeaders.authHeaders(device: device, app: app),
            body: body
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)

        let fields = try parseAuthResponse(response.body)
        guard let masterToken = fields["Token"], !masterToken.isEmpty else {
            throw FinskyError.invalidAuthResponse("Access-token auth response did not contain Token.")
        }
        guard let authCookie = fields["Auth"], !authCookie.isEmpty else {
            throw FinskyError.invalidAuthResponse("Access-token auth response did not contain Auth.")
        }

        return FinskyAuthTokens(
            email: fields["Email"] ?? fallbackEmail,
            masterToken: masterToken,
            authCookie: authCookie
        )
    }

    func requestAndroidMarketAuth(
        email: String?,
        masterToken: String,
        device: FinskyDeviceState
    ) async throws -> String {
        try await requestServiceAuth(
            email: email,
            masterToken: masterToken,
            service: "androidmarket",
            app: "com.android.vending",
            clientSignature: "38918a453d07199354f8b19af05ec6562ced5788",
            device: device
        )
    }

    func requestAC2DMAuth(
        email: String?,
        masterToken: String,
        device: FinskyDeviceState
    ) async throws -> String {
        try await requestServiceAuth(
            email: email,
            masterToken: masterToken,
            service: "ac2dm",
            app: "com.google.android.gsf",
            clientSignature: "38918a453d07199354f8b19af05ec6562ced5788",
            device: device
        )
    }

    private func requestServiceAuth(
        email: String?,
        masterToken: String,
        service: String,
        app: String,
        clientSignature: String,
        device: FinskyDeviceState
    ) async throws -> String {
        let body = authBody(
            token: masterToken,
            email: email,
            service: service,
            app: app,
            clientSignature: clientSignature,
            device: device,
            isAccessToken: false
        )

        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.authURL,
            headers: FinskyHeaders.authHeaders(device: device, app: app),
            body: body
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)

        let fields = try parseAuthResponse(response.body)
        guard let auth = fields["Auth"], !auth.isEmpty else {
            throw FinskyError.invalidAuthResponse("\(service) auth response did not contain Auth.")
        }
        return auth
    }

    private func authBody(
        token: String,
        email: String?,
        service: String,
        app: String,
        clientSignature: String,
        device: FinskyDeviceState,
        isAccessToken: Bool
    ) -> Data {
        FinskyForm.encode([
            ("accountType", "HOSTED_OR_GOOGLE"),
            ("Token", token),
            ("ACCESS_TOKEN", isAccessToken ? "1" : nil),
            ("Email", email),
            ("add_account", isAccessToken ? "1" : nil),
            ("check_email", !isAccessToken && email != nil ? "1" : nil),
            ("androidId", device.androidID == 0 ? nil : device.androidIDHex),
            ("has_permission", "1"),
            ("service", service),
            ("source", "android"),
            ("app", app),
            ("device_country", device.country),
            ("lang", device.locale),
            ("sdk_version", String(device.sdkVersion)),
            ("client_sig", clientSignature),
            ("system_partition", "1"),
            ("droidguard_results", "null")
        ])
    }

    func parseAuthResponse(_ data: Data) throws -> [String: String] {
        let fields = FinskyKeyValue.parse(data: data)
        guard !fields.isEmpty else {
            throw FinskyError.invalidAuthResponse("Auth response was empty or malformed.")
        }
        return fields
    }
}
