import Foundation
import XCTest
@testable import PCLCore

final class MicrosoftAuthenticationTests: XCTestCase {
    private static let clientID = "f0e5a9cd-2c86-4f11-a320-3a6d954bc214"

    func testDeviceCodePollsAndExchangesTokensForJavaProfile() async throws {
        let fixture = AuthenticationResponses([
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/devicecode", body: Self.deviceCode) { request in
                let fields = Self.form(request)
                XCTAssertEqual(fields["client_id"], Self.clientID)
                XCTAssertEqual(fields["scope"], "XboxLive.SignIn XboxLive.offline_access")
                XCTAssertEqual(Set(fields.keys), ["client_id", "scope"])
            },
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/token", status: 400, body: #"{"error":"authorization_pending"}"#) { request in
                let fields = Self.form(request)
                XCTAssertEqual(fields["grant_type"], "urn:ietf:params:oauth:grant-type:device_code")
                XCTAssertEqual(fields["device_code"], "fixture+device&code")
                XCTAssertEqual(fields["client_id"], Self.clientID)
            },
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/token", body: Self.microsoftToken)
        ] + Self.exchangeResponses())
        let auth = makeAuthentication(fixture)
        let code = try await auth.requestDeviceCode()
        XCTAssertEqual(code.userCode, "TEST-1234")
        XCTAssertEqual(code.verificationURL.absoluteString, "https://www.microsoft.com/link")
        XCTAssertFalse(String(reflecting: code).contains("fixture+device&code"))
        XCTAssertFalse(String(describing: code).contains("TEST-1234"))
        let session = try await auth.completeSignIn(code)
        XCTAssertEqual(session.profileName, "FixturePlayer")
        XCTAssertEqual(session.profileID, "fedcba9876544321abca0123456789ab")
        XCTAssertEqual(session.accessToken, "fixture-game-token")
        XCTAssertEqual(session.refreshToken, "fixture-rotated-refresh")
        XCTAssertEqual(session.xuid, "123456789")
        XCTAssertFalse(String(reflecting: session).contains("fixture-game-token"))
        XCTAssertFalse(String(describing: session).contains("fixture-rotated-refresh"))
        XCTAssertGreaterThan(session.expiresAt.timeIntervalSinceNow, 3_500)
        XCTAssertTrue(fixture.isExhausted)
    }

    func testRefreshUsesNewTokenWhenReturnedAndRetainsPreviousTokenWhenOmitted() async throws {
        for (body, expected) in [(Self.microsoftToken, "fixture-rotated-refresh"),
                                 (#"{"access_token":"fixture-microsoft-token"}"#, "previous+refresh&token")] {
            let fixture = AuthenticationResponses([
                .init("login.microsoftonline.com/consumers/oauth2/v2.0/token", body: body) { request in
                    let fields = Self.form(request)
                    XCTAssertEqual(fields["grant_type"], "refresh_token")
                    XCTAssertEqual(fields["refresh_token"], "previous+refresh&token")
                    XCTAssertEqual(fields["client_id"], Self.clientID)
                    XCTAssertFalse(fields.keys.contains("client_secret"))
                }
            ] + Self.exchangeResponses())
            let session = try await makeAuthentication(fixture).refresh(refreshToken: "previous+refresh&token")
            XCTAssertEqual(session.refreshToken, expected)
            XCTAssertTrue(fixture.isExhausted)
        }
    }

    func testDeviceCodeExpiryAndCancellationStopPolling() async throws {
        let expiry = AuthenticationResponses([
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/devicecode",
                  body: Self.deviceCode.replacingOccurrences(of: "60", with: "0.2"))
        ])
        let expiringAuth = makeAuthentication(expiry)
        let expiringCode = try await expiringAuth.requestDeviceCode()
        do {
            _ = try await expiringAuth.completeSignIn(expiringCode)
            XCTFail("Expired codes must not authenticate")
        } catch let error as MicrosoftAuthenticationError {
            XCTAssertEqual(error, .deviceCodeExpired)
        }
        XCTAssertTrue(expiry.isExhausted)

        let cancellation = AuthenticationResponses([
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/devicecode", body: Self.deviceCode)
        ])
        let cancelledAuth = makeAuthentication(cancellation)
        let code = try await cancelledAuth.requestDeviceCode()
        let task = Task { try await cancelledAuth.completeSignIn(code) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled sign-in must stop polling")
        } catch is CancellationError {}
        XCTAssertTrue(cancellation.isExhausted)
    }

    func testUnrecognizedVerificationHostIsRejected() async throws {
        let fixture = AuthenticationResponses([
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/devicecode",
                  body: Self.deviceCode.replacingOccurrences(of: "www.microsoft.com", with: "www.microsoft.com.example.invalid"))
        ])
        do {
            _ = try await makeAuthentication(fixture).requestDeviceCode()
            XCTFail("Verification must remain on Microsoft hosts")
        } catch let error as MicrosoftAuthenticationError {
            XCTAssertEqual(error, .invalidResponse(.microsoft))
        }
        XCTAssertTrue(fixture.isExhausted)
    }

    func testClassifiesRevocationRejectionAndMissingJavaAccessWithoutExposingBodies() async throws {
        let oauth = AuthenticationResponses([
            .init("login.microsoftonline.com/consumers/oauth2/v2.0/token", status: 400,
                  body: #"{"error":"invalid_grant","error_description":"sensitive-fixture-value"}"#)
        ])
        await assertRefresh(oauth, failsWith: .reauthenticationRequired)

        let token = AuthenticationResponse("login.microsoftonline.com/consumers/oauth2/v2.0/token", body: Self.microsoftToken)
        let xbox = AuthenticationResponses([token] + Self.exchangeResponses().prefix(1) + [
            .init("xsts.auth.xboxlive.com/xsts/authorize", status: 401, body: #"{"XErr":2148916238}"#)
        ])
        await assertRefresh(xbox, failsWith: .xboxFamilyPermissionRequired)

        let approval = AuthenticationResponses([token] + Self.exchangeResponses().prefix(2) + [
            .init("api.minecraftservices.com/authentication/login_with_xbox", status: 403,
                  body: #"{"errorMessage":"Invalid app registration: sensitive-fixture-value"}"#)
        ])
        await assertRefresh(approval, failsWith: .minecraftAPIApprovalRequired)

        let license = AuthenticationResponses([token] + Self.exchangeResponses().prefix(3) + [
            .init("api.minecraftservices.com/entitlements/mcstore", body: #"{"items":[{"name":"game_minecraft_bedrock"}]}"#)
        ])
        await assertRefresh(license, failsWith: .javaLicenseRequired)

        let profile = AuthenticationResponses([token] + Self.exchangeResponses().prefix(4) + [
            .init("api.minecraftservices.com/minecraft/profile", status: 404, body: #"{"error":"NOT_FOUND"}"#)
        ])
        await assertRefresh(profile, failsWith: .javaProfileRequired)
    }

    private func assertRefresh(_ fixture: AuthenticationResponses, failsWith expected: MicrosoftAuthenticationError) async {
        do {
            _ = try await makeAuthentication(fixture).refresh(refreshToken: "old")
            XCTFail("Expected \(expected)")
        } catch let error as MicrosoftAuthenticationError {
            XCTAssertEqual(error, expected)
            XCTAssertFalse(error.localizedDescription.contains("sensitive-fixture-value"))
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(fixture.isExhausted)
    }

    private func makeAuthentication(_ responses: AuthenticationResponses) -> MicrosoftAuthentication {
        let fixtureID = UUID().uuidString
        AuthenticationProtocol.register(responses, id: fixtureID)
        addTeardownBlock { AuthenticationProtocol.remove(id: fixtureID) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuthenticationProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Test-Fixture": fixtureID]
        let session = URLSession(configuration: configuration)
        addTeardownBlock { session.invalidateAndCancel() }
        return MicrosoftAuthentication(clientID: " \(Self.clientID.uppercased())\n", session: session)
    }

    private static let deviceCode = #"{"device_code":"fixture+device&code","user_code":"TEST-1234","verification_uri":"https://www.microsoft.com/link","expires_in":60,"interval":1}"#
    private static let microsoftToken = #"{"access_token":"fixture-microsoft-token","refresh_token":"fixture-rotated-refresh"}"#

    private static func exchangeResponses() -> [AuthenticationResponse] {
        [
            .init("user.auth.xboxlive.com/user/authenticate",
                  body: #"{"Token":"fixture-xbox-token","DisplayClaims":{"xui":[{"uhs":"fixture-hash"}]}}"#) { request in
                let body = Self.json(request)
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-xbl-contract-version"), "1")
                XCTAssertEqual(body["RelyingParty"] as? String, "http://auth.xboxlive.com")
                XCTAssertEqual((body["Properties"] as? [String: String])?["RpsTicket"], "d=fixture-microsoft-token")
            },
            .init("xsts.auth.xboxlive.com/xsts/authorize",
                  body: #"{"Token":"fixture-xsts-token","DisplayClaims":{"xui":[{"uhs":"fixture-hash","xid":"123456789"}]}}"#) { request in
                let body = Self.json(request)
                XCTAssertEqual(body["RelyingParty"] as? String, "rp://api.minecraftservices.com/")
                XCTAssertEqual((body["Properties"] as? [String: Any])?["UserTokens"] as? [String], ["fixture-xbox-token"])
            },
            .init("api.minecraftservices.com/authentication/login_with_xbox",
                  body: #"{"access_token":"fixture-game-token","expires_in":3600}"#) { request in
                XCTAssertEqual(Self.json(request)["identityToken"] as? String, "XBL3.0 x=fixture-hash;fixture-xsts-token")
            },
            .init("api.minecraftservices.com/entitlements/mcstore", body: #"{"items":[{"name":"game_minecraft"},{"name":"product_game_pass_pc"}]}"#) { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-game-token")
            },
            .init("api.minecraftservices.com/minecraft/profile", body: #"{"id":"FEDCBA98-7654-4321-ABCA-0123456789AB","name":"FixturePlayer"}"#) { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-game-token")
            }
        ]
    }

    private static func form(_ request: URLRequest) -> [String: String] {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: body(request), as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private static func json(_ request: URLRequest) -> [String: Any] {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        return (try? JSONSerialization.jsonObject(with: body(request))) as? [String: Any] ?? [:]
    }

    private static func body(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}

private struct AuthenticationResponse {
    let route: String
    let status: Int
    let body: String
    let validate: (URLRequest) -> Void

    init(_ route: String, status: Int = 200, body: String, validate: @escaping (URLRequest) -> Void = { _ in }) {
        self.route = route
        self.status = status
        self.body = body
        self.validate = validate
    }
}

private final class AuthenticationResponses {
    private let lock = NSLock()
    private var responses: [AuthenticationResponse]

    init(_ responses: [AuthenticationResponse]) { self.responses = responses }

    func next() -> AuthenticationResponse? {
        lock.lock()
        defer { lock.unlock() }
        return responses.isEmpty ? nil : responses.removeFirst()
    }

    var isExhausted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return responses.isEmpty
    }
}

private final class AuthenticationProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [String: AuthenticationResponses] = [:]

    static func register(_ fixture: AuthenticationResponses, id: String) {
        lock.lock()
        defer { lock.unlock() }
        fixtures[id] = fixture
    }

    static func remove(id: String) {
        lock.lock()
        defer { lock.unlock() }
        fixtures.removeValue(forKey: id)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Test-Fixture") ?? ""
        Self.lock.lock()
        let fixture = Self.fixtures[id]
        Self.lock.unlock()
        guard let url = request.url, let next = fixture?.next() else {
            XCTFail("Unexpected request to \(request.url?.host ?? "missing host")\(request.url?.path ?? "")")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        XCTAssertEqual((url.host ?? "") + url.path, next.route)
        XCTAssertEqual(url.scheme, "https")
        next.validate(request)
        let response = HTTPURLResponse(url: url, statusCode: next.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
