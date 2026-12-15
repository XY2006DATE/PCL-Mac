import Foundation
import XCTest
@testable import PCLCore

final class MinecraftProfileSkinTests: XCTestCase {
    func testOfficialTexturePathAndModelAreCheckedBeforeRestoring() throws {
        let hash = String(repeating: "a", count: 64)
        let path = "textures.minecraft.net/texture/" + hash
        let skin = try XCTUnwrap(MinecraftProfileSkin(url: "http://" + path, variant: "CLASSIC"))
        XCTAssertEqual(skin.textureURL.absoluteString, "https://" + path)
        XCTAssertEqual(skin.isSlim, false)
        XCTAssertEqual(try JSONDecoder().decode(MinecraftProfileSkin.self, from: JSONEncoder().encode(skin)), skin)
        for invalid in ["file:///" + path, "https://user@" + path, "https://" + path + "?token=bad",
                        "https://" + path + "/other", "https://textures.minecraft.net/texture/%2f" + hash,
                        "https://textures.minecraft.net.invalid/texture/" + hash, "https://textures.minecraft.net/texture/abc"] {
            XCTAssertNil(MinecraftProfileSkin(url: invalid, variant: "slim"))
        }
        XCTAssertThrowsError(try JSONDecoder().decode(MinecraftProfileSkin.self, from: Data(#"{"textureID":"../../outside"}"#.utf8)))
    }

    func testDecoderRejectsMissingOrOversizedImages() throws {
        XCTAssertThrowsError(try MinecraftSkinLoader.decode(Data("not a PNG".utf8)))
        XCTAssertThrowsError(try MinecraftSkinLoader.decode(Data(repeating: 0, count: 256 * 1024 + 1)))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources")
        let image = try MinecraftSkinLoader.decode(Data(contentsOf: resources.appendingPathComponent("Skins/Steve.png")))
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 64)
    }
}
