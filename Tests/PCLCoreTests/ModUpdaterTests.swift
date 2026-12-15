import CryptoKit
import Foundation
import XCTest
@testable import PCLCore

final class ModUpdaterTests: XCTestCase {
    func testIdentifiesRenamedJarByHashAndUpdatesDisabledFileWithBackupAndIndex() async throws {
        let fixture = try makeFixture(disabled: true)
        let index = fixture.root.appendingPathComponent("PCL/community-resources.json")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["mods:modrinth:sample": [
            "versionID": "v1", "relativePath": "mods/" + fixture.local.lastPathComponent
        ]]).write(to: index)
        let service = fixture.makeUpdater()
        let report = try await service.check(directory: fixture.mods, minecraftVersion: "1.20.1", loader: .fabric)
        XCTAssertEqual(report.scannedCount, 1)
        XCTAssertEqual(report.matchedCount, 1)
        let update = try XCTUnwrap(report.updates.first)
        XCTAssertEqual(update.currentVersion, "1.0")
        XCTAssertEqual(update.latestVersion, "2.0")
        XCTAssertEqual(update.projectID, "sample")
        XCTAssertEqual(update.newFilename, "sample-2.0.jar.disabled")
        XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
        let installed = try await service.install(update)
        XCTAssertEqual(installed.lastPathComponent, update.newFilename)
        XCTAssertEqual(try Data(contentsOf: installed), fixture.new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.local.path))
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.root.appendingPathComponent("PCL/mod-backups"),
                                                                   includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(backups.first).appendingPathComponent(fixture.local.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: backup), fixture.old)
        let entries = try CommunityResourceInstaller.readIndex(index)
        XCTAssertEqual(entries["mods:modrinth:sample"]?.versionID, "v2")
        XCTAssertEqual(entries["mods:modrinth:sample"]?.relativePath, "mods/" + update.newFilename)
        XCTAssertEqual(try LocalModManager.scan(directory: fixture.mods).map(\.enabled), [false])
    }

    func testRejectsDowngradesWrongProjectUnstableAndIncompatibleReleases() async throws {
        let fixture = try makeFixture()
        let original = fixture.next
        for (key, value) in [
            ("version_number", "0.9"), ("version_type", "beta"), ("status", "archived"),
            ("project_id", "unrelated"), ("date_published", "2023-01-01T00:00:00Z"),
            ("id", "v1"), ("loaders", ["forge"]), ("game_versions", ["1.20.2"])
        ] as [(String, Any)] {
            fixture.next = original
            fixture.next[key] = value
            let result = try await fixture.check()
            XCTAssertTrue(result.updates.isEmpty, key)
        }
        fixture.current["version_number"] = "mc1.20.1-0.5.3"
        fixture.next = original
        fixture.next["version_number"] = "mc1.20.1-0.4.9"
        let maintenance = try await fixture.check()
        XCTAssertTrue(maintenance.updates.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
    }

    func testUnknownModDuplicateAndMissingDependenciesDoNotAutoInstall() async throws {
        let fixture = try makeFixture()
        fixture.next["dependencies"] = [["project_id": "missing", "dependency_type": "required"]]
        let blocked = try await fixture.check()
        XCTAssertTrue(blocked.updates.isEmpty)
        XCTAssertEqual(blocked.dependencyBlockedCount, 1)
        fixture.next["dependencies"] = []
        let duplicate = fixture.mods.appendingPathComponent("other.jar")
        try fixture.old.write(to: duplicate)
        let ambiguous = try await fixture.check()
        XCTAssertTrue(ambiguous.updates.isEmpty)
        try FileManager.default.removeItem(at: duplicate)
        fixture.recognized = false
        let unknown = try await fixture.check()
        XCTAssertEqual(unknown.matchedCount, 0)
        XCTAssertTrue(unknown.updates.isEmpty)
    }

    func testCandidatePinsAndConflictsAreRespectedAcrossTheWholeBatch() async throws {
        let fixture = try makeFixture()
        let other = try ModFixture.jar(id: "library", version: "1.0")
        let otherUpdate = try ModFixture.jar(id: "library", version: "2.0")
        try other.write(to: fixture.mods.appendingPathComponent("library.jar"))
        let hash = ModFixture.hash(other)
        fixture.additionalCurrent[hash] = ModFixture.version(other, version: 1, project: "library")
        fixture.additionalUpdates[hash] = ModFixture.version(otherUpdate, version: 2, project: "library")
        let both = try await fixture.check()
        XCTAssertEqual(Set(both.updates.map(\.projectID)), ["sample", "library"])
        fixture.next["dependencies"] = [["project_id": "library", "dependency_type": "required", "version_id": "library-v1"]]
        let pinned = try await fixture.check()
        XCTAssertEqual(pinned.updates.map(\.projectID), ["sample"])
        XCTAssertEqual(pinned.dependencyBlockedCount, 1)
        fixture.next["dependencies"] = [["project_id": "library", "dependency_type": "incompatible", "version_id": "library-v2"]]
        let conflict = try await fixture.check()
        XCTAssertTrue(conflict.updates.isEmpty)
        XCTAssertEqual(conflict.dependencyBlockedCount, 2)
    }

    func testChangedSourceAndDestinationConflictNeverOverwriteUserFiles() async throws {
        let fixture = try makeFixture()
        let report = try await fixture.check()
        let update = try XCTUnwrap(report.updates.first)
        let existing = fixture.mods.appendingPathComponent(update.newFilename.uppercased())
        let userBytes = Data("user file".utf8)
        try userBytes.write(to: existing)
        do { try await fixture.makeUpdater().install(update); XCTFail("Name collision") }
        catch LocalModError.collision {}
        XCTAssertEqual(try Data(contentsOf: existing), userBytes)
        try FileManager.default.removeItem(at: existing)
        try userBytes.write(to: fixture.local)
        do { try await fixture.makeUpdater().install(update); XCTFail("Stale update") }
        catch LocalModError.invalidFile {}
        XCTAssertEqual(try Data(contentsOf: fixture.local), userBytes)
    }

    func testDownloadTamperingAndUnrelatedModMetadataCannotReplaceOriginal() async throws {
        let fixture = try makeFixture()
        for file in [fixture.new, try ModFixture.jar(id: "another", version: "2.0")] {
            fixture.next = ModFixture.version(file, version: 2)
            fixture.download = file == fixture.new ? Data(repeating: 0, count: file.count) : file
            let report = try await fixture.check()
            let update = try XCTUnwrap(report.updates.first)
            do { try await fixture.makeUpdater().install(update); XCTFail("Rejected file") }
            catch CommunityInstallError.invalidFile {}
            catch LocalModError.invalidFile {}
            XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.mods.path), [fixture.local.lastPathComponent])
        }
    }

    func testRechecksSourceAfterDownloadAndRejectsBackupSymlinks() async throws {
        let fixture = try makeFixture()
        let report = try await fixture.check()
        let update = try XCTUnwrap(report.updates.first)
        let other = Data("changed during download".utf8)
        do {
            let source = fixture.local
            try await fixture.makeUpdater().install(update) { progress in
                if progress == 0.95 { try? other.write(to: source) }
            }
            XCTFail("Changed original")
        } catch LocalModError.invalidFile {}
        XCTAssertEqual(try Data(contentsOf: fixture.local), other)
        try fixture.old.write(to: fixture.local)
        let folder = fixture.root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("PCL"), withDestinationURL: folder)
        do { try await fixture.makeUpdater().install(update); XCTFail("Unsafe backup location") }
        catch CommunityInstallError.unsafePath {}
        XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testCancellationDuringDownloadLeavesOriginalAndNoStagedFile() async throws {
        let fixture = try makeFixture()
        fixture.holdDownload = true
        let report = try await fixture.check()
        let update = try XCTUnwrap(report.updates.first)
        let service = fixture.makeUpdater()
        let task = Task { try await service.install(update) }
        await fulfillment(of: [fixture.started], timeout: 4)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled") } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["mods"])
    }

    func testCommitRollsBackIfStagedBytesChangeAfterVerification() async throws {
        let fixture = try makeFixture()
        let report = try await fixture.check()
        let update = try XCTUnwrap(report.updates.first)
        let root = fixture.root
        do {
            try await fixture.makeUpdater().install(update) { fraction in
                guard fraction == 0.95 else { return }
                do {
                    let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    let staging = try XCTUnwrap(dirs.first { $0.lastPathComponent.hasPrefix(".pcl-mod-update-") })
                    try Data("changed".utf8).write(to: staging.appendingPathComponent("incoming.jar"))
                } catch { XCTFail("Could not change staging file: \(error)") }
            }
            XCTFail("Changed bytes were published")
        } catch LocalModError.invalidFile {}
        XCTAssertEqual(try Data(contentsOf: fixture.local), fixture.old)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.mods.path), [fixture.local.lastPathComponent])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("PCL/mod-backups").path), [])
    }

    private func makeFixture(disabled: Bool = false) throws -> ModFixture {
        let fixture = try ModFixture(disabled: disabled)
        ModFixtureProtocol.register(fixture)
        addTeardownBlock {
            ModFixtureProtocol.unregister(fixture)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        return fixture
    }
}

private final class ModFixture {
    let id = UUID().uuidString
    let root: URL, mods: URL, local: URL
    let old: Data, new: Data
    var current: [String: Any], next: [String: Any], download: Data
    var additionalCurrent: [String: [String: Any]] = [:], additionalUpdates: [String: [String: Any]] = [:]
    var recognized = true, holdDownload = false
    let started = XCTestExpectation(description: "Download started")
    init(disabled: Bool) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PCL-ModUpdate-\(id)")
        mods = root.appendingPathComponent("mods")
        local = mods.appendingPathComponent(disabled ? "custom.jar.disabled" : "custom.jar")
        old = try Self.jar(id: "my_mod", version: "1.0")
        new = try Self.jar(id: "my_mod", version: "2.0")
        current = Self.version(old, version: 1)
        next = Self.version(new, version: 2)
        download = new
        try FileManager.default.createDirectory(at: mods, withIntermediateDirectories: true)
        try old.write(to: local)
    }
    func makeUpdater() -> ModUpdater {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["X-Test-Mod": id, "Authorization": "private", "Cookie": "private"]
        config.protocolClasses = [ModFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return ModUpdater(session: session)
    }
    func check() async throws -> ModUpdateReport {
        try await makeUpdater().check(directory: mods, minecraftVersion: "1.20.1", loader: .fabric)
    }
    static func jar(id: String, version: String) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "version": version], options: [.sortedKeys])
        return try communityZIP([("fabric.mod.json", data)])
    }
    static func hash(_ data: Data) -> String {
        SHA512.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func version(_ data: Data, version: Int, project: String = "sample") -> [String: Any] {
        let filename = "\(project)-\(version).0.jar"
        let identifier = project == "sample" ? "v\(version)" : "\(project)-v\(version)"
        return ["id": identifier, "project_id": project, "name": project, "version_number": "\(version).0",
                "version_type": "release", "date_published": "2026-01-0\(version)T00:00:00Z",
                "loaders": ["fabric"], "game_versions": ["1.20.1"], "dependencies": [],
                "files": [["filename": filename, "size": data.count, "primary": true,
                           "url": "https://cdn.modrinth.com/data/\(project)/versions/\(identifier)/" + filename,
                           "hashes": ["sha1": MinecraftInstaller.hash(data), "sha512": hash(data)]]]]
    }
}

private final class ModFixtureProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures = [String: ModFixture]()
    static func register(_ fixture: ModFixture) { lock.lock(); fixtures[fixture.id] = fixture; lock.unlock() }
    static func unregister(_ fixture: ModFixture) { lock.lock(); fixtures[fixture.id] = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.lock()
        let fixture = Self.fixtures[request.value(forHTTPHeaderField: "X-Test-Mod") ?? ""]
        Self.lock.unlock()
        guard let fixture, let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        let data: Data
        if url.host == "api.modrinth.com" {
            let hash = ModFixture.hash(fixture.old)
            XCTAssertEqual(request.httpMethod, "POST")
            let updates = url.path == "/v2/version_files/update"
            XCTAssertTrue(updates || url.path == "/v2/version_files")
            if let body = try? JSONSerialization.jsonObject(with: requestBody()) as? [String: Any] {
                XCTAssertEqual(body["algorithm"] as? String, "sha512")
                XCTAssertEqual(body["hashes"] as? [String], ([hash] + fixture.additionalCurrent.keys).sorted())
                if updates {
                    XCTAssertEqual(body["game_versions"] as? [String], ["1.20.1"])
                    XCTAssertEqual(body["loaders"] as? [String], ["fabric"])
                    XCTAssertEqual(body["version_types"] as? [String], ["release"])
                }
            } else { XCTFail("Missing Modrinth request body") }
            var versions = updates ? fixture.additionalUpdates : fixture.additionalCurrent
            if fixture.recognized { versions[hash] = updates ? fixture.next : fixture.current }
            data = try! JSONSerialization.data(withJSONObject: versions)
        } else {
            XCTAssertTrue(["cdn.modrinth.com", "mod.mcimirror.top"].contains(url.host ?? ""))
            if fixture.holdDownload { fixture.started.fulfill(); return }
            data = fixture.download
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": String(data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func requestBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { return data }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
}
