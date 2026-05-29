import Foundation

struct FinskyCheckinService: Sendable {
    private let transport: any FinskyHTTPTransport
    private let endpoints: FinskyEndpoints
    private let store: (any FinskyDeviceStateStoring)?
    private let factory: FinskyDeviceFactory

    init(
        transport: any FinskyHTTPTransport,
        endpoints: FinskyEndpoints = .production,
        store: (any FinskyDeviceStateStoring)? = nil,
        factory: FinskyDeviceFactory = FinskyDeviceFactory()
    ) {
        self.transport = transport
        self.endpoints = endpoints
        self.store = store
        self.factory = factory
    }

    func loadOrCreateDeviceState(userID: String) async throws -> FinskyDeviceState {
        if let stored = try await store?.load(userID: userID) {
            return stored
        }
        return factory.make()
    }

    func loadDeviceState(userID: String) async throws -> FinskyDeviceState? {
        try await store?.load(userID: userID)
    }

    func saveDeviceState(_ state: FinskyDeviceState, userID: String) async throws {
        try await store?.save(state, userID: userID)
    }

    func checkin(
        _ state: FinskyDeviceState,
        accountEmail: String? = nil,
        authCookie: String? = nil
    ) async throws -> FinskyDeviceState {
        let message = makeCheckinRequest(
            state: state,
            accountEmail: accountEmail,
            authCookie: authCookie
        )

        let body = try FinskyGzip.compress(message.serializedData())
        let request = FinskyHTTPRequest(
            method: .post,
            url: endpoints.checkinURL,
            headers: [
                "Content-Type": "application/x-protobuffer",
                "Content-Encoding": "gzip",
                "Accept-Encoding": "gzip",
                "User-Agent": FinskyHeaders.checkinUserAgent(device: state)
            ],
            body: body
        )
        let response = try await transport.send(request)
        try FinskyError.throwIfNeeded(statusCode: response.statusCode, body: response.utf8Body)

        guard !response.body.isEmpty else {
            throw FinskyError.invalidResponse("Checkin response was empty.")
        }

        let responseBody = try response.body.finskyDecompressedIfGzipped()
        let checkedIn = try Finsky_GSF_AndroidCheckinResponse(serializedBytes: responseBody)
        guard checkedIn.androidID != nil, checkedIn.securityToken != nil else {
            throw FinskyError.invalidResponse("Checkin response did not contain androidId/securityToken.")
        }

        return state.applying(checkin: checkedIn)
    }

    private func makeCheckinRequest(
        state: FinskyDeviceState,
        accountEmail: String?,
        authCookie: String?
    ) -> Finsky_GSF_AndroidCheckinRequest {
        var request = Finsky_GSF_AndroidCheckinRequest()
        request.version = 3
        request.fragment = 0
        request.locale = state.locale
        request.timeZone = state.timeZone
        request.loggingID = state.loggingID
        request.serialNumber = state.serial
        request.meid = state.meid

        if state.androidID != 0 {
            request.id = Int64(bitPattern: state.androidID)
        }
        if state.securityToken != 0 {
            request.securityToken = state.securityToken
        }
        if let consistencyToken = state.dfeConsistencyToken {
            request.deviceDataVersionInfo = consistencyToken
        }
        if !state.macAddress.isEmpty {
            request.macAddress = [state.macAddress]
            request.macAddressType = ["wifi"]
        }
        if let accountEmail, let authCookie, !accountEmail.isEmpty, !authCookie.isEmpty {
            request.accountCookie = ["[\(accountEmail)]", authCookie]
        }

        var checkin = Finsky_GSF_AndroidCheckinProto()
        checkin.deviceType = 3
        checkin.voiceCapable = false
        checkin.userNumber = 0
        checkin.roaming = "WIFI::"
        checkin.lastCheckinMsec = state.checkinTimeMsec ?? 0
        if state.checkinTimeMsec == nil || state.checkinTimeMsec == 0 {
            var event = Finsky_GSF_AndroidEventProto()
            event.tag = "event_log_start"
            event.timeMsec = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
            checkin.event = [event]
        }
        checkin.build = buildProto(from: state)
        request.checkin = checkin

        request.deviceConfiguration = FinskyDeviceConfiguration.proto(from: state)
        return request
    }

    private func buildProto(from state: FinskyDeviceState) -> Finsky_GSF_AndroidBuildProto {
        var build = Finsky_GSF_AndroidBuildProto()
        build.id = state.buildFingerprint
        build.product = state.product
        build.carrier = state.manufacturer
        build.bootloader = "unknown"
        build.client = "android-google"
        build.timestamp = 1_480_546_800
        build.googleServices = 251_333_035
        build.device = state.device
        build.sdkVersion = Int32(state.sdkVersion)
        build.model = state.model
        build.manufacturer = state.manufacturer
        build.buildProduct = state.product
        build.otaInstalled = false
        return build
    }

}

private extension FinskyDeviceState {
    func applying(checkin response: Finsky_GSF_AndroidCheckinResponse) -> FinskyDeviceState {
        FinskyDeviceState(
            androidID: response.androidID ?? androidID,
            securityToken: response.securityToken ?? securityToken,
            loggingID: loggingID,
            consistencyToken: response.deviceDataVersionInfo.isEmpty
                ? consistencyToken
                : Data(response.deviceDataVersionInfo.utf8),
            deviceDataVersionInfo: response.deviceDataVersionInfo.isEmpty ? deviceDataVersionInfo : response.deviceDataVersionInfo,
            dfeTocCookie: dfeTocCookie,
            dfeDeviceConfigToken: dfeDeviceConfigToken,
            deviceConfigProfileVersion: deviceConfigProfileVersion,
            checkinTimeMsec: response.timeMsec ?? checkinTimeMsec,
            serial: serial,
            macAddress: macAddress,
            meid: meid,
            sdkVersion: sdkVersion,
            device: device,
            model: model,
            manufacturer: manufacturer,
            product: product,
            locale: locale,
            country: country,
            timeZone: timeZone,
            buildID: buildID,
            buildVersionRelease: buildVersionRelease,
            buildFingerprint: buildFingerprint,
            vendingVersion: vendingVersion,
            vendingVersionString: vendingVersionString,
            supportedABIs: supportedABIs
        )
    }
}
