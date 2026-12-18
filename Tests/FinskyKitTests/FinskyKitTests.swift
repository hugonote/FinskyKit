import CryptoKit
import Foundation
import XCTest
@testable import FinskyKit

final class FinskyKitTests: XCTestCase {
    func testAuthParsesTokenAndFormsAccessTokenRequest() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Email=user@example.com\nToken=master-token\nAuth=ac2dm-cookie\n".utf8)
        ))
        let service = FinskyAuthService(transport: transport, endpoints: .test)

        let tokens = try await service.exchangeAccessToken(
            accessToken: "access token",
            fallbackEmail: "user@example.com",
            device: .fixture
        )

        XCTAssertEqual(tokens.email, "user@example.com")
        XCTAssertEqual(tokens.masterToken, "master-token")
        XCTAssertEqual(tokens.authCookie, "ac2dm-cookie")

        let requests = await transport.recordedRequests()
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.url, FinskyEndpoints.test.authURL)
        XCTAssertEqual(request.headers["Content-Type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(request.headers["app"], "com.google.android.gsf")

        let body = try XCTUnwrap(String(data: try XCTUnwrap(request.body), encoding: .utf8))
        XCTAssertTrue(body.contains("Token=access+token"))
        XCTAssertFalse(body.contains("oauth2:"))
        XCTAssertTrue(body.contains("ACCESS_TOKEN=1"))
        XCTAssertTrue(body.contains("service=ac2dm"))
        XCTAssertTrue(body.contains("androidId=0123456789abcdef"))
        XCTAssertTrue(body.contains("sdk_version=36"))
        XCTAssertTrue(body.contains("client_sig=61ed377e85d386a8dfee6b864bd85b0bfaa5af81"))
        XCTAssertTrue(body.contains("droidguard_results=null"))
    }

    func testAndroidMarketAuthParsesAuthCookie() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Auth=androidmarket-cookie\n".utf8)
        ))
        let service = FinskyAuthService(transport: transport, endpoints: .test)

        let cookie = try await service.requestAndroidMarketAuth(
            email: "user@example.com",
            masterToken: "master-token",
            device: .fixture
        )

        XCTAssertEqual(cookie, "androidmarket-cookie")
        let requests = await transport.recordedRequests()
        let body = String(data: try XCTUnwrap(requests.first?.body), encoding: .utf8)
        XCTAssertTrue(try XCTUnwrap(body).contains("service=androidmarket"))
        XCTAssertTrue(try XCTUnwrap(body).contains("Token=master-token"))
        XCTAssertTrue(try XCTUnwrap(body).contains("client_sig=38918a453d07199354f8b19af05ec6562ced5788"))
    }

    func testDeviceStatePersistsAndLoadsFromFileStore() async throws {
        let directory = try temporaryDirectory()
        let store = FileFinskyDeviceStateStore(directory: directory)

        try await store.save(.fixture, userID: "user@example.com")
        let loaded = try await store.load(userID: "user@example.com")

        XCTAssertEqual(loaded, .fixture)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(userID: "user@example.com").path))
        XCTAssertEqual(try posixPermissions(at: directory), 0o700)
        XCTAssertEqual(try posixPermissions(at: store.fileURL(userID: "user@example.com")), 0o600)
    }

    func testDeviceFactoryCreatesStableAndroidIdentifiers() {
        let state = FinskyDeviceFactory().make()

        XCTAssertGreaterThan(state.loggingID, 0)
        XCTAssertEqual(state.serial.count, 12)
        XCTAssertTrue(state.serial.allSatisfy(\.isHexDigit))
        XCTAssertFalse(state.serial.hasPrefix("FK"))
    }

    func testCheckinPostsProtobufAndAppliesServerTokens() async throws {
        var returned = Finsky_GSF_AndroidCheckinResponse()
        returned.androidID = 0xfedcba9876543210
        returned.securityToken = 0x8877665544332211
        returned.timeMsec = 1_700_000_000_000
        returned.deviceDataVersionInfo = "server-consistency-token"

        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            headers: ["Content-Type": "application/x-protobuffer"],
            body: try returned.serializedData()
        ))
        let service = FinskyCheckinService(transport: transport, endpoints: .test)

        let state = try await service.checkin(
            .fixture,
            accountEmail: "user@example.com",
            authCookie: "ac2dm-cookie"
        )

        XCTAssertEqual(state.androidID, 0xfedcba9876543210)
        XCTAssertEqual(state.securityToken, 0x8877665544332211)
        XCTAssertEqual(state.loggingID, FinskyDeviceState.fixture.loggingID)
        XCTAssertEqual(state.checkinTimeMsec, returned.timeMsec)
        XCTAssertEqual(state.deviceDataVersionInfo, "server-consistency-token")

        let requests = await transport.recordedRequests()
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url, FinskyEndpoints.test.checkinURL)
        XCTAssertEqual(request.headers["Content-Type"], "application/x-protobuffer")
        XCTAssertEqual(request.headers["Content-Encoding"], "gzip")
        XCTAssertEqual(request.headers["Accept-Encoding"], "gzip")

        let body = try FinskyGzip.decompress(try XCTUnwrap(request.body))
        let decoded = try Finsky_GSF_AndroidCheckinRequest(serializedBytes: body)
        XCTAssertEqual(decoded.id, Optional(Int64(bitPattern: FinskyDeviceState.fixture.androidID)))
        XCTAssertEqual(decoded.securityToken, Optional(FinskyDeviceState.fixture.securityToken))
        XCTAssertEqual(decoded.loggingID, Optional(FinskyDeviceState.fixture.loggingID))
        XCTAssertEqual(decoded.version, 3 as Int32)
        XCTAssertEqual(decoded.fragment, 0 as Int32)
        XCTAssertEqual(decoded.accountCookie, ["[user@example.com]", "ac2dm-cookie"])
        XCTAssertEqual(decoded.deviceConfiguration?.nativePlatform.first, "arm64-v8a")
        XCTAssertEqual(decoded.checkin?.build?.sdkVersion, 36 as Int32)
    }

    func testLatestBuildsDFERequestAndParsesResponseWrapper() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try detailsResponse(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                versionString: "1.20.81.01"
            )
        ))
        let service = FinskyAPIService(transport: transport, endpoints: .test)

        let version = try await service.latest(
            packageName: "com.mojang.minecraftpe",
            abi: "arm64-v8a",
            credential: .fixture
        )

        XCTAssertEqual(version.packageName, "com.mojang.minecraftpe")
        XCTAssertEqual(version.versionCode, 840626000)
        XCTAssertEqual(version.versionName, "1.20.81.01")
        XCTAssertEqual(version.abi, "arm64-v8a")

        let requests = await transport.recordedRequests()
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url.path, "/fdfe/details")
        XCTAssertEqual(request.headers["Authorization"], "GoogleLogin auth=androidmarket-cookie")
        XCTAssertEqual(request.headers["Accept"], "application/x-protobuf")
        XCTAssertEqual(request.headers["X-DFE-Device-Checkin-Consistency-Token"], "fixture-token")
        XCTAssertEqual(request.headers["X-DFE-Cookie"], "fixture-toc-cookie")
        XCTAssertNil(request.headers["X-DFE-Device-Config-Token"])
        XCTAssertEqual(request.queryValue("doc"), "com.mojang.minecraftpe")
        XCTAssertNil(request.queryValue("abi"))
        XCTAssertTrue(try XCTUnwrap(request.headers["User-Agent"]).contains("supportedAbis=arm64-v8a;"))
    }

    func testLatestFallsBackToBulkDetailsWhenDetailsOmitsVersionCode() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try detailsResponseWithoutVersionCode(packageName: "com.mojang.minecraftpe")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try bulkDetailsResponse(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                versionString: "1.20.81.01"
            )
        ))
        let service = FinskyAPIService(transport: transport, endpoints: .test)

        let version = try await service.latest(
            packageName: "com.mojang.minecraftpe",
            abi: "arm64-v8a",
            credential: .fixture
        )

        XCTAssertEqual(version.versionCode, 840626000)
        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), ["/fdfe/details", "/fdfe/bulkDetails"])
        let bulkRequest = try XCTUnwrap(requests.last)
        XCTAssertEqual(bulkRequest.method, .post)
        XCTAssertEqual(bulkRequest.headers["Content-Type"], "application/x-protobuf")
        XCTAssertEqual(bulkRequest.headers["X-DFE-Device-Config-Token"], "fixture-device-config-token")
        let body = try Finsky_DFE_BulkDetailsRequest(serializedBytes: try XCTUnwrap(bulkRequest.body))
        XCTAssertEqual(body.entry.first?.docid, "com.mojang.minecraftpe")
        XCTAssertEqual(body.entry.first?.includeDetails, true)
    }

    func testLatestFallsBackToDeliveryWhenDetailsAndBulkOmitVersionCode() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try detailsResponseWithoutVersionCode(packageName: "com.mojang.minecraftpe")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try emptyBulkDetailsResponse()
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try deliveryLatestResponse(versionCode: 840626000)
        ))
        let service = FinskyAPIService(transport: transport, endpoints: .test)

        let version = try await service.latest(
            packageName: "com.mojang.minecraftpe",
            abi: "arm64-v8a",
            credential: .fixture
        )

        XCTAssertEqual(version.versionCode, 840626000)
        XCTAssertNil(version.versionName)
        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), ["/fdfe/details", "/fdfe/bulkDetails", "/fdfe/delivery"])
        XCTAssertNil(requests.last?.queryValue("vc"))
        XCTAssertEqual(requests.last?.queryValues("fdcf"), ["1", "2"])
    }

    func testClientRetriesTransientGETFailuresForLatest() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(statusCode: 429, body: Data("busy".utf8)))
        await transport.enqueue(FinskyHTTPResponse(statusCode: 503, body: Data("try later".utf8)))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try detailsResponse(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                versionString: "1.20.81.01"
            )
        ))
        let client = FinskyClient(transport: transport, endpoints: .test)

        let version = try await client.latest(
            packageName: "com.mojang.minecraftpe",
            abi: "arm64-v8a",
            credential: .fixture
        )

        XCTAssertEqual(version.versionCode, 840626000)
        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), ["/fdfe/details", "/fdfe/details", "/fdfe/details"])
    }

    func testClientRetriesTransientGETFailuresForDelivery() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(statusCode: 500, body: Data("server error".utf8)))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try deliveryResponse(
                baseURL: "https://download.test/base.apk",
                gzippedBaseURL: "",
                gzippedBaseSize: 0,
                splitID: "config.arm64_v8a",
                splitURL: "https://download.test/split.apk"
            )
        ))
        let client = FinskyClient(transport: transport, endpoints: .test)

        try await client.checkDownloadAccess(
            packageName: "com.mojang.minecraftpe",
            versionCode: 840626000,
            abi: "arm64-v8a",
            credential: .fixture
        )

        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), ["/fdfe/delivery", "/fdfe/delivery"])
    }



    func testClientAuthBootstrapsDFEState() async throws {
        var checkin = Finsky_GSF_AndroidCheckinResponse()
        checkin.androidID = FinskyDeviceState.fixture.androidID
        checkin.securityToken = FinskyDeviceState.fixture.securityToken
        checkin.deviceDataVersionInfo = "server-consistency-token"

        let store = MemoryDeviceStore()
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Email=user@example.com\nToken=master-token\nAuth=ac2dm-cookie\n".utf8)
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try checkin.serializedData()
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Auth=androidmarket-cookie\n".utf8)
        ))
        await transport.enqueue(FinskyHTTPResponse(statusCode: 200))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try tocResponse(requiresUploadDeviceConfig: true, cookie: "initial-toc-cookie")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try uploadDeviceConfigResponse(token: "device-config-token")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try tocResponse(
                requiresUploadDeviceConfig: false,
                cookie: "toc-cookie",
                tosToken: "tos-token",
                tosContent: "Terms"
            )
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try acceptTosResponse()
        ))

        let client = FinskyClient(
            transport: transport,
            deviceStore: store,
            endpoints: .test
        )

        let credential = try await client.auth(
            accessToken: "access-token",
            fallbackEmail: "user@example.com",
            userID: "user-id"
        )

        XCTAssertEqual(credential.authCookie, "androidmarket-cookie")
        XCTAssertEqual(credential.device.dfeTocCookie, "toc-cookie")
        XCTAssertEqual(credential.device.dfeDeviceConfigToken, "device-config-token")
        let saved = try await store.load(userID: "user-id")
        XCTAssertEqual(saved?.dfeTocCookie, "toc-cookie")
        XCTAssertEqual(saved?.dfeDeviceConfigToken, "device-config-token")

        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), [
            "/auth",
            "/checkin",
            "/auth",
            "/fdfe/userSettings",
            "/fdfe/toc",
            "/fdfe/uploadDeviceConfig",
            "/fdfe/toc",
            "/fdfe/acceptTos"
        ])
        let uploadRequest = try XCTUnwrap(requests.first { $0.url.path == "/fdfe/uploadDeviceConfig" })
        XCTAssertEqual(uploadRequest.headers["Content-Type"], "application/x-protobuf")
        XCTAssertEqual(uploadRequest.headers["X-DFE-Cookie"], "initial-toc-cookie")

        let uploadBody = try Finsky_DFE_UploadDeviceConfigRequest(
            serializedBytes: try XCTUnwrap(uploadRequest.body)
        )
        XCTAssertEqual(uploadBody.deviceConfiguration?.nativePlatform.first, "arm64-v8a")
        XCTAssertEqual(uploadBody.shortDescription?.fingerprint, FinskyDeviceDefaults.buildFingerprint)
        XCTAssertEqual(uploadBody.shortDescription?.userCount, 1 as Int32)

        let secondToc = requests.filter { $0.url.path == "/fdfe/toc" }[1]
        XCTAssertEqual(secondToc.headers["X-DFE-Device-Config-Token"], "device-config-token")

        let acceptTos = try XCTUnwrap(requests.first { $0.url.path == "/fdfe/acceptTos" })
        XCTAssertEqual(acceptTos.headers["X-DFE-Cookie"], "toc-cookie")
        XCTAssertNil(acceptTos.headers["X-DFE-Device-Config-Token"])
        let acceptBody = String(data: try XCTUnwrap(acceptTos.body), encoding: .utf8)
        XCTAssertEqual(acceptBody, "toscme=false&tost=tos-token")
    }

    func testClientImportsLegacyMasterTokenCredential() async throws {
        var checkin = Finsky_GSF_AndroidCheckinResponse()
        checkin.androidID = FinskyDeviceState.fixture.androidID
        checkin.securityToken = FinskyDeviceState.fixture.securityToken
        checkin.deviceDataVersionInfo = "server-consistency-token"

        let store = MemoryDeviceStore()
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Auth=ac2dm-cookie\n".utf8)
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try checkin.serializedData()
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: Data("Auth=androidmarket-cookie\n".utf8)
        ))
        await transport.enqueue(FinskyHTTPResponse(statusCode: 200))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try tocResponse(requiresUploadDeviceConfig: true, cookie: "initial-toc-cookie")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try uploadDeviceConfigResponse(token: "device-config-token")
        ))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try tocResponse(requiresUploadDeviceConfig: false, cookie: "toc-cookie")
        ))

        let client = FinskyClient(
            transport: transport,
            deviceStore: store,
            endpoints: .test
        )

        let credential = try await client.importLegacyCredential(
            email: "user@example.com",
            userID: "user-id",
            masterToken: "legacy-master-token"
        )

        XCTAssertEqual(credential.email, "user@example.com")
        XCTAssertEqual(credential.userID, "user-id")
        XCTAssertEqual(credential.masterToken, "legacy-master-token")
        XCTAssertEqual(credential.authCookie, "androidmarket-cookie")
        XCTAssertEqual(credential.device.dfeTocCookie, "toc-cookie")
        XCTAssertEqual(credential.device.dfeDeviceConfigToken, "device-config-token")
        let saved = try await store.load(userID: "user-id")
        XCTAssertEqual(saved?.dfeTocCookie, "toc-cookie")
        XCTAssertEqual(saved?.dfeDeviceConfigToken, "device-config-token")

        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.path), [
            "/auth",
            "/checkin",
            "/auth",
            "/fdfe/userSettings",
            "/fdfe/toc",
            "/fdfe/uploadDeviceConfig",
            "/fdfe/toc"
        ])
        let checkinRequest = try XCTUnwrap(requests.first { $0.url.path == "/checkin" })
        let checkinBody = try FinskyGzip.decompress(try XCTUnwrap(checkinRequest.body))
        let decodedCheckin = try Finsky_GSF_AndroidCheckinRequest(serializedBytes: checkinBody)
        XCTAssertEqual(decodedCheckin.accountCookie, ["[user@example.com]", "ac2dm-cookie"])

        let authRequests = requests.filter { $0.url.path == "/auth" }
        let ac2dmBody = String(data: try XCTUnwrap(authRequests.first?.body), encoding: .utf8)
        XCTAssertTrue(try XCTUnwrap(ac2dmBody).contains("Token=legacy-master-token"))
        XCTAssertTrue(try XCTUnwrap(ac2dmBody).contains("service=ac2dm"))
        XCTAssertFalse(try XCTUnwrap(ac2dmBody).contains("ACCESS_TOKEN=1"))

        let androidMarketBody = String(data: try XCTUnwrap(authRequests.last?.body), encoding: .utf8)
        XCTAssertTrue(try XCTUnwrap(androidMarketBody).contains("Token=legacy-master-token"))
        XCTAssertTrue(try XCTUnwrap(androidMarketBody).contains("service=androidmarket"))

        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try detailsResponse(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                versionString: "1.20.81.01"
            )
        ))

        let latest = try await client.latest(
            packageName: "com.mojang.minecraftpe",
            abi: "arm64-v8a",
            credential: credential
        )

        XCTAssertEqual(latest.versionCode, 840626000)
        let requestsAfterLatest = await transport.recordedRequests()
        XCTAssertEqual(
            requestsAfterLatest.map(\.url.path),
            requests.map(\.url.path) + ["/fdfe/details"]
        )
    }

    func testDeliveryAndDownloadReturnBaseBeforeSplitsWithProgress() async throws {
        let transport = MockHTTPTransport()
        let gzippedBase = try FinskyGzip.compress(Data("base".utf8))
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 200,
            body: try deliveryResponse(
                baseURL: "https://download.test/base.apk",
                gzippedBaseURL: "https://download.test/base.apk.gz",
                gzippedBaseSize: Int64(gzippedBase.count),
                splitID: "config.arm64_v8a",
                splitURL: "https://download.test/split.apk"
            )
        ))
        await transport.enqueueDownload(
            FinskyHTTPResponse(statusCode: 200, body: gzippedBase),
            progressSteps: [
                MockDownloadProgressStep(
                    bytesReceived: 0,
                    totalBytesExpected: Int64(gzippedBase.count)
                ),
                MockDownloadProgressStep(
                    bytesReceived: Int64(max(1, gzippedBase.count / 2)),
                    totalBytesExpected: Int64(gzippedBase.count),
                    delayNanoseconds: 1_100_000_000
                ),
                MockDownloadProgressStep(
                    bytesReceived: Int64(gzippedBase.count),
                    totalBytesExpected: Int64(gzippedBase.count)
                )
            ]
        )
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("split".utf8)))

        let client = FinskyClient(transport: transport, endpoints: .test)
        let directory = try temporaryDirectory()
        let progressBox = ProgressBox()

        let apks = try await client.download(
            packageName: "com.mojang.minecraftpe",
            versionCode: 840626000,
            abi: "arm64-v8a",
            credential: .fixture,
            outputDirectory: directory
        ) { progress in
            progressBox.append(progress)
        }

        XCTAssertEqual(apks.map(\.kind), [.base, .split])
        XCTAssertEqual(apks.first?.fileName, "com.mojang.minecraftpe-840626000-base.apk")
        XCTAssertEqual(apks.last?.fileName, "com.mojang.minecraftpe-840626000-split-config.arm64_v8a.apk")
        XCTAssertEqual(
            try Data(contentsOf: try XCTUnwrap(apks.first?.fileURL)),
            Data("base".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: try XCTUnwrap(apks.last?.fileURL)),
            Data("split".utf8)
        )

        XCTAssertEqual(apks.map(\.sha256), [sha256Base64URL("base"), sha256Base64URL("split")])
        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.first?.queryValue("vc"), "840626000")
        XCTAssertNil(requests.first?.queryValue("abi"))
        XCTAssertEqual(requests.first?.queryValues("fdcf"), ["1", "2"])
        XCTAssertEqual(requests.dropFirst().map(\.url.absoluteString), [
            "https://download.test/base.apk.gz",
            "https://download.test/split.apk"
        ])
        XCTAssertEqual(requests.dropFirst().first?.headers["Cookie"], "download=auth")
        XCTAssertEqual(requests.dropFirst().first?.headers["Accept-Encoding"], "identity")

        let progressEvents = progressBox.values
        XCTAssertTrue(progressEvents.contains { $0.completedFiles == 2 })
        XCTAssertTrue(progressEvents.contains { ($0.speedBytesPerSecond ?? 0) > 1 })
        XCTAssertTrue(progressEvents.contains { ($0.etaSeconds ?? 0) > 0 })
    }

    func testUnnamedSplitsGetUniqueOutputFileNames() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("base".utf8)))
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("split-a".utf8)))
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("split-b".utf8)))

        let directory = try temporaryDirectory()
        let files = [
            FinskyDeliveryFile(
                kind: .base,
                splitName: nil,
                downloadURL: URL(string: "https://download.test/base.apk")!
            ),
            FinskyDeliveryFile(
                kind: .split,
                splitName: nil,
                downloadURL: URL(string: "https://download.test/split-a.apk")!
            ),
            FinskyDeliveryFile(
                kind: .split,
                splitName: "",
                downloadURL: URL(string: "https://download.test/split-b.apk")!
            )
        ]

        let apks = try await FinskyDownloader(transport: transport).download(
            packageName: "com.mojang.minecraftpe",
            versionCode: 840626000,
            files: files,
            outputDirectory: directory,
            progress: { _ in }
        )

        XCTAssertEqual(apks.map(\.fileName), [
            "com.mojang.minecraftpe-840626000-base.apk",
            "com.mojang.minecraftpe-840626000-split-0.apk",
            "com.mojang.minecraftpe-840626000-split-1.apk"
        ])
        XCTAssertEqual(try Data(contentsOf: apks[1].fileURL), Data("split-a".utf8))
        XCTAssertEqual(try Data(contentsOf: apks[2].fileURL), Data("split-b".utf8))
    }

    func testDownloadFailureDoesNotRemoveExistingOutputFiles() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("new-base".utf8)))
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 503, body: Data("try later".utf8)))

        let directory = try temporaryDirectory()
        let existingBaseURL = directory.appendingPathComponent(
            "com.mojang.minecraftpe-840626000-base.apk",
            isDirectory: false
        )
        try Data("old-base".utf8).write(to: existingBaseURL)

        let files = [
            FinskyDeliveryFile(
                kind: .base,
                splitName: nil,
                downloadURL: URL(string: "https://download.test/base.apk")!
            ),
            FinskyDeliveryFile(
                kind: .split,
                splitName: "config.arm64_v8a",
                downloadURL: URL(string: "https://download.test/split.apk")!
            )
        ]

        do {
            _ = try await FinskyDownloader(transport: transport).download(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                files: files,
                outputDirectory: directory,
                progress: { _ in }
            )
            XCTFail("Expected HTTP 503 failure.")
        } catch let error as FinskyError {
            XCTAssertEqual(error, .httpStatus(code: 503, body: "try later"))
        }

        XCTAssertEqual(try Data(contentsOf: existingBaseURL), Data("old-base".utf8))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory
                .appendingPathComponent("com.mojang.minecraftpe-840626000-split-config.arm64_v8a.apk")
                .path
        ))
    }

    func testDownloadFailureKeepsFilesThatFinished() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("new-base".utf8)))
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 503, body: Data("try later".utf8)))

        let directory = try temporaryDirectory()
        let existingBaseURL = directory.appendingPathComponent(
            "com.mojang.minecraftpe-840626000-base.apk",
            isDirectory: false
        )

        let files = [
            FinskyDeliveryFile(
                kind: .base,
                splitName: nil,
                downloadURL: URL(string: "https://download.test/base.apk")!
            ),
            FinskyDeliveryFile(
                kind: .split,
                splitName: "config.arm64_v8a",
                downloadURL: URL(string: "https://download.test/split.apk")!
            )
        ]

        do {
            _ = try await FinskyDownloader(transport: transport).download(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                files: files,
                outputDirectory: directory,
                device: .fixture,
                progress: { _ in }
            )
            XCTFail("Expected HTTP 503 failure.")
        } catch let error as FinskyError {
            XCTAssertEqual(error, .httpStatus(code: 503, body: "try later"))
        }

        XCTAssertEqual(try Data(contentsOf: existingBaseURL), Data("new-base".utf8))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            ["com.mojang.minecraftpe-840626000-base.apk"]
        )
    }

    func testDownloadReusesCompleteFileFromEarlierAttempt() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data("split".utf8)))

        let directory = try temporaryDirectory()
        let existingBaseURL = directory.appendingPathComponent("com.mojang.minecraftpe-840626000-base.apk")
        try Data("base".utf8).write(to: existingBaseURL)
        try Data("spl".utf8).write(
            to: directory.appendingPathComponent("com.mojang.minecraftpe-840626000-split-config.arm64_v8a.apk")
        )

        let progressBox = ProgressBox()
        let apks = try await FinskyDownloader(transport: transport).download(
            packageName: "com.mojang.minecraftpe",
            versionCode: 840626000,
            files: [
                FinskyDeliveryFile(
                    kind: .base,
                    splitName: nil,
                    downloadURL: URL(string: "https://download.test/base.apk")!,
                    sizeBytes: 4,
                    sha256: sha256Base64URL("base")
                ),
                FinskyDeliveryFile(
                    kind: .split,
                    splitName: "config.arm64_v8a",
                    downloadURL: URL(string: "https://download.test/split.apk")!,
                    sizeBytes: 5
                )
            ],
            outputDirectory: directory,
            device: .fixture,
            progress: { progressBox.append($0) }
        )

        let requests = await transport.recordedRequests()
        XCTAssertEqual(requests.map(\.url.absoluteString), ["https://download.test/split.apk"])
        XCTAssertEqual(try Data(contentsOf: apks[0].fileURL), Data("base".utf8))
        XCTAssertEqual(try Data(contentsOf: apks[1].fileURL), Data("split".utf8))
        XCTAssertEqual(progressBox.values.last?.totalBytesReceived, 9)
        XCTAssertEqual(progressBox.values.last?.totalBytesExpected, 9)
    }

    func testDownloadRejectsAndRefetchesFilesThatDoNotMatchTheirSHA256() async throws {
        let directory = try temporaryDirectory()
        let finalURL = directory.appendingPathComponent("com.mojang.minecraftpe-840626000-base.apk")
        let file = FinskyDeliveryFile(
            kind: .base,
            splitName: nil,
            downloadURL: URL(string: "https://download.test/base.apk")!,
            sizeBytes: 4,
            sha256: sha256Base64URL("base")
        )
        func download(serving body: String) async throws -> [FinskyAPK] {
            let transport = MockHTTPTransport()
            await transport.enqueueDownload(FinskyHTTPResponse(statusCode: 200, body: Data(body.utf8)))
            return try await FinskyDownloader(transport: transport).download(
                packageName: "com.mojang.minecraftpe",
                versionCode: 840626000,
                files: [file],
                outputDirectory: directory,
                device: .fixture,
                progress: { _ in }
            )
        }

        do {
            _ = try await download(serving: "evil")
            XCTFail("A damaged download must fail.")
        } catch let error as FinskyError {
            guard case .invalidResponse = error else {
                return XCTFail("\(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        try Data("evil".utf8).write(to: finalURL)
        _ = try await download(serving: "base")
        XCTAssertEqual(try Data(contentsOf: finalURL), Data("base".utf8))
    }

    func testHTTPErrorCarriesTheServersOwnMessage() throws {
        XCTAssertThrowsError(
            try FinskyError.throwIfNeeded(FinskyHTTPResponse(statusCode: 404, body: try serverErrorResponse("Item not found.")))
        ) { XCTAssertEqual($0 as? FinskyError, .httpStatus(code: 404, body: "Item not found.")) }

        let page = String(repeating: "x", count: 5_000)
        XCTAssertThrowsError(
            try FinskyError.throwIfNeeded(FinskyHTTPResponse(statusCode: 403, body: Data(page.utf8)))
        ) { XCTAssertEqual($0 as? FinskyError, .httpStatus(code: 403, body: String(page.prefix(200)))) }
    }

    func testUnreadableAnswerIsAFinskyError() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(statusCode: 200, body: Data("<html>Sorry</html>".utf8)))
        let client = FinskyClient(transport: transport, endpoints: .test)

        do {
            _ = try await client.latest(
                packageName: "com.mojang.minecraftpe",
                abi: "arm64-v8a",
                credential: .fixture
            )
            XCTFail("Expected the lookup to fail.")
        } catch let error as FinskyError {
            guard case .invalidResponse = error else {
                return XCTFail("\(error)")
            }
        }
    }

    func testFallbackCacheServerComesFromTheLinkAndKeepsItsSignature() throws {
        let link = "https://rr1---sn-aaa-bbb.gvt1.com/play-apps-download-default/download/by-token/x"
            + "?mh=k1&mm=31,29&mn=sn-aaa-bbb,sn-ccc&expire=1&sparams=expire,ip&signature=A%2Bb%3D.c_d"
        let fallback = try XCTUnwrap(URL(string: link)?.finskyFallbackCacheServerURL)

        XCTAssertEqual(fallback.absoluteString, link.replacingOccurrences(of: "sn-aaa-bbb.gvt1", with: "sn-ccc.gvt1"))
        XCTAssertNil(URL(string: "https://rr1---sn-aaa-bbb.gvt1.com/x?mn=sn-aaa-bbb")?.finskyFallbackCacheServerURL)
        XCTAssertNil(URL(string: "https://play.googleapis.com/download/by-token/x?mn=sn-a,sn-b")?.finskyFallbackCacheServerURL)
    }

    func testServerRetrievalFailureIsRecognisedInLatestError() async throws {
        let body = try serverErrorResponse("Error retrieving information from server. DF-DFERH-01")

        let transport = MockHTTPTransport()
        for _ in 0..<3 {
            await transport.enqueue(FinskyHTTPResponse(statusCode: 200, body: body))
        }
        let client = FinskyClient(transport: transport, endpoints: .test)

        do {
            _ = try await client.latest(packageName: "com.mojang.minecraftpe", abi: "arm64-v8a", credential: .fixture)
            XCTFail("Expected the lookup to fail.")
        } catch let error as FinskyError {
            XCTAssertTrue(error.isServerRetrievalFailure, "\(error)")
        }
        XCTAssertFalse(FinskyError.httpStatus(code: 500, body: "try later").isServerRetrievalFailure)
    }

    func testCheckDownloadAccessMapsNoEntitlementToTypedError() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(
            statusCode: 403,
            body: Data("no entitlement for this account".utf8)
        ))
        let service = FinskyDeliveryService(transport: transport, endpoints: .test)

        do {
            try await service.checkDownloadAccess(
                packageName: "com.example.locked",
                versionCode: 1,
                abi: "arm64-v8a",
                credential: .fixture
            )
            XCTFail("Expected noEntitlement error.")
        } catch let error as FinskyError {
            XCTAssertEqual(error, .noEntitlement(packageName: "com.example.locked"))
        }
    }

    func testCheckDownloadAccessPreservesAuthFailuresWithoutEntitlementBody() async throws {
        let transport = MockHTTPTransport()
        await transport.enqueue(FinskyHTTPResponse(statusCode: 403))
        let service = FinskyDeliveryService(transport: transport, endpoints: .test)

        do {
            try await service.checkDownloadAccess(
                packageName: "com.example.locked",
                versionCode: 1,
                abi: "arm64-v8a",
                credential: .fixture
            )
            XCTFail("Expected httpStatus error.")
        } catch let error as FinskyError {
            XCTAssertEqual(error, .httpStatus(code: 403, body: nil))
        }
    }

    func testDeliveryStatusTwoWithoutDeliveryDataReportsNoEntitlement() async throws {
        var delivery = Finsky_DFE_DeliveryResponse()
        delivery.status = 2

        var payload = Finsky_DFE_Payload()
        payload.deliveryResponse = delivery

        var wrapper = Finsky_DFE_ResponseWrapper()
        wrapper.payload = payload

        do {
            _ = try FinskyDeliveryService.parseDelivery(
                from: wrapper.serializedData(),
                packageName: "com.example.locked"
            )
            XCTFail("Expected noEntitlement error.")
        } catch let error as FinskyError {
            XCTAssertEqual(error, .noEntitlement(packageName: "com.example.locked"))
        }
    }

    func testDeliveryRejectsNonOkStatusEvenWhenPayloadHasDownloadData() async throws {
        var data = Finsky_DFE_AndroidAppDeliveryData()
        data.downloadURL = "https://download.test/base.apk"
        data.downloadSize = 4

        var delivery = Finsky_DFE_DeliveryResponse()
        delivery.status = 2
        delivery.appDeliveryData = data

        var payload = Finsky_DFE_Payload()
        payload.deliveryResponse = delivery

        var wrapper = Finsky_DFE_ResponseWrapper()
        wrapper.payload = payload

        do {
            _ = try FinskyDeliveryService.parseDelivery(
                from: wrapper.serializedData(),
                packageName: "com.example.locked"
            )
            XCTFail("Expected unavailable error.")
        } catch let error as FinskyError {
            XCTAssertEqual(
                error,
                .unavailable(
                    packageName: "com.example.locked",
                    message: "payload: deliveryResponse(status=2, hasAppDeliveryData=true, additionalFileVersionCodes=none)"
                )
            )
        }
    }

    func testRealProtocolProtobufRoundTrips() throws {
        var checkin = Finsky_GSF_AndroidCheckinRequest()
        checkin.version = 3
        checkin.fragment = 0
        checkin.accountCookie = ["[user@example.com]", "ac2dm-cookie"]

        var app = Finsky_DFE_AppDetails()
        app.versionCode = 840626000
        app.versionString = "1.20.81.01"

        let decodedCheckin = try Finsky_GSF_AndroidCheckinRequest(serializedBytes: checkin.serializedData())
        let decodedApp = try Finsky_DFE_AppDetails(serializedBytes: app.serializedData())

        XCTAssertEqual(decodedCheckin.version, 3 as Int32)
        XCTAssertEqual(decodedCheckin.fragment, 0 as Int32)
        XCTAssertEqual(decodedCheckin.accountCookie, ["[user@example.com]", "ac2dm-cookie"])
        XCTAssertEqual(decodedApp.versionCode, 840626000 as Int32)
        XCTAssertEqual(decodedApp.versionString, "1.20.81.01")
    }

    func testLiveSmokeIsGatedByEnvironment() async throws {
        guard ProcessInfo.processInfo.environment["FINSKY_LIVE_SMOKE"] == "1" else {
            throw XCTSkip("Set FINSKY_LIVE_SMOKE=1 and token env vars to run the manual live smoke test.")
        }

        let environment = ProcessInfo.processInfo.environment
        let accessToken = try XCTUnwrap(environment["FINSKY_ACCESS_TOKEN"])
        let userID = try XCTUnwrap(environment["FINSKY_USER_ID"])
        let packageName = environment["FINSKY_PACKAGE_NAME"] ?? "com.mojang.minecraftpe"
        let abi = environment["FINSKY_ABI"] ?? "arm64-v8a"
        let email = environment["FINSKY_EMAIL"]
        let store = FileFinskyDeviceStateStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("FinskyKitLiveSmoke", isDirectory: true)
        )
        let client = FinskyClient(deviceStore: store)

        let credential = try await client.auth(
            accessToken: accessToken,
            fallbackEmail: email,
            userID: userID
        )
        _ = try await client.latest(packageName: packageName, abi: abi, credential: credential)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinskyKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func posixPermissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
    }
}

private func detailsResponse(
    packageName: String,
    versionCode: Int32,
    versionString: String
) throws -> Data {
    var app = Finsky_DFE_AppDetails()
    app.versionCode = versionCode
    app.versionString = versionString
    app.packageName = packageName

    var details = Finsky_DFE_DocumentDetails()
    details.appDetails = app

    var doc = Finsky_DFE_DocV2()
    doc.docid = packageName
    doc.backendDocid = packageName
    doc.details = details

    var detailsResponse = Finsky_DFE_DetailsResponse()
    detailsResponse.docV2 = doc

    var payload = Finsky_DFE_Payload()
    payload.detailsResponse = detailsResponse

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func detailsResponseWithoutVersionCode(packageName: String) throws -> Data {
    var app = Finsky_DFE_AppDetails()
    app.versionString = "missing-version-code"
    app.packageName = packageName

    var details = Finsky_DFE_DocumentDetails()
    details.appDetails = app

    var doc = Finsky_DFE_DocV2()
    doc.docid = packageName
    doc.backendDocid = packageName
    doc.details = details

    var detailsResponse = Finsky_DFE_DetailsResponse()
    detailsResponse.docV2 = doc

    var payload = Finsky_DFE_Payload()
    payload.detailsResponse = detailsResponse

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func bulkDetailsResponse(
    packageName: String,
    versionCode: Int32,
    versionString: String
) throws -> Data {
    var app = Finsky_DFE_AppDetails()
    app.versionCode = versionCode
    app.versionString = versionString
    app.packageName = packageName

    var details = Finsky_DFE_DocumentDetails()
    details.appDetails = app

    var doc = Finsky_DFE_DocV2()
    doc.docid = packageName
    doc.backendDocid = packageName
    doc.details = details

    var entry = Finsky_DFE_BulkDetailsEntry()
    entry.doc = doc

    var bulk = Finsky_DFE_BulkDetailsResponse()
    bulk.entry = [entry]

    var payload = Finsky_DFE_Payload()
    payload.bulkDetailsResponse = bulk

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func emptyBulkDetailsResponse() throws -> Data {
    var bulk = Finsky_DFE_BulkDetailsResponse()
    bulk.entry = [Finsky_DFE_BulkDetailsEntry()]

    var payload = Finsky_DFE_Payload()
    payload.bulkDetailsResponse = bulk

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func deliveryLatestResponse(versionCode: Int32) throws -> Data {
    var file = Finsky_DFE_AppFileMetadata()
    file.fileType = 0
    file.versionCode = versionCode
    file.downloadURL = "https://download.test/base.apk"

    var data = Finsky_DFE_AndroidAppDeliveryData()
    data.additionalFile = [file]

    var delivery = Finsky_DFE_DeliveryResponse()
    delivery.status = 1
    delivery.appDeliveryData = data

    var payload = Finsky_DFE_Payload()
    payload.deliveryResponse = delivery

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func deliveryResponse(
    baseURL: String,
    gzippedBaseURL: String,
    gzippedBaseSize: Int64,
    splitID: String,
    splitURL: String
) throws -> Data {
    var cookie = Finsky_DFE_HTTPCookie()
    cookie.name = "download"
    cookie.value = "auth"

    var split = Finsky_DFE_SplitDeliveryData()
    split.id = splitID
    split.downloadURL = splitURL
    split.downloadSize = 5
    split.sha256 = sha256Base64URL("split")

    var data = Finsky_DFE_AndroidAppDeliveryData()
    data.downloadURL = baseURL
    data.downloadSize = 4
    data.sha256 = sha256Base64URL("base")
    data.gzippedDownloadURL = gzippedBaseURL
    data.gzippedDownloadSize = gzippedBaseSize
    data.downloadAuthCookie = [cookie]
    data.splitDeliveryData = [split]

    var delivery = Finsky_DFE_DeliveryResponse()
    delivery.status = 1
    delivery.appDeliveryData = data

    var payload = Finsky_DFE_Payload()
    payload.deliveryResponse = delivery

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func tocResponse(
    requiresUploadDeviceConfig: Bool,
    cookie: String,
    tosToken: String = "",
    tosContent: String = ""
) throws -> Data {
    var toc = Finsky_DFE_TocResponse()
    toc.requiresUploadDeviceConfig = requiresUploadDeviceConfig
    toc.cookie = cookie
    toc.tosToken = tosToken
    toc.tosContent = tosContent

    var payload = Finsky_DFE_Payload()
    payload.tocResponse = toc

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func uploadDeviceConfigResponse(token: String) throws -> Data {
    var response = Finsky_DFE_UploadDeviceConfigResponse()
    response.uploadDeviceConfigToken = token

    var payload = Finsky_DFE_Payload()
    payload.uploadDeviceConfigResponse = response

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private func acceptTosResponse() throws -> Data {
    var payload = Finsky_DFE_Payload()
    payload.acceptTosResponse = Finsky_DFE_AcceptTosResponse()

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.payload = payload
    return try wrapper.serializedData()
}

private extension FinskyEndpoints {
    static let test = FinskyEndpoints(
        authURL: URL(string: "https://unit.test/auth")!,
        checkinURL: URL(string: "https://unit.test/checkin")!,
        userSettingsURL: URL(string: "https://unit.test/fdfe/userSettings")!,
        tocURL: URL(string: "https://unit.test/fdfe/toc")!,
        uploadDeviceConfigURL: URL(string: "https://unit.test/fdfe/uploadDeviceConfig")!,
        acceptTosURL: URL(string: "https://unit.test/fdfe/acceptTos")!,
        detailsURL: URL(string: "https://unit.test/fdfe/details")!,
        bulkDetailsURL: URL(string: "https://unit.test/fdfe/bulkDetails")!,
        deliveryURL: URL(string: "https://unit.test/fdfe/delivery")!
    )
}

private extension FinskyDeviceState {
    static let fixture = FinskyDeviceState(
        androidID: 0x0123456789abcdef,
        securityToken: 0xfedcba9876543210,
        consistencyToken: Data("fixture-token".utf8),
        dfeTocCookie: "fixture-toc-cookie",
        dfeDeviceConfigToken: "fixture-device-config-token",
        serial: "ABC123",
        macAddress: "aa:bb:cc:dd:ee:ff",
        meid: "12345678901234"
    )
}

private extension FinskyCredential {
    static let fixture = FinskyCredential(
        email: "user@example.com",
        userID: "user-id",
        masterToken: "master-token",
        authCookie: "androidmarket-cookie",
        device: .fixture
    )
}

private actor MemoryDeviceStore: FinskyDeviceStateStoring {
    private var devices: [String: FinskyDeviceState] = [:]

    func load(userID: String) async throws -> FinskyDeviceState? {
        devices[userID]
    }

    func save(_ state: FinskyDeviceState, userID: String) async throws {
        devices[userID] = state
    }
}

private extension FinskyHTTPRequest {
    func queryValue(_ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }

    func queryValues(_ name: String) -> [String] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .filter { $0.name == name }
            .compactMap(\.value) ?? []
    }
}

private func serverErrorResponse(_ message: String) throws -> Data {
    var commands = Finsky_DFE_ServerCommands()
    commands.displayErrorMessage = message

    var wrapper = Finsky_DFE_ResponseWrapper()
    wrapper.commands = commands
    return try wrapper.serializedData()
}

private func sha256Base64URL(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
