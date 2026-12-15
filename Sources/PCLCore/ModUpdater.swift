import CryptoKit
import Darwin
import Foundation

struct ModCatalogEntry: Sendable {
    let version: CommunityVersion
    let file: CommunityResourceFile
    let conflicts: [CommunityDependency]

    func supports(_ minecraft: String, _ loader: ModLoaderKind) -> Bool {
        version.gameVersions.contains(minecraft) && version.loaders.contains(loader.rawValue.lowercased())
    }
}

public struct ModUpdateReport: Sendable {
    public let updates: [ModUpdate]
    public let scannedCount: Int
    public let matchedCount: Int
    public let dependencyBlockedCount: Int
}

/// Only issued for a known, unambiguous local file and a compatible stable release.
public struct ModUpdate: Identifiable, Sendable {
    public let file: LocalModFile
    public var id: String { file.id }
    public var currentVersion: String { current.version.versionNumber }
    public var latestVersion: String { latest.version.versionNumber }
    public var projectID: String { latest.version.projectID }
    public var byteCount: Int64 { latest.file.size }
    public var newFilename: String { latest.file.filename + (file.enabled ? "" : ".disabled") }
    fileprivate let current: ModCatalogEntry
    fileprivate let latest: ModCatalogEntry
    fileprivate let folder: URL
}

/// Checks the exact installed bytes with Modrinth's batch APIs, then commits
/// each chosen update individually. Checking alone never writes to the instance.
public actor ModUpdater {
    private let client: CommunityResourceClient
    private let downloads: URLSession
    private var installing = false

    public init(session: URLSession = .shared) {
        client = CommunityResourceClient(session: session)
        downloads = CommunityResourceClient.publicSession(copying: session, host: "cdn.modrinth.com")
    }

    deinit { downloads.finishTasksAndInvalidate() }

    public func check(directory: URL, minecraftVersion: String, loader: ModLoaderKind,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ModUpdateReport {
        try Task.checkCancellation()
        try MinecraftInstaller.validateComponent(minecraftVersion)
        let files = try LocalModManager.scan(directory: directory)
        let folder = try MinecraftVersionMetadata.safeFile(relativePath: ".pcl-probe", under: directory).deletingLastPathComponent()
        var local: [(file: LocalModFile, hash: String)] = []
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let name = file.filename.lowercased()
            if file.error == nil, !file.modID.isEmpty, name.hasSuffix(".jar") || name.hasSuffix(".jar.disabled") {
                local.append((file, try Self.hash(file)))
            }
            progress(0.45 * Double(index + 1) / Double(files.count))
        }

        let hashes = Set(local.map(\.hash)).sorted()
        var installed: [String: ModCatalogEntry] = [:], available: [String: ModCatalogEntry] = [:]
        for start in stride(from: 0, to: hashes.count, by: 100) {
            let end = min(start + 100, hashes.count)
            let batch = Array(hashes[start..<end])
            let matches = try await client.modVersions(hashes: batch)
            installed.merge(matches) { _, new in new }
            let relevant = matches.filter { $0.value.supports(minecraftVersion, loader) }.keys.sorted()
            if !relevant.isEmpty {
                let results = try await client.modVersions(hashes: relevant, target: (minecraftVersion, loader))
                available.merge(results) { _, new in new }
            }
            progress(0.45 + 0.5 * Double(end) / Double(hashes.count))
        }
        try Task.checkCancellation()
        let known = local.compactMap { item -> (file: LocalModFile, entry: ModCatalogEntry)? in
            guard let current = installed[item.hash], current.file.size == item.file.byteCount,
                  current.supports(minecraftVersion, loader) else { return nil }
            return (item.file, current)
        }
        let projects = Dictionary(grouping: known, by: { $0.entry.version.projectID })
        let modIDs = Dictionary(grouping: files, by: \.modID)
        let active = known.filter(\.file.enabled).map(\.entry)
        var updates: [ModUpdate] = [], blocked = 0
        for (file, current) in known {
            try Task.checkCancellation()
            guard let hash = current.file.sha512, let latest = available[hash],
                  projects[current.version.projectID]?.count == 1, modIDs[file.modID]?.count == 1,
                  latest.supports(minecraftVersion, loader), Self.isUpgrade(from: current, to: latest) else { continue }
            guard Self.dependenciesAllowUpdate(current: current, latest: latest, active: active) else {
                blocked += 1
                continue
            }
            updates.append(ModUpdate(file: file, current: current, latest: latest, folder: folder))
        }
        // Each update must work on its own and with the other possible choices.
        // A newly introduced pin to B's current version must keep B in place,
        // even when its own update would have been safe in the original set.
        let possible = active + updates.filter(\.file.enabled).map(\.latest)
        let safe = updates.filter {
            Self.dependenciesAllowUpdate(current: $0.current, latest: $0.latest, active: possible)
        }
        blocked += updates.count - safe.count
        try Task.checkCancellation()
        progress(1)
        return ModUpdateReport(updates: safe, scannedCount: files.count, matchedCount: known.count,
                               dependencyBlockedCount: blocked)
    }

    private static func hash(_ file: LocalModFile) throws -> String {
        let fd = open(file.url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw LocalModError.unsafePath(file.filename) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_nlink == 1, status.st_size == file.byteCount else { throw LocalModError.invalidFile(file.filename) }
        var hash = SHA512()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isUpgrade(from current: ModCatalogEntry, to latest: ModCatalogEntry) -> Bool {
        let old = current.version, new = latest.version
        guard old.projectID == new.projectID, old.id != new.id, current.file.sha512 != latest.file.sha512,
              let before = old.published, let after = new.published, before < after,
              !old.versionNumber.isEmpty, !new.versionNumber.isEmpty,
              old.versionNumber != new.versionNumber else { return false }
        // Modrinth allows arbitrary version labels. For numeric release lines
        // also reject late uploads of an older maintenance release.
        func number(_ label: String) -> String? {
            guard let range = label.range(of: #"^[vV]?[0-9]+(?:\.[0-9]+)*"#, options: .regularExpression) else { return nil }
            return String(label[range].drop(while: { !$0.isNumber }))
        }
        if let a = number(old.versionNumber), let b = number(new.versionNumber), b.compare(a, options: .numeric) == .orderedAscending { return false }
        // Some projects put the Minecraft version or loader first, as in
        // "mc1.20.1-0.5.3". Compare all components when the format is unchanged.
        let oldLabel = old.versionNumber.lowercased(), newLabel = new.versionNumber.lowercased()
        if oldLabel.filter({ !$0.isNumber }) == newLabel.filter({ !$0.isNumber }),
           newLabel.compare(oldLabel, options: .numeric) == .orderedAscending { return false }
        return true
    }

    private static func dependenciesAllowUpdate(current: ModCatalogEntry, latest: ModCatalogEntry, active: [ModCatalogEntry]) -> Bool {
        func matches(_ dependency: CommunityDependency, _ version: CommunityVersion) -> Bool {
            (dependency.projectID != nil || dependency.versionID != nil)
                && (dependency.projectID == nil || dependency.projectID == version.projectID)
                && (dependency.versionID == nil || dependency.versionID == version.id)
        }
        for requirement in latest.version.dependencies where requirement.required {
            guard active.contains(where: { matches(requirement, $0.version) }) else { return false }
        }
        for other in active where other.version.projectID != current.version.projectID {
            if latest.conflicts.contains(where: { matches($0, other.version) })
                || other.conflicts.contains(where: { matches($0, latest.version) })
                || other.version.dependencies.contains(where: { $0.required && $0.versionID == current.version.id }) {
                return false
            }
        }
        return true
    }

    /// The original remains in place throughout download and verification.
    /// Once the commit starts it either completes or restores the old file.
    @discardableResult public func install(_ update: ModUpdate,
        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard !installing else { throw CommunityInstallError.alreadyInstalling }
        installing = true
        defer { installing = false }
        try Task.checkCancellation()
        try Self.preflight(update)
        let fm = FileManager.default
        let root = update.folder.deletingLastPathComponent()
        let staging = try CommunityResourceInstaller.descendant(".pcl-mod-update-\(UUID().uuidString)", under: root)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("incoming.jar")
        let artifact = update.latest.file
        progress(0)
        try await CommunityResourceInstaller.fetch(artifact, to: staged, session: downloads) { bytes, _ in
            progress(min(0.9, max(0, Double(bytes) / Double(artifact.size)) * 0.9))
        }
        try Task.checkCancellation()
        guard try CommunityResourceInstaller.fileMatches(at: staged, file: artifact),
              let parsed = try LocalModManager.scan(directory: staging).first,
              parsed.error == nil, parsed.modID == update.file.modID else { throw LocalModError.invalidFile(artifact.filename) }
        progress(0.95)
        try Self.preflight(update)
        try Task.checkCancellation()
        let destination = try Self.commit(update, staged: staged)
        progress(1)
        return destination
    }

    private static func preflight(_ update: ModUpdate) throws {
        let original = update.file
        let sources = try LocalModManager.validatedURLs([original], directory: update.folder)
        guard sources.first?.deletingLastPathComponent().path == update.folder.path,
              try CommunityResourceInstaller.fileMatches(at: original.url, file: update.current.file) else {
            throw LocalModError.invalidFile("\(original.filename) 已改变，请重新检查更新")
        }
        let target = update.latest.file.filename
        let existing = try FileManager.default.contentsOfDirectory(atPath: update.folder.path)
        for name in existing where name != original.filename {
            let enabled = name.lowercased().hasSuffix(".disabled") ? String(name.dropLast(9)) : name
            if enabled.caseInsensitiveCompare(target) == .orderedSame { throw LocalModError.collision(name) }
        }
    }

    private static func commit(_ update: ModUpdate, staged: URL) throws -> URL {
        let fm = FileManager.default
        let root = update.folder.deletingLastPathComponent()
        let destination = try CommunityResourceInstaller.descendant(update.newFilename, under: update.folder)
        let indexURL = try CommunityResourceInstaller.descendant("PCL/community-resources.json", under: root)
        let indexKey = "mods:modrinth:" + update.projectID
        var index = try CommunityResourceInstaller.readIndex(indexURL)
        var indexBytes: Data?
        if let previous = index[indexKey] {
            let old = try CommunityResourceInstaller.descendant(previous.relativePath, under: root)
            if old.path == update.file.url.path || !fm.fileExists(atPath: old.path) {
                index[indexKey] = .init(versionID: update.latest.version.id, relativePath: "mods/" + update.newFilename)
                indexBytes = try JSONEncoder().encode(index)
            }
        }
        let backup = try CommunityResourceInstaller.descendant("PCL/mod-backups/\(UUID().uuidString)", under: root)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        let saved = backup.appendingPathComponent(update.file.filename)
        try Task.checkCancellation()
        try fm.moveItem(at: update.file.url, to: saved)
        var published = false
        do {
            guard try CommunityResourceInstaller.fileMatches(at: saved, file: update.current.file) else {
                throw LocalModError.invalidFile(update.file.filename)
            }
            try Task.checkCancellation()
            try fm.moveItem(at: staged, to: destination)
            published = true
            guard try CommunityResourceInstaller.fileMatches(at: destination, file: update.latest.file) else {
                throw LocalModError.invalidFile(update.newFilename)
            }
            try Task.checkCancellation()
            if let indexBytes { try indexBytes.write(to: indexURL, options: .atomic) }
            return destination
        } catch {
            do {
                if published { try fm.moveItem(at: destination, to: staged) }
                try fm.moveItem(at: saved, to: update.file.url)
                try? fm.removeItem(at: backup)
            } catch {
                throw LocalModError.rollback(saved.path)
            }
            throw error
        }
    }
}
