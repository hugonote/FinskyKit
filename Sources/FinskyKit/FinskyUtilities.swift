import Foundation
import SwiftProtobuf

enum FinskyHeaders {
    static func authUserAgent(device: FinskyDeviceState) -> String {
        "GoogleAuth/1.4 (\(device.product) \(device.buildID)); gzip"
    }

    static func checkinUserAgent(device: FinskyDeviceState) -> String {
        "Dalvik/2.1.0 (Linux; U; Android \(device.buildVersionRelease); \(device.model) Build/\(device.buildID))"
    }

    static func dfeUserAgent(device: FinskyDeviceState, preferredABI: String? = nil) -> String {
        let abis = device.supportedABIs.finskyPreferredABIOrder(preferredABI)
        return "Android-Finsky/\(device.vendingVersionString) (api=3,versionCode=\(device.vendingVersion),sdk=\(device.sdkVersion),device=\(device.device),hardware=\(device.product),product=\(device.product),platformVersionRelease=\(device.buildVersionRelease),buildId=\(device.buildID),isWideScreen=0,supportedAbis=\(abis.joined(separator: ";")))"
    }

    static func downloadUserAgent(device: FinskyDeviceState?) -> String {
        let buildVersionRelease = device?.buildVersionRelease ?? FinskyDeviceDefaults.buildVersionRelease
        let model = device?.model ?? FinskyDeviceDefaults.model
        let buildID = device?.buildID ?? FinskyDeviceDefaults.buildID
        return "AndroidDownloadManager/\(buildVersionRelease) (Linux; U; Android \(buildVersionRelease); \(model) Build/\(buildID))"
    }

    static func authHeaders(device: FinskyDeviceState, app: String) -> [String: String] {
        var headers = [
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "*/*",
            "User-Agent": authUserAgent(device: device),
            "app": app
        ]
        if device.androidID != 0 {
            headers["device"] = device.androidIDHex
        }
        return headers
    }

    static func dfeHeaders(
        credential: FinskyCredential,
        preferredABI: String? = nil,
        includeDeviceConfigToken: Bool = false
    ) -> [String: String] {
        let locale = credential.device.locale.replacingOccurrences(of: "_", with: "-")
        var headers = [
            "Authorization": "GoogleLogin auth=\(credential.authCookie)",
            "User-Agent": dfeUserAgent(device: credential.device, preferredABI: preferredABI),
            "Accept-Language": locale,
            "Accept": "application/x-protobuf",
            "X-DFE-Device-Id": credential.device.androidIDHex,
            "X-DFE-Client-Id": "am-android-google",
            "X-DFE-Network-Type": "4",
            "X-DFE-Request-Params": "timeoutMs=2500",
            "X-DFE-Content-Filters": ""
        ]
        if let consistencyToken = credential.device.dfeConsistencyToken {
            headers["X-DFE-Device-Checkin-Consistency-Token"] = consistencyToken
        }
        if let tocCookie = credential.device.dfeTocCookie, !tocCookie.isEmpty {
            headers["X-DFE-Cookie"] = tocCookie
        }
        if includeDeviceConfigToken,
           let deviceConfigToken = credential.device.dfeDeviceConfigToken,
           !deviceConfigToken.isEmpty {
            headers["X-DFE-Device-Config-Token"] = deviceConfigToken
        }
        return headers
    }
}

enum FinskyForm {
    static func encode(_ pairs: [(String, String?)]) -> Data {
        let encoded = pairs.compactMap { key, value -> String? in
            guard let value else {
                return nil
            }
            return "\(escape(key))=\(escape(value))"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }

    private static func escape(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        return encoded.replacingOccurrences(of: "%20", with: "+")
    }
}

enum FinskyKeyValue {
    static func parse(data: Data) -> [String: String] {
        guard let text = String(data: data, encoding: .utf8) else {
            return [:]
        }
        return text
            .split(whereSeparator: \.isNewline)
            .reduce(into: [String: String]()) { fields, line in
                guard let separator = line.firstIndex(of: "=") else {
                    return
                }
                let key = String(line[..<separator])
                let valueStart = line.index(after: separator)
                fields[key] = String(line[valueStart..<line.endIndex])
            }
    }
}

extension URL {
    func finskyAppendingQueryItems(_ items: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            throw FinskyError.invalidURL(absoluteString)
        }
        components.queryItems = (components.queryItems ?? []) + items
        guard let url = components.url else {
            throw FinskyError.invalidURL(absoluteString)
        }
        return url
    }
}

extension String {
    var finskySafeFileComponent: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        let safe = String(scalars)
        return safe.isEmpty ? "value" : safe
    }
}

extension Optional where Wrapped == String {
    var finskyIsNonEmpty: Bool {
        guard let value = self else {
            return false
        }
        return !value.isEmpty
    }
}

extension Array where Element == String {
    func finskyPreferredABIOrder(_ preferredABI: String?) -> [String] {
        guard let preferredABI, !preferredABI.isEmpty else {
            return self
        }
        var ordered = filter { $0 != preferredABI }
        ordered.insert(preferredABI, at: 0)
        return ordered
    }
}

extension JSONEncoder {
    static var finskyPretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension SwiftProtobuf.Message {
    init(finskyBody body: Data) throws {
        do {
            try self.init(serializedBytes: body.finskyDecompressedIfGzipped())
        } catch {
            throw FinskyError.invalidResponse("Google Play sent an answer that could not be read (\(body.count) bytes).")
        }
    }
}
