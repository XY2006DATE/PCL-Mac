import CoreGraphics
import Foundation
import ImageIO
import zlib

/// Mirrors ModLaunch.vb's offline skin resource pack. An offline account has no session
/// profile for Minecraft to load a skin from, so the custom skin ships as a resource pack
/// that overrides the default player textures and is enabled through options.txt.
public enum OfflineSkinResourcePack {
    public static let packFileName = "PCL Mac Skin.zip"
    public static let packDescription = "PCL 自定义离线皮肤资源包"
    /// 1.19.3 moved the default skins under textures/entity/player/<model>/ and added new ones.
    private static let modernSkinNames = ["alex", "ari", "efe", "kai", "makena", "noor", "steve", "sunny", "zuri"]
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public enum Error: LocalizedError, Equatable {
        case invalidSkin(String)
        case unsupportedVersion(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidSkin(let reason): return "皮肤文件无效：\(reason)"
            case .unsupportedVersion(let version): return "Minecraft \(version) 尚不支持自定义离线皮肤"
            case .writeFailed(let reason): return "写入皮肤资源包失败：\(reason)"
            }
        }
    }

    public struct SkinSize: Equatable, Sendable {
        public let width: Int
        public let height: Int
    }

    /// The vanilla version behind a launcher profile. `pclOriginalVersion` keeps the real
    /// Minecraft id when the profile itself carries a custom name.
    struct VanillaVersion {
        let raw: String
        let parts: [Int]

        init?(_ raw: String) {
            var parts: [Int] = []
            for component in raw.split(separator: ".", omittingEmptySubsequences: false) {
                guard let value = Int(component.prefix(while: \.isNumber)), !component.prefix(while: \.isNumber).isEmpty else { break }
                parts.append(value)
            }
            guard !parts.isEmpty else { return nil }
            self.raw = raw
            self.parts = parts
        }

        /// PCL's `Version.Vanilla.Major`: the second component of a 1.x.y release.
        var pclMajor: Int? { parts.count >= 2 && parts[0] == 1 ? parts[1] : nil }
        var build: Int { parts.count >= 3 ? parts[2] : 0 }

        var usesModernSkinLayout: Bool {
            guard parts.count >= 2 else { return parts[0] > 1 }
            if parts[0] != 1 { return parts[0] > 1 }
            if parts[1] != 19 { return parts[1] > 19 }
            return build >= 3
        }

        /// PCL's NewTypeSetup: 1.13+ writes `file/` prefixed entries, 1.6-1.12 does not.
        var usesFilePrefix: Bool {
            guard let major = pclMajor else { return true }
            return major >= 13 || major < 6
        }
    }

    static func vanillaVersion(_ metadata: [String: Any]) -> VanillaVersion? {
        let raw = metadata["pclOriginalVersion"] as? String ?? metadata["inheritsFrom"] as? String ?? metadata["id"] as? String ?? ""
        return VanillaVersion(raw)
    }

    /// Pack format from the profile JSON when a loader declares one, otherwise PCL's table.
    static func packFormat(metadata: [String: Any]) -> Int {
        if let value = metadata["pack_version"] as? Int, value > 0 { return value }
        if let object = metadata["pack_version"] as? [String: Any], let value = object["resource"] as? Int, value > 0 { return value }
        guard let version = vanillaVersion(metadata), let major = version.pclMajor else { return 17 }
        switch major {
        case 6, 7, 8: return 1
        case 9, 10: return 2
        case 11, 12: return 3
        case 13, 14: return 4
        case 15: return 5
        case 16: return version.build <= 1 ? 5 : 6
        case 17: return 7
        case 18: return 8
        default: return 17
        }
    }

    static func skinEntryNames(metadata: [String: Any], isSlim: Bool) throws -> [String] {
        guard let version = vanillaVersion(metadata) else { throw Error.unsupportedVersion("未知版本") }
        if let major = version.pclMajor, major < 6 { throw Error.unsupportedVersion(version.raw) }
        if version.usesModernSkinLayout {
            let model = isSlim ? "slim" : "wide"
            return modernSkinNames.map { "assets/minecraft/textures/entity/player/\(model)/\($0).png" }
        }
        return ["assets/minecraft/textures/entity/\(isSlim ? "alex" : "steve").png"]
    }

    static func resourcePackEntry(metadata: [String: Any]) -> String {
        (vanillaVersion(metadata)?.usesFilePrefix ?? true) ? "file/\(packFileName)" : packFileName
    }

    /// Rewrites the options.txt `resourcePacks` value. Entries are kept as raw quoted tokens
    /// so unrelated packs survive untouched.
    static func updatedResourcePacks(_ raw: String, entry: String, enabled: Bool, usesFilePrefix: Bool) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("[") { value.removeFirst() }
        if value.hasSuffix("]") { value.removeLast() }
        var tokens = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let quoted = "\"\(entry)\""
        tokens.removeAll { $0 == quoted || $0 == "\"\(packFileName)\"" || $0 == "\"file/\(packFileName)\"" }
        if enabled {
            if tokens.isEmpty && usesFilePrefix { tokens = ["\"vanilla\""] }
            tokens.append(quoted)
        }
        return "[" + tokens.joined(separator: ",") + "]"
    }

    static func decodeSkin(_ data: Data) throws -> CGImage {
        guard data.count > pngSignature.count, data.prefix(pngSignature.count) == pngSignature else {
            throw Error.invalidSkin("不是 PNG 图片")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Error.invalidSkin("无法读取图片内容")
        }
        guard image.width == 64, image.height == 64 || image.height == 32 else {
            throw Error.invalidSkin("尺寸必须是 64×64 或 64×32（当前为 \(image.width)×\(image.height)）")
        }
        return image
    }

    /// Slim ("Alex") arms are three pixels wide, so every arm face ends two columns earlier than a
    /// wide ("Steve") skin and the freed columns stay transparent. 64×32 skins predate slim arms.
    public static func isSlim(skin: CGImage) -> Bool {
        guard skin.width == 64, skin.height == 64,
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.draw(skin, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let gaps = [CGRect(x: 54, y: 20, width: 2, height: 12), CGRect(x: 46, y: 52, width: 2, height: 12),
                    CGRect(x: 50, y: 16, width: 2, height: 4), CGRect(x: 42, y: 48, width: 2, height: 4)]
        for gap in gaps {
            for y in Int(gap.minY)..<Int(gap.maxY) {
                for x in Int(gap.minX)..<Int(gap.maxX) where bytes[(y * 64 + x) * 4 + 3] != 0 { return false }
            }
        }
        return true
    }

    public static func isSlim(skinAt url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), let image = try? decodeSkin(data) else { return false }
        return isSlim(skin: image)
    }

    /// 1.6 and 1.7 only understand single-layer skins, so the second layer is dropped.
    private static func croppedSkin(_ image: CGImage) throws -> Data {
        guard let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: 32)) else {
            throw Error.invalidSkin("无法裁剪为单层皮肤")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw Error.writeFailed("无法创建 PNG 输出")
        }
        CGImageDestinationAddImage(destination, cropped, nil)
        guard CGImageDestinationFinalize(destination) else { throw Error.writeFailed("无法写入裁剪后的皮肤") }
        return output as Data
    }

    private static func packURL(in runtimeDirectory: URL) throws -> URL {
        try MinecraftVersionMetadata.safeFile(relativePath: "resourcepacks/\(packFileName)", under: runtimeDirectory)
    }

    private static func optionsURL(in runtimeDirectory: URL) throws -> URL {
        try MinecraftVersionMetadata.safeFile(relativePath: "options.txt", under: runtimeDirectory)
    }

    private static func rewriteResourcePacks(metadata: [String: Any], runtimeDirectory: URL, enabled: Bool) throws {
        let file = try optionsURL(in: runtimeDirectory)
        let text: String
        if FileManager.default.fileExists(atPath: file.path) {
            guard let decoded = try? String(contentsOf: file, encoding: .utf8) else {
                throw Error.writeFailed("options.txt 不是 UTF-8 编码")
            }
            text = decoded
        } else { text = "" }
        let entry = resourcePackEntry(metadata: metadata)
        let usesFilePrefix = vanillaVersion(metadata)?.usesFilePrefix ?? true
        var lines = text.components(separatedBy: "\n")
        var replaced = false
        for index in lines.indices where lines[index].hasPrefix("resourcePacks:") {
            let current = String(lines[index].dropFirst("resourcePacks:".count))
            lines[index] = "resourcePacks:" + updatedResourcePacks(current, entry: entry, enabled: enabled, usesFilePrefix: usesFilePrefix)
            replaced = true
        }
        if !replaced {
            let line = "resourcePacks:" + updatedResourcePacks("", entry: entry, enabled: enabled, usesFilePrefix: usesFilePrefix)
            if lines.count > 1, lines.last?.isEmpty == true { lines.insert(line, at: lines.count - 1) } else { lines.append(line) }
        }
        try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static func archive(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data(), central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let size = UInt32(entry.data.count)
            let checksum: UInt32 = entry.data.isEmpty ? 0 : entry.data.withUnsafeBytes { bytes in
                UInt32(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(entry.data.count)))
            }
            let offset = UInt32(archive.count)
            archive.pack32(0x04034b50); archive.pack16(20); archive.pack16(0x0800); archive.pack16(0)
            archive.pack16(0); archive.pack16(0x21); archive.pack32(checksum); archive.pack32(size); archive.pack32(size)
            archive.pack16(UInt16(name.count)); archive.pack16(0); archive.append(name); archive.append(entry.data)
            central.pack32(0x02014b50); central.pack16(0x0314); central.pack16(20); central.pack16(0x0800); central.pack16(0)
            central.pack16(0); central.pack16(0x21); central.pack32(checksum); central.pack32(size); central.pack32(size)
            central.pack16(UInt16(name.count)); central.pack16(0); central.pack16(0); central.pack16(0); central.pack16(0)
            central.pack32(UInt32(0o100644) << 16); central.pack32(offset); central.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(central)
        archive.pack32(0x06054b50); archive.pack16(0); archive.pack16(0)
        archive.pack16(UInt16(entries.count)); archive.pack16(UInt16(entries.count))
        archive.pack32(UInt32(central.count)); archive.pack32(directoryOffset); archive.pack16(0)
        return archive
    }

    /// Validates a skin and stores it where the launcher keeps its own data, so the choice
    /// survives the original file being moved or deleted.
    @discardableResult
    public static func installSkin(from source: URL, to destination: URL) throws -> SkinSize {
        let data = try Data(contentsOf: source)
        let image = try decodeSkin(data)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return SkinSize(width: image.width, height: image.height)
    }

    public static func apply(skin: URL, isSlim: Bool, metadata: [String: Any], runtimeDirectory: URL) throws {
        let names = try skinEntryNames(metadata: metadata, isSlim: isSlim)
        let data = try Data(contentsOf: skin)
        let image = try decodeSkin(data)
        var payload = data
        if let major = vanillaVersion(metadata)?.pclMajor, major == 6 || major == 7, image.height == 64 {
            payload = try croppedSkin(image)
        }
        let manifest = "{\"pack\":{\"pack_format\":\(packFormat(metadata: metadata)),\"description\":\"\(packDescription)\"}}"
        var entries: [(name: String, data: Data)] = [("pack.mcmeta", Data(manifest.utf8))]
        for name in names { entries.append((name, payload)) }
        let target = try packURL(in: runtimeDirectory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try archive(entries: entries).write(to: target, options: .atomic)
        try rewriteResourcePacks(metadata: metadata, runtimeDirectory: runtimeDirectory, enabled: true)
    }

    public static func remove(metadata: [String: Any], runtimeDirectory: URL) throws {
        let target = try packURL(in: runtimeDirectory)
        let existed = FileManager.default.fileExists(atPath: target.path)
        if existed { try FileManager.default.removeItem(at: target) }
        let options = try optionsURL(in: runtimeDirectory)
        let mentionsPack = (try? String(contentsOf: options, encoding: .utf8))?.contains(packFileName) ?? false
        guard existed || mentionsPack else { return }
        try rewriteResourcePacks(metadata: metadata, runtimeDirectory: runtimeDirectory, enabled: false)
    }

    public static func synchronize(configuration: LaunchConfiguration, metadata: [String: Any], runtimeDirectory: URL) throws {
        if try configuration.validatedSession() == nil, configuration.offlineSkinModel == .custom,
           let skin = configuration.customSkinURL, FileManager.default.fileExists(atPath: skin.path) {
            try apply(skin: skin, isSlim: configuration.customSkinIsSlim, metadata: metadata, runtimeDirectory: runtimeDirectory)
        } else {
            try remove(metadata: metadata, runtimeDirectory: runtimeDirectory)
        }
    }
}

private extension Data {
    mutating func pack16(_ value: UInt16) { append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8)) }
    mutating func pack32(_ value: UInt32) { pack16(UInt16(truncatingIfNeeded: value)); pack16(UInt16(truncatingIfNeeded: value >> 16)) }
}
