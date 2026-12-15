import AppKit
import Combine
import AVFoundation
import Foundation
import ImageIO
import PCLCore
import UniformTypeIdentifiers

enum LauncherPage: String, CaseIterable, Identifiable {
    case launch = "开始游戏", library = "版本管理", downloads = "下载游戏", versionSettings = "版本设置", activity = "任务与日志", multiplayer = "联机", settings = "设置", about = "关于"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .launch: return "play.square.stack"
        case .library: return "square.stack.3d.up"
        case .downloads: return "arrow.down.circle"
        case .versionSettings: return "wrench.and.screwdriver"
        case .activity: return "text.alignleft"
        case .multiplayer: return "network"
        case .settings: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .launch: return "新的冒险，从这里开始。"
        case .library: return "管理这台 Mac 上的 Minecraft 版本。"
        case .downloads: return "从 Mojang 官方源获取原版游戏。"
        case .versionSettings: return "管理所选版本的显示与独立启动设置。"
        case .activity: return "下载进度与游戏输出，尽在此处。"
        case .multiplayer: return "创建或加入异地联机房间。"
        case .settings: return "让启动器适合你的使用习惯。"
        case .about: return "一份面向 macOS 的原生重构。"
        }
    }
}

enum VersionSettingsTab: String, CaseIterable {
    case overview = "概览", settings = "设置", modify = "修改", mods = "Mod 管理", export = "导出"
}

struct LauncherPreferences: Codable {
    var gamePath: String = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PCL-SwiftUI/minecraft").path
    var javaPath = ""
    var javaDownloadSource: JavaInstaller.Source?
    var interfaceLanguage: InterfaceLanguage?
    var downloadRegion: String?
    var memoryMB = 4096
    var selectedVersion = ""
    var showSnapshots = false
    var extraJVMArguments = ""
}

@MainActor final class LauncherStore: ObservableObject {
    @Published var homepageNodes: [HomepageNode] = []
    @Published var homepageLoading = false
    @Published var homepageError: String?
    var homepageTask: Task<Void, Never>?
    @Published var settingsTab = "启动"
    @Published var globalSettings = GlobalLauncherSettings.load() {
        didSet {
            globalSettings.save(); applyPersonalization()
            if oldValue.homeMode != globalSettings.homeMode || oldValue.homeURL != globalSettings.homeURL || oldValue.homePreset != globalSettings.homePreset { refreshHomepage() }
        }
    }
    var loadedBackgroundPath = ""
    @Published var backgroundImage: NSImage?
    var musicPlayer: AVAudioPlayer?
    @Published var page: LauncherPage = .launch
    @Published var preferences: LauncherPreferences { didSet { savePreferences() } }
    @Published var installedVersions: [InstalledVersion] = []
    @Published var remoteVersions: [RemoteVersion] = []
    @Published var javaRuntimes: [JavaRuntime] = []
    @Published var manifestLoading = false
    @Published var scanning = false
    @Published var installProgress: InstallProgress?
    @Published var installingID: String?
    @Published var isGameRunning = false
    @Published var isLaunching = false
    @Published var errorMessage: String?
    @Published var logs: [String] = []
    @Published var statusMessage = "准备就绪"
    @Published var search = ""
    @Published var showLaunchConsent = false
    @Published private(set) var launchNeedsJava = false
    @Published var currentRemoteSelection: RemoteVersion?
    @Published var installNameDraft = ""
    @Published var showHiddenVersions = false
    @Published var versionSettingsTargetID: String?
    @Published var versionSettingsTab: VersionSettingsTab = .overview
    let multiplayerState = MultiplayerState()
    let microsoftAccount: MicrosoftAccountStore
    @Published private(set) var loginMode: LauncherLoginMode
    @Published var offlineName: String
    @Published private(set) var offlineNameHistory: [String]
    @Published var offlineSkinModel: OfflineSkinModel {
        didSet { defaults.set(offlineSkinModel.rawValue, forKey: Self.offlineSkinKey) }
    }
    let customSkinURL: URL
    @Published private var customSkinImage: CGImage?
    let versionModState = VersionModState()
    let versionExportState = VersionExportState()
    let versionModifyState = VersionModifyState()
    private var versionStateSubscriptions: Set<AnyCancellable> = []
    @Published var versionSettingsDraft = VersionProfileSettings()
    @Published var profileSaveError: String?
    @Published var versionWindowInputError: String?
    @Published var preparingInstall = false
    @Published var completedInstallID: String?
    @Published var moddedState = ModdedInstallState()
    @Published var communityState = CommunityBrowserState()
    @Published var hasRenderedGame = false
    var versionProfileCache: [String: VersionProfileSettings] = [:]
    var originalVersionIDs: [String: String] = [:]
    var hydratingVersionSettings = false
    var versionSettingsReturnPage: LauncherPage = .launch

    let installer = MinecraftInstaller()
    lazy var modLoaderInstaller = ModLoaderInstaller(vanillaInstaller: installer)
    lazy var modpackImporter = ModpackImporter(installer: installer, loaderInstaller: modLoaderInstaller)
    let communityClient = CommunityResourceClient()
    let fabricAPIComponent = FabricAPIComponent()
    let extraComponentsInstaller = ExtraComponentsInstaller()
    lazy var communityInstaller = CommunityResourceInstaller(client: communityClient)
    private let launcher = MinecraftLauncher()
    var installTask: Task<Void, Never>?
    var installOperation: UUID?
    private let defaults: UserDefaults
    // Keep identities separate from portable settings and from the older, offline-only app.
    private static let preferencesKey = "PCLSwiftUI.preferences.v2"
    private static let loginModeKey = "PCLSwiftUI.loginMode.v1"
    private static let offlineHistoryKey = "PCLSwiftUI.offlineNameHistory.v2"
    private static let offlineSkinKey = "PCLSwiftUI.offlineSkinModel.v2"
    private var pendingVersionLaunch: VersionLaunchRequest?
    private var requestedGameStop = false

    init(defaults: UserDefaults = .standard, microsoftAccount: MicrosoftAccountStore? = nil,
         customSkinURL: URL? = nil) {
        self.defaults = defaults
        let mode = defaults.string(forKey: Self.loginModeKey).flatMap(LauncherLoginMode.init(rawValue:)) ?? .microsoft
        self.loginMode = mode
        self.microsoftAccount = microsoftAccount ?? MicrosoftAccountStore(defaults: defaults, restoreAtStartup: mode == .microsoft)
        let legacyData = defaults.data(forKey: "PCLSwiftUI.preferences.v1")
        if let data = defaults.data(forKey: Self.preferencesKey) ?? legacyData,
           let saved = try? JSONDecoder().decode(LauncherPreferences.self, from: data) {
            preferences = saved
        } else { preferences = LauncherPreferences() }
        struct LegacyProfile: Decodable { let playerName: String }
        let legacyName = legacyData.flatMap { try? JSONDecoder().decode(LegacyProfile.self, from: $0).playerName }
        let history = defaults.stringArray(forKey: Self.offlineHistoryKey)
            ?? defaults.stringArray(forKey: "PCLSwiftUI.offlineNameHistory.v1")
            ?? [legacyName].compactMap { $0 }.filter { !$0.isEmpty }
        offlineNameHistory = history
        offlineName = history.first ?? ""
        let skinURL = customSkinURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PCL-SwiftUI/CustomSkin.png")
        self.customSkinURL = skinURL
        let image = Self.readOfflineSkin(at: skinURL)
        customSkinImage = image
        let savedSkin = defaults.string(forKey: Self.offlineSkinKey) ?? defaults.string(forKey: "PCLSwiftUI.offlineSkinModel.v1")
        let model = savedSkin.flatMap(OfflineSkinModel.init(rawValue:)) ?? .automatic
        offlineSkinModel = model == .custom && image == nil ? .automatic : model
        for publisher in [versionModState.objectWillChange, versionExportState.objectWillChange, versionModifyState.objectWillChange] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &versionStateSubscriptions)
        }
        multiplayerState.$phase.dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &versionStateSubscriptions)
        self.microsoftAccount.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &versionStateSubscriptions)
        self.microsoftAccount.$profileName
            .sink { [weak self] name in
                guard let self else { return }
                if name == nil, multiplayerState.isActive { multiplayerState.stop() }
                if name != nil, statusMessage == "请先登录 Microsoft 正版账号" { statusMessage = "准备就绪" }
            }
            .store(in: &versionStateSubscriptions)
    }

    var gameDirectory: URL { URL(fileURLWithPath: preferences.gamePath, isDirectory: true) }
    var selectedVersion: InstalledVersion? { installedVersions.first { $0.id == preferences.selectedVersion } }
    var selectedJava: JavaRuntime? {
        let javaPath = selectedVersion.map { effectiveJavaPath(for: $0) } ?? preferences.javaPath
        if !javaPath.isEmpty {
            return javaRuntimes.first { $0.executable.path == javaPath }
        }
        let requirement = selectedVersion?.requiredJava ?? 21
        let architecture = selectedVersion?.requiredJavaArchitecture
        let compatible = javaRuntimes.filter { architecture == nil || $0.architecture == architecture }
        return compatible.first { $0.majorVersion == requirement }
            ?? compatible.filter { $0.majorVersion >= requirement }.min { $0.majorVersion < $1.majorVersion }
    }
    var visibleRemoteVersions: [RemoteVersion] {
        remoteVersions.filter {
            (preferences.showSnapshots || $0.type == "release") &&
            (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search))
        }
    }
    var visibleInstalledVersions: [InstalledVersion] {
        installedVersions.filter {
            let hidden = profileSettings(for: $0).category == "hidden"
            return (showHiddenVersions ? hidden : !hidden)
                && (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search)
                    || profileSettings(for: $0).displayDescription.localizedCaseInsensitiveContains(search))
        }
    }
    var isBusy: Bool { installingID != nil || isLaunching || preparingInstall || versionModState.mutating || versionExportState.isExporting }
    var memoryLimit: Int { max(1024, Int(ProcessInfo.processInfo.physicalMemory / 1024 / 1024) - 2048) }
    var memoryLabel: String { String(format: "%.1f GB", Double(preferences.memoryMB) / 1024) }
    func start() async {
        applyPersonalization()
        refreshHomepage()
        if globalSettings.musicAuto && !globalSettings.musicPath.isEmpty { playMusic() }
        await refreshLocal()
    }

    func refreshLocal() async {
        guard !scanning else { return }
        scanning = true
        let directory = gameDirectory
        let customJava = preferences.javaPath
        let knownJavaIDs = Set(javaRuntimes.map(\.id))
        let result = await Task.detached(priority: .userInitiated) { () -> ([InstalledVersion], [JavaRuntime], [String: VersionProfileSettings], [String: String], [String]) in
            var runtimes = JavaDiscovery.discover()
            if !customJava.isEmpty, !runtimes.contains(where: { $0.executable.path == customJava }),
               let runtime = JavaDiscovery.inspect(executable: URL(fileURLWithPath: customJava)) { runtimes.insert(runtime, at: 0) }
            do {
                let versions = try LocalVersionScanner.scan(gameDirectory: directory)
                var profiles: [String: VersionProfileSettings] = [:]
                var originals: [String: String] = [:]
                var warnings: [String] = []
                for version in versions {
                    do { profiles[version.id] = try VersionSettingsRepository.load(version: version) }
                    catch { profiles[version.id] = VersionProfileSettings(); warnings.append("\(version.id)：\(error.localizedDescription)") }
                    let json = try? MinecraftVersionMetadata.resolve(versionID: version.id, gameDirectory: directory)
                    originals[version.id] = json?["pclOriginalVersion"] as? String ?? version.id
                    if let path = profiles[version.id]?.javaPath, !path.isEmpty,
                       !runtimes.contains(where: { $0.executable.path == path }),
                       let java = JavaDiscovery.inspect(executable: URL(fileURLWithPath: path)) { runtimes.append(java) }
                }
                return (versions, runtimes, profiles, originals, warnings)
            } catch { return ([], runtimes, [:], [:], [error.localizedDescription]) }
        }.value
        // A folder choice may change while Java detection is in progress.
        guard directory == gameDirectory else { scanning = false; await refreshLocal(); return }
        // A recycle operation may finish while the detached scan is returning.
        installedVersions = result.0.filter {
            FileManager.default.fileExists(atPath: $0.directory.appendingPathComponent("\($0.id).json").path)
        }
        let scannedJavaIDs = Set(result.1.map(\.id))
        javaRuntimes = result.1 + javaRuntimes.filter { !knownJavaIDs.contains($0.id) && !scannedJavaIDs.contains($0.id) }
        let availableIDs = Set(installedVersions.map(\.id))
        versionProfileCache = result.2.filter { availableIDs.contains($0.key) }
        originalVersionIDs = result.3.filter { availableIDs.contains($0.key) }
        if selectedVersion == nil { preferences.selectedVersion = installedVersions.first(where: { profileSettings(for: $0).category != "hidden" })?.id ?? "" }
        for warning in result.4 { appendLog(warning) }
        scanning = false
        openPendingVersionLaunch()
    }

    func fetchManifest() async {
        guard !manifestLoading else { return }
        manifestLoading = true
        defer { manifestLoading = false }
        do {
            let manifest = try await installer.fetchManifest()
            remoteVersions = manifest.versions
            appendLog("已获取官方版本列表，共 \(manifest.versions.count) 个版本。")
        } catch { report(error) }
    }

    func install(_ version: RemoteVersion, profileID: String? = nil) {
        guard !isBusy, !isGameRunning, checkMinecraftDownloadRegion() else { return }
        let targetID = profileID ?? version.id
        installingID = targetID
        completedInstallID = nil
        let operation = UUID()
        installOperation = operation
        installProgress = nil
        statusMessage = "正在安装 \(targetID)"
        appendLog("开始从 Mojang 官方源安装 \(version.id)，版本名称：\(targetID)。")
        let directory = gameDirectory
        installTask = Task { [self] in
            do {
                try await installer.install(version: version, gameDirectory: directory, profileID: targetID) { [self] progress in
                    Task { @MainActor in
                        if installOperation == operation { installProgress = progress }
                    }
                }
                preferences.selectedVersion = targetID
                completedInstallID = targetID
                statusMessage = "\(targetID) 安装完成"
                appendLog(statusMessage)
            } catch is CancellationError {
                statusMessage = "下载已取消，可再次安装以继续"
                appendLog(statusMessage)
            } catch { report(error) }
            installingID = nil
            installOperation = nil
            installProgress = nil
            installTask = nil
            await refreshLocal()
            if completedInstallID == targetID && page == .activity { page = .library }
        }
    }

    func cancelInstall() {
        if let installTask { installTask.cancel() }
        else { installProgress = nil }
    }

    func repair(_ version: InstalledVersion) {
        guard !isBusy, !isGameRunning, checkMinecraftDownloadRegion() else { return }
        let directory = gameDirectory
        let sourceID = remoteVersionID(for: version)
        preparingInstall = true
        Task {
            defer { preparingInstall = false }
            if remoteVersions.isEmpty { await fetchManifest() }
            guard directory == gameDirectory,
                  FileManager.default.fileExists(atPath: version.directory.appendingPathComponent("\(version.id).json").path) else {
                appendLog("补全任务已取消：版本或游戏文件夹已发生变化。")
                return
            }
            guard let remote = remoteVersions.first(where: { $0.id == sourceID }) else {
                if errorMessage == nil { errorMessage = "官方版本列表中没有此版本的基础游戏，无法补全文件。" }
                return
            }
            let raw = (try? MinecraftVersionMetadata.load(versionID: version.id, gameDirectory: directory)) ?? [:]
            let metadata = (try? MinecraftVersionMetadata.resolve(versionID: version.id, gameDirectory: directory)) ?? raw
            preparingInstall = false
            if let loader = MinecraftVersionMetadata.modLoader(in: metadata) {
                repairModdedVersion(version, remote: remote, loader: loader)
            } else {
                install(remote, profileID: version.id)
            }
            page = .activity
        }
    }

    func requestVersionLaunch(_ request: VersionLaunchRequest) {
        guard !isBusy, !isGameRunning, !showLaunchConsent else {
            errorMessage = "请先结束当前游戏或启动任务，再打开启动脚本。"
            return
        }
        guard request.gameDirectory.standardizedFileURL.path == gameDirectory.standardizedFileURL.path else {
            errorMessage = "启动脚本对应的 Minecraft 文件夹与当前设置不同，请切换到对应文件夹后重试。"
            return
        }
        pendingVersionLaunch = request
        page = .launch
        if !scanning { Task { await refreshLocal() } }
    }

    private func openPendingVersionLaunch() {
        guard let request = pendingVersionLaunch else { return }
        pendingVersionLaunch = nil
        guard !isBusy, !isGameRunning, !showLaunchConsent else {
            errorMessage = "请先结束当前游戏或启动任务，再打开启动脚本。"
            return
        }
        guard request.gameDirectory.standardizedFileURL.path == gameDirectory.standardizedFileURL.path,
              installedVersions.contains(where: { $0.id == request.versionID }) else {
            errorMessage = "当前 Minecraft 文件夹中找不到启动脚本对应的版本，请从版本设置重新导出。"
            return
        }
        preferences.selectedVersion = request.versionID
        page = .launch
        requestLaunch()
    }

    private func requireMinecraftAccount() -> Bool {
        guard loginMode == .microsoft else {
            errorMessage = "创建或加入联机房间前，请在启动页切换到正版登录。"
            return false
        }
        guard microsoftAccount.isSignedIn else {
            page = .launch
            statusMessage = "请先登录 Microsoft 正版账号"
            return false
        }
        return true
    }

    private func requireLaunchIdentity() -> Bool {
        switch loginMode {
        case .microsoft: return requireMinecraftAccount() && !microsoftAccount.isRefreshing
        case .offline: return completeOfflineLogin(reportErrors: true)
        }
    }

    func requestLaunch() {
        guard !isBusy, !isGameRunning, !showLaunchConsent else { return }
        guard let version = selectedVersion else { page = .downloads; return }
        guard requireLaunchIdentity() else { return }
        launchNeedsJava = false
        do { _ = try launchConfiguration(for: version) }
        catch LauncherError.invalidJava(_) where usesAutomaticJava(for: version) { launchNeedsJava = true }
        catch { report(error); return }
        showLaunchConsent = true
    }

    func launchGame() {
        showLaunchConsent = false
        guard let version = selectedVersion, !isBusy, !isGameRunning, requireLaunchIdentity() else { return }
        if launchNeedsJava {
            launchNeedsJava = false
            installJava(thenLaunch: version)
            return
        }
        let preflight: LaunchConfiguration
        do { preflight = try launchConfiguration(for: version) }
        catch { report(error); return }
        isLaunching = true
        requestedGameStop = false
        hasRenderedGame = false
        statusMessage = preflight.loginMode == .microsoft ? "正在检查正版会话" : "正在准备游戏"
        let state = self
        Task {
            defer { isLaunching = false }
            do {
                var configuration = preflight
                if configuration.loginMode == .microsoft {
                    configuration.onlineSession = try await microsoftAccount.gameSession()
                }
                try await updateModsBeforeLaunch(for: version)
                // A long batch of downloads can outlast the initial session.
                if let session = configuration.onlineSession, session.expiresAt.timeIntervalSinceNow <= 60 {
                    configuration.onlineSession = try await microsoftAccount.gameSession()
                }
                let readyConfiguration = configuration
                statusMessage = "正在准备游戏"
                appendLog("准备启动 \(version.id)，Java \(configuration.javaMajorVersion ?? version.requiredJava)，内存 \(configuration.memoryMB) MB，游戏目录：\(configuration.runtimeGameDirectory?.path ?? gameDirectory.path)。")
                try await Task.detached(priority: .userInitiated) { [launcher, state] in
                    try launcher.launch(configuration: readyConfiguration, onOutput: { output in
                        Task { @MainActor in
                            state.appendLog(output)
                            state.multiplayerState.observeGameOutput(output)
                            if output.contains("Created:"), output.contains("textures/atlas/") {
                                state.hasRenderedGame = true
                                state.statusMessage = "游戏已启动"
                            }
                        }
                    }, onExit: { code in
                        Task { @MainActor in
                            state.isGameRunning = false
                            state.multiplayerState.gameExited()
                            state.applyGameVisibility(started: false)
                            let stopped = state.requestedGameStop
                            state.statusMessage = stopped ? "游戏已停止" : (code == 0 ? "游戏已退出" : "游戏异常退出（\(code)）")
                            state.appendLog(state.statusMessage)
                            if code != 0 && !stopped { state.errorMessage = "游戏已退出，退出码 \(code)。请在任务与日志中查看详细输出。" }
                        }
                    })
                }.value
                isGameRunning = launcher.isRunning
                if isGameRunning { applyGameVisibility(started: true) }
                statusMessage = isGameRunning ? "游戏运行中" : "游戏已退出"
            } catch is CancellationError {
                statusMessage = "已取消启动"
            } catch { report(error) }
        }
    }

    func stopGame() { requestedGameStop = true; launcher.stop(); appendLog("已发送停止游戏请求。") }

    func connectToMultiplayerRoom(asHost: Bool) {
        guard !multiplayerState.isActive, !microsoftAccount.isRefreshing, !isLaunching, requireMinecraftAccount() else { return }
        Task {
            do {
                let session = try await microsoftAccount.gameSession()
                guard page == .multiplayer, loginMode == .microsoft else { return }
                if asHost { multiplayerState.create(session: session) }
                else { multiplayerState.join(session: session) }
            } catch is CancellationError {
                return
            } catch { report(error) }
        }
    }

    func prepareToQuit() {
        microsoftAccount.cancelPendingRequests()
        cancelVersionModUpdates()
        multiplayerState.stop()
        installTask?.cancel()
        cancelVersionExport()
        launcher.stop()
    }

    func chooseGameDirectory() {
        guard !isBusy, !isGameRunning else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = "选择 Minecraft 游戏目录（包含 versions、libraries 和 assets）"
        panel.directoryURL = gameDirectory
        if panel.runModal() == .OK, let url = panel.url {
            versionSettingsTargetID = nil
            preferences.gamePath = url.path
            Task { await refreshLocal() }
        }
    }

    private func usesAutomaticJava(for version: InstalledVersion) -> Bool {
        let mode = profileSettings(for: version).javaConfigurationMode
        return mode == "auto" || (mode == "global" && preferences.javaPath.isEmpty)
    }

    func installJava(thenLaunch version: InstalledVersion? = nil) {
        let target = version ?? selectedVersion
        let major = target?.requiredJava ?? 21
        let architecture = target?.requiredJavaArchitecture ?? InstallPlatform.architecture
        let directory = gameDirectory
        let mode = loginMode
        let profileName = mode == .offline ? offlineName : microsoftAccount.profileName
        runModdedInstallation(profileID: "Java \(major)", directory: directory, summary: "安装 Java",
            selectVersionOnSuccess: false, successPage: version == nil ? .settings : .launch, onSuccess: { [self] in
                guard let version, selectedVersion?.id == version.id, gameDirectory == directory,
                      loginMode == mode, (mode == .offline ? offlineName : microsoftAccount.profileName) == profileName else { return }
                launchGame()
            }) { [self] progress in
                _ = try await installJavaRuntime(major: major, architecture: architecture, progress: progress)
            }
    }

    func installJavaRuntime(major: Int, architecture: String,
                            progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> JavaRuntime {
        if let existing = javaRuntimes.first(where: { $0.majorVersion == major && $0.architecture == architecture }),
           let runtime = JavaDiscovery.inspect(executable: existing.executable) {
            return runtime
        }
        let runtime = try await JavaInstaller.install(major: major, architecture: architecture,
                                                     preferredSource: preferences.javaDownloadSource ?? .zulu, progress: progress)
        javaRuntimes.append(runtime)
        appendLog("已安装 \(runtime.displayName)。")
        return runtime
    }

    func chooseJava() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.showsHiddenFiles = true; panel.message = "选择 JDK 中 Contents/Home/bin/java 可执行文件"
        panel.directoryURL = URL(fileURLWithPath: "/Library/Java/JavaVirtualMachines")
        if panel.runModal() == .OK, let url = panel.url {
            guard let runtime = JavaDiscovery.inspect(executable: url) else {
                errorMessage = "此文件无法作为 Java 运行，请选择有效的 bin/java。"; return
            }
            if !javaRuntimes.contains(where: { $0.id == runtime.id }) { javaRuntimes.append(runtime) }
            preferences.javaPath = url.path
        }
    }

    func revealGameDirectory() {
        do { try FileManager.default.createDirectory(at: gameDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(gameDirectory)
        } catch { report(error) }
    }

    func reveal(_ version: InstalledVersion) { NSWorkspace.shared.open(version.directory) }

    func exportLogs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PCL-SwiftUI.log"
        if panel.runModal() == .OK, let url = panel.url {
            do { try logs.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
            catch { report(error) }
        }
    }

    func appendLog(_ message: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        logs.append(contentsOf: message.split(whereSeparator: \.isNewline).map { "[\(time)] \($0)" })
        if logs.count > 2000 { logs.removeFirst(logs.count - 2000) }
    }

    func report(_ error: Error) {
        errorMessage = error.localizedDescription
        statusMessage = "操作失败"
        appendLog("错误：\(error.localizedDescription)")
    }
    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.preferencesKey) }
    }
}

@MainActor extension LauncherStore {
    var canSwitchLoginMode: Bool {
        !isBusy && !isGameRunning && !showLaunchConsent && !multiplayerState.isActive && !microsoftAccount.isRefreshing
    }

    var canLaunchWithCurrentIdentity: Bool {
        switch loginMode {
        case .microsoft: return microsoftAccount.isSignedIn && !microsoftAccount.isRefreshing
        case .offline: return (try? validatedOfflineName()) != nil
        }
    }

    func selectLoginMode(_ mode: LauncherLoginMode) {
        guard canSwitchLoginMode, mode != loginMode else { return }
        if mode == .offline {
            // A pending device code belongs only to this sign-in. Keep saved accounts intact.
            microsoftAccount.cancelSignIn()
        } else {
            completeOfflineLogin()
            microsoftAccount.restoreCredential()
        }
        loginMode = mode
        defaults.set(mode.rawValue, forKey: Self.loginModeKey)
        if statusMessage == "请先登录 Microsoft 正版账号" { statusMessage = "准备就绪" }
    }

    private func validatedOfflineName() throws -> String {
        try OfflineLogin.validateName(offlineName, versionID: selectedVersion.map { remoteVersionID(for: $0) })
    }

    var offlineNameWarning: String? {
        guard !offlineName.isEmpty else { return nil }
        do {
            let name = try validatedOfflineName()
            return name.range(of: #"^[0-9A-Za-z_]+$"#, options: .regularExpression) == nil
                ? "玩家名如果包含英文、数字、下划线以外的内容，可能会无法进入 Minecraft 1.18 以后的世界！" : nil
        } catch { return error.localizedDescription }
    }

    @discardableResult
    func completeOfflineLogin(reportErrors: Bool = false) -> Bool {
        guard loginMode == .offline else { return false }
        do {
            let name = try validatedOfflineName()
            if offlineName != name { offlineName = name }
            if offlineNameHistory.first != name {
                offlineNameHistory.removeAll { $0 == name }
                offlineNameHistory.insert(name, at: 0)
                defaults.set(offlineNameHistory, forKey: Self.offlineHistoryKey)
            }
            return true
        } catch {
            if reportErrors { errorMessage = error.localizedDescription }
            return false
        }
    }

    func selectOfflineName(_ name: String) {
        guard loginMode == .offline, canSwitchLoginMode else { return }
        offlineName = name
        completeOfflineLogin()
    }

    func deleteOfflineName(_ name: String) {
        guard loginMode == .offline, canSwitchLoginMode else { return }
        offlineNameHistory.removeAll { $0 == name }
        if OfflineLogin.normalizedName(offlineName) == name { offlineName = offlineNameHistory.first ?? "" }
        defaults.set(offlineNameHistory, forKey: Self.offlineHistoryKey)
    }

    var hasCustomSkin: Bool { customSkinImage != nil }
    var customSkinIsSlim: Bool { customSkinImage.map(OfflineSkinResourcePack.isSlim(skin:)) ?? false }
    var effectiveOfflineModel: OfflineSkinModel { offlineSkinModel == .custom && !hasCustomSkin ? .automatic : offlineSkinModel }
    var offlineSkinImage: CGImage? { effectiveOfflineModel == .custom ? customSkinImage : nil }
    var offlineSkinIsSlim: Bool {
        switch effectiveOfflineModel {
        case .automatic: return OfflineLogin.skinName(forUUID: OfflineLogin.uuid(for: OfflineLogin.normalizedName(offlineName))) == "Alex"
        case .alex: return true
        case .steve: return false
        case .custom: return customSkinIsSlim
        }
    }

    private static func readOfflineSkin(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 64,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height == 64 || height == 32 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func chooseCustomSkin() {
        guard canSwitchLoginMode else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png]
        panel.message = text("选择 64×64 或 64×32 的 PNG 皮肤文件")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importCustomSkin(from: url)
    }

    func importCustomSkin(from url: URL) {
        guard canSwitchLoginMode else { return }
        do {
            _ = try OfflineSkinResourcePack.installSkin(from: url, to: customSkinURL)
            customSkinImage = Self.readOfflineSkin(at: customSkinURL)
            offlineSkinModel = .custom
        } catch { errorMessage = error.localizedDescription }
    }

    func clearCustomSkin() {
        guard canSwitchLoginMode else { return }
        do {
            if FileManager.default.fileExists(atPath: customSkinURL.path) {
                try FileManager.default.removeItem(at: customSkinURL)
            }
            customSkinImage = nil
            if offlineSkinModel == .custom { offlineSkinModel = .automatic }
        } catch { errorMessage = error.localizedDescription }
    }
}
