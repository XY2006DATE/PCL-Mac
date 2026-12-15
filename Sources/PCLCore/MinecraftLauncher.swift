import Foundation
import Darwin

public struct LaunchPlan: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let executable: URL
    public let arguments: [String]
    public let workingDirectory: URL
    public let warnings: [String]

    public init(executable: URL, arguments: [String], workingDirectory: URL, warnings: [String] = []) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.warnings = warnings
    }

    public var description: String { "LaunchPlan(\(executable.lastPathComponent))" }
    public var debugDescription: String { description }
}

enum MinecraftArguments {
    private static let accountOptions: Set<String> = [
        "--username", "--uuid", "--accesstoken", "--session", "--usertype", "--userproperties", "--xuid", "--clientid"
    ]
    private static let credentialPlaceholders = ["${auth_access_token}", "${access_token}", "${auth_session}"]

    static func offlineUUID(for name: String) -> String {
        OfflineLogin.uuid(for: name)
    }

    static func tokenize(_ input: String) throws -> [String] {
        var arguments: [String] = [], token = ""
        var quote: Character?, escaped = false, started = false
        for character in input {
            if escaped { token.append(character); escaped = false; started = true; continue }
            if character == "\\", quote != "'" { escaped = true; started = true; continue }
            if let active = quote {
                if character == active { quote = nil } else { token.append(character) }
                continue
            }
            if character == "\"" || character == "'" { quote = character; started = true; continue }
            if character.isWhitespace {
                if started { arguments.append(token); token = ""; started = false }
            } else { token.append(character); started = true }
        }
        guard quote == nil, !escaped else { throw LauncherError.invalidArguments("引号或转义字符没有闭合") }
        if started { arguments.append(token) }
        return arguments
    }

    static func resolve(_ values: [Any], variables: [String: String], features: [String: Bool]) throws -> [String] {
        var resolved: [String] = []
        for value in values {
            let strings: [String]
            if let text = value as? String { strings = [text] }
            else if let argument = value as? [String: Any] {
                if let rules = argument["rules"] as? [[String: Any]], !InstallPlatform.rulesAllowed(rules, features: features) { continue }
                if let text = argument["value"] as? String { strings = [text] }
                else { strings = argument["value"] as? [String] ?? [] }
            } else { continue }
            for string in strings {
                var replaced = string
                for (key, value) in variables { replaced = replaced.replacingOccurrences(of: "${\(key)}", with: value) }
                guard !replaced.contains("${") else { throw LauncherError.invalidArguments("无法解析 \(string)") }
                resolved.append(replaced)
            }
        }
        return resolved
    }

    static func build(metadata: [String: Any], configuration: LaunchConfiguration, classpath: [URL], nativesDirectory: URL) throws -> [String] {
        let originalVersion = metadata["pclOriginalVersion"] as? String ?? metadata["id"] as? String ?? configuration.versionID
        let playerName: String, uuid: String, accessToken: String, session: String
        let onlineSession = try configuration.validatedSession()
        if let onlineSession {
            playerName = onlineSession.playerName
            uuid = try onlineSession.validatedProfileID()
            accessToken = onlineSession.accessToken
            session = "token:\(accessToken):\(uuid)"
        } else {
            playerName = try OfflineLogin.validateName(configuration.playerName, versionID: originalVersion)
            uuid = OfflineLogin.uuid(for: playerName, skinModel: configuration.offlineSkinModel, customSkinIsSlim: configuration.customSkinIsSlim)
            accessToken = uuid
            session = uuid
        }
        let indexID = (metadata["assetIndex"] as? [String: Any])?["id"] as? String ?? metadata["assets"] as? String ?? "legacy"
        try MinecraftVersionMetadata.validateVersionID(indexID)
        let assetsDirectory = try MinecraftVersionMetadata.safeFile(relativePath: "assets", under: configuration.gameDirectory)
        var gameAssetsDirectory = assetsDirectory
        let indexFile = try MinecraftVersionMetadata.safeFile(relativePath: "indexes/\(indexID).json", under: assetsDirectory)
        if let data = try? Data(contentsOf: indexFile), let index = try? JSONSerialization.jsonObject(with: data) as? [String: Any], index["virtual"] as? Bool == true {
            gameAssetsDirectory = try MinecraftVersionMetadata.safeFile(relativePath: "virtual/\(indexID)", under: assetsDirectory)
        }
        let variables = [
            "auth_player_name": playerName,
            "version_name": configuration.versionID,
            "game_directory": (configuration.runtimeGameDirectory ?? configuration.gameDirectory).path,
            "assets_root": assetsDirectory.path,
            "game_assets": gameAssetsDirectory.path,
            "assets_index_name": indexID,
            "auth_uuid": uuid,
            "auth_access_token": accessToken,
            "access_token": accessToken,
            "auth_session": session,
            "user_type": "msa",
            "user_properties": "{}",
            "version_type": configuration.customInfo.isEmpty ? (metadata["type"] as? String ?? "release") : configuration.customInfo,
            "natives_directory": nativesDirectory.path,
            "launcher_name": "PCL-SwiftUI-Community",
            "launcher_version": "0.1.0",
            "classpath": classpath.map(\.path).joined(separator: ":"),
            "classpath_separator": ":",
            "library_directory": configuration.gameDirectory.appendingPathComponent("libraries").path,
            "primary_jar": configuration.gameDirectory.appendingPathComponent("versions/\(metadata["jar"] as? String ?? configuration.versionID)/\(metadata["jar"] as? String ?? configuration.versionID).jar").path,
            "resolution_width": String(configuration.width),
            "resolution_height": String(configuration.height),
            "auth_xuid": onlineSession?.xuid ?? "0",
            "clientid": ""
        ]
        let features = ["has_custom_resolution": true, "is_demo_user": false, "has_quick_plays_support": false]
        let modern = metadata["arguments"] as? [String: Any]
        var jvm: [String]
        if let arguments = modern?["jvm"] as? [Any] {
            jvm = try resolve(arguments, variables: variables, features: features)
        } else {
            jvm = ["-Djava.library.path=\(nativesDirectory.path)", "-cp", variables["classpath"]!]
        }
        // NeoForge excludes the client JAR from its module discovery. An inherited
        // profile uses its parent's JAR even when version_name is a custom name.
        let clientJarName = (metadata["jar"] as? String ?? configuration.versionID) + ".jar"
        jvm = jvm.map { argument in
            guard argument.hasPrefix("-DignoreList=") else { return argument }
            let entries = argument.dropFirst("-DignoreList=".count).split(separator: ",").map(String.init)
            return entries.contains(clientJarName) ? argument : argument + "," + clientJarName
        }
        if !jvm.contains("-XstartOnFirstThread") { jvm.insert("-XstartOnFirstThread", at: 0) }
        jvm.insert(contentsOf: ["-Xms256M", "-Xmx\(configuration.memoryMB)M", "-Dfile.encoding=UTF-8", "-Dlog4j2.formatMsgNoLookups=true"], at: 0)
        var extraJVM = try tokenize(configuration.extraJVMArguments)
        if configuration.garbageCollector != "global" {
            guard ["g1", "g1tuned", "zgc", "generational-zgc", "none"].contains(configuration.garbageCollector) else { throw LauncherError.invalidArguments("未知的内存管理方式") }
            let isCollector: (String) -> Bool = { $0.range(of: #"^-XX:[+-]?(Use\w+GC|ZGenerational|UseCompactObjectHeaders|G1\w+Percent|G1\w+Size|(Max|Min)(GCPauseMillis|HeapFreeRatio))"#, options: .regularExpression) != nil }
            jvm.removeAll(where: isCollector)
            if configuration.garbageCollector != "none" {
                extraJVM.removeAll(where: isCollector)
                let major = configuration.javaMajorVersion ?? MinecraftVersionMetadata.requiredJava(metadata)
                let useZGC = configuration.garbageCollector == "zgc" ? major >= 15 : configuration.garbageCollector == "generational-zgc" && major >= 21
                jvm.append(useZGC ? "-XX:+UseZGC" : "-XX:+UseG1GC")
                if useZGC && (21...22).contains(major) { jvm.append("-XX:+ZGenerational") }
                if !useZGC {
                    if !jvm.contains("-XX:+UnlockExperimentalVMOptions") && !extraJVM.contains("-XX:+UnlockExperimentalVMOptions") { jvm.insert("-XX:+UnlockExperimentalVMOptions", at: 0) }
                    jvm += ["-XX:G1NewSizePercent=20", "-XX:G1ReservePercent=20", "-XX:G1HeapRegionSize=32M", "-XX:MaxGCPauseMillis=50"]
                    if configuration.garbageCollector == "g1tuned" {
                        if major == 8 { jvm.append("-XX:+ParallelRefProcEnabled") }
                        if major >= 12 { jvm += ["-XX:MinHeapFreeRatio=25", "-XX:MaxHeapFreeRatio=40"] }
                    }
                }
            }
        }
        jvm += extraJVM
        if let compatibility = try LegacyOpenGLCompatibility.javaAgentArgument(
            metadata: metadata, javaMajorVersion: configuration.javaMajorVersion ?? MinecraftVersionMetadata.requiredJava(metadata),
            gameDirectory: configuration.gameDirectory), !jvm.contains(compatibility) {
            jvm.append(compatibility)
        }
        if let logging = metadata["logging"] as? [String: Any], let client = logging["client"] as? [String: Any],
           let file = client["file"] as? [String: Any], let id = file["id"] as? String, let argument = client["argument"] as? String {
            let logFile = try MinecraftVersionMetadata.safeFile(relativePath: id, under: assetsDirectory.appendingPathComponent("log_configs"))
            guard FileManager.default.fileExists(atPath: logFile.path) else { throw LauncherError.missingFile("assets/log_configs/\(id)") }
            jvm.append(argument.replacingOccurrences(of: "${path}", with: logFile.path))
        }
        guard let mainClass = metadata["mainClass"] as? String, !mainClass.isEmpty else { throw LauncherError.invalidVersion("缺少 mainClass") }
        var game: [String]
        if let arguments = modern?["game"] as? [Any] { game = try resolve(arguments, variables: variables, features: features) }
        else if let legacy = metadata["minecraftArguments"] as? String {
            // Split before substitution so paths with spaces remain a single Java argument.
            game = try resolve(tokenize(legacy), variables: variables, features: features)
        } else { throw LauncherError.unsupportedVersion("缺少 Minecraft 启动参数") }
        let extraGame = try tokenize(configuration.extraGameArguments)
        if extraGame.contains(where: { argument in
            let option = argument.split(separator: "=", maxSplits: 1).first?.lowercased() ?? ""
            return accountOptions.contains(option) || credentialPlaceholders.contains(where: argument.contains)
        }) {
            throw LauncherError.invalidArguments("自定义游戏参数不能覆盖账号信息或引用会话令牌。")
        }
        game += try resolve(extraGame, variables: variables, features: features)
        // ModLaunch.vb: LiteLoader/Forge must use OptiFine's cooperative
        // tweaker last, otherwise both tweakers supply --version twice.
        let libraries = (metadata["libraries"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let cooperativeLoader = libraries.contains { $0.hasPrefix("com.mumfrey:liteloader:") }
            || MinecraftVersionMetadata.modLoader(in: metadata)?.kind == .forge
        if cooperativeLoader && (game.contains("optifine.OptiFineTweaker") || game.contains("optifine.OptiFineForgeTweaker")) {
            var normalized: [String] = [], index = 0
            while index < game.count {
                if game[index] == "--tweakClass", index + 1 < game.count,
                   ["optifine.OptiFineTweaker", "optifine.OptiFineForgeTweaker"].contains(game[index + 1]) { index += 2 }
                else { normalized.append(game[index]); index += 1 }
            }
            game = normalized + ["--tweakClass", "optifine.OptiFineForgeTweaker"]
        }
        if !configuration.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let server = try MinecraftServerAddress(configuration.serverAddress)
            var supportsQuickPlay = false
            if let released = metadata["releaseTime"] as? String {
                let formatter = ISO8601DateFormatter()
                let date = formatter.date(from: released)
                formatter.formatOptions.insert(.withFractionalSeconds)
                if let date = date ?? formatter.date(from: released) { supportsQuickPlay = date > Date(timeIntervalSince1970: 1_680_566_400) }
            } else {
                let pieces = originalVersion.split(separator: ".").compactMap { Int($0) }
                supportsQuickPlay = pieces.count >= 2 && (pieces[0] > 1 || pieces[1] >= 20)
            }
            if supportsQuickPlay { game += ["--quickPlayMultiplayer", server.address] }
            else { game += ["--server", server.host, "--port", String(server.port)] }
        }
        guard !(jvm + game + [configuration.customInfo]).contains(where: { $0.contains("\0") }) else { throw LauncherError.invalidArguments("参数中不能包含空字符") }
        return jvm + [mainClass] + game
    }
}

extension LaunchConfiguration {
    /// The only valid nil result is an explicitly selected offline identity.
    func validatedSession() throws -> MinecraftGameSession? {
        switch loginMode {
        case .microsoft:
            guard let onlineSession else { throw MicrosoftAuthenticationError.reauthenticationRequired }
            try onlineSession.requireUnexpired()
            return onlineSession
        case .offline:
            guard onlineSession == nil else {
                throw LauncherError.invalidArguments("离线模式不能使用 Microsoft 登录会话。请重新选择登录方式。")
            }
            return nil
        }
    }
}

private extension MinecraftGameSession {
    func requireUnexpired() throws {
        guard expiresAt.timeIntervalSinceNow > 0 else {
            throw MicrosoftAuthenticationError.reauthenticationRequired
        }
    }

    func validatedProfileID() throws -> String {
        let dashlessID = UUID(uuidString: profileID)?.uuidString.replacingOccurrences(of: "-", with: "") ?? profileID
        guard playerName.range(of: #"\A[A-Za-z0-9_]{1,16}\z"#, options: .regularExpression) != nil,
              dashlessID.range(of: #"\A[0-9A-Fa-f]{32}\z"#, options: .regularExpression) != nil,
              !accessToken.isEmpty,
              accessToken.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw LauncherError.invalidArguments("正版会话无效，请重新登录 Microsoft 账户。")
        }
        return dashlessID.lowercased()
    }

    func redactingAccessToken(in message: String) -> String {
        guard !accessToken.isEmpty else { return message }
        return message.replacingOccurrences(of: accessToken, with: "[已隐藏]")
    }

    func redactingAccessToken(from error: Error) -> Error {
        let original = error as NSError
        let detail = redactingAccessToken(in: original.localizedDescription)
        guard detail != original.localizedDescription else { return error }
        return NSError(domain: original.domain, code: original.code, userInfo: [NSLocalizedDescriptionKey: detail])
    }
}

public final class MinecraftLauncher: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var preparing = false

    public init() {}

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return preparing || process?.isRunning == true
    }

    public static func makeLaunchPlan(configuration: LaunchConfiguration) throws -> LaunchPlan {
        let session = try configuration.validatedSession()
        do {
            let plan = try prepareLaunchPlan(configuration: configuration)
            try session?.requireUnexpired()
            return plan
        } catch {
            throw session?.redactingAccessToken(from: error) ?? error
        }
    }

    private static func prepareLaunchPlan(configuration: LaunchConfiguration) throws -> LaunchPlan {
        var configuration = configuration
        if let onlineSession = configuration.onlineSession {
            _ = try onlineSession.validatedProfileID()
        } else {
            // Reject an empty or quoted offline name before touching the filesystem.
            configuration.playerName = try OfflineLogin.validateName(configuration.playerName)
        }
        guard configuration.memoryMB >= 256, configuration.width >= 320, configuration.height >= 240 else { throw LauncherError.invalidArguments("内存或窗口大小超出允许范围") }
        guard !configuration.gameDirectory.path.contains(":") else { throw LauncherError.invalidArguments("游戏目录不能包含冒号（Java 类路径分隔符）。") }
        let metadata = try MinecraftVersionMetadata.resolve(versionID: configuration.versionID, gameDirectory: configuration.gameDirectory)
        if configuration.onlineSession == nil {
            let originalVersion = metadata["pclOriginalVersion"] as? String ?? metadata["id"] as? String ?? configuration.versionID
            configuration.playerName = try OfflineLogin.validateName(configuration.playerName, versionID: originalVersion)
        }
        let runtimeDirectory: URL
        if let requested = configuration.runtimeGameDirectory {
            let root = configuration.gameDirectory.standardizedFileURL
            if requested.standardizedFileURL == root { runtimeDirectory = root }
            else {
                let rootPath = root.path + "/"
                guard requested.standardizedFileURL.path.hasPrefix(rootPath) else { throw LauncherError.invalidArguments("独立游戏目录必须位于当前 Minecraft 文件夹内。") }
                runtimeDirectory = try MinecraftVersionMetadata.safeFile(relativePath: String(requested.standardizedFileURL.path.dropFirst(rootPath.count)), under: root)
            }
        } else { runtimeDirectory = configuration.gameDirectory }
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        configuration.runtimeGameDirectory = runtimeDirectory
        guard let java = JavaDiscovery.inspect(executable: configuration.javaExecutable) else { throw LauncherError.invalidJava("请选择可执行的 Java 8 或更新版本") }
        configuration.javaMajorVersion = java.majorVersion
        let required = MinecraftVersionMetadata.requiredJava(metadata)
        guard java.majorVersion >= required else { throw LauncherError.invalidJava("此版本需要 Java \(required)，当前选择的是 Java \(java.majorVersion)") }
        let libraries = metadata["libraries"] as? [[String: Any]] ?? []
        if MinecraftVersionMetadata.hasArchitectureSpecificNatives(libraries), java.architecture != InstallPlatform.architecture {
            throw LauncherError.invalidJava("此版本已按 \(InstallPlatform.architecture) 下载原生库，请选择相同架构的 Java；当前为 \(java.architecture)。")
        }
        let nativesPath = "versions/\(configuration.versionID)/natives-macos-\(java.architecture)"
        // This directory is rebuilt below. Even a link to another directory inside
        // the game root must not turn native cleanup into deletion of user files.
        var nativeComponent = configuration.gameDirectory
        for component in nativesPath.split(separator: "/") {
            nativeComponent.appendPathComponent(String(component))
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: nativeComponent.path)) != nil {
                throw LauncherError.invalidVersion("原生库生成目录不能使用符号链接")
            }
        }
        let natives = try MinecraftVersionMetadata.safeFile(relativePath: nativesPath, under: configuration.gameDirectory)
        try FileManager.default.createDirectory(at: natives, withIntermediateDirectories: true)
        var classpath: [URL] = []
        var nativeArchives: [URL] = []
        let libraryRoot = configuration.gameDirectory.appendingPathComponent("libraries")
        for library in libraries where InstallPlatform.libraryAllowed(library) {
            let downloads = library["downloads"] as? [String: Any]
            if downloads == nil || downloads?["artifact"] != nil, let path = MinecraftVersionMetadata.libraryPath(library) {
                let file = try MinecraftVersionMetadata.safeFile(relativePath: path, under: libraryRoot)
                guard FileManager.default.fileExists(atPath: file.path) else { throw LauncherError.missingFile(path) }
                classpath.append(file)
                let classifier = (library["name"] as? String)?.split(separator: ":").dropFirst(3).first
                if classifier?.hasPrefix("natives-") == true { nativeArchives.append(file) }
            }
            if let classifier = InstallPlatform.nativeClassifier(for: library),
               let classifiers = downloads?["classifiers"] as? [String: Any], let artifact = classifiers[classifier] as? [String: Any], let path = artifact["path"] as? String {
                let file = try MinecraftVersionMetadata.safeFile(relativePath: path, under: libraryRoot)
                guard FileManager.default.fileExists(atPath: file.path) else { throw LauncherError.missingFile(path) }
                nativeArchives.append(file)
            }
        }
        // Rebuild only this generated directory; never allow stale dylibs to shadow a new version.
        for item in try FileManager.default.contentsOfDirectory(at: natives, includingPropertiesForKeys: nil) {
            if ["dylib", "jnilib", "so"].contains(item.pathExtension) { try FileManager.default.removeItem(at: item) }
        }
        for archive in nativeArchives { try extractNatives(from: archive, into: natives) }
        for native in try FileManager.default.contentsOfDirectory(at: natives, includingPropertiesForKeys: nil) where ["dylib", "jnilib"].contains(native.pathExtension) {
            let architectures = try NativeLibraryArchitecture.architectures(in: native)
            guard architectures.contains(java.architecture) else {
                throw LauncherError.invalidJava("原生库 \(native.lastPathComponent) 与 \(java.architecture) Java 不兼容。旧版 Minecraft 的 Intel 原生库需要 Intel Java 和 Rosetta；新版请使用与本机一致的 Java。")
            }
        }
        let jarID = metadata["jar"] as? String ?? configuration.versionID
        try MinecraftVersionMetadata.validateVersionID(jarID)
        let jar = try MinecraftVersionMetadata.safeFile(relativePath: "versions/\(jarID)/\(jarID).jar", under: configuration.gameDirectory)
        guard FileManager.default.fileExists(atPath: jar.path) else { throw LauncherError.missingFile(jar.lastPathComponent) }
        classpath.append(jar)
        let arguments = try MinecraftArguments.build(metadata: metadata, configuration: configuration, classpath: classpath, nativesDirectory: natives)
        // A broken skin pack must not stop the game from starting, so failures become warnings.
        var warnings: [String] = []
        do { try OfflineSkinResourcePack.synchronize(configuration: configuration, metadata: metadata, runtimeDirectory: runtimeDirectory) }
        catch { warnings.append("自定义离线皮肤未生效：\(error.localizedDescription)") }
        return LaunchPlan(executable: configuration.javaExecutable, arguments: arguments, workingDirectory: runtimeDirectory, warnings: warnings)
    }

    private static func extractNatives(from archive: URL, into destination: URL) throws {
        let listing = try NativeProcess.capture(URL(fileURLWithPath: "/usr/bin/unzip"), ["-Z1", archive.path], timeout: 20)
        guard listing.status == 0 else { throw LauncherError.extractionFailed(archive.lastPathComponent) }
        for entry in listing.text.split(separator: "\n").map(String.init) {
            let name = (entry as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            guard ["dylib", "jnilib", "so"].contains(ext), !entry.hasPrefix("META-INF/"), !name.isEmpty else { continue }
            // Read each member as bytes and flatten its name: archive paths and symlinks cannot escape.
            let extracted = try NativeProcess.capture(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", archive.path, entry], timeout: 20)
            guard extracted.status == 0 else { throw LauncherError.extractionFailed(name) }
            let target = destination.appendingPathComponent(name)
            try extracted.output.write(to: target, options: .atomic)
        }
    }

    public static func openedLANPort(in output: String) -> UInt16? {
        let message = "Started serving on "
        guard let delimiter = output.range(of: "]: "),
              output[..<delimiter.lowerBound].hasSuffix("/INFO") else { return nil }
        let body = output[delimiter.upperBound...]
        guard body.hasPrefix(message),
              let port = UInt16(body.dropFirst(message.count).trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 1024 else { return nil }
        return port
    }

    public func launch(configuration: LaunchConfiguration, onOutput: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.lock()
        if preparing || process?.isRunning == true { lock.unlock(); throw LauncherError.alreadyRunning }
        preparing = true
        lock.unlock()
        defer { lock.lock(); preparing = false; lock.unlock() }
        let session = try configuration.validatedSession()
        let safeOutput: @Sendable (String) -> Void = { line in
            onOutput(session?.redactingAccessToken(in: line) ?? line)
        }
        safeOutput("正在检查版本、Java 与原生库……")
        let plan = try Self.makeLaunchPlan(configuration: configuration)
        plan.warnings.forEach(safeOutput)
        let child = Process()
        let output = Pipe()
        child.executableURL = plan.executable
        child.arguments = plan.arguments
        child.currentDirectoryURL = plan.workingDirectory
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = output
        let buffer = GameOutputBuffer(callback: safeOutput)
        output.fileHandleForReading.readabilityHandler = { buffer.read(from: $0) }
        child.terminationHandler = { [weak self] process in
            output.fileHandleForReading.readabilityHandler = nil
            buffer.read(from: output.fileHandleForReading, final: true)
            if let self {
                self.lock.lock()
                if self.process === process { self.process = nil }
                self.lock.unlock()
            }
            onExit(process.terminationStatus)
        }
        lock.lock(); process = child; lock.unlock()
        do {
            try session?.requireUnexpired()
            try child.run()
        }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            lock.lock(); process = nil; lock.unlock()
            throw session?.redactingAccessToken(from: error) ?? error
        }
        safeOutput("已启动 Minecraft \(configuration.versionID)（PID \(child.processIdentifier)）。")
    }

    public func stop() {
        lock.lock(); let running = process; lock.unlock()
        if running?.isRunning == true { running?.terminate() }
    }
}

private final class GameOutputBuffer: @unchecked Sendable {
    private var pending = Data()
    private var discardingLine = false
    private var finished = false
    private let lock = NSLock()
    private let callback: @Sendable (String) -> Void

    init(callback: @escaping @Sendable (String) -> Void) {
        self.callback = callback
    }

    func read(from handle: FileHandle, final: Bool = false) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        // Read and buffer under the same lock so termination cannot overtake a
        // readability callback holding a partial access token.
        pending.append(final ? handle.readDataToEndOfFile() : handle.availableData)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 10) {
            if !discardingLine { lines.append(String(decoding: pending[..<newline], as: UTF8.self)) }
            pending.removeSubrange(...newline)
            discardingLine = false
        }
        if discardingLine {
            pending.removeAll(keepingCapacity: true)
        } else if !final, pending.count > 64 * 1024 {
            // A partial line can end inside the access token. Wait for a line break
            // before delivering any further output from an authenticated process.
            discardingLine = true
            lines.append("[已省略超长游戏日志]")
            pending.removeAll(keepingCapacity: true)
        }
        if final {
            if !pending.isEmpty { lines.append(String(decoding: pending, as: UTF8.self)) }
            pending.removeAll()
            finished = true
        }
        lock.unlock()
        lines.forEach(callback)
    }
}
