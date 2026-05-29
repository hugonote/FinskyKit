import Foundation

public struct FinskyEndpoints: Sendable, Equatable {
    public var authURL: URL
    public var checkinURL: URL
    public var userSettingsURL: URL
    public var tocURL: URL
    public var uploadDeviceConfigURL: URL
    public var acceptTosURL: URL
    public var detailsURL: URL
    public var bulkDetailsURL: URL
    public var deliveryURL: URL

    public init(
        authURL: URL,
        checkinURL: URL,
        userSettingsURL: URL,
        tocURL: URL,
        uploadDeviceConfigURL: URL,
        acceptTosURL: URL,
        detailsURL: URL,
        bulkDetailsURL: URL,
        deliveryURL: URL
    ) {
        self.authURL = authURL
        self.checkinURL = checkinURL
        self.userSettingsURL = userSettingsURL
        self.tocURL = tocURL
        self.uploadDeviceConfigURL = uploadDeviceConfigURL
        self.acceptTosURL = acceptTosURL
        self.detailsURL = detailsURL
        self.bulkDetailsURL = bulkDetailsURL
        self.deliveryURL = deliveryURL
    }

    public static let production = FinskyEndpoints(
        authURL: URL(string: "https://android.clients.google.com/auth")!,
        checkinURL: URL(string: "https://android.clients.google.com/checkin")!,
        userSettingsURL: URL(string: "https://android.clients.google.com/fdfe/userSettings")!,
        tocURL: URL(string: "https://android.clients.google.com/fdfe/toc")!,
        uploadDeviceConfigURL: URL(string: "https://android.clients.google.com/fdfe/uploadDeviceConfig")!,
        acceptTosURL: URL(string: "https://android.clients.google.com/fdfe/acceptTos")!,
        detailsURL: URL(string: "https://android.clients.google.com/fdfe/details")!,
        bulkDetailsURL: URL(string: "https://android.clients.google.com/fdfe/bulkDetails")!,
        deliveryURL: URL(string: "https://android.clients.google.com/fdfe/delivery")!
    )
}
