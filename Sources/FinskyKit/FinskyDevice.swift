import Foundation

struct FinskyDeviceState: Codable, Sendable, Equatable {
    var androidID: UInt64
    var securityToken: UInt64
    var loggingID: Int64
    var consistencyToken: Data
    var deviceDataVersionInfo: String?
    var dfeTocCookie: String?
    var dfeDeviceConfigToken: String?
    var deviceConfigProfileVersion: Int
    var checkinTimeMsec: Int64?
    var serial: String
    var macAddress: String
    var meid: String
    var sdkVersion: Int
    var device: String
    var model: String
    var manufacturer: String
    var product: String
    var locale: String
    var country: String
    var timeZone: String
    var buildID: String
    var buildVersionRelease: String
    var buildFingerprint: String
    var vendingVersion: Int
    var vendingVersionString: String
    var supportedABIs: [String]

    init(
        androidID: UInt64,
        securityToken: UInt64,
        loggingID: Int64 = FinskyRandom.loggingID(),
        consistencyToken: Data,
        deviceDataVersionInfo: String? = nil,
        dfeTocCookie: String? = nil,
        dfeDeviceConfigToken: String? = nil,
        deviceConfigProfileVersion: Int = FinskyDeviceDefaults.deviceConfigProfileVersion,
        checkinTimeMsec: Int64? = nil,
        serial: String,
        macAddress: String,
        meid: String,
        sdkVersion: Int = FinskyDeviceDefaults.sdkVersion,
        device: String = FinskyDeviceDefaults.device,
        model: String = FinskyDeviceDefaults.model,
        manufacturer: String = FinskyDeviceDefaults.manufacturer,
        product: String = FinskyDeviceDefaults.product,
        locale: String = FinskyDeviceDefaults.locale,
        country: String = FinskyDeviceDefaults.country,
        timeZone: String = FinskyDeviceDefaults.timeZone,
        buildID: String = FinskyDeviceDefaults.buildID,
        buildVersionRelease: String = FinskyDeviceDefaults.buildVersionRelease,
        buildFingerprint: String = FinskyDeviceDefaults.buildFingerprint,
        vendingVersion: Int = FinskyDeviceDefaults.vendingVersion,
        vendingVersionString: String = FinskyDeviceDefaults.vendingVersionString,
        supportedABIs: [String] = FinskyDeviceDefaults.supportedABIs
    ) {
        self.androidID = androidID
        self.securityToken = securityToken
        self.loggingID = loggingID
        self.consistencyToken = consistencyToken
        self.deviceDataVersionInfo = deviceDataVersionInfo
        self.dfeTocCookie = dfeTocCookie
        self.dfeDeviceConfigToken = dfeDeviceConfigToken
        self.deviceConfigProfileVersion = deviceConfigProfileVersion
        self.checkinTimeMsec = checkinTimeMsec
        self.serial = serial
        self.macAddress = macAddress
        self.meid = meid
        self.sdkVersion = sdkVersion
        self.device = device
        self.model = model
        self.manufacturer = manufacturer
        self.product = product
        self.locale = locale
        self.country = country
        self.timeZone = timeZone
        self.buildID = buildID
        self.buildVersionRelease = buildVersionRelease
        self.buildFingerprint = buildFingerprint
        self.vendingVersion = vendingVersion
        self.vendingVersionString = vendingVersionString
        self.supportedABIs = supportedABIs
    }

    var androidIDHex: String {
        String(format: "%016llx", androidID)
    }

    var dfeConsistencyToken: String? {
        if let deviceDataVersionInfo, !deviceDataVersionInfo.isEmpty {
            return deviceDataVersionInfo
        }
        return String(data: consistencyToken, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    var isDFEBootstrapped: Bool {
        dfeDeviceConfigToken.finskyIsNonEmpty
            && deviceConfigProfileVersion >= FinskyDeviceConfiguration.profileVersion
    }

    private enum CodingKeys: String, CodingKey {
        case androidID
        case securityToken
        case loggingID
        case consistencyToken
        case deviceDataVersionInfo
        case dfeTocCookie
        case dfeDeviceConfigToken
        case deviceConfigProfileVersion
        case checkinTimeMsec
        case serial
        case macAddress
        case meid
        case sdkVersion
        case device
        case model
        case manufacturer
        case product
        case locale
        case country
        case timeZone
        case buildID
        case buildVersionRelease
        case buildFingerprint
        case vendingVersion
        case vendingVersionString
        case supportedABIs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.androidID = try container.decode(UInt64.self, forKey: .androidID)
        self.securityToken = try container.decode(UInt64.self, forKey: .securityToken)
        self.loggingID = try container.decodeIfPresent(Int64.self, forKey: .loggingID) ?? FinskyRandom.loggingID()
        self.consistencyToken = try container.decodeIfPresent(Data.self, forKey: .consistencyToken) ?? Data()
        self.deviceDataVersionInfo = try container.decodeIfPresent(String.self, forKey: .deviceDataVersionInfo)
        self.dfeTocCookie = try container.decodeIfPresent(String.self, forKey: .dfeTocCookie)
        self.dfeDeviceConfigToken = try container.decodeIfPresent(String.self, forKey: .dfeDeviceConfigToken)
        self.deviceConfigProfileVersion = try container.decodeIfPresent(Int.self, forKey: .deviceConfigProfileVersion) ?? 0
        self.checkinTimeMsec = try container.decodeIfPresent(Int64.self, forKey: .checkinTimeMsec)
        self.serial = try container.decode(String.self, forKey: .serial)
        self.macAddress = try container.decode(String.self, forKey: .macAddress)
        self.meid = try container.decode(String.self, forKey: .meid)
        self.sdkVersion = try container.decodeIfPresent(Int.self, forKey: .sdkVersion) ?? FinskyDeviceDefaults.sdkVersion
        self.device = try container.decodeIfPresent(String.self, forKey: .device) ?? FinskyDeviceDefaults.device
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? FinskyDeviceDefaults.model
        self.manufacturer = try container.decodeIfPresent(String.self, forKey: .manufacturer) ?? FinskyDeviceDefaults.manufacturer
        self.product = try container.decodeIfPresent(String.self, forKey: .product) ?? FinskyDeviceDefaults.product
        self.locale = try container.decodeIfPresent(String.self, forKey: .locale) ?? FinskyDeviceDefaults.locale
        self.country = try container.decodeIfPresent(String.self, forKey: .country) ?? FinskyDeviceDefaults.country
        self.timeZone = try container.decodeIfPresent(String.self, forKey: .timeZone) ?? FinskyDeviceDefaults.timeZone
        self.buildID = try container.decodeIfPresent(String.self, forKey: .buildID) ?? FinskyDeviceDefaults.buildID
        self.buildVersionRelease = try container.decodeIfPresent(String.self, forKey: .buildVersionRelease)
            ?? FinskyDeviceDefaults.buildVersionRelease
        self.buildFingerprint = try container.decodeIfPresent(String.self, forKey: .buildFingerprint)
            ?? FinskyDeviceDefaults.buildFingerprint
        self.vendingVersion = try container.decodeIfPresent(Int.self, forKey: .vendingVersion)
            ?? FinskyDeviceDefaults.vendingVersion
        self.vendingVersionString = try container.decodeIfPresent(String.self, forKey: .vendingVersionString)
            ?? FinskyDeviceDefaults.vendingVersionString
        self.supportedABIs = try container.decodeIfPresent([String].self, forKey: .supportedABIs)
            ?? FinskyDeviceDefaults.supportedABIs
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(androidID, forKey: .androidID)
        try container.encode(securityToken, forKey: .securityToken)
        try container.encode(loggingID, forKey: .loggingID)
        try container.encode(consistencyToken, forKey: .consistencyToken)
        try container.encodeIfPresent(deviceDataVersionInfo, forKey: .deviceDataVersionInfo)
        try container.encodeIfPresent(dfeTocCookie, forKey: .dfeTocCookie)
        try container.encodeIfPresent(dfeDeviceConfigToken, forKey: .dfeDeviceConfigToken)
        try container.encode(deviceConfigProfileVersion, forKey: .deviceConfigProfileVersion)
        try container.encodeIfPresent(checkinTimeMsec, forKey: .checkinTimeMsec)
        try container.encode(serial, forKey: .serial)
        try container.encode(macAddress, forKey: .macAddress)
        try container.encode(meid, forKey: .meid)
        try container.encode(sdkVersion, forKey: .sdkVersion)
        try container.encode(device, forKey: .device)
        try container.encode(model, forKey: .model)
        try container.encode(manufacturer, forKey: .manufacturer)
        try container.encode(product, forKey: .product)
        try container.encode(locale, forKey: .locale)
        try container.encode(country, forKey: .country)
        try container.encode(timeZone, forKey: .timeZone)
        try container.encode(buildID, forKey: .buildID)
        try container.encode(buildVersionRelease, forKey: .buildVersionRelease)
        try container.encode(buildFingerprint, forKey: .buildFingerprint)
        try container.encode(vendingVersion, forKey: .vendingVersion)
        try container.encode(vendingVersionString, forKey: .vendingVersionString)
        try container.encode(supportedABIs, forKey: .supportedABIs)
    }
}

enum FinskyDeviceDefaults {
    static let sdkVersion = 36
    static let device = "D001"
    static let model = "DIY_D001"
    static let manufacturer = "diy"
    static let product = "desktop"
    static let locale = "en_US"
    static let country = "us"
    static let timeZone = "America/New_York"
    static let buildID = "DSKTOP"
    static let buildVersionRelease = "6.0.1"
    static let buildFingerprint = "diy/desktop/desktop:6.0/DSKTOP/desktop:user/release-keys"
    static let vendingVersion = 84_582_130
    static let vendingVersionString = "45.8.21-31 [0] [PR] 747433787"
    static let supportedABIs = ["arm64-v8a", "armeabi-v7a", "armeabi"]
    static let deviceConfigProfileVersion = 3
}

struct FinskyDeviceFactory: Sendable {
    init() {}

    func make() -> FinskyDeviceState {
        FinskyDeviceState(
            androidID: 0,
            securityToken: 0,
            loggingID: FinskyRandom.loggingID(),
            consistencyToken: Data(),
            serial: FinskyRandom.hex(byteCount: 6),
            macAddress: FinskyRandom.macAddress(),
            meid: FinskyRandom.decimalDigits(count: 14)
        )
    }
}

protocol FinskyDeviceStateStoring: Sendable {
    func load(userID: String) async throws -> FinskyDeviceState?
    func save(_ state: FinskyDeviceState, userID: String) async throws
}

struct FileFinskyDeviceStateStore: FinskyDeviceStateStoring {
    var directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func load(userID: String) async throws -> FinskyDeviceState? {
        let url = fileURL(userID: userID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(FinskyDeviceState.self, from: data)
    }

    func save(_ state: FinskyDeviceState, userID: String) async throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: directory.path
        )
        let data = try JSONEncoder.finskyPretty.encode(state)
        let url = fileURL(userID: userID)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: url.path
        )
    }

    func fileURL(userID: String) -> URL {
        directory
            .appendingPathComponent(userID.finskySafeFileComponent, isDirectory: false)
            .appendingPathExtension("json")
    }
}

private enum FinskyRandom {
    static func data(byteCount: Int) -> Data {
        Data((0..<byteCount).map { _ in UInt8.random(in: 0...UInt8.max) })
    }

    static func hex(byteCount: Int) -> String {
        data(byteCount: byteCount).map { String(format: "%02x", $0) }.joined()
    }

    static func macAddress() -> String {
        (0..<6)
            .map { _ in String(format: "%02x", UInt8.random(in: 0...UInt8.max)) }
            .joined(separator: ":")
    }

    static func decimalDigits(count: Int) -> String {
        (0..<count).map { _ in String(Int.random(in: 0...9)) }.joined()
    }

    static func loggingID() -> Int64 {
        Int64.random(in: 1...Int64.max)
    }
}
