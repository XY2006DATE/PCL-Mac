import AppKit
import Combine
import PCLCore
import UniformTypeIdentifiers

@MainActor final class VersionModState: ObservableObject {
    enum Filter: String, CaseIterable { case all = "全部", enabled = "启用", disabled = "禁用", updates = "可更新" }
    @Published var entries: [LocalModFile] = []
    @Published var search = ""
    @Published var filter = Filter.all
    @Published var selected = Set<String>()
    @Published var loading = false
    @Published var mutating = false
    @Published var error: String?
    @Published fileprivate(set) var updateReport: ModUpdateReport?
    @Published fileprivate(set) var updates: [String: ModUpdate] = [:]
    @Published fileprivate(set) var installedCount = 0
    @Published fileprivate(set) var updateFraction = 0.0
    @Published fileprivate(set) var updateFile = ""
    @Published fileprivate(set) var cancelling = false
    @Published fileprivate(set) var hasBackups = false
    @Published fileprivate var updateTask: Task<Void, Error>?
    fileprivate var updatePhase = UUID()
    fileprivate let updater: ModUpdater
    init(updater: ModUpdater = ModUpdater()) { self.updater = updater }
    var isUpdating: Bool { updateTask != nil }
    var request = UUID()
    var folder: URL?
    var targetKey = ""
    var visible: [LocalModFile] {
        entries.filter { file in
            (filter == .all || (filter == .updates ? updates[file.id] != nil : file.enabled == (filter == .enabled))) &&
            (search.isEmpty || [file.name, file.filename, file.version, file.modID, file.summary].contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }
    var selectedEntries: [LocalModFile] { entries.filter { selected.contains($0.id) } }

    fileprivate func clearUpdates() {
        if filter == .updates { filter = .all }
        updateReport = nil
        updates = [:]
        installedCount = 0
    }

    /// Discard late callbacks from the previous file or a cancelled request.
    fileprivate func progress(for file: String = "") -> @Sendable (Double) -> Void {
        let phase = UUID()
        updatePhase = phase
        updateFile = file
        updateFraction = 0
        return { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.updatePhase == phase, self.isUpdating, !self.cancelling,
                      fraction == 1 || fraction - self.updateFraction >= 0.01 else { return }
                self.updateFraction = min(1, fraction)
            }
        }
    }
}

@MainActor extension LauncherStore {
    var versionModTargetKey: String {
        guard let version = versionSettingsTarget else { return "" }
        return [gameDirectory.path, version.id, String(profileSettings(for: version).isolateGameDirectory),
                version.modLoader?.id ?? ""].joined(separator: "\u{0}")
    }

    func refreshVersionMods(clearSearch: Bool = false, keepingUpdates: Bool = false) {
        let state = versionModState
        guard !isBusy else { return }
        guard !state.loading || state.targetKey != versionModTargetKey || clearSearch else { return }
        if !keepingUpdates || state.targetKey != versionModTargetKey { state.clearUpdates() }
        guard let version = versionSettingsTarget else { state.entries = []; state.folder = nil; return }
        do {
            let folder = try LocalModManager.directory(gameDirectory: gameDirectory, version: version, isolate: profileSettings(for: version).isolateGameDirectory)
            let request = UUID(); state.request = request
            if state.targetKey != versionModTargetKey || clearSearch {
                state.search = ""; state.filter = .all; state.selected = []
            }
            state.targetKey = versionModTargetKey; state.folder = folder; state.loading = true; state.error = nil
            state.hasBackups = modBackupDirectory(for: folder) != nil
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try LocalModManager.scan(directory: folder) } }.value
                guard state.request == request else { return }
                state.loading = false
                guard state.targetKey == versionModTargetKey else { return }
                switch result {
                case .success(let entries):
                    state.entries = entries; state.selected.formIntersection(Set(entries.map(\.id)))
                    let ids = Set(entries.map(\.id))
                    state.updates = state.updates.filter { ids.contains($0.key) }
                    if state.updates.isEmpty, state.filter == .updates { state.filter = .all }
                case .failure(let error): state.entries = []; state.error = error.localizedDescription
                }
            }
        } catch {
            state.request = UUID()
            state.entries = []; state.folder = nil; state.hasBackups = false
            state.loading = false; state.error = error.localizedDescription
        }
    }

    func toggleVersionModSelection(_ file: LocalModFile) {
        if versionModState.selected.contains(file.id) { versionModState.selected.remove(file.id) }
        else { versionModState.selected.insert(file.id) }
    }

    func selectAllVersionMods() {
        let ids = Set(versionModState.visible.map(\.id))
        if ids.isSubset(of: versionModState.selected) { versionModState.selected.subtract(ids) }
        else { versionModState.selected.formUnion(ids) }
    }

    func setVersionModsEnabled(_ enabled: Bool, files: [LocalModFile]? = nil) {
        let state = versionModState
        guard !isBusy, !isGameRunning, let folder = state.folder else { return }
        let entries = files ?? state.selectedEntries
        guard !entries.isEmpty else { return }
        let targetKey = versionModTargetKey
        state.mutating = true; state.error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try LocalModManager.setEnabled(enabled, files: entries, directory: folder) } }.value
            state.mutating = false
            guard state.targetKey == targetKey, versionModTargetKey == targetKey else { return }
            state.selected = []; refreshVersionMods()
            if case .failure(let error) = result { state.error = error.localizedDescription }
            else { statusMessage = enabled ? "Mod 已启用" : "Mod 已禁用" }
        }
    }

    func importVersionMods() {
        guard !isBusy, !isGameRunning, let version = versionSettingsTarget else { return }
        do {
            let folder = try LocalModManager.directory(gameDirectory: gameDirectory, version: version, isolate: profileSettings(for: version).isolateGameDirectory)
            let targetKey = versionModTargetKey
            let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
            panel.allowedContentTypes = [UTType("com.sun.java-archive") ?? UTType(filenameExtension: "jar") ?? .data]; panel.message = "选择要安装的 Mod 文件"; panel.prompt = "安装"
            guard panel.runModal() == .OK, !isBusy, !isGameRunning, versionModTargetKey == targetKey else { return }
            let sources = panel.urls; let state = versionModState; state.mutating = true; state.error = nil
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try LocalModManager.importFiles(sources, directory: folder) } }.value
                state.mutating = false
                guard state.targetKey == targetKey, versionModTargetKey == targetKey else { return }
                refreshVersionMods()
                switch result {
                case .success(let count): statusMessage = "已安装 \(count) 个 Mod"
                case .failure(let error): state.error = error.localizedDescription
                }
            }
        } catch { versionModState.error = error.localizedDescription }
    }

    func deleteVersionMods(_ files: [LocalModFile]? = nil) {
        let state = versionModState
        guard !isBusy, !isGameRunning, let folder = state.folder else { return }
        let entries = files ?? state.selectedEntries
        guard !entries.isEmpty else { return }
        let targetKey = versionModTargetKey
        do {
            _ = try LocalModManager.validatedURLs(entries, directory: folder)
            let alert = NSAlert(); alert.messageText = "Mod 删除确认"
            alert.informativeText = "你确定要删除这 \(entries.count) 个 Mod 吗？\n" + entries.map { "· " + $0.filename }.joined(separator: "\n")
            alert.addButton(withTitle: "删除"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn, !isBusy, !isGameRunning, versionModTargetKey == targetKey else { return }
            let urls = try LocalModManager.validatedURLs(entries, directory: folder)
            state.mutating = true
            NSWorkspace.shared.recycle(urls) { _, error in
                Task { @MainActor in
                    state.mutating = false
                    guard state.targetKey == targetKey, self.versionModTargetKey == targetKey else { return }
                    if let error { self.report(error) }
                    else { self.statusMessage = "已删除 \(entries.count) 个 Mod" }
                    state.selected = []; self.refreshVersionMods()
                }
            }
        } catch { state.error = error.localizedDescription }
    }

    func revealVersionModFolder() {
        guard let version = versionSettingsTarget else { return }
        do {
            let folder = try LocalModManager.directory(gameDirectory: gameDirectory, version: version, isolate: profileSettings(for: version).isolateGameDirectory, create: true)
            NSWorkspace.shared.open(folder)
        } catch { versionModState.error = error.localizedDescription }
    }

    func showVersionModDetails(_ file: LocalModFile) {
        let alert = NSAlert(); alert.messageText = file.name
        alert.informativeText = [file.version.isEmpty ? nil : "版本：\(file.version)", file.modID.isEmpty ? nil : "Mod ID：\(file.modID)",
            file.summary.isEmpty ? nil : file.summary, "文件：\(file.filename)", file.enabled ? "状态：已启用" : "状态：已禁用", file.error].compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: "确定"); alert.runModal()
    }

    func downloadVersionMods() {
        openCommunity(.mod)
        if let version = versionSettingsTarget {
            communityState.minecraftVersion = remoteVersionID(for: version)
            communityState.loader = version.modLoader?.kind.rawValue ?? ""
            communityState.targetVersionID = version.id
            searchCommunity(reset: true)
        }
    }
}

@MainActor extension LauncherStore {
    private func modBackupDirectory(for mods: URL) -> URL? {
        guard let backup = try? MinecraftVersionMetadata.safeFile(relativePath: "PCL/mod-backups", under: mods.deletingLastPathComponent()),
              (try? backup.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
        return backup
    }

    func revealVersionModBackups() {
        guard let folder = versionModState.folder, versionModState.targetKey == versionModTargetKey,
              let backup = modBackupDirectory(for: folder) else { return }
        NSWorkspace.shared.open(backup)
    }

    func checkVersionModUpdates() { runManualModUpdate(installing: nil) }

    func installVersionModUpdates(only file: LocalModFile? = nil) {
        let state = versionModState
        guard let folder = state.folder else { return }
        let folderPath = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let updates = (file.map { [$0] } ?? state.entries).compactMap { entry -> ModUpdate? in
            guard let update = state.updates[entry.id], update.file.url == entry.url,
                  entry.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == folderPath else { return nil }
            return update
        }
        guard !updates.isEmpty else { return }
        runManualModUpdate(installing: updates)
    }

    private func runManualModUpdate(installing updates: [ModUpdate]?) {
        let state = versionModState
        guard !isBusy, !isGameRunning, !scanning, !state.loading, !showLaunchConsent,
              let version = versionSettingsTarget, let loader = version.modLoader,
              state.targetKey == versionModTargetKey, let folder = state.folder else { return }
        let target = state.targetKey
        let isolated = profileSettings(for: version).isolateGameDirectory
        if !isolated && updates != nil {
            let alert = NSAlert()
            alert.messageText = text("更新共享文件夹中的 Mod？")
            alert.informativeText = text("使用此文件夹的其他实例也会受到影响。旧文件会备份到 PCL/mod-backups。")
            alert.addButton(withTitle: text("继续更新"))
            alert.addButton(withTitle: text("取消"))
            guard alert.runModal() == .alertFirstButtonReturn, !isBusy, !isGameRunning,
                  !state.loading, !scanning, !showLaunchConsent, target == versionModTargetKey else { return }
        }
        do {
            let current = try LocalModManager.directory(gameDirectory: gameDirectory, version: version, isolate: isolated)
            guard current == folder else { throw LocalModError.unsafePath(folder.path) }
        } catch { state.error = error.localizedDescription; return }

        let task = beginModUpdate(folder: folder, loader: loader, installing: updates, automatic: false)
        Task {
            let result = await task.result
            finishModUpdate()
            guard state.targetKey == target, versionModTargetKey == target else { return }
            if updates != nil { refreshVersionMods(keepingUpdates: true) }
            if case .failure(let error) = result {
                if error is CancellationError {
                    statusMessage = text("已取消 Mod 更新任务")
                    state.error = statusMessage
                } else {
                    state.error = error.localizedDescription
                    statusMessage = text("操作失败")
                    appendLog(error.localizedDescription)
                }
            }
        }
    }

    /// Called after sign-in, while isLaunching owns the launcher's operation lock.
    func updateModsBeforeLaunch(for version: InstalledVersion) async throws {
        let profile = profileSettings(for: version)
        guard profile.automaticallyUpdateMods, profile.isolateGameDirectory, let loader = version.modLoader else { return }
        guard isLaunching, !isGameRunning, !versionModState.mutating, !versionExportState.isExporting,
              installingID == nil, !preparingInstall else { throw CancellationError() }
        let folder = try LocalModManager.directory(gameDirectory: gameDirectory, version: version, isolate: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let task = beginModUpdate(folder: folder, loader: loader, installing: nil, automatic: true)
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: { task.cancel() }
        finishModUpdate()
        try Task.checkCancellation()
        guard case .failure(let error) = result else { return }
        if case LocalModError.rollback = error { throw error }
        let alert = NSAlert()
        alert.messageText = text(error is CancellationError ? "已取消 Mod 更新任务" : "Mod 自动更新未完成")
        let detail = error is CancellationError ? "" : error.localizedDescription + "\n\n"
        alert.informativeText = detail + String(format: text("已更新 %lld 个 Mod。要使用当前文件继续启动游戏吗？"), versionModState.installedCount)
        appendLog(alert.messageText + " " + alert.informativeText)
        alert.addButton(withTitle: text("取消启动"))
        alert.addButton(withTitle: text("继续启动"))
        guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
    }

    func cancelVersionModUpdates() {
        guard let task = versionModState.updateTask else { return }
        versionModState.cancelling = true
        task.cancel()
    }

    private func finishModUpdate() {
        let state = versionModState
        state.updateTask = nil
        state.mutating = false
        state.cancelling = false
        state.updateFile = ""
        state.updateFraction = 0
    }

    private func beginModUpdate(folder: URL, loader: ModLoaderVersion, installing requested: [ModUpdate]?,
                                automatic: Bool) -> Task<Void, Error> {
        let state = versionModState
        state.mutating = true
        state.error = nil
        if requested == nil { state.clearUpdates() }
        let task = Task { [self] in
            let updater = state.updater
            let candidates: [ModUpdate]
            if let requested {
                candidates = requested
            } else {
                statusMessage = text("正在检查 Mod 更新")
                let report = try await updater.check(directory: folder, minecraftVersion: loader.minecraftVersion,
                                                     loader: loader.kind, progress: state.progress())
                try Task.checkCancellation()
                statusMessage = String(format: text("找到 %lld 个可更新的 Mod"), report.updates.count)
                appendLog("\(loader.minecraftVersion) · \(loader.kind.displayName) · \(statusMessage)")
                guard automatic else {
                    state.updateReport = report
                    state.updates = Dictionary(report.updates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    return
                }
                candidates = report.updates
            }
            var failures = [String]()
            for (index, update) in candidates.enumerated() {
                try Task.checkCancellation()
                let label = "\(index + 1)/\(candidates.count)  \(update.file.name) → \(update.latestVersion)"
                statusMessage = text("正在更新 Mod") + " · " + label
                do {
                    _ = try await updater.install(update, progress: state.progress(for: label))
                    state.installedCount += 1
                    state.updates[update.id] = nil
                    appendLog("\(update.file.filename) → \(update.newFilename)")
                } catch {
                    if case LocalModError.rollback = error { throw error }
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    let message = update.file.filename + " · " + error.localizedDescription
                    appendLog(message)
                    failures.append(message)
                }
            }
            try Task.checkCancellation()
            if let first = failures.first {
                let message = String(format: text("%lld 个 Mod 更新失败，详情见启动日志。"), failures.count) + "\n" + first
                throw NSError(domain: "PCL.ModUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            statusMessage = String(format: text("已更新 %lld 个 Mod"), state.installedCount)
        }
        state.updateTask = task
        return task
    }
}
