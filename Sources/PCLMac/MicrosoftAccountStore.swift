import AppKit
import Foundation
import PCLCore
import Security
import SwiftUI

@MainActor final class MicrosoftAccountStore: ObservableObject {
    enum SignInPhase {
        case idle
        case requestingCode
        case waitingForPlayer(MicrosoftDeviceCode)
        case verifyingMinecraft
    }

    @Published private(set) var clientID: String
    @Published private(set) var profileName: String?
    @Published private(set) var skinImage: CGImage?
    @Published private(set) var skinIsSlim = false
    @Published private(set) var isLoadingSkin = false
    @Published private(set) var skinLoadFailed = false
    @Published private(set) var signInPhase: SignInPhase = .idle
    @Published private(set) var isRefreshing = false
    @Published private(set) var copiedCode = false
    @Published private(set) var errorMessage: String?

    private static let clientIDKey = "PCLSwiftUI.microsoftClientID.v1"
    private let defaults: UserDefaults
    private let keychain: MicrosoftCredentialStorage
    private let skinLoader: MinecraftSkinLoader
    private var skinTask: Task<Void, Never>?
    private let authentication: (String) -> MicrosoftAuthentication
    private let openPage: (URL) -> Bool
    private let pasteboard: NSPasteboard
    private var codeChangeCount: Int?
    private let bundledClientID: String
    private var credential: MicrosoftCredential? {
        didSet { profileName = credential?.profileName }
    }
    private var session: MicrosoftMinecraftSession?
    private var signInTask: Task<Void, Never>?
    private var refreshTask: Task<MicrosoftMinecraftSession, Error>?
    private var signInID: UUID?

    var isConfigured: Bool { !clientID.isEmpty }
    var isSignedIn: Bool { credential != nil }

    var isSigningIn: Bool {
        if case .idle = signInPhase { return false }
        return true
    }
    var hasVerifiedSession: Bool { (session?.expiresAt.timeIntervalSinceNow ?? 0) > 60 }

    private static var defaultClientID: String {
        let key = "PCLMicrosoftClientID"
        if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String { return value }
        #if SWIFT_PACKAGE
        // A plain swift run executable has no app bundle.
        if let url = PCLResources.url("Info", extension: "plist"),
           let data = try? Data(contentsOf: url),
           let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return info[key] as? String ?? ""
        }
        #endif
        return ""
    }

    init(defaults: UserDefaults = .standard, restoreAtStartup: Bool = true,
         keychain: MicrosoftCredentialStorage = MicrosoftKeychain(),
         skinLoader: MinecraftSkinLoader = MinecraftSkinLoader(),
         authentication: @escaping (String) -> MicrosoftAuthentication = MicrosoftAuthentication.init(clientID:),
         pasteboard: NSPasteboard = .general,
         openPage: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.defaults = defaults
        self.keychain = keychain
        self.skinLoader = skinLoader
        self.authentication = authentication
        self.pasteboard = pasteboard
        self.openPage = openPage
        bundledClientID = MicrosoftAuthentication.normalizedClientID(Self.defaultClientID) ?? ""
        let savedClientID = defaults.string(forKey: Self.clientIDKey) ?? ""
        clientID = MicrosoftAuthentication.normalizedClientID(savedClientID) ?? bundledClientID
        if restoreAtStartup { restoreCredential() }
    }

    @discardableResult func saveClientID(_ value: String) -> Bool {
        guard !isRefreshing, !isSigningIn else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = MicrosoftAuthentication.normalizedClientID(trimmed)
        guard trimmed.isEmpty || override != nil else {
            errorMessage = MicrosoftAuthenticationError.invalidClientID.localizedDescription
            return false
        }
        let newClientID = override ?? bundledClientID
        if newClientID != clientID {
            if isConfigured {
                do { try keychain.remove(clientID: clientID) }
                catch { errorMessage = error.localizedDescription; return false }
            }
            clearSession()
            clientID = newClientID
        }
        if let override { defaults.set(override, forKey: Self.clientIDKey) }
        else { defaults.removeObject(forKey: Self.clientIDKey) }
        errorMessage = nil
        return true
    }

    func signIn() {
        guard !isSigningIn, !isRefreshing, !isSignedIn else { return }
        guard isConfigured else {
            errorMessage = MicrosoftAuthenticationError.invalidClientID.localizedDescription
            return
        }
        let id = UUID()
        let client = authentication(clientID)
        signInID = id
        signInPhase = .requestingCode
        let initialChangeCount = pasteboard.changeCount
        errorMessage = nil
        signInTask = Task { [weak self] in
            do {
                let code = try await client.requestDeviceCode()
                guard self?.signInID == id else { return }
                self?.showCode(code, initialChangeCount: initialChangeCount)
                let signedIn = try await client.completeSignIn(code) { @MainActor [weak self] in
                    guard let self, signInID == id else { return }
                    clearCopiedCode()
                    errorMessage = nil
                    signInPhase = .verifyingMinecraft
                }
                guard self?.signInID == id else { return }
                try self?.saveSession(signedIn)
            } catch {
                guard self?.signInID == id else { return }
                self?.errorMessage = error.localizedDescription
            }
            self?.finishSignIn()
        }
    }

    private func showCode(_ code: MicrosoftDeviceCode, initialChangeCount: Int) {
        signInPhase = .waitingForPlayer(code)
        // The player may have copied something else while waiting for Microsoft.
        if pasteboard.changeCount == initialChangeCount { copyCode() }
        openVerificationPage()
    }

    func openVerificationPage() {
        guard case .waitingForPlayer(let code) = signInPhase else { return }
        errorMessage = openPage(code.verificationURL) ? nil : "无法打开浏览器，请手动打开上方网址。"
    }

    func copyCode() {
        guard case .waitingForPlayer(let code) = signInPhase else { return }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(code.userCode, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        copiedCode = pasteboard.writeObjects([item])
        codeChangeCount = copiedCode ? pasteboard.changeCount : nil
    }

    private func clearCopiedCode() {
        if let codeChangeCount, pasteboard.changeCount == codeChangeCount { pasteboard.clearContents() }
        codeChangeCount = nil
        copiedCode = false
    }

    func cancelSignIn() {
        guard isSigningIn else { return }
        signInTask?.cancel()
        errorMessage = nil
        finishSignIn()
    }

    func signOut() {
        guard !isRefreshing else { return }
        cancelSignIn()
        do {
            if isConfigured { try keychain.remove(clientID: clientID) }
            clearSession()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func gameSession() async throws -> MinecraftGameSession {
        guard let credential else { throw MicrosoftAuthenticationError.reauthenticationRequired }
        if let session, hasVerifiedSession {
            return session.gameSession
        }

        guard !isRefreshing else { throw CancellationError() }
        isRefreshing = true
        errorMessage = nil
        let client = authentication(clientID)
        let task = Task { try await client.refresh(refreshToken: credential.refreshToken) }
        refreshTask = task
        defer {
            refreshTask = nil
            isRefreshing = false
        }
        do {
            let refreshed = try await task.value
            try Task.checkCancellation()
            guard !task.isCancelled else { throw CancellationError() }
            try saveSession(refreshed)
            return refreshed.gameSession
        } catch {
            guard !task.isCancelled, !(error is CancellationError) else { throw CancellationError() }
            if let authError = error as? MicrosoftAuthenticationError, authError.requiresNewSignIn {
                clearSession()
                do { try keychain.remove(clientID: clientID) }
                catch {
                    errorMessage = error.localizedDescription
                    throw error
                }
            }
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func cancelPendingRequests() {
        cancelSignIn()
        refreshTask?.cancel()
        skinTask?.cancel()
    }

    func restoreCredential() {
        guard isConfigured, credential == nil else { return }
        do {
            credential = try keychain.load(clientID: clientID)
            loadSkin(credential?.skin)
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveSession(_ value: MicrosoftMinecraftSession) throws {
        let saved = MicrosoftCredential(profileName: value.profileName, refreshToken: value.refreshToken, skin: value.skin)
        try keychain.save(saved, clientID: clientID)
        let unchanged = saved.skin == credential?.skin && skinImage != nil
        credential = saved
        session = value
        if !unchanged { loadSkin(value.skin) }
    }

    private func clearSession() {
        session = nil
        credential = nil
        loadSkin(nil)
    }

    func refreshSkin() {
        guard isSignedIn, !isRefreshing, !isLoadingSkin else { return }
        guard let session, hasVerifiedSession else {
            // Restored credentials need a fresh Minecraft session. Saving it refreshes the preview too.
            Task { [weak self] in _ = try? await self?.gameSession() }
            return
        }
        let client = authentication(clientID)
        skinTask?.cancel()
        isLoadingSkin = true
        skinLoadFailed = false
        skinTask = Task { [weak self] in
            do {
                let skin = try await client.currentSkin(for: session)
                guard !Task.isCancelled, let self, self.session?.profileID == session.profileID,
                      var saved = credential else { return }
                saved.skin = skin
                // A preview cache failure must not invalidate a working login.
                try? keychain.save(saved, clientID: clientID)
                credential = saved
                loadSkin(skin)
            } catch {
                guard !Task.isCancelled else { return }
                self?.skinLoadFailed = true
                self?.isLoadingSkin = false
            }
        }
    }

    private func loadSkin(_ skin: MinecraftProfileSkin?) {
        skinTask?.cancel()
        skinTask = nil
        skinImage = nil
        skinIsSlim = skin?.isSlim ?? false
        skinLoadFailed = false
        isLoadingSkin = skin != nil
        guard let skin else { return }
        skinTask = Task { [weak self, skinLoader] in
            do {
                let image = try await skinLoader.image(for: skin)
                guard !Task.isCancelled else { return }
                self?.skinIsSlim = image.height == 64 && (skin.isSlim ?? OfflineSkinResourcePack.isSlim(skin: image))
                self?.skinImage = image
            } catch {
                guard !Task.isCancelled else { return }
                self?.skinLoadFailed = true
            }
            self?.isLoadingSkin = false
        }
    }

    private func finishSignIn() {
        signInID = nil
        signInTask = nil
        clearCopiedCode()
        signInPhase = .idle
    }
}

struct MicrosoftCredential: Codable {
    let profileName: String
    let refreshToken: String
    var skin: MinecraftProfileSkin? = nil
}

protocol MicrosoftCredentialStorage {
    func load(clientID: String) throws -> MicrosoftCredential?
    func save(_ credential: MicrosoftCredential, clientID: String) throws
    func remove(clientID: String) throws
}

private struct MicrosoftKeychain: MicrosoftCredentialStorage {
    struct StorageError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法访问 macOS 钥匙串（系统错误 \(status)）。" }
    }

    func load(clientID: String) throws -> MicrosoftCredential? {
        var query = item(clientID: clientID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw StorageError(status: status) }
        guard let data = result as? Data,
              let value = try? JSONDecoder().decode(MicrosoftCredential.self, from: data),
              !value.profileName.isEmpty, !value.refreshToken.isEmpty else {
            throw StorageError(status: errSecDecode)
        }
        return value
    }

    func save(_ credential: MicrosoftCredential, clientID: String) throws {
        let data = try JSONEncoder().encode(credential)
        var query = item(clientID: clientID)
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = "PCL Mac Microsoft 帐号"
            status = SecItemAdd(query as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(item(clientID: clientID) as CFDictionary, attributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw StorageError(status: status) }
    }

    func remove(clientID: String) throws {
        let status = SecItemDelete(item(clientID: clientID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw StorageError(status: status)
        }
    }

    private func item(clientID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.pcl.swiftui.thirdparty.microsoft",
            kSecAttrAccount as String: clientID
        ]
    }
}
