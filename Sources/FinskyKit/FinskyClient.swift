import Foundation

public protocol FinskyDownloading: Sendable {
    func auth(
        accessToken: String,
        fallbackEmail: String?,
        userID: String
    ) async throws -> FinskyCredential

    func importLegacyCredential(
        email: String,
        userID: String,
        masterToken: String
    ) async throws -> FinskyCredential

    func latest(
        packageName: String,
        abi: String,
        credential: FinskyCredential
    ) async throws -> FinskyVersion

    func download(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential,
        outputDirectory: URL,
        progress: @Sendable @escaping (FinskyDownloadProgress) -> Void
    ) async throws -> [FinskyAPK]

    func checkDownloadAccess(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential
    ) async throws
}

public struct FinskyClient: FinskyDownloading {
    private let authService: FinskyAuthService
    private let checkinService: FinskyCheckinService
    private let bootstrapService: FinskyBootstrapService
    private let apiService: FinskyAPIService
    private let deliveryService: FinskyDeliveryService
    private let downloader: FinskyDownloader

    public init(
        deviceStateDirectory: URL? = nil,
        endpoints: FinskyEndpoints = .production
    ) {
        self.init(
            transport: URLSessionFinskyHTTPTransport(),
            deviceStore: deviceStateDirectory.map(FileFinskyDeviceStateStore.init(directory:)),
            endpoints: endpoints
        )
    }

    init(
        transport: any FinskyHTTPTransport = URLSessionFinskyHTTPTransport(),
        deviceStore: (any FinskyDeviceStateStoring)? = nil,
        endpoints: FinskyEndpoints = .production
    ) {
        let retryingTransport = FinskyRetryingHTTPTransport(base: transport)
        authService = FinskyAuthService(transport: transport, endpoints: endpoints)
        checkinService = FinskyCheckinService(
            transport: transport,
            endpoints: endpoints,
            store: deviceStore
        )
        bootstrapService = FinskyBootstrapService(transport: transport, endpoints: endpoints)
        apiService = FinskyAPIService(transport: retryingTransport, endpoints: endpoints)
        deliveryService = FinskyDeliveryService(transport: retryingTransport, endpoints: endpoints)
        downloader = FinskyDownloader(transport: transport)
    }

    public func auth(
        accessToken: String,
        fallbackEmail: String?,
        userID: String
    ) async throws -> FinskyCredential {
        let device = try await checkinService.loadOrCreateDeviceState(userID: userID)
        let tokens = try await authService.exchangeAccessToken(
            accessToken: accessToken,
            fallbackEmail: fallbackEmail,
            device: device
        )
        let email = tokens.email ?? fallbackEmail
        return try await finalizeAuth(
            email: email,
            userID: userID,
            masterToken: tokens.masterToken,
            checkinAuthCookie: tokens.authCookie,
            device: device
        )
    }

    public func importLegacyCredential(
        email: String,
        userID: String,
        masterToken: String
    ) async throws -> FinskyCredential {
        let device = try await checkinService.loadOrCreateDeviceState(userID: userID)
        let checkinAuthCookie: String
        if device.androidID == 0 || device.securityToken == 0 || device.dfeConsistencyToken == nil {
            checkinAuthCookie = try await authService.requestAC2DMAuth(
                email: email,
                masterToken: masterToken,
                device: device
            )
        } else {
            checkinAuthCookie = ""
        }
        return try await finalizeAuth(
            email: email,
            userID: userID,
            masterToken: masterToken,
            checkinAuthCookie: checkinAuthCookie,
            device: device
        )
    }

    private func finalizeAuth(
        email: String?,
        userID: String,
        masterToken: String,
        checkinAuthCookie: String,
        device: FinskyDeviceState
    ) async throws -> FinskyCredential {
        var device = device
        if device.androidID == 0 || device.securityToken == 0 || device.dfeConsistencyToken == nil {
            device = try await checkinService.checkin(
                device,
                accountEmail: email,
                authCookie: checkinAuthCookie.isEmpty ? nil : checkinAuthCookie
            )
            try await checkinService.saveDeviceState(device, userID: userID)
        }

        let authCookie = try await authService.requestAndroidMarketAuth(
            email: email,
            masterToken: masterToken,
            device: device
        )
        let credential = FinskyCredential(
            email: email,
            userID: userID,
            masterToken: masterToken,
            authCookie: authCookie,
            device: device
        )
        let bootstrapped = try await bootstrapService.bootstrap(credential: credential)
        try await checkinService.saveDeviceState(bootstrapped.device, userID: userID)
        return bootstrapped
    }

    public func latest(
        packageName: String,
        abi: String,
        credential: FinskyCredential
    ) async throws -> FinskyVersion {
        let credential = try await preparedCredential(credential)
        return try await apiService.latest(
            packageName: packageName,
            abi: abi,
            credential: credential
        )
    }

    public func checkDownloadAccess(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential
    ) async throws {
        let credential = try await preparedCredential(credential)
        try await deliveryService.checkDownloadAccess(
            packageName: packageName,
            versionCode: versionCode,
            abi: abi,
            credential: credential
        )
    }

    public func download(
        packageName: String,
        versionCode: Int,
        abi: String,
        credential: FinskyCredential,
        outputDirectory: URL,
        progress: @Sendable @escaping (FinskyDownloadProgress) -> Void
    ) async throws -> [FinskyAPK] {
        let credential = try await preparedCredential(credential)
        let files = try await deliveryService.deliveryFiles(
            packageName: packageName,
            versionCode: versionCode,
            abi: abi,
            credential: credential
        )
        return try await downloader.download(
            packageName: packageName,
            versionCode: versionCode,
            files: files,
            outputDirectory: outputDirectory,
            device: credential.device,
            progress: progress
        )
    }

    private func preparedCredential(_ credential: FinskyCredential) async throws -> FinskyCredential {
        var current = credential
        if !current.device.isDFEBootstrapped,
           let stored = try? await checkinService.loadDeviceState(userID: current.userID),
           stored.isDFEBootstrapped {
            current.device = stored
        }
        guard !current.device.isDFEBootstrapped else {
            return current
        }
        let prepared = try await bootstrapService.bootstrap(credential: current)
        if prepared.device != current.device {
            try await checkinService.saveDeviceState(prepared.device, userID: prepared.userID)
        }
        return prepared
    }
}
