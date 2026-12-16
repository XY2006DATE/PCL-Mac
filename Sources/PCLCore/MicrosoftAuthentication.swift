import Foundation

public struct MicrosoftDeviceCode: Sendable, CustomDebugStringConvertible {
    public let verificationURL: URL
    public let userCode: String
    public let expiresAt: Date
    fileprivate let code: String
    fileprivate let interval: TimeInterval
    fileprivate let clientID: String

    public var debugDescription: String { "MicrosoftDeviceCode(expiresAt: \(expiresAt))" }
}

public struct MicrosoftMinecraftSession: Sendable, CustomDebugStringConvertible {
    public let profileName: String
    public let profileID: String
    public let accessToken: String
    public let expiresAt: Date
    public let xuid: String?
    public let refreshToken: String
    public let skin: MinecraftProfileSkin?

    public var gameSession: MinecraftGameSession {
        MinecraftGameSession(playerName: profileName, profileID: profileID, accessToken: accessToken,
                             xuid: xuid, expiresAt: expiresAt)
    }

    public var debugDescription: String { "MicrosoftMinecraftSession(expiresAt: \(expiresAt))" }
}

public enum MicrosoftAuthenticationError: LocalizedError, Equatable, Sendable {
    public enum Service: String, Sendable {
        case microsoft = "Microsoft"
        case xbox = "Xbox Live"
        case minecraft = "Minecraft"
    }

    /// Only fixed stage names and numeric URL error codes may reach the UI.
    public enum Stage: String, Sendable {
        case deviceCode = "获取 Microsoft 登录码"
        case authorization = "确认 Microsoft 授权"
        case refresh = "续期 Microsoft 登录"
        case xbox = "Xbox Live 登录"
        case xsts = "Xbox XSTS 验证"
        case minecraftLogin = "Minecraft 登录"
        case entitlements = "验证 Java 版购买资格"
        case profile = "读取 Minecraft 玩家档案"

        var service: Service {
            switch self {
            case .deviceCode, .authorization, .refresh: return .microsoft
            case .xbox, .xsts: return .xbox
            case .minecraftLogin, .entitlements, .profile: return .minecraft
            }
        }
    }

    case invalidClientID
    case clientConfigurationRejected
    case deviceCodeExpired
    case authorizationDeclined
    case reauthenticationRequired
    case xboxProfileRequired
    case xboxFamilyPermissionRequired
    case xboxRegionUnavailable
    case xboxAgeVerificationRequired
    case minecraftAPIApprovalRequired
    case minecraftAccountSuspended
    case javaLicenseRequired
    case javaProfileRequired
    case networkUnavailable
    case transportFailure(Stage, code: Int)
    case serviceRejected(Service, status: Int)
    case invalidResponse(Service)

    /// A network or app configuration error should not sign the player out.
    public var requiresNewSignIn: Bool {
        switch self {
        case .reauthenticationRequired, .minecraftAccountSuspended, .javaLicenseRequired, .javaProfileRequired:
            return true
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidClientID: return "请填写有效的 Microsoft 应用程序（客户端）ID。"
        case .clientConfigurationRejected: return "Microsoft 未接受此启动器的登录请求，请联系启动器开发者。"
        case .deviceCodeExpired: return "设备代码已过期，请重新发起 Microsoft 登录。"
        case .authorizationDeclined: return "Microsoft 登录授权已取消。"
        case .reauthenticationRequired: return "Microsoft 登录已失效，请重新登录。"
        case .xboxProfileRequired: return "这个 Microsoft 账户尚未创建 Xbox 个人档案，请先在 Xbox 网站完成设置。"
        case .xboxFamilyPermissionRequired: return "此账户受到 Xbox 家庭限制，请让家庭组织者检查在线游戏权限。"
        case .xboxRegionUnavailable: return "此账户所在地区暂时无法使用 Xbox Live。"
        case .xboxAgeVerificationRequired: return "请先在 Microsoft 或 Xbox 完成年龄验证。"
        case .minecraftAPIApprovalRequired: return "Minecraft 登录接口拒绝了当前应用注册（HTTP 403，Invalid app registration）。请核对启动器的 Client ID 和 Mojang 白名单。"
        case .minecraftAccountSuspended: return "Minecraft 已暂停此账户的访问权限。"
        case .javaLicenseRequired: return "此账户当前没有 Minecraft Java 版游玩资格。"
        case .javaProfileRequired: return "此账户尚未创建 Minecraft Java 版玩家档案，请先在官网或官方启动器中设置。"
        case .networkUnavailable: return "无法连接认证服务，请检查网络后重试。"
        case .transportFailure(let stage, let code):
            let message: String
            switch URLError.Code(rawValue: code) {
            case .secureConnectionFailed: message = "TLS 握手失败，请检查代理或切换网络后重试。"
            case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
                message = "证书验证失败，请检查系统时间与网络设置。"
            case .timedOut: message = "连接超时，请重试。"
            case .cannotFindHost, .dnsLookupFailed: message = "域名解析失败，请检查 DNS 设置。"
            case .cannotConnectToHost: message = "无法连接服务器，请检查网络或代理。"
            case .networkConnectionLost: message = "网络连接已中断，请重试。"
            case .notConnectedToInternet: message = "未连接到互联网，请检查网络。"
            default: message = "无法连接认证服务，请检查网络后重试。"
            }
            return "\(NSLocalizedString(stage.rawValue, comment: "")) (\(code))\n\(NSLocalizedString(message, comment: ""))"
        case .serviceRejected(let service, let status): return "\(service.rawValue) 认证请求失败（HTTP \(status)）。"
        case .invalidResponse(let service): return "\(service.rawValue) 返回了无法读取的认证数据。"
        }
    }
}

public struct MicrosoftAuthentication: Sendable {
    private static let deviceEndpoint = URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode")!
    private static let tokenEndpoint = URL(string: "https://login.microsoftonline.com/consumers/oauth2/v2.0/token")!
    private static let xboxEndpoint = URL(string: "https://user.auth.xboxlive.com/user/authenticate")!
    private static let xstsEndpoint = URL(string: "https://xsts.auth.xboxlive.com/xsts/authorize")!
    private static let minecraftEndpoint = URL(string: "https://api.minecraftservices.com/authentication/login_with_xbox")!
    private static let entitlementsEndpoint = URL(string: "https://api.minecraftservices.com/entitlements/mcstore")!
    private static let profileEndpoint = URL(string: "https://api.minecraftservices.com/minecraft/profile")!
    private static let scope = "XboxLive.SignIn XboxLive.offline_access"
    private static let privateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private let clientID: String?
    private let session: URLSession

    public init(clientID: String) {
        self.init(clientID: clientID, session: Self.privateSession)
    }

    init(clientID: String, session: URLSession) {
        self.clientID = Self.normalizedClientID(clientID)
        self.session = session
    }

    public static func normalizedClientID(_ value: String) -> String? {
        UUID(uuidString: value.trimmingCharacters(in: .whitespacesAndNewlines))?.uuidString.lowercased()
    }

    public func requestDeviceCode() async throws -> MicrosoftDeviceCode {
        guard let clientID else { throw MicrosoftAuthenticationError.invalidClientID }
        let reply = try await send(formRequest(Self.deviceEndpoint, fields: [("client_id", clientID), ("scope", Self.scope)]), at: .deviceCode)
        guard reply.succeeded else { throw microsoftError(reply, refreshing: false) }
        let response: DeviceResponse = try decode(reply.data, from: .microsoft)
        guard !response.deviceCode.isEmpty, !response.userCode.isEmpty, response.expiresIn > 0,
              let verificationURL = URL(string: response.verificationURI), Self.isVerificationURL(verificationURL) else {
            throw MicrosoftAuthenticationError.invalidResponse(.microsoft)
        }
        return MicrosoftDeviceCode(verificationURL: verificationURL, userCode: response.userCode,
            expiresAt: Date().addingTimeInterval(response.expiresIn), code: response.deviceCode,
            interval: max(1, response.interval ?? 5), clientID: clientID)
    }

    public func completeSignIn(_ deviceCode: MicrosoftDeviceCode,
                               onMicrosoftSignIn: @Sendable () async -> Void = {}) async throws -> MicrosoftMinecraftSession {
        guard let clientID, clientID == deviceCode.clientID else { throw MicrosoftAuthenticationError.invalidClientID }
        let request = formRequest(Self.tokenEndpoint, fields: [("client_id", clientID),
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"), ("device_code", deviceCode.code)])
        var interval = deviceCode.interval
        while deviceCode.expiresAt.timeIntervalSinceNow > 0 {
            let delay = min(interval, deviceCode.expiresAt.timeIntervalSinceNow)
            try await Task.sleep(for: .seconds(max(0, delay)))
            guard deviceCode.expiresAt.timeIntervalSinceNow > 0 else { break }

            let reply: Reply
            do { reply = try await send(request, at: .authorization) }
            catch MicrosoftAuthenticationError.transportFailure(.authorization, let code) where code == URLError.timedOut.rawValue {
                // RFC 8628 requires a lower polling frequency after a timeout.
                interval *= 2
                continue
            }
            if reply.succeeded {
                let token: MicrosoftToken = try decode(reply.data, from: .microsoft)
                try Task.checkCancellation()
                await onMicrosoftSignIn()
                return try await minecraftSession(token, previousRefreshToken: nil)
            }
            switch reply.oauthError {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            default: throw microsoftError(reply, refreshing: false)
            }
        }
        try Task.checkCancellation()
        throw MicrosoftAuthenticationError.deviceCodeExpired
    }

    public func refresh(refreshToken: String) async throws -> MicrosoftMinecraftSession {
        guard let clientID else { throw MicrosoftAuthenticationError.invalidClientID }
        guard !refreshToken.isEmpty else { throw MicrosoftAuthenticationError.reauthenticationRequired }
        let request = formRequest(Self.tokenEndpoint, fields: [("client_id", clientID),
            ("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("scope", Self.scope)])
        let reply = try await send(request, at: .refresh)
        guard reply.succeeded else { throw microsoftError(reply, refreshing: true) }
        return try await minecraftSession(try decode(reply.data, from: .microsoft), previousRefreshToken: refreshToken)
    }

    /// Updating the preview does not grant or extend a game session.
    public func currentSkin(for player: MicrosoftMinecraftSession) async throws -> MinecraftProfileSkin? {
        let profile = try await fetchProfile(accessToken: player.accessToken)
        guard profile.normalizedID == player.profileID else { throw MicrosoftAuthenticationError.invalidResponse(.minecraft) }
        return profile.skin
    }

    private func fetchProfile(accessToken: String) async throws -> Profile {
        let reply = try await send(bearerRequest(Self.profileEndpoint, token: accessToken), at: .profile)
        if reply.status == 404 { throw MicrosoftAuthenticationError.javaProfileRequired }
        try requireSuccess(reply, from: .minecraft)
        return try decode(reply.data, from: .minecraft)
    }

    private func minecraftSession(_ microsoft: MicrosoftToken, previousRefreshToken: String?) async throws -> MicrosoftMinecraftSession {
        guard !microsoft.accessToken.isEmpty,
              let refreshToken = microsoft.refreshToken ?? previousRefreshToken, !refreshToken.isEmpty else {
            throw MicrosoftAuthenticationError.invalidResponse(.microsoft)
        }
        let user = try await xboxSignIn(url: Self.xboxEndpoint, payload: [
            "Properties": ["AuthMethod": "RPS", "SiteName": "user.auth.xboxlive.com", "RpsTicket": "d=\(microsoft.accessToken)"],
            "RelyingParty": "http://auth.xboxlive.com", "TokenType": "JWT"
        ])
        let xsts = try await xboxSignIn(url: Self.xstsEndpoint, payload: [
            "Properties": ["SandboxId": "RETAIL", "UserTokens": [user.token]],
            "RelyingParty": "rp://api.minecraftservices.com/", "TokenType": "JWT"
        ])
        guard let identity = xsts.displayClaims.users.first, let userHash = identity.uhs, !userHash.isEmpty,
              userHash == user.displayClaims.users.first?.uhs else { throw MicrosoftAuthenticationError.invalidResponse(.xbox) }

        let login = try await send(jsonRequest(Self.minecraftEndpoint, payload: ["identityToken": "XBL3.0 x=\(userHash);\(xsts.token)"]), at: .minecraftLogin)
        if login.status == 403 {
            let failure = try? JSONDecoder().decode(MinecraftFailure.self, from: login.data)
            if failure?.details?.reason == "ACCOUNT_SUSPENDED" { throw MicrosoftAuthenticationError.minecraftAccountSuspended }
            if failure?.errorMessage?.localizedCaseInsensitiveContains("invalid app registration") == true {
                throw MicrosoftAuthenticationError.minecraftAPIApprovalRequired
            }
        }
        try requireSuccess(login, from: .minecraft)
        let game: GameToken = try decode(login.data, from: .minecraft)
        guard !game.accessToken.isEmpty, game.expiresIn > 0 else { throw MicrosoftAuthenticationError.invalidResponse(.minecraft) }
        let expiresAt = Date().addingTimeInterval(game.expiresIn)

        let license = try await send(bearerRequest(Self.entitlementsEndpoint, token: game.accessToken), at: .entitlements)
        try requireSuccess(license, from: .minecraft)
        let entitlements: Entitlements = try decode(license.data, from: .minecraft)
        guard entitlements.items.contains(where: { $0.name == "game_minecraft" || $0.name == "product_minecraft" }) else {
            throw MicrosoftAuthenticationError.javaLicenseRequired
        }

        let profile = try await fetchProfile(accessToken: game.accessToken)
        let profileID = profile.normalizedID
        guard profileID.utf8.count == 32, profileID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MicrosoftAuthenticationError.invalidResponse(.minecraft)
        }
        let xuid = [identity.xid, user.displayClaims.users.first?.xid, Self.gameTokenXUID(game.accessToken)]
            .compactMap { $0 }.first { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
        return MicrosoftMinecraftSession(profileName: profile.name, profileID: profileID, accessToken: game.accessToken,
            expiresAt: expiresAt, xuid: xuid, refreshToken: refreshToken, skin: profile.skin)
    }

    private func xboxSignIn(url: URL, payload: [String: Any]) async throws -> XboxToken {
        var request = try jsonRequest(url, payload: payload)
        request.setValue("1", forHTTPHeaderField: "x-xbl-contract-version")
        let reply = try await send(request, at: url == Self.xstsEndpoint ? .xsts : .xbox)
        if !reply.succeeded, let failure = try? JSONDecoder().decode(XboxFailure.self, from: reply.data) {
            switch failure.XErr {
            case 2148916233: throw MicrosoftAuthenticationError.xboxProfileRequired
            case 2148916229, 2148916238: throw MicrosoftAuthenticationError.xboxFamilyPermissionRequired
            case 2148916235: throw MicrosoftAuthenticationError.xboxRegionUnavailable
            case 2148916236: throw MicrosoftAuthenticationError.xboxAgeVerificationRequired
            default: break
            }
        }
        try requireSuccess(reply, from: .xbox)
        let token: XboxToken = try decode(reply.data, from: .xbox)
        guard !token.token.isEmpty else { throw MicrosoftAuthenticationError.invalidResponse(.xbox) }
        return token
    }

    private func microsoftError(_ response: Reply, refreshing: Bool) -> MicrosoftAuthenticationError {
        switch response.oauthError {
        case "invalid_client", "unauthorized_client", "invalid_scope": return .clientConfigurationRejected
        case "expired_token", "code_expired": return .deviceCodeExpired
        case "authorization_declined", "access_denied": return .authorizationDeclined
        case "invalid_grant", "interaction_required", "login_required":
            return refreshing ? .reauthenticationRequired : .serviceRejected(.microsoft, status: response.status)
        default: return .serviceRejected(.microsoft, status: response.status)
        }
    }

    private func requireSuccess(_ reply: Reply, from service: MicrosoftAuthenticationError.Service) throws {
        guard reply.succeeded else { throw MicrosoftAuthenticationError.serviceRejected(service, status: reply.status) }
    }

    private func decode<T: Decodable>(_ data: Data, from service: MicrosoftAuthenticationError.Service) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw MicrosoftAuthenticationError.invalidResponse(service) }
    }

    private func send(_ request: URLRequest, at stage: MicrosoftAuthenticationError.Stage) async throws -> Reply {
        try Task.checkCancellation()
        let (data, response): (Data, URLResponse)
        let policy = AuthenticationRedirectPolicy.shared
        do {
            do {
                (data, response) = try await PCLHTTPS.data(for: request, session: session, delegate: policy)
            } catch let error as URLError where error.code == .networkConnectionLost && request.httpMethod == "GET" {
                // The server may already have consumed a POST. Only replay read-only requests after a disconnect.
                try Task.checkCancellation()
                (data, response) = try await session.data(for: request, delegate: policy)
            }
        } catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            throw MicrosoftAuthenticationError.transportFailure(stage, code: error.code.rawValue)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw MicrosoftAuthenticationError.networkUnavailable
        }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw MicrosoftAuthenticationError.invalidResponse(stage.service) }
        return Reply(data: data, status: response.statusCode)
    }

    private func request(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func formRequest(_ url: URL, fields: [(String, String)]) -> URLRequest {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let body = fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        var request = request(url, method: "POST")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        return request
    }

    private func jsonRequest(_ url: URL, payload: [String: Any]) throws -> URLRequest {
        var request = request(url, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    private func bearerRequest(_ url: URL, token: String) -> URLRequest {
        var request = request(url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func isVerificationURL(_ url: URL) -> Bool {
        let hosts = ["www.microsoft.com", "microsoft.com", "login.microsoftonline.com", "login.live.com", "aka.ms"]
        return url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
            && url.host.map { hosts.contains($0.lowercased()) } == true
    }

    private static func gameTokenXUID(_ token: String) -> String? {
        // This claim is display metadata from the HTTPS response. The Java client and servers validate the token itself.
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: payload) else { return nil }
        return (try? JSONDecoder().decode(GameTokenClaims.self, from: data))?.xuid
    }
}

final class AuthenticationRedirectPolicy: NSObject, URLSessionTaskDelegate {
    static let shared = AuthenticationRedirectPolicy()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // A 307 or 308 could forward a credential-bearing request body to another origin.
        completionHandler(nil)
    }
}

private struct Reply {
    let data: Data
    let status: Int
    var succeeded: Bool { (200..<300).contains(status) }
    var oauthError: String? { (try? JSONDecoder().decode(OAuthFailure.self, from: data))?.error }
}

private struct DeviceResponse: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let expiresIn: TimeInterval
    let interval: TimeInterval?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct OAuthFailure: Decodable { let error: String }

private struct MicrosoftToken: Decodable {
    let accessToken: String
    let refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
    }
}

private struct XboxToken: Decodable {
    struct Claims: Decodable {
        struct User: Decodable {
            let uhs: String?
            let xid: String?
        }

        let users: [User]
        enum CodingKeys: String, CodingKey { case users = "xui" }
    }

    let token: String
    let displayClaims: Claims

    enum CodingKeys: String, CodingKey {
        case token = "Token"
        case displayClaims = "DisplayClaims"
    }
}

private struct XboxFailure: Decodable { let XErr: UInt64 }

private struct GameToken: Decodable {
    let accessToken: String
    let expiresIn: TimeInterval

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
    }
}

private struct GameTokenClaims: Decodable { let xuid: String }

private struct MinecraftFailure: Decodable {
    struct Details: Decodable { let reason: String? }
    let details: Details?
    let errorMessage: String?
}

private struct Entitlements: Decodable {
    struct Item: Decodable { let name: String }
    let items: [Item]
}

private struct Profile: Decodable {
    let id: String
    let name: String
    let skin: MinecraftProfileSkin?
    var normalizedID: String { id.replacingOccurrences(of: "-", with: "").lowercased() }

    private enum CodingKeys: CodingKey { case id, name, skins }
    private struct SkinInfo: Decodable {
        let state: String?
        let url: String?
        let variant: String?
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        // Cosmetic metadata must never break sign-in or substitute a different skin.
        let skins = try? values.decode([SkinInfo].self, forKey: .skins)
        skin = skins?.lazy.compactMap { item -> MinecraftProfileSkin? in
            guard item.state?.uppercased() == "ACTIVE", let url = item.url else { return nil }
            return MinecraftProfileSkin(url: url, variant: item.variant)
        }.first
    }
}
