import CoreGraphics
import Foundation
import ImageIO

/// Only the content identifier and model are persisted. The profile sometimes returns
/// an HTTP URL, so always reconstruct a credential-free HTTPS request to Mojang's CDN.
public struct MinecraftProfileSkin: Codable, Equatable, Sendable {
    public let textureID: String
    public let isSlim: Bool?
    public var textureURL: URL { URL(string: "https://textures.minecraft.net/texture/" + textureID)! }

    init?(url: String, variant: String?) {
        guard let parts = URLComponents(string: url),
              ["https", "http"].contains(parts.scheme?.lowercased()),
              parts.host?.lowercased() == "textures.minecraft.net",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.hasPrefix("/texture/") else { return nil }
        let identifier = String(parts.percentEncodedPath.dropFirst("/texture/".count)).lowercased()
        guard Self.isValidID(identifier) else { return nil }
        textureID = identifier
        switch variant?.lowercased() {
        case "slim": isSlim = true
        case "classic", "wide": isSlim = false
        default: isSlim = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        textureID = try values.decode(String.self, forKey: .textureID)
        guard Self.isValidID(textureID) else {
            throw DecodingError.dataCorruptedError(forKey: .textureID, in: values, debugDescription: "Invalid texture ID")
        }
        isSlim = try values.decodeIfPresent(Bool.self, forKey: .isSlim)
    }

    private static func isValidID(_ id: String) -> Bool {
        (32...64).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public struct MinecraftSkinLoader: Sendable {
    private static let byteLimit = 256 * 1024
    private let session: URLSession
    private let cacheDirectory: URL?

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        self.init(session: URLSession(configuration: config),
                  cacheDirectory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("PCL-SwiftUI/Skins", isDirectory: true))
    }

    init(session: URLSession, cacheDirectory: URL?) {
        self.session = session
        self.cacheDirectory = cacheDirectory
    }

    public func image(for skin: MinecraftProfileSkin) async throws -> CGImage {
        try Task.checkCancellation()
        let cached = cacheDirectory?.appendingPathComponent(skin.textureID + ".png")
        if let cached, let values = try? cached.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           values.isRegularFile == true, values.isSymbolicLink != true,
           let size = values.fileSize, size <= Self.byteLimit,
           let data = try? Data(contentsOf: cached), let image = try? Self.decode(data) { return image }

        var request = URLRequest(url: skin.textureURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("image/png", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: AuthenticationRedirectPolicy.shared)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == skin.textureURL, http.expectedContentLength <= Self.byteLimit else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.byteLimit else {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let image = try Self.decode(data)
        if let cached, let cacheDirectory {
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: cached, options: .atomic)
        }
        return image
    }

    static func decode(_ data: Data) throws -> CGImage {
        // Reject non-skin dimensions before ImageIO allocates a decoded bitmap.
        guard data.count <= byteLimit, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png",
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == 64,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height == 64 || height == 32,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw URLError(.cannotDecodeContentData)
        }
        return image
    }
}
