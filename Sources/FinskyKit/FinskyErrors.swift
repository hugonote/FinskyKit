import Foundation

public enum FinskyError: Error, Sendable, Equatable {
    case invalidURL(String)
    case invalidAuthResponse(String)
    case httpStatus(code: Int, body: String?)
    case notOwned(packageName: String)
    case notPurchased(packageName: String)
    case noEntitlement(packageName: String)
    case unavailable(packageName: String, message: String)
    case versionCodeMissing(String)
    case invalidResponse(String)
}

extension FinskyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "Invalid URL: \(value)"
        case .invalidAuthResponse(let message):
            return "Invalid Google auth response: \(message)"
        case .httpStatus(let code, let body):
            if let body, !body.isEmpty {
                return "HTTP \(code): \(body)"
            }
            return "HTTP \(code)"
        case .notOwned(let packageName):
            return "\(packageName) is not owned by the account."
        case .notPurchased(let packageName):
            return "\(packageName) is not purchased by the account."
        case .noEntitlement(let packageName):
            return "No download entitlement for \(packageName)."
        case .unavailable(let packageName, let message):
            return "\(packageName) is unavailable: \(message)"
        case .versionCodeMissing(let message):
            return "Finsky response did not contain an app version code: \(message)"
        case .invalidResponse(let message):
            return "Invalid Finsky response: \(message)"
        }
    }
}

extension FinskyError {
    static func throwIfNeeded(
        statusCode: Int,
        body: String?,
        packageName: String? = nil
    ) throws {
        guard !(200..<300).contains(statusCode) else {
            return
        }

        if let packageName,
           let body,
           let entitlement = entitlementError(in: body, packageName: packageName) {
            throw entitlement
        }

        throw FinskyError.httpStatus(code: statusCode, body: body)
    }

    static func entitlementError(in body: String, packageName: String) -> FinskyError? {
        if body.range(of: "not owned", options: .caseInsensitive) != nil {
            return .notOwned(packageName: packageName)
        }
        if body.range(of: "not purchased", options: .caseInsensitive) != nil {
            return .notPurchased(packageName: packageName)
        }
        if body.range(of: "no entitlement", options: .caseInsensitive) != nil
            || body.range(of: "not entitled", options: .caseInsensitive) != nil {
            return .noEntitlement(packageName: packageName)
        }
        return nil
    }
}
