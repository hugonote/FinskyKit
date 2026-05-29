import Foundation

extension Finsky_DFE_ResponseWrapper {
    var finskyDiagnosticSummary: String {
        var parts: [String] = []
        if let commands {
            var commandParts: [String] = []
            if let clearCache = commands.clearCache {
                commandParts.append("clearCache=\(clearCache)")
            }
            if !commands.displayErrorMessage.isEmpty {
                commandParts.append("displayError=\(commands.displayErrorMessage.finskyDiagnosticSnippet)")
            }
            if !commands.logErrorStacktrace.isEmpty {
                commandParts.append("hasLogErrorStacktrace=true")
            }
            if !commandParts.isEmpty {
                parts.append("commands(\(commandParts.joined(separator: ", ")))")
            }
        }

        guard let payload else {
            return parts.isEmpty ? "wrapper payload is missing." : parts.joined(separator: "; ")
        }

        var payloadParts: [String] = []
        if let details = payload.detailsResponse {
            payloadParts.append("detailsResponse(\(details.finskyDiagnosticSummary))")
        }
        if let toc = payload.tocResponse {
            payloadParts.append("tocResponse(requiresUploadDeviceConfig=\(toc.requiresUploadDeviceConfig.map(String.init) ?? "missing"), hasCookie=\(!toc.cookie.isEmpty), hasTosToken=\(!toc.tosToken.isEmpty))")
        }
        if let bulk = payload.bulkDetailsResponse {
            payloadParts.append("bulkDetailsResponse(entries=\(bulk.entry.count), first=\(bulk.entry.first?.doc?.finskyDiagnosticSummary ?? "missing"))")
        }
        if let delivery = payload.deliveryResponse {
            let versionCodes = delivery.appDeliveryData?.additionalFile.compactMap(\.versionCode) ?? []
            let versions = versionCodes.isEmpty ? "none" : versionCodes.map(String.init).joined(separator: "|")
            payloadParts.append("deliveryResponse(status=\(delivery.status.map(String.init) ?? "missing"), hasAppDeliveryData=\(delivery.appDeliveryData != nil), additionalFileVersionCodes=\(versions))")
        }
        if payload.acceptTosResponse != nil {
            payloadParts.append("acceptTosResponse")
        }
        if let upload = payload.uploadDeviceConfigResponse {
            payloadParts.append("uploadDeviceConfigResponse(hasToken=\(!upload.uploadDeviceConfigToken.isEmpty))")
        }

        if payloadParts.isEmpty {
            parts.append("payload did not contain known response fields")
        } else {
            parts.append("payload: \(payloadParts.joined(separator: ", "))")
        }
        return parts.joined(separator: "; ")
    }
}

private extension Finsky_DFE_DetailsResponse {
    var finskyDiagnosticSummary: String {
        guard let doc = docV2 else {
            return "docV2=missing"
        }
        return doc.finskyDiagnosticSummary
    }
}

private extension Finsky_DFE_DocV2 {
    var finskyDiagnosticSummary: String {
        var parts = [
            "docid=\(docid.finskyDiagnosticSnippet)",
            "backendDocid=\(backendDocid.finskyDiagnosticSnippet)",
            "hasDetails=\(details != nil)"
        ]
        if let appDetails = details?.appDetails {
            parts.append("hasAppDetails=true")
            parts.append("versionCode=\(appDetails.versionCode.map(String.init) ?? "missing")")
            parts.append("packageName=\(appDetails.packageName.finskyDiagnosticSnippet)")
            let fileVersionCodes = appDetails.file.compactMap(\.versionCode)
            parts.append("fileVersionCodes=\(fileVersionCodes.isEmpty ? "none" : fileVersionCodes.map(String.init).joined(separator: "|"))")
        } else {
            parts.append("hasAppDetails=false")
        }
        return parts.joined(separator: ", ")
    }
}

private extension String {
    var finskyDiagnosticSnippet: String {
        guard !isEmpty else {
            return "empty"
        }
        let normalized = replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if normalized.count <= 160 {
            return normalized
        }
        return String(normalized.prefix(157)) + "..."
    }
}
