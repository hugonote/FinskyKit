import Foundation

public struct FinskyCredential: Codable, Sendable, Equatable {
    public var email: String?
    public var userID: String
    public var masterToken: String
    public var authCookie: String
    var device: FinskyDeviceState

    init(
        email: String?,
        userID: String,
        masterToken: String,
        authCookie: String,
        device: FinskyDeviceState
    ) {
        self.email = email
        self.userID = userID
        self.masterToken = masterToken
        self.authCookie = authCookie
        self.device = device
    }
}

public struct FinskyVersion: Codable, Sendable, Equatable {
    public var packageName: String
    public var versionCode: Int
    public var versionName: String?
    public var abi: String

    public init(packageName: String, versionCode: Int, versionName: String?, abi: String) {
        self.packageName = packageName
        self.versionCode = versionCode
        self.versionName = versionName
        self.abi = abi
    }
}

public struct FinskyAPK: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case base
        case split
    }

    public var kind: Kind
    public var splitName: String?
    public var fileName: String
    public var fileURL: URL
    public var sizeBytes: Int64
    public var sha256: String?

    public init(
        kind: Kind,
        splitName: String?,
        fileName: String,
        fileURL: URL,
        sizeBytes: Int64,
        sha256: String? = nil
    ) {
        self.kind = kind
        self.splitName = splitName
        self.fileName = fileName
        self.fileURL = fileURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public struct FinskyDownloadProgress: Sendable, Equatable {
    public var packageName: String
    public var fileName: String
    public var bytesReceived: Int64
    public var totalBytesReceived: Int64
    public var totalBytesExpected: Int64?
    public var completedFiles: Int
    public var totalFiles: Int
    public var speedBytesPerSecond: Double?
    public var etaSeconds: Double?

    public init(
        packageName: String,
        fileName: String,
        bytesReceived: Int64,
        totalBytesReceived: Int64,
        totalBytesExpected: Int64?,
        completedFiles: Int,
        totalFiles: Int,
        speedBytesPerSecond: Double? = nil,
        etaSeconds: Double? = nil
    ) {
        self.packageName = packageName
        self.fileName = fileName
        self.bytesReceived = bytesReceived
        self.totalBytesReceived = totalBytesReceived
        self.totalBytesExpected = totalBytesExpected
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.speedBytesPerSecond = speedBytesPerSecond
        self.etaSeconds = etaSeconds
    }
}
