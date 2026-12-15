import AppKit
import ImageIO
import SceneKit
import SwiftUI
import simd

/// Release notes bundled with the launcher.
enum PCLAnnouncement {
    struct Change {
        let title: String
        let detail: String
    }

    private static let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.4"
    static let version = "v" + release
    static let title = "PCL Mac版 " + release
    static let date = "2026 年 12 月 15 日"
    static let summary = "这是 Plain Craft Launcher 的第三方 SwiftUI 重构，原作者为龙腾猫跃。"
    static let changes: [Change] = [
        Change(title: "登录方式", detail: "启动页可切换离线模式和 Microsoft 正版登录，并记住上次选择。"),
        Change(title: "皮肤预览", detail: "支持 3D 角色预览。离线模式可切换默认皮肤或导入 PNG。"),
        Change(title: "Mod 自动更新", detail: "可在 Mod 管理页检查 Modrinth 更新。隔离实例支持启动前自动更新，替换前会备份旧文件。"),
        Change(title: "启动脚本", detail: "新版 .command 会打开 PCL Mac，按当前选择的登录方式启动。")
    ]
    static let limitation = "内置应用仍待 Mojang 审批，正版登录和联机房间暂不可用。离线模式可正常使用。"
}

struct PCLAnnouncementPanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.pclBlue.opacity(0.14))
                    PCLIcon("Update").frame(width: 13, height: 13).foregroundStyle(Color.pclBlue)
                }.frame(width: 26, height: 26)
                Text("更新公告")
                    .font(.custom("PCL English", size: 13).weight(.bold))
                    .foregroundStyle(Color(red: 0.20, green: 0.24, blue: 0.29))
                Spacer()
                Text(PCLAnnouncement.version)
                    .font(.custom("PCL English", size: 11).weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.pclBlue, in: Capsule())
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(PCLAnnouncement.title)
                    .font(.custom("PCL English", size: 15).weight(.bold))
                    .foregroundStyle(Color.pclBlue)
                Text(PCLAnnouncement.date)
                    .font(.custom("PCL English", size: 11)).foregroundStyle(.secondary)
            }
            Divider().overlay(Color.black.opacity(0.08))
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(PCLAnnouncement.summary)
                    section("更新内容")
                    ForEach(PCLAnnouncement.changes, id: \.title) { change in
                        HStack(alignment: .top, spacing: 7) {
                            Circle().fill(Color.pclBlue).frame(width: 4, height: 4).padding(.top, 6)
                            Text(change.title).bold() + Text("：" + change.detail)
                        }
                    }
                    section("已知限制")
                    Text(PCLAnnouncement.limitation)
                }
                .font(.custom("PCL English", size: 12))
                .foregroundStyle(Color(red: 0.35, green: 0.37, blue: 0.39))
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
        }
        .padding(16)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.6), lineWidth: 1) }
        .shadow(color: Color.black.opacity(0.10), radius: 14, y: 5)
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.custom("PCL English", size: 12).weight(.bold))
            .foregroundStyle(Color(red: 0.20, green: 0.24, blue: 0.29))
            .padding(.top, 2)
    }
}

/// The account store supplies a decoded texture shared by the two previews. Keep the
/// bundled fallbacks stable so a SwiftUI state change cannot reset the rotation.
private enum PCLSkinTexture {
    static let wide = bundled("Steve")
    static let slim = bundled("Alex")

    private static func bundled(_ name: String) -> CGImage? {
        guard let url = PCLResources.url(name, extension: "png", subdirectory: "Skins"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func resolve(_ image: CGImage?, isSlim: Bool) -> CGImage? {
        if let image, image.width == 64, image.height == 64 || image.height == 32 { return image }
        return isSlim ? slim : wide
    }

    /// Pre-1.8 skins can have a fully opaque, unused upper-right region. In that
    /// case the hat must be ignored, or a solid box would cover the entire head.
    static func hasHat(_ image: CGImage) -> Bool {
        guard image.height == 32 else { return true }
        guard let region = image.cropping(to: CGRect(x: 32, y: 0, width: 32, height: 16)),
              let context = CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 32 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.draw(region, in: CGRect(x: 0, y: 0, width: 32, height: 16))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return stride(from: 3, to: 32 * 16 * 4, by: 4).contains { bytes[$0] < 128 }
    }
}

struct PCLSkinAvatar: View {
    let image: CGImage?
    let isSlim: Bool

    var body: some View {
        ZStack {
            if let texture = PCLSkinTexture.resolve(image, isSlim: isSlim),
               let face = texture.cropping(to: CGRect(x: 8, y: 8, width: 8, height: 8)) {
                Image(decorative: face, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .scaleEffect(8.0 / 9.0)
                if PCLSkinTexture.hasHat(texture),
                   let hat = texture.cropping(to: CGRect(x: 40, y: 8, width: 8, height: 8)) {
                    Image(decorative: hat, scale: 1).resizable().interpolation(.none).scaledToFit()
                }
            } else {
                Image(systemName: "person.crop.circle").resizable().scaledToFit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("皮肤头像")
    }
}

struct PCLSkinModelPreview: View {
    let image: CGImage?
    let isSlim: Bool

    var body: some View {
        GeometryReader { proxy in
            if let texture = PCLSkinTexture.resolve(image, isSlim: isSlim) {
                let height = proxy.size.height
                ZStack(alignment: .bottom) {
                    Ellipse()
                        .fill(Color(red: 0.12, green: 0.23, blue: 0.35).opacity(0.17))
                        .frame(width: height * 0.43, height: height * 0.05)
                        .blur(radius: height * 0.016)
                        .padding(.bottom, height * 0.035)
                        .allowsHitTesting(false)
                    PCLSkinSceneView(image: texture, isSlim: isSlim && texture.height == 64)
                        .frame(width: proxy.size.width, height: height)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("3D 皮肤预览")
            } else {
                Image(systemName: "person.crop.circle").resizable().scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PCLSkinSceneView: NSViewRepresentable {
    let image: CGImage
    let isSlim: Bool

    func makeNSView(context: Context) -> PCLSkinSceneCanvas {
        let view = PCLSkinSceneCanvas()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        return view
    }

    func updateNSView(_ view: PCLSkinSceneCanvas, context: Context) {
        view.setSkin(image, isSlim: isSlim)
    }
}

private final class PCLSkinSceneCanvas: SCNView {
    private static let initialAngles = SCNVector3(0.13, 0.43, 0)
    private var model: SCNNode?
    private var image: CGImage?
    private var slim = false
    private var angles = initialAngles

    func setSkin(_ image: CGImage, isSlim: Bool) {
        guard self.image !== image || slim != isSlim else { return }
        self.image = image
        slim = isSlim
        let preview = PCLSkinModel.scene(image: image, isSlim: isSlim)
        model = preview.model
        applyAngles()
        scene = preview.scene
        pointOfView = preview.camera
        adjustCamera()
    }

    override func layout() {
        super.layout()
        adjustCamera()
    }

    private func adjustCamera() {
        guard bounds.width > 0, let camera = pointOfView?.camera else { return }
        // Allow room for both the second skin layer and the widest rotated pose.
        let scale = max(18.5, 11 * bounds.height / bounds.width)
        if camera.orthographicScale != scale { camera.orthographicScale = scale }
    }

    private func applyAngles() {
        // Tilt around the viewer's horizontal axis after turning the player. This
        // keeps the body upright as the model rotates through a full circle.
        model?.simdOrientation = simd_quatf(angle: Float(angles.x), axis: [1, 0, 0])
            * simd_quatf(angle: Float(angles.y), axis: [0, 1, 0])
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            angles = Self.initialAngles
            applyAngles()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let sensitivity = CGFloat.pi / max(120, bounds.height * 0.7)
        angles.y = (angles.y + event.deltaX * sensitivity).truncatingRemainder(dividingBy: .pi * 2)
        angles.x = min(max(angles.x + event.deltaY * sensitivity, -0.65), 0.65)
        applyAngles()
    }
}

private enum PCLSkinModel {
    private struct Part {
        let size: SIMD3<Double>
        let center: SIMD3<Double>
        let texture: CGPoint
        let overlay: CGPoint?
        let mirror: Bool
        let angles: SCNVector3

        init(_ size: SIMD3<Double>, at center: SIMD3<Double>, base: CGPoint, outer: CGPoint?,
             mirror: Bool = false, angles: SCNVector3 = SCNVector3Zero) {
            self.size = size
            self.center = center
            self.texture = base
            self.overlay = outer
            self.mirror = mirror
            self.angles = angles
        }
    }

    static func scene(image: CGImage, isSlim: Bool) -> (scene: SCNScene, model: SCNNode, camera: SCNNode) {
        let scene = SCNScene()
        scene.background.contents = NSColor.clear
        let model = SCNNode()
        scene.rootNode.addChildNode(model)
        let parts = parts(image: image, isSlim: isSlim)
        for (index, part) in parts.enumerated() {
            let body = SCNNode(geometry: geometry(part, image: image, origin: part.texture, expansion: 0))
            body.simdPosition = SIMD3<Float>(part.center)
            body.eulerAngles = part.angles
            model.addChildNode(body)
            if let origin = part.overlay {
                // In the game the hat extends half a texel beyond the head. Jacket,
                // sleeves and trousers have a quarter-texel clearance.
                let layer = SCNNode(geometry: geometry(part, image: image, origin: origin, expansion: index == 0 ? 0.5 : 0.25))
                layer.renderingOrder = 1
                body.addChildNode(layer)
            }
        }

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 18.5
        camera.position = SCNVector3(0, 0, 60)
        scene.rootNode.addChildNode(camera)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 550
        key.eulerAngles = SCNVector3(-0.55, -0.38, 0)
        scene.rootNode.addChildNode(key)
        return (scene, model, camera)
    }

    private static func parts(image: CGImage, isSlim: Bool) -> [Part] {
        let legacy = image.height == 32
        let armWidth = isSlim ? 3.0 : 4.0
        let armOffset = 4 + armWidth / 2 + 0.40
        let arm = SIMD3(armWidth, 12, 4)
        return [
            Part([8, 8, 8], at: [0, 12, 0], base: CGPoint(x: 0, y: 0),
                 outer: PCLSkinTexture.hasHat(image) ? CGPoint(x: 32, y: 0) : nil, angles: SCNVector3(0, -0.15, 0)),
            Part([8, 12, 4], at: [0, 2, 0], base: CGPoint(x: 16, y: 16), outer: legacy ? nil : CGPoint(x: 16, y: 32)),
            Part(arm, at: [-armOffset, 2, 0], base: CGPoint(x: 40, y: 16), outer: legacy ? nil : CGPoint(x: 40, y: 32),
                 angles: SCNVector3(0, 0, -0.07)),
            Part(arm, at: [armOffset, 2, 0], base: legacy ? CGPoint(x: 40, y: 16) : CGPoint(x: 32, y: 48),
                 outer: legacy ? nil : CGPoint(x: 48, y: 48), mirror: legacy, angles: SCNVector3(0, 0, 0.07)),
            Part([4, 12, 4], at: [-2, -10, 0.38], base: CGPoint(x: 0, y: 16),
                 outer: legacy ? nil : CGPoint(x: 0, y: 32), angles: SCNVector3(-0.065, 0, 0)),
            Part([4, 12, 4], at: [2, -10, -0.38], base: legacy ? CGPoint(x: 0, y: 16) : CGPoint(x: 16, y: 48),
                 outer: legacy ? nil : CGPoint(x: 0, y: 48), mirror: legacy, angles: SCNVector3(0.065, 0, 0))
        ]
    }

    private static func material(image: CGImage, outer: Bool) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = image
        material.diffuse.magnificationFilter = .nearest
        material.diffuse.minificationFilter = .nearest
        material.diffuse.mipFilter = .none
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.writesToDepthBuffer = !outer
        return material
    }

    /// Crop each face before sampling so edges at grazing angles never borrow
    /// pixels from adjacent regions of the atlas. Legacy limbs mirror the UVs.
    private static func geometry(_ part: Part, image: CGImage, origin: CGPoint, expansion: Double) -> SCNGeometry {
        let w = part.size.x, h = part.size.y, d = part.size.z
        let x = w / 2 + expansion, y = h / 2 + expansion, z = d / 2 + expansion
        typealias V = SIMD3<Double>
        // Bottom-left corner, width and height vectors as seen from outside each face.
        let faces: [(corner: V, across: V, up: V, uv: CGRect)] = [
            ([x, -y, z], [0, 0, -2 * z], [0, 2 * y, 0], CGRect(x: d + w, y: d, width: d, height: h)),
            ([-x, -y, -z], [0, 0, 2 * z], [0, 2 * y, 0], CGRect(x: 0, y: d, width: d, height: h)),
            ([-x, -y, z], [2 * x, 0, 0], [0, 2 * y, 0], CGRect(x: d, y: d, width: w, height: h)),
            ([x, -y, -z], [-2 * x, 0, 0], [0, 2 * y, 0], CGRect(x: 2 * d + w, y: d, width: w, height: h)),
            ([-x, y, z], [2 * x, 0, 0], [0, 0, -2 * z], CGRect(x: d, y: 0, width: w, height: d)),
            ([-x, -y, -z], [2 * x, 0, 0], [0, 0, 2 * z], CGRect(x: d + w, y: 0, width: w, height: d))
        ]
        var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], coordinates: [CGPoint] = []
        var elements: [SCNGeometryElement] = [], materials: [SCNMaterial] = []
        for (index, face) in faces.enumerated() {
            let normal = simd_normalize(simd_cross(face.across, face.up))
            let base = Int32(vertices.count)
            let rect = part.mirror && index < 2 ? faces[1 - index].uv : face.uv
            guard let crop = image.cropping(to: rect.offsetBy(dx: origin.x, dy: origin.y)) else { continue }
            for (u, v) in [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)] {
                let point = face.corner + face.across * u + face.up * v
                vertices.append(SCNVector3(point.x, point.y, point.z))
                normals.append(SCNVector3(normal.x, normal.y, normal.z))
                coordinates.append(CGPoint(x: part.mirror ? 1 - u : u, y: 1 - v))
            }
            elements.append(SCNGeometryElement(indices: [base, base + 1, base + 2, base, base + 2, base + 3], primitiveType: .triangles))
            materials.append(material(image: crop, outer: expansion > 0))
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals),
                                             SCNGeometrySource(textureCoordinates: coordinates)], elements: elements)
        geometry.materials = materials
        return geometry
    }
}
