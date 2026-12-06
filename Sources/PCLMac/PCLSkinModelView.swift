import AppKit
import PCLCore
import SceneKit
import SwiftUI
import simd

/// Release notes shown next to the skin preview. The text ships with the app, so the
/// launch page never waits on the network; edit this to publish the next note.
enum PCLAnnouncement {
    struct Change {
        let title: String
        let detail: String
    }

    static let version = "v0.2.2"
    static let title = "PCL Mac版 0.2.2"
    static let date = "2026 年 11 月 7 日"
    static let summary = "这是 Plain Craft Launcher 的第三方 SwiftUI 重构，原作者为龙腾猫跃。"
    static let changes: [Change] = [
        Change(title: "Java", detail: "优先使用已有的兼容 Java，缺少对应版本时可在启动器内下载安装并继续启动。支持 Azul Zulu 和 Amazon Corretto，安装前校验 SHA-256。"),
        Change(title: "下载", detail: "安装总进度随实际下载更新，「最大线程数」和「速度限制」滑杆各显示五个参考值。"),
        Change(title: "联机", detail: "自动联机可先建房和加入，无需先启动 Minecraft 或填写端口。PCL CE 可加入 PCL Mac 创建的大厅。"),
        Change(title: "语言与地区", detail: "主要界面支持简体中文、English 和跟随系统，下载地区可独立选择。"),
        Change(title: "界面", detail: "更新 PCL Mac 标志和鸣谢页，精简「更多」侧栏。")
    ]
    static let limitation = "Microsoft / Xbox 正版登录暂未实现。安装包要求 macOS 14 或更新版本。"
}

/// Launch-page preview of the currently selected skin, assembled as the player box model.
struct PCLSkinModelPreview: View {
    @EnvironmentObject private var store: LauncherStore
    private static let order: [OfflineSkinModel] = [.automatic, .steve, .alex, .custom]

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                PCLSkinArrowButton(icon: "ChevronLeft", help: "上一个皮肤") { step(-1) }
                model
                PCLSkinArrowButton(icon: "ChevronRight", help: "下一个皮肤") { step(1) }
            }
            VStack(spacing: 8) {
                Text(caption)
                    .font(.custom("PCL English", size: 12).weight(.medium))
                    .foregroundStyle(Color(red: 0.20, green: 0.24, blue: 0.29))
                HStack(spacing: 6) {
                    ForEach(Self.order, id: \.self) { model in
                        Circle()
                            .fill(model == store.offlineSkinModel ? Color.pclBlue : Color.black.opacity(0.16))
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            store.importCustomSkin(from: url)
            return true
        }
    }

    @ViewBuilder private var model: some View {
        if let skin {
            PCLSkinSceneView(image: skin.image, isSlim: skin.isSlim)
                .help("拖动可旋转皮肤模型，也可以把新的 PNG 拖进来替换")
                .frame(width: 240, height: 380)
        } else if store.offlineSkinModel == .custom {
            importZone
        }
    }

    /// Importing happens on the blank area, as in PCL2 and the official launcher; the model type
    /// is detected from the skin itself.
    private var importZone: some View {
        Button { store.chooseCustomSkin() } label: {
            VStack(spacing: 10) {
                PCLIcon("OpenFile").frame(width: 26, height: 26).foregroundStyle(Color.pclBlue)
                Text("点击选择或拖入 PNG 皮肤")
                    .font(.custom("PCL English", size: 13).weight(.medium))
                    .foregroundStyle(Color(red: 0.20, green: 0.24, blue: 0.29))
                Text("支持 64×64 与 64×32")
                    .font(.custom("PCL English", size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.pclBlue.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            }
        }
        .buttonStyle(.plain)
        .help("点击选择 PNG 皮肤，或直接把文件拖到这里")
        .frame(width: 240, height: 380)
    }

    private var caption: String {
        switch store.offlineSkinModel {
        case .automatic: "随机 · \(resolvedName)"
        case .steve: "Steve"
        case .alex: "Alex"
        case .custom: skin == nil ? "自定义（未导入）" : "自定义 · \(store.customSkinIsSlim ? "细臂" : "宽臂")"
        }
    }

    private var resolvedName: String {
        OfflineLogin.skinName(forUUID: OfflineLogin.uuid(for: OfflineLogin.normalizedName(store.preferences.playerName),
                                                         skinModel: store.offlineSkinModel, customSkinIsSlim: store.customSkinIsSlim))
    }

    private var skin: (image: CGImage, isSlim: Bool)? {
        if store.offlineSkinModel == .custom {
            guard store.hasCustomSkin, let image = PCLResources.image(contentsOf: store.customSkinURL) else { return nil }
            return (image, store.customSkinIsSlim)
        }
        guard let url = PCLResources.url(resolvedName, extension: "png", subdirectory: "Skins"),
              let image = PCLResources.image(contentsOf: url) else { return nil }
        return (image, resolvedName == "Alex")
    }

    private func step(_ delta: Int) {
        let order = Self.order
        let index = order.firstIndex(of: store.offlineSkinModel) ?? 0
        store.offlineSkinModel = order[(index + delta + order.count) % order.count]
    }
}

private struct PCLSkinArrowButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            PCLIcon(icon)
                .frame(width: 12, height: 12)
                .foregroundStyle(hovering ? Color.pclBlue : Color.black.opacity(0.45))
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 1) }
                .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
                .scaleEffect(hovering ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}

/// Release notes for the current build, kept next to the skin preview on the launch page.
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

private struct PCLSkinSceneView: NSViewRepresentable {
    let image: CGImage
    let isSlim: Bool

    final class Coordinator {
        var image: CGImage?
        var isSlim: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PCLSkinSceneCanvas {
        let view = PCLSkinSceneCanvas()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        apply(to: view)
        context.coordinator.image = image
        context.coordinator.isSlim = isSlim
        return view
    }

    func updateNSView(_ view: PCLSkinSceneCanvas, context: Context) {
        // Rebuilding on every store update would reset the rotation the user dragged to.
        guard context.coordinator.image !== image || context.coordinator.isSlim != isSlim else { return }
        context.coordinator.image = image
        context.coordinator.isSlim = isSlim
        apply(to: view)
    }

    private func apply(to view: PCLSkinSceneCanvas) {
        let scene = PCLSkinModel.scene(image: image, isSlim: isSlim)
        view.scene = scene
        view.pointOfView = scene.rootNode.childNodes.first { $0.camera != nil }
        view.setModel(scene.rootNode.childNode(withName: PCLSkinModel.modelName, recursively: false))
    }
}

/// Dragging spins the model around its own centre while the camera stays put, so the preview
/// can rotate but never slides.
private final class PCLSkinSceneCanvas: SCNView {
    private var model: SCNNode?
    private var yaw: CGFloat = 0.5
    private var pitch: CGFloat = 0

    func setModel(_ node: SCNNode?) {
        model = node
        node?.eulerAngles = SCNVector3(pitch, yaw, 0)
    }

    override func mouseDragged(with event: NSEvent) {
        yaw += event.deltaX * 0.012
        pitch = min(max(pitch + event.deltaY * 0.012, -1.2), 1.2)
        model?.eulerAngles = SCNVector3(pitch, yaw, 0)
    }
}

private enum PCLSkinModel {
    private struct Part {
        let width: Double
        let height: Double
        let depth: Double
        let center: SIMD3<Double>
        /// Base-layer regions in +x, -x, +z, -z, +y, -y order.
        let faces: [CGRect]
        let overlay: [CGRect]?
    }

    private struct Face {
        /// Corner seen at the texture's bottom-left, plus the directions its width and height run in.
        let origin: SIMD3<Double>
        let width: SIMD3<Double>
        let height: SIMD3<Double>
    }

    static let modelName = "model"

    static func scene(image: CGImage, isSlim: Bool) -> SCNScene {
        let scene = SCNScene()
        let model = node(image: image, isSlim: isSlim)
        model.name = modelName
        scene.rootNode.addChildNode(model)

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 30
        cameraNode.position = SCNVector3(0, 0, 84)
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 550
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 750
        key.eulerAngles = SCNVector3(-0.45, 0.55, 0)
        scene.rootNode.addChildNode(key)
        return scene
    }

    /// The model stands on y = -16 so the camera's orbit pivot stays at its centre.
    private static func node(image: CGImage, isSlim: Bool) -> SCNNode {
        let root = SCNNode()
        for part in parts(isSlim: isSlim, legacy: image.height < 64) {
            var vertices: [SCNVector3] = [], normals: [SCNVector3] = [], coordinates: [CGPoint] = []
            var elements: [SCNGeometryElement] = [], materials: [SCNMaterial] = []
            for (index, face) in corners(width: part.width, height: part.height, depth: part.depth, center: part.center).enumerated() {
                let normal = normalized(cross(face.width, face.height))
                let base = Int32(vertices.count)
                for (u, v) in [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)] {
                    let point = face.origin + face.width * u + face.height * v
                    vertices.append(SCNVector3(point.x, point.y, point.z))
                    normals.append(SCNVector3(normal.x, normal.y, normal.z))
                    // SceneKit measures texture v from the top of the image, while v here runs up the face.
                    coordinates.append(CGPoint(x: u, y: 1 - v))
                }
                elements.append(SCNGeometryElement(indices: [base, base + 1, base + 2, base, base + 2, base + 3], primitiveType: .triangles))
                materials.append(material(image: image, base: part.faces[index], overlay: part.overlay?[index]))
            }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: normals),
                                                 SCNGeometrySource(textureCoordinates: coordinates)], elements: elements)
            geometry.materials = materials
            root.addChildNode(SCNNode(geometry: geometry))
        }
        return root
    }

    private static func parts(isSlim: Bool, legacy: Bool) -> [Part] {
        let armWidth = isSlim ? 3.0 : 4.0
        func part(_ width: Double, _ height: Double, _ depth: Double, origin: (x: Double, y: Double), overlay: (x: Double, y: Double)?,
                  center: SIMD3<Double>) -> Part {
            Part(width: width, height: height, depth: depth, center: center,
                 faces: faceRegions(width: width, height: height, depth: depth, origin: origin),
                 overlay: legacy || overlay == nil ? nil : faceRegions(width: width, height: height, depth: depth, origin: overlay!))
        }
        let armOffset = 4 + armWidth / 2
        return [
            part(8, 8, 8, origin: (0, 0), overlay: (32, 0), center: SIMD3(0, 12, 0)),
            part(8, 12, 4, origin: (16, 16), overlay: (16, 32), center: SIMD3(0, 2, 0)),
            part(armWidth, 12, 4, origin: (40, 16), overlay: (40, 32), center: SIMD3(-armOffset, 2, 0)),
            part(armWidth, 12, 4, origin: legacy ? (40, 16) : (32, 48), overlay: (48, 48), center: SIMD3(armOffset, 2, 0)),
            part(4, 12, 4, origin: (0, 16), overlay: (0, 32), center: SIMD3(-2, -10, 0)),
            part(4, 12, 4, origin: legacy ? (0, 16) : (16, 48), overlay: (0, 48), center: SIMD3(2, -10, 0))
        ]
    }

    /// Skin layout of one box: top and bottom above a right/front/left/back strip.
    private static func faceRegions(width: Double, height: Double, depth: Double, origin: (x: Double, y: Double)) -> [CGRect] {
        let right = CGRect(x: origin.x, y: origin.y + depth, width: depth, height: height)
        let front = CGRect(x: origin.x + depth, y: origin.y + depth, width: width, height: height)
        let left = CGRect(x: origin.x + depth + width, y: origin.y + depth, width: depth, height: height)
        let back = CGRect(x: origin.x + depth * 2 + width, y: origin.y + depth, width: width, height: height)
        // The viewer faces +z, so the model's own right side sits on -x.
        return [left, right, front, back,
                CGRect(x: origin.x + depth, y: origin.y, width: width, height: depth),
                CGRect(x: origin.x + depth + width, y: origin.y, width: width, height: depth)]
    }

    /// Each face is described from outside the box, so textures stay upright and unmirrored.
    private static func corners(width: Double, height: Double, depth: Double, center: SIMD3<Double>) -> [Face] {
        let halfWidth = width / 2, halfHeight = height / 2, halfDepth = depth / 2
        let low = center.y - halfHeight, high = center.y + halfHeight
        let near = center.z + halfDepth, far = center.z - halfDepth
        return [
            Face(origin: SIMD3(center.x + halfWidth, low, near), width: SIMD3(0, 0, -depth), height: SIMD3(0, height, 0)),
            Face(origin: SIMD3(center.x - halfWidth, low, far), width: SIMD3(0, 0, depth), height: SIMD3(0, height, 0)),
            Face(origin: SIMD3(center.x - halfWidth, low, near), width: SIMD3(width, 0, 0), height: SIMD3(0, height, 0)),
            Face(origin: SIMD3(center.x + halfWidth, low, far), width: SIMD3(-width, 0, 0), height: SIMD3(0, height, 0)),
            Face(origin: SIMD3(center.x + halfWidth, high, far), width: SIMD3(-width, 0, 0), height: SIMD3(0, 0, depth)),
            Face(origin: SIMD3(center.x - halfWidth, low, far), width: SIMD3(width, 0, 0), height: SIMD3(0, 0, depth))
        ]
    }

    private static func material(image: CGImage, base: CGRect, overlay: CGRect?) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = face(image: image, base: base, overlay: overlay)
        material.diffuse.magnificationFilter = .nearest
        material.diffuse.minificationFilter = .nearest
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        return material
    }

    /// The outer layer is painted over the base layer, which keeps transparent overlay pixels showing the skin below.
    private static func face(image: CGImage, base: CGRect, overlay: CGRect?) -> CGImage? {
        guard let base = image.cropping(to: base) else { return nil }
        guard let overlay, let layer = image.cropping(to: overlay),
              let context = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return base }
        let bounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        context.draw(base, in: bounds)
        context.draw(layer, in: bounds)
        return context.makeImage() ?? base
    }

    private static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    private static func normalized(_ vector: SIMD3<Double>) -> SIMD3<Double> {
        vector / max(sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z), 0.0001)
    }
}
