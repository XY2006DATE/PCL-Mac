import AppKit
import Combine
import XCTest
@testable import PCLCore
@testable import PCLMac

@MainActor
final class MicrosoftAccountStoreTests: XCTestCase {
    func testDefaultClientMatchesAppBundleAndOverrideCanBeReset() async throws {
        let fixture = makeFixture()
        let store = fixture.makeStore()
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let bundled = try XCTUnwrap(MicrosoftAuthentication.normalizedClientID(info["PCLMicrosoftClientID"] as? String ?? ""))
        XCTAssertTrue(store.isConfigured)
        XCTAssertEqual(store.clientID, bundled)
        let custom = UUID().uuidString
        XCTAssertTrue(store.saveClientID(" \(custom) "))
        XCTAssertEqual(fixture.makeStore().clientID, custom.lowercased())
        XCTAssertFalse(store.saveClientID("invalid"))
        XCTAssertEqual(store.clientID, custom.lowercased())
        XCTAssertTrue(store.saveClientID(""))
        XCTAssertEqual(fixture.makeStore().clientID, bundled)
    }

    func testSignInOpensMicrosoftOnceAndCancelClearsOnlyTheLoginCode() async {
        let fixture = makeFixture()
        let store = fixture.makeStore()
        store.signIn()
        store.signIn()
        await fulfillment(of: [fixture.didOpen], timeout: 3)
        XCTAssertEqual(fixture.pages.map(\.absoluteString), ["https://www.microsoft.com/link"])
        XCTAssertTrue(store.copiedCode)
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "TEST-1234")
        XCTAssertFalse(store.saveClientID(UUID().uuidString))
        XCTAssertFalse(store.isSignedIn)
        store.cancelSignIn()
        XCTAssertFalse(store.isSigningIn)
        XCTAssertNil(fixture.pasteboard.string(forType: .string))
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(fixture.keychain.accounts.isEmpty)
    }

    func testUserCopyDuringRequestAndAfterManualCopySurvives() async {
        let fixture = makeFixture()
        let store = fixture.makeStore()
        store.signIn()
        fixture.copyText("copied while waiting")
        await fulfillment(of: [fixture.didOpen], timeout: 3)
        XCTAssertFalse(store.copiedCode)
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "copied while waiting")
        store.copyCode()
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "TEST-1234")
        fixture.copyText("copied later")
        store.cancelSignIn()
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "copied later")
    }

    func testVerifiedPlayerCanSignOutAndSignInAsAnotherPlayer() async throws {
        let fixture = makeFixture()
        let store = fixture.makeStore()
        for player in ["PlayerOne", "PlayerTwo"] {
            fixture.scenario = player
            let verifying = expectation(description: "Verifying Java Edition access")
            let finished = expectation(description: "Sign-in finished")
            let observer = store.$signInPhase.dropFirst().sink { phase in
                switch phase {
                case .verifyingMinecraft:
                    XCTAssertNil(fixture.pasteboard.string(forType: .string))
                    XCTAssertFalse(store.isSignedIn)
                    verifying.fulfill()
                case .idle: finished.fulfill()
                default: break
                }
            }
            store.signIn()
            await fulfillment(of: [verifying, finished], timeout: 5, enforceOrder: true)
            observer.cancel()
            XCTAssertNil(store.errorMessage)
            XCTAssertTrue(store.hasVerifiedSession)
            XCTAssertEqual(store.profileName, player)
            XCTAssertEqual(fixture.keychain.accounts[store.clientID]?.profileName, player)
            let session = try await store.gameSession()
            XCTAssertEqual(session.playerName, player)
            store.signOut()
            XCTAssertFalse(store.isSignedIn)
            XCTAssertFalse(store.hasVerifiedSession)
            XCTAssertNil(store.profileName)
            XCTAssertTrue(fixture.keychain.accounts.isEmpty)
        }
        XCTAssertEqual(fixture.pages.count, 2)
    }

    func testRefreshKeepsSavedAccountDuringOutageButClearsItAfterLosingJavaAccess() async throws {
        let fixture = makeFixture()
        let clientID = fixture.makeStore().clientID
        fixture.keychain.accounts[clientID] = MicrosoftCredential(profileName: "PlayerOne", refreshToken: "old-refresh")
        let store = fixture.makeStore()
        XCTAssertEqual(store.profileName, "PlayerOne")
        XCTAssertFalse(store.hasVerifiedSession)
        let offline = MicrosoftAuthenticationError.transportFailure(.refresh, code: URLError.notConnectedToInternet.rawValue)
        for (scenario, expected) in [("offline", offline), ("unlicensed", .javaLicenseRequired)] {
            fixture.scenario = scenario
            do {
                _ = try await store.gameSession()
                XCTFail("The player should not receive a game session")
            } catch let error as MicrosoftAuthenticationError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertFalse(store.isRefreshing)
            XCTAssertFalse(store.hasVerifiedSession)
            XCTAssertEqual(store.isSignedIn, scenario == "offline")
            XCTAssertEqual(fixture.keychain.accounts[clientID] != nil, scenario == "offline")
        }
        XCTAssertNil(store.profileName)
        XCTAssertTrue(fixture.pages.isEmpty)
    }

    func testSkinIsLoadedForVerifiedPlayerCachedOnRestoreAndClearedOnSignOut() async throws {
        let fixture = makeFixture()
        fixture.scenario = "SkinPlayer"
        let store = fixture.makeStore()
        let key = store.clientID
        fixture.keychain.accounts[key] = MicrosoftCredential(profileName: "SkinPlayer", refreshToken: "old")
        let player = fixture.makeStore()
        let loaded = expectation(description: "Active slim texture loaded")
        let observer = player.$skinImage.compactMap { $0 }.first().sink { image in
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.height, 64)
            loaded.fulfill()
        }
        _ = try await player.gameSession()
        await fulfillment(of: [loaded], timeout: 4)
        observer.cancel()
        XCTAssertTrue(player.skinIsSlim)
        let descriptor = try XCTUnwrap(fixture.keychain.accounts[key]?.skin)
        XCTAssertEqual(descriptor.textureURL.scheme, "https")
        XCTAssertEqual(descriptor.textureID, String(repeating: "a", count: 64))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.skinCache.appendingPathComponent(descriptor.textureID + ".png").path))

        fixture.scenario = "offline"
        let restored = fixture.makeStore()
        let cached = expectation(description: "Restored without signing in again")
        let cacheObserver = restored.$skinImage.compactMap { $0 }.first().sink { _ in cached.fulfill() }
        await fulfillment(of: [cached], timeout: 3)
        cacheObserver.cancel()
        XCTAssertTrue(restored.skinIsSlim)
        XCTAssertFalse(restored.hasVerifiedSession)
        restored.signOut()
        XCTAssertNil(restored.skinImage)
        XCTAssertFalse(restored.skinIsSlim)
        XCTAssertFalse(restored.isLoadingSkin)
        XCTAssertTrue(fixture.keychain.accounts.isEmpty)
    }

    func testManualSkinRefreshKeepsLastPreviewOnOutageThenLoadsChangedProfile() async throws {
        let fixture = makeFixture()
        fixture.scenario = "SkinPlayer"
        let id = fixture.makeStore().clientID
        fixture.keychain.accounts[id] = MicrosoftCredential(profileName: "SkinPlayer", refreshToken: "old")
        let player = fixture.makeStore()
        let loaded = expectation(description: "Initial preview ready")
        let observer = player.$skinImage.compactMap { $0 }.first().sink { _ in loaded.fulfill() }
        _ = try await player.gameSession()
        await fulfillment(of: [loaded], timeout: 4)
        observer.cancel()
        XCTAssertTrue(player.skinIsSlim)

        fixture.scenario = "offline"
        let failed = expectation(description: "Profile endpoint unavailable")
        let failureObserver = player.$skinLoadFailed.filter { $0 }.first().sink { _ in failed.fulfill() }
        player.refreshSkin()
        await fulfillment(of: [failed], timeout: 4)
        failureObserver.cancel()
        XCTAssertNotNil(player.skinImage)
        XCTAssertTrue(player.hasVerifiedSession)

        fixture.scenario = "ChangedSkin"
        let changed = expectation(description: "New texture ready")
        let changeObserver = player.$skinImage.dropFirst().compactMap { $0 }.first().sink { _ in changed.fulfill() }
        player.refreshSkin()
        await fulfillment(of: [changed], timeout: 4)
        changeObserver.cancel()
        XCTAssertEqual(fixture.keychain.accounts[id]?.skin?.textureID, String(repeating: "b", count: 64))
        XCTAssertFalse(player.skinIsSlim)
        XCTAssertFalse(player.skinLoadFailed)
        XCTAssertTrue(player.hasVerifiedSession)
        XCTAssertTrue(fixture.pages.isEmpty)
    }

    func testInvalidSkinURLDoesNotBlockAccountOrTriggerCDNRequest() async throws {
        let fixture = makeFixture()
        fixture.scenario = "BadSkin"
        let id = fixture.makeStore().clientID
        fixture.keychain.accounts[id] = MicrosoftCredential(profileName: "BadSkin", refreshToken: "old")
        let store = fixture.makeStore()
        let session = try await store.gameSession()
        XCTAssertEqual(session.playerName, "BadSkin")
        XCTAssertTrue(store.hasVerifiedSession)
        XCTAssertNil(store.skinImage)
        XCTAssertNil(fixture.keychain.accounts[id]?.skin)
        XCTAssertFalse(store.isLoadingSkin)
    }

    func testModeIsExplicitAndSavedWithAnIndependentLocalName() async throws {
        let fixture = makeFixture()
        fixture.defaults.set(["LegacyName"], forKey: "PCLSwiftUI.offlineNameHistory.v1")
        let app = fixture.makeLauncher()
        let version = try XCTUnwrap(app.selectedVersion)
        XCTAssertEqual(app.loginMode, .microsoft)
        XCTAssertFalse(app.canLaunchWithCurrentIdentity)
        XCTAssertThrowsError(try app.launchConfiguration(for: version))
        app.requestLaunch()
        XCTAssertFalse(app.showLaunchConsent)
        app.selectLoginMode(.offline)
        XCTAssertEqual(app.offlineName, "LegacyName")
        app.offlineName = "  LocalPlayer  "
        app.offlineSkinModel = .alex
        app.requestLaunch()
        XCTAssertTrue(app.showLaunchConsent)
        XCTAssertFalse(app.canSwitchLoginMode)
        app.selectLoginMode(.microsoft)
        XCTAssertEqual(app.loginMode, .offline)
        let config = try app.launchConfiguration(for: version)
        XCTAssertEqual(config.loginMode, .offline)
        XCTAssertEqual(config.playerName, "LocalPlayer")
        XCTAssertEqual(config.offlineSkinModel, .alex)
        XCTAssertNil(config.onlineSession)
        XCTAssertTrue(fixture.pages.isEmpty)
        XCTAssertTrue(fixture.keychain.accounts.isEmpty)
        let reopened = fixture.makeLauncher()
        XCTAssertEqual(reopened.loginMode, .offline)
        XCTAssertEqual(reopened.offlineNameHistory, ["LocalPlayer", "LegacyName"])
        XCTAssertEqual(reopened.offlineName, "LocalPlayer")
        XCTAssertEqual(reopened.offlineSkinModel, .alex)
        reopened.deleteOfflineName("LegacyName")
        XCTAssertEqual(reopened.offlineName, "LocalPlayer")
        reopened.deleteOfflineName("LocalPlayer")
        XCTAssertFalse(reopened.canLaunchWithCurrentIdentity)
        XCTAssertTrue(fixture.makeLauncher().offlineNameHistory.isEmpty)
        XCTAssertEqual(fixture.defaults.stringArray(forKey: "PCLSwiftUI.offlineNameHistory.v1"), ["LegacyName"])
    }

    func testOfflineModeNeverUsesStoredMicrosoftProfileOrItsCredentials() async throws {
        let fixture = makeFixture()
        let id = fixture.makeStore().clientID
        fixture.keychain.accounts[id] = MicrosoftCredential(profileName: "OnlineUser", refreshToken: "saved-refresh")
        let app = fixture.makeLauncher()
        let version = try XCTUnwrap(app.selectedVersion)
        XCTAssertEqual(try app.launchConfiguration(for: version).playerName, "OnlineUser")
        app.selectLoginMode(.offline)
        XCTAssertFalse(app.canLaunchWithCurrentIdentity)
        app.offlineName = "LocalUser"
        let png = try XCTUnwrap(PCLResources.url("Alex", extension: "png", subdirectory: "Skins"))
        app.importCustomSkin(from: png)
        XCTAssertNotNil(app.offlineSkinImage)
        let local = try app.launchConfiguration(for: version)
        XCTAssertEqual(local.playerName, "LocalUser")
        XCTAssertEqual(local.loginMode, .offline)
        XCTAssertEqual(local.customSkinURL, app.customSkinURL)
        XCTAssertNil(local.onlineSession)
        app.connectToMultiplayerRoom(asHost: true)
        XCTAssertFalse(app.multiplayerState.isActive)
        XCTAssertNotNil(app.errorMessage)
        XCTAssertTrue(app.microsoftAccount.isSignedIn)
        app.selectLoginMode(.microsoft)
        let online = try app.launchConfiguration(for: version)
        XCTAssertEqual(online.loginMode, .microsoft)
        XCTAssertEqual(online.playerName, "OnlineUser")
        XCTAssertNil(online.customSkinURL)
        XCTAssertEqual(online.offlineSkinModel, .automatic)
        XCTAssertEqual(fixture.keychain.accounts[id]?.refreshToken, "saved-refresh")
        app.selectLoginMode(.offline)
        XCTAssertEqual(app.offlineName, "LocalUser")
        app.clearCustomSkin()
        XCTAssertNil(app.offlineSkinImage)
        XCTAssertEqual(app.offlineSkinModel, .automatic)
    }

    func testOfflineValidationUsesActualGameVersionAndCannotSwitchDuringMultiplayer() async throws {
        let fixture = makeFixture()
        let app = fixture.makeLauncher()
        app.multiplayerState.phase = .connected
        app.selectLoginMode(.offline)
        XCTAssertEqual(app.loginMode, .microsoft)
        app.multiplayerState.phase = .idle
        app.selectLoginMode(.offline)
        for invalid in [" ", "bad\"name", "01234567890123456"] {
            app.offlineName = invalid
            XCTAssertFalse(app.canLaunchWithCurrentIdentity)
            XCTAssertNotNil(app.offlineNameWarning)
            app.requestLaunch()
            XCTAssertFalse(app.showLaunchConsent)
            XCTAssertTrue(app.offlineNameHistory.isEmpty)
        }
        app.originalVersionIDs["TestProfile"] = "1.20.2"
        XCTAssertTrue(app.canLaunchWithCurrentIdentity)
    }

    func testSwitchCancelsPendingCodeAndRestoresAccountOnlyWhenReturningToMicrosoft() async throws {
        let fixture = makeFixture()
        let app = fixture.makeLauncher()
        app.microsoftAccount.signIn()
        await fulfillment(of: [fixture.didOpen], timeout: 3)
        app.selectLoginMode(.offline)
        XCTAssertFalse(app.microsoftAccount.isSigningIn)
        XCTAssertNil(fixture.pasteboard.string(forType: .string))
        let id = app.microsoftAccount.clientID
        fixture.keychain.accounts[id] = MicrosoftCredential(profileName: "Account", refreshToken: "cached")
        let reopened = fixture.makeLauncher()
        XCTAssertEqual(reopened.loginMode, .offline)
        XCTAssertNil(reopened.microsoftAccount.profileName)
        reopened.selectLoginMode(.microsoft)
        XCTAssertEqual(reopened.microsoftAccount.profileName, "Account")
        XCTAssertEqual(fixture.pages.count, 1)
    }

    private func makeFixture() -> AccountFixture {
        let fixture = AccountFixture()
        addTeardownBlock { @MainActor in
            fixture.sessions.forEach { $0.invalidateAndCancel() }
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
            fixture.pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: fixture.skinCache)
        }
        return fixture
    }
}

private final class MemoryKeychain: MicrosoftCredentialStorage {
    var accounts = [String: MicrosoftCredential]()
    func load(clientID: String) -> MicrosoftCredential? { accounts[clientID] }
    func save(_ credential: MicrosoftCredential, clientID: String) { accounts[clientID] = credential }
    func remove(clientID: String) { accounts[clientID] = nil }
}

@MainActor
private final class AccountFixture {
    let suite = "PCLMacTests.\(UUID().uuidString)"
    lazy var defaults = UserDefaults(suiteName: suite)!
    let pasteboard = NSPasteboard.withUniqueName()
    let keychain = MemoryKeychain()
    let skinCache = FileManager.default.temporaryDirectory.appendingPathComponent("PCL-Skins-" + UUID().uuidString)
    var scenario = "PlayerOne"
    var sessions = [URLSession]()
    var pages = [URL]()
    let didOpen = XCTestExpectation(description: "Open the Microsoft verification page")

    func copyText(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func transport() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountResponses.self]
        configuration.httpAdditionalHeaders = ["X-Test-Scenario": scenario]
        let session = URLSession(configuration: configuration)
        sessions.append(session)
        return session
    }

    func makeLauncher() -> LauncherStore {
        let restore = defaults.string(forKey: "PCLSwiftUI.loginMode.v1") != "offline"
        let launcher = LauncherStore(defaults: defaults, microsoftAccount: makeStore(restoreAtStartup: restore),
                                     customSkinURL: skinCache.appendingPathComponent("CustomSkin.png"))
        let version = InstalledVersion(id: "TestProfile", type: "release", requiredJava: 17, directory: skinCache)
        launcher.preferences.gamePath = skinCache.path
        launcher.installedVersions = [version]
        launcher.originalVersionIDs[version.id] = "1.20.4"
        launcher.preferences.selectedVersion = version.id
        launcher.javaRuntimes = [JavaRuntime(executable: skinCache.appendingPathComponent("bin/java"),
                                             majorVersion: 17, architecture: "arm64", displayName: "Test Java")]
        return launcher
    }

    func makeStore(restoreAtStartup: Bool = true) -> MicrosoftAccountStore {
        MicrosoftAccountStore(defaults: defaults, restoreAtStartup: restoreAtStartup, keychain: keychain,
                              skinLoader: MinecraftSkinLoader(session: transport(), cacheDirectory: skinCache),
                              authentication: { MicrosoftAuthentication(clientID: $0, session: self.transport()) },
                              pasteboard: pasteboard, openPage: { url in
            self.pages.append(url)
            self.didOpen.fulfill()
            return true
        })
    }
}

/// Intercept every request, including unexpected routes. No live HTTP or system browser is used.
private final class AccountResponses: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let scenario = request.value(forHTTPHeaderField: "X-Test-Scenario"), scenario != "offline" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if url.host == "textures.minecraft.net" {
            XCTAssertEqual(scenario, "SkinPlayer")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(url.scheme, "https")
            let filename = url.lastPathComponent.hasPrefix("b") ? "Steve.png" : "Alex.png"
            let skin = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/Skins/" + filename)
            guard let png = try? Data(contentsOf: skin) else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: png)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body: String
        switch url.path {
        case "/consumers/oauth2/v2.0/devicecode":
            body = #"{"device_code":"private-device-code","user_code":"TEST-1234","verification_uri":"https://www.microsoft.com/link","expires_in":60,"interval":1}"#
        case "/consumers/oauth2/v2.0/token":
            body = #"{"access_token":"ms-token","refresh_token":"new-refresh"}"#
        case "/user/authenticate", "/xsts/authorize":
            body = #"{"Token":"xbox-token","DisplayClaims":{"xui":[{"uhs":"hash"}]}}"#
        case "/authentication/login_with_xbox":
            body = #"{"access_token":"game-token","expires_in":3600}"#
        case "/entitlements/mcstore":
            body = scenario == "unlicensed" ? #"{"items":[]}"# : #"{"items":[{"name":"game_minecraft"}]}"#
        case "/minecraft/profile" where scenario == "ChangedSkin":
            body = #"{"id":"fedcba9876544321abca0123456789ab","name":"SkinPlayer","skins":[{"state":"ACTIVE","variant":"CLASSIC","url":"https://textures.minecraft.net/texture/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]}"#
        case "/minecraft/profile":
            let activeHost = scenario == "SkinPlayer" ? "textures.minecraft.net" : "textures.minecraft.net.invalid"
            body = #"""
            {"id":"fedcba9876544321abca0123456789ab","name":"\#(scenario)",
             "skins":[{"state":"INACTIVE","variant":"CLASSIC","url":"https://textures.minecraft.net/texture/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
                      {"state":"ACTIVE","variant":"SLIM","url":"http://\#(activeHost)/texture/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}
            """#
        default:
            XCTFail("Unexpected request to \(url.path)")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
