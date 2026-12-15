import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import PCLCore

final class OfflineSkinResourcePackTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PCLSkinTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testPackFormatPrefersDeclaredPackVersionThenFallsBackToOriginalTable() {
        XCTAssertEqual(OfflineSkinResourcePack.packFormat(metadata: ["id": "1.20.4", "pack_version": 15]), 15)
        XCTAssertEqual(OfflineSkinResourcePack.packFormat(metadata: ["id": "1.20.4", "pack_version": ["resource": 22, "data": 26] as [String: Any]]), 22)
        let table = ["1.6.4": 1, "1.7.10": 1, "1.8.9": 1, "1.9.4": 2, "1.10.2": 2, "1.11.2": 3, "1.12.2": 3,
                     "1.13.2": 4, "1.14.4": 4, "1.15.2": 5, "1.16.1": 5, "1.16.5": 6, "1.17.1": 7, "1.18.2": 8,
                     "1.19.2": 17, "1.20.4": 17, "1.21.4": 17]
        for (version, format) in table {
            XCTAssertEqual(OfflineSkinResourcePack.packFormat(metadata: ["id": version]), format, version)
        }
        XCTAssertEqual(OfflineSkinResourcePack.packFormat(metadata: ["id": "unknown"]), 17)
    }

    func testSkinEntriesFollowModernAndLegacyLayouts() throws {
        let modern = try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.19.3"], isSlim: false)
        XCTAssertEqual(modern.count, 9)
        XCTAssertTrue(modern.contains("assets/minecraft/textures/entity/player/wide/steve.png"))
        XCTAssertTrue(modern.contains("assets/minecraft/textures/entity/player/wide/zuri.png"))
        let slim = try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.20.4"], isSlim: true)
        XCTAssertTrue(slim.allSatisfy { $0.contains("/player/slim/") })
        XCTAssertEqual(try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.19.2"], isSlim: false),
                       ["assets/minecraft/textures/entity/steve.png"])
        XCTAssertEqual(try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.12.2"], isSlim: true),
                       ["assets/minecraft/textures/entity/alex.png"])
        XCTAssertThrowsError(try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.5.2"], isSlim: false))
    }

    func testResourcePackEntryUsesFilePrefixOnlyOutsideOneSixToOneTwelve() {
        XCTAssertEqual(OfflineSkinResourcePack.resourcePackEntry(metadata: ["id": "1.20.4"]), "file/\(OfflineSkinResourcePack.packFileName)")
        XCTAssertEqual(OfflineSkinResourcePack.resourcePackEntry(metadata: ["id": "1.12.2"]), OfflineSkinResourcePack.packFileName)
        XCTAssertEqual(OfflineSkinResourcePack.resourcePackEntry(metadata: ["id": "1.6.4"]), OfflineSkinResourcePack.packFileName)
    }

    func testResourcePackListKeepsUnrelatedPacksAndRemovesEveryOwnToken() {
        let entry = "file/\(OfflineSkinResourcePack.packFileName)"
        let existing = "[\"vanilla\",\"file/Other.zip\",\"file/\(OfflineSkinResourcePack.packFileName)\",\"\(OfflineSkinResourcePack.packFileName)\"]"
        let enabled = OfflineSkinResourcePack.updatedResourcePacks(existing, entry: entry, enabled: true, usesFilePrefix: true)
        XCTAssertEqual(enabled, "[\"vanilla\",\"file/Other.zip\",\"file/\(OfflineSkinResourcePack.packFileName)\"]")
        let disabled = OfflineSkinResourcePack.updatedResourcePacks(existing, entry: entry, enabled: false, usesFilePrefix: true)
        XCTAssertEqual(disabled, "[\"vanilla\",\"file/Other.zip\"]")
        XCTAssertEqual(OfflineSkinResourcePack.updatedResourcePacks("", entry: entry, enabled: true, usesFilePrefix: true),
                       "[\"vanilla\",\"file/\(OfflineSkinResourcePack.packFileName)\"]")
        XCTAssertEqual(OfflineSkinResourcePack.updatedResourcePacks("", entry: OfflineSkinResourcePack.packFileName, enabled: true, usesFilePrefix: false),
                       "[\"\(OfflineSkinResourcePack.packFileName)\"]")
        XCTAssertEqual(OfflineSkinResourcePack.updatedResourcePacks("[\"vanilla\"]", entry: entry, enabled: false, usesFilePrefix: true),
                       "[\"vanilla\"]")
    }

    func testDecodeSkinAcceptsBothLayerCountsAndRejectsEverythingElse() throws {
        let wide = try pngData(width: 64, height: 64)
        XCTAssertEqual(try OfflineSkinResourcePack.decodeSkin(wide).height, 64)
        XCTAssertEqual(try OfflineSkinResourcePack.decodeSkin(try pngData(width: 64, height: 32)).height, 32)
        for invalid in [Data("not a png".utf8), try pngData(width: 128, height: 128), try pngData(width: 64, height: 128)] {
            XCTAssertThrowsError(try OfflineSkinResourcePack.decodeSkin(invalid)) { error in
                guard case OfflineSkinResourcePack.Error.invalidSkin = error else { return XCTFail("unexpected error \(error)") }
            }
        }
    }

    func testSlimArmsAreDetectedFromTheArmColumns() throws {
        XCTAssertFalse(try OfflineSkinResourcePack.isSlim(skin: try decode(armSkin(slim: false))))
        XCTAssertTrue(try OfflineSkinResourcePack.isSlim(skin: try decode(armSkin(slim: true))))
        XCTAssertFalse(try OfflineSkinResourcePack.isSlim(skin: try decode(try pngData(width: 64, height: 32))))
        let file = directory.appendingPathComponent("slim.png")
        try armSkin(slim: true).write(to: file)
        XCTAssertTrue(OfflineSkinResourcePack.isSlim(skinAt: file))
        XCTAssertFalse(OfflineSkinResourcePack.isSlim(skinAt: directory.appendingPathComponent("missing.png")))
    }

    func testApplyWritesPackAndEnablesItInOptionsWithoutLosingOtherSettings() throws {
        let skin = directory.appendingPathComponent("skin.png")
        try pngData(width: 64, height: 64).write(to: skin)
        let options = directory.appendingPathComponent("options.txt")
        try "lang:zh_cn\nresourcePacks:[\"vanilla\",\"file/Keep.zip\"]\nfov:70\n".write(to: options, atomically: true, encoding: .utf8)

        try OfflineSkinResourcePack.apply(skin: skin, isSlim: false, metadata: ["id": "1.20.4"], runtimeDirectory: directory)

        let archive = try Data(contentsOf: directory.appendingPathComponent("resourcepacks/\(OfflineSkinResourcePack.packFileName)"))
        let entries = try storedEntries(in: archive)
        XCTAssertEqual(Set(entries.keys), Set(try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.20.4"], isSlim: false)).union(["pack.mcmeta"]))
        XCTAssertEqual(entries["assets/minecraft/textures/entity/player/wide/steve.png"], try Data(contentsOf: skin))
        let manifest = try XCTUnwrap(String(data: try XCTUnwrap(entries["pack.mcmeta"]), encoding: .utf8))
        XCTAssertTrue(manifest.contains("\"pack_format\":17"))
        XCTAssertTrue(manifest.contains(OfflineSkinResourcePack.packDescription))

        let text = try String(contentsOf: options, encoding: .utf8)
        XCTAssertTrue(text.contains("lang:zh_cn"))
        XCTAssertTrue(text.contains("fov:70"))
        XCTAssertTrue(text.contains("resourcePacks:[\"vanilla\",\"file/Keep.zip\",\"file/\(OfflineSkinResourcePack.packFileName)\"]"))
    }

    func testLegacyOneSixSkinDropsTheSecondLayer() throws {
        let skin = directory.appendingPathComponent("skin.png")
        try pngData(width: 64, height: 64).write(to: skin)
        try OfflineSkinResourcePack.apply(skin: skin, isSlim: false, metadata: ["id": "1.6.4"], runtimeDirectory: directory)
        let archive = try Data(contentsOf: directory.appendingPathComponent("resourcepacks/\(OfflineSkinResourcePack.packFileName)"))
        let entries = try storedEntries(in: archive)
        XCTAssertEqual(Set(entries.keys), ["pack.mcmeta", "assets/minecraft/textures/entity/steve.png"])
        let stored = try XCTUnwrap(entries["assets/minecraft/textures/entity/steve.png"])
        let source = CGImageSourceCreateWithData(stored as CFData, nil)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(source), 0, nil))
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 32)
        let text = try String(contentsOf: directory.appendingPathComponent("options.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("resourcePacks:[\"\(OfflineSkinResourcePack.packFileName)\"]"))
    }

    func testRemoveDeletesPackAndEntryAndKeepsUntouchedOptionsFileAbsent() throws {
        let skin = directory.appendingPathComponent("skin.png")
        try pngData(width: 64, height: 64).write(to: skin)
        try "resourcePacks:[\"vanilla\"]\n".write(to: directory.appendingPathComponent("options.txt"), atomically: true, encoding: .utf8)
        try OfflineSkinResourcePack.apply(skin: skin, isSlim: true, metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        try OfflineSkinResourcePack.remove(metadata: ["id": "1.20.4"], runtimeDirectory: directory)

        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("resourcepacks/\(OfflineSkinResourcePack.packFileName)").path))
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("options.txt"), encoding: .utf8), "resourcePacks:[\"vanilla\"]\n")

        let untouched = directory.appendingPathComponent("untouched")
        try FileManager.default.createDirectory(at: untouched, withIntermediateDirectories: true)
        try OfflineSkinResourcePack.remove(metadata: ["id": "1.20.4"], runtimeDirectory: untouched)
        XCTAssertFalse(FileManager.default.fileExists(atPath: untouched.appendingPathComponent("options.txt").path))
    }

    func testSynchronizeAppliesOnlyForCustomModelWithAnExistingSkin() throws {
        let skin = directory.appendingPathComponent("skin.png")
        try pngData(width: 64, height: 64).write(to: skin)
        let pack = directory.appendingPathComponent("resourcepacks/\(OfflineSkinResourcePack.packFileName)")
        func configuration(model: OfflineSkinModel, skinURL: URL?) -> LaunchConfiguration {
            LaunchConfiguration(gameDirectory: directory, versionID: "1.20.4", playerName: "Steve",
                                javaExecutable: URL(fileURLWithPath: "/usr/bin/false"), memoryMB: 1024,
                                offlineSkinModel: model, customSkinURL: skinURL, customSkinIsSlim: false, loginMode: .offline)
        }
        try OfflineSkinResourcePack.synchronize(configuration: configuration(model: .custom, skinURL: skin),
                                                metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pack.path))

        var customized = configuration(model: .custom, skinURL: skin)
        customized.loginMode = .microsoft
        XCTAssertThrowsError(try OfflineSkinResourcePack.synchronize(configuration: customized, metadata: ["id": "1.20.4"],
                                                                    runtimeDirectory: directory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pack.path))
        customized.onlineSession = MinecraftGameSession(playerName: "JavaPlayer", profileID: "00112233445566778899aabbccddeeff",
                                                        accessToken: "test-token", expiresAt: .distantFuture)
        try OfflineSkinResourcePack.synchronize(configuration: customized, metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pack.path))
        let options = directory.appendingPathComponent("options.txt")
        XCTAssertFalse(try String(contentsOf: options, encoding: .utf8).contains(OfflineSkinResourcePack.packFileName))

        customized.loginMode = .offline
        XCTAssertThrowsError(try OfflineSkinResourcePack.synchronize(configuration: customized, metadata: ["id": "1.20.4"],
                                                                    runtimeDirectory: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pack.path))
        customized.onlineSession = nil
        try OfflineSkinResourcePack.synchronize(configuration: customized, metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pack.path))

        try OfflineSkinResourcePack.synchronize(configuration: configuration(model: .steve, skinURL: skin),
                                                metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pack.path))

        try OfflineSkinResourcePack.synchronize(configuration: configuration(model: .custom, skinURL: directory.appendingPathComponent("missing.png")),
                                                metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pack.path))
    }

    func testCustomSkinModelDrivesOfflineUUIDParity() {
        let name = "Steve"
        XCTAssertEqual(OfflineLogin.skinName(forUUID: OfflineLogin.uuid(for: name, skinModel: .custom, customSkinIsSlim: false)), "Steve")
        XCTAssertEqual(OfflineLogin.skinName(forUUID: OfflineLogin.uuid(for: name, skinModel: .custom, customSkinIsSlim: true)), "Alex")
        XCTAssertEqual(OfflineLogin.uuid(for: name, skinModel: .custom, customSkinIsSlim: false),
                       OfflineLogin.uuid(for: name, skinModel: .steve))
        XCTAssertEqual(OfflineLogin.uuid(for: name, skinModel: .custom, customSkinIsSlim: true),
                       OfflineLogin.uuid(for: name, skinModel: .alex))
    }

    func testWrittenArchiveIsReadableBySystemUnzip() throws {
        let skin = directory.appendingPathComponent("skin.png")
        try pngData(width: 64, height: 64).write(to: skin)
        try OfflineSkinResourcePack.apply(skin: skin, isSlim: true, metadata: ["id": "1.20.4"], runtimeDirectory: directory)
        let pack = directory.appendingPathComponent("resourcepacks/\(OfflineSkinResourcePack.packFileName)")
        let test = try run("/usr/bin/unzip", ["-tq", pack.path])
        XCTAssertEqual(test.status, 0, test.text)
        let listing = try run("/usr/bin/unzip", ["-Z1", pack.path])
        XCTAssertEqual(listing.status, 0, listing.text)
        XCTAssertEqual(Set(listing.text.split(separator: "\n").map(String.init)),
                       Set(try OfflineSkinResourcePack.skinEntryNames(metadata: ["id": "1.20.4"], isSlim: true)).union(["pack.mcmeta"]))
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, text: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func decode(_ data: Data) throws -> CGImage {
        try OfflineSkinResourcePack.decodeSkin(data)
    }

    /// Paints only the two arms, wide (4 px) or slim (3 px), so detection has to read the layout.
    private func armSkin(slim: Bool) throws -> Data {
        let width = slim ? 3 : 4
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        for origin in [(40, 16), (32, 48)] {
            let (x, y) = (origin.0, origin.1)
            // Regions are given in image space, so the flipped context needs the height subtracted.
            for region in [(x, y + 4, 4, 12), (x + 4, y + 4, width, 12), (x + 4 + width, y + 4, 4, 12),
                           (x + 8 + width, y + 4, width, 12), (x + 4, y, width, 4), (x + 4 + width, y, width, 4)] {
                context.fill(CGRect(x: region.0, y: 64 - region.1 - region.3, width: region.2, height: region.3))
            }
        }
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func pngData(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// The pack is written with stored (uncompressed) entries, so a linear local-header walk is enough.
    private func storedEntries(in archive: Data) throws -> [String: Data] {
        var result: [String: Data] = [:]
        var offset = 0
        while offset + 30 <= archive.count {
            let signature = try XCTUnwrap(UInt32(archive[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }))
            guard signature == 0x04034b50 else { break }
            let size = Int(try XCTUnwrap(UInt32(archive[offset + 18..<offset + 22].reversed().reduce(0) { $0 << 8 | UInt32($1) })))
            let nameLength = Int(try XCTUnwrap(UInt16(archive[offset + 26..<offset + 28].reversed().reduce(0) { $0 << 8 | UInt16($1) })))
            let extraLength = Int(try XCTUnwrap(UInt16(archive[offset + 28..<offset + 30].reversed().reduce(0) { $0 << 8 | UInt16($1) })))
            let nameStart = offset + 30
            let name = String(decoding: archive[nameStart..<nameStart + nameLength], as: UTF8.self)
            let dataStart = nameStart + nameLength + extraLength
            result[name] = archive[dataStart..<dataStart + size]
            offset = dataStart + size
        }
        return result
    }
}
