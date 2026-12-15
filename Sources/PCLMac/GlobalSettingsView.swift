import AppKit
import AVFoundation
import PCLCore
import SwiftUI
import UniformTypeIdentifiers

extension GlobalLauncherSettings {
    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "PCLSwiftUI.globalSettings.v1"),
              let value = try? JSONDecoder().decode(Self.self, from: data), (try? value.validate()) != nil else { return Self() }
        return value
    }
    func save() {
        guard (try? validate()) != nil else { return }
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "PCLSwiftUI.globalSettings.v1") }
    }
}

private struct SettingsBackup: Codable {
    var formatVersion = 1
    var launch: LauncherPreferences
    var settings: GlobalLauncherSettings
}

@MainActor extension LauncherStore {
    func applyPersonalization() {
        DownloadPolicy.shared.configure(maximumConcurrent: globalSettings.downloadThreads,
                                        bytesPerSecond: DownloadPolicy.speedBytes(slider: globalSettings.downloadSpeed))
        ThemePalette.apply(globalSettings)
        for window in NSApp.windows where window.title == "PCL Mac版" {
            window.alphaValue = globalSettings.opacity
        }
        if loadedBackgroundPath != globalSettings.backgroundPath {
            backgroundImage = NSImage(contentsOfFile: globalSettings.backgroundPath)
            loadedBackgroundPath = globalSettings.backgroundPath
        }
        musicPlayer?.volume = Float(globalSettings.musicVolume)
    }
    func choosePersonalFile(music: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = music ? [.audio] : [.png, .jpeg, .tiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size < (music ? 200 : 32) * 1024 * 1024 else { throw VersionManagementError.invalidSettings("文件过大，请选择较小的文件。") }
            // Keep selected media in app support, independent of the original file location.
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PCL-SwiftUI/Personalization", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
            if music {
                _ = try AVAudioPlayer(contentsOf: url)
            } else if NSImage(contentsOf: url) == nil { throw VersionManagementError.invalidSettings("无法读取该图片。") }
            try FileManager.default.copyItem(at: url, to: destination)
            if music { musicPlayer?.stop(); musicPlayer = nil; globalSettings.musicPath = destination.path; playMusic() }
            else { globalSettings.backgroundPath = destination.path }
        } catch { errorMessage = error.localizedDescription }
    }
    func playMusic() {
        do {
            if musicPlayer == nil {
                musicPlayer = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: globalSettings.musicPath))
                musicPlayer?.numberOfLoops = -1
            }
            musicPlayer?.volume = Float(globalSettings.musicVolume)
            musicPlayer?.play()
        } catch { errorMessage = "背景音乐无法播放：\(error.localizedDescription)" }
    }
    func applyGameVisibility(started: Bool) {
        if started {
            if globalSettings.visibility == "hide" { NSApp.hide(nil) }
            if globalSettings.visibility == "minimize" { NSApp.windows.first(where: { $0.isVisible })?.miniaturize(nil) }
            if globalSettings.musicPauseInGame { musicPlayer?.pause() }
        } else {
            if globalSettings.visibility == "hide" { NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true) }
            if globalSettings.musicPauseInGame && globalSettings.musicAuto && !globalSettings.musicPath.isEmpty { playMusic() }
        }
    }
    func exportGlobalSettings() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "PCL-Mac-settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Exclude the game directory, Java path and local media locations.
            var launch = preferences
            launch.gamePath = ""; launch.javaPath = ""; launch.selectedVersion = ""
            var settings = globalSettings; settings.backgroundPath = ""; settings.musicPath = ""
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(SettingsBackup(launch: launch, settings: settings)).write(to: url, options: .atomic)
        } catch { errorMessage = error.localizedDescription }
    }
    func importGlobalSettings() {
        guard !isBusy, !isGameRunning else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count < 1024 * 1024 else { throw VersionManagementError.invalidSettings("设置文件过大。") }
            var backup = try JSONDecoder().decode(SettingsBackup.self, from: data)
            guard backup.formatVersion == 1, (256...memoryLimit).contains(backup.launch.memoryMB) else { throw VersionManagementError.invalidSettings("不支持的设置格式或内存值。") }
            try backup.settings.validate()
            var validation = VersionProfileSettings()
            validation.extraJVMArguments = backup.launch.extraJVMArguments
            try validation.validate()
            // Keep filesystem paths local to this installation.
            backup.launch.gamePath = preferences.gamePath
            backup.launch.javaPath = preferences.javaPath; backup.launch.selectedVersion = preferences.selectedVersion
            backup.settings.backgroundPath = globalSettings.backgroundPath; backup.settings.musicPath = globalSettings.musicPath
            preferences = backup.launch; globalSettings = backup.settings
        } catch { errorMessage = error.localizedDescription }
    }
}

struct GlobalSettingsView: View {
    let launchBasics: AnyView
    @State private var showsMicrosoftConfiguration = false
    @EnvironmentObject private var store: LauncherStore
    var body: some View {
        Group {
            switch store.settingsTab {
            case "个性化": personalization
            case "其他": other
            default: launch
            }
        }.font(.custom("PCL English", size: 13))
    }
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 15) {
            Text(store.text(title)).frame(width: 115, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minHeight: 30)
    }
    private func select(_ title: String, _ selection: Binding<String>, _ options: [(String, String)]) -> some View {
        PCLComboBox(title: title, selection: selection, options: options.map { .init(title: $0.0, value: $0.1) }).frame(height: 28)
    }
    private var launch: some View {
        Group {
            PCLCard(title: "启动选项") {
                VStack(spacing: 15) {
                    row("自定义信息") { TextField("PCL", text: $store.globalSettings.customInfo).textFieldStyle(.roundedBorder) }
                    row("启动器可见性") {
                        select("启动器可见性", $store.globalSettings.visibility, [("游戏启动后隐藏，游戏退出后重新打开", "hide"), ("游戏启动后最小化", "minimize"), ("游戏启动后仍保持不变", "keep")])
                    }
                    row("窗口大小") { Toggle("全屏", isOn: $store.globalSettings.fullscreen).toggleStyle(.checkbox) }
                    row("自定义尺寸") {
                        HStack {
                            TextField("宽", value: $store.globalSettings.width, format: .number.grouping(.never)).frame(width: 75)
                            Text("×")
                            TextField("高", value: $store.globalSettings.height, format: .number.grouping(.never)).frame(width: 75)
                        }.textFieldStyle(.roundedBorder).disabled(store.globalSettings.fullscreen)
                    }
                    row("内存分配") { Toggle("自动配置", isOn: $store.globalSettings.memoryAuto).toggleStyle(.checkbox) }
                }
            }
            launchBasics

        }
    }
    private func themeChoices(_ choices: [Int]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 5), alignment: .leading, spacing: 12) {
            ForEach(choices, id: \.self) { index in
                Button { store.globalSettings.theme = index } label: {
                    HStack(spacing: 5) {
                        PCLIcon(store.globalSettings.theme == index ? "CircleFilled" : "Circle").frame(width: 13, height: 13)
                        Text(ThemePalette.names[index]).fixedSize()
                    }.foregroundStyle(store.globalSettings.theme == index ? ClassicTheme.blue : ClassicTheme.text)
                }.buttonStyle(.plain).accessibilityLabel(ThemePalette.names[index]).accessibilityValue(store.globalSettings.theme == index ? "已选择" : "未选择")
            }
        }
    }
    private var personalization: some View {
        Group {
            PCLCard(title: "基础") {
                VStack(spacing: 15) {
                    row("不透明度") { Slider(value: $store.globalSettings.opacity, in: 0.4...1) }
                    row("主题") { themeChoices([0, 1, 2, 3, 4]) }
                    row("隐藏主题") { themeChoices([5, 12, 6, 7, 13, 8, 9, 10, 11, 14]) }
                    if store.globalSettings.theme == 14 {
                        row("色调") { Slider(value: $store.globalSettings.themeHue, in: 0...360) }
                        row("饱和度") { Slider(value: $store.globalSettings.themeSaturation, in: 0...1) }
                        row("亮度") { Slider(value: $store.globalSettings.themeBrightness, in: 0.2...1) }
                    }
                }
            }
            PCLCard(title: "背景图片") {
                VStack(spacing: 15) {
                    row("自适应方式") { select("自适应方式", $store.globalSettings.backgroundFit, [("居中（保持长宽比）", "fit"), ("填满（保持长宽比）", "fill")]) }
                    row("不透明度") { Slider(value: $store.globalSettings.backgroundOpacity, in: 0...1) }
                    row("背景模糊") { Slider(value: $store.globalSettings.backgroundBlur, in: 0...50) }
                    HStack {
                        Button("更改背景图片") { store.choosePersonalFile(music: false) }
                        Button("清空背景图片") { store.globalSettings.backgroundPath = "" }.disabled(store.globalSettings.backgroundPath.isEmpty)
                    }.buttonStyle(PCLActionStyle())
                }
            }
            PCLCard(title: "背景音乐") {
                VStack(spacing: 15) {
                    row("音量") { Slider(value: $store.globalSettings.musicVolume, in: 0...1) }
                    Toggle("打开启动器自动开始播放", isOn: $store.globalSettings.musicAuto).frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("游戏启动后自动暂停播放", isOn: $store.globalSettings.musicPauseInGame).frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button("更改背景音乐") { store.choosePersonalFile(music: true) }
                        Button("播放") { store.playMusic() }.disabled(store.globalSettings.musicPath.isEmpty)
                        Button("暂停") { store.musicPlayer?.pause() }
                        Button("清空") { store.musicPlayer?.stop(); store.musicPlayer = nil; store.globalSettings.musicPath = "" }
                    }.buttonStyle(PCLActionStyle())
                }.toggleStyle(.checkbox)
            }
            PCLCard(title: "标题栏") { row("标题栏文本") { TextField("PCL Mac", text: $store.globalSettings.title).textFieldStyle(.roundedBorder) } }
            PCLCard(title: "主页") {
                VStack(alignment: .leading, spacing: 15) {
                    row("主页内容") { select("主页内容", $store.globalSettings.homeMode, [("空白", "blank"), ("预设", "preset"), ("读取本地文件", "local"), ("联网更新", "network")]) }
                    if store.globalSettings.homeMode == "preset" {
                        row("主页预设") {
                            PCLComboBox(title: "主页预设", selection: $store.globalSettings.homePreset,
                                        options: HomepagePresets.all.enumerated().map { .init(title: $0.element.title, value: $0.offset) }).frame(height: 28)
                        }
                    }
                    if store.globalSettings.homeMode == "network" {
                        row("下载地址") { TextField("https://", text: $store.globalSettings.homeURL).textFieldStyle(.roundedBorder) }
                    }
                    if store.globalSettings.homeMode == "local" {
                        Text("从应用支持目录的 Homepage/Custom.xaml 读取主页。支持常用原版卡片、文字、图片和按钮；复杂 WPF 控件会提示不支持。")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("刷新主页") { store.refreshHomepage() }
                        Button("生成教学文件") { store.generateHomepageTutorial() }
                        Button("打开主页文件夹") { store.openHomepageFolder() }
                    }.buttonStyle(PCLActionStyle())
                    Text("请谨慎使用陌生人提供的主页。联网主页可能加载外部图片，按钮操作仅在点击后执行。")
                        .font(.custom("PCL English", size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }
    private var languageAndRegion: some View {
        PCLCard(title: "语言与地区") {
            VStack(alignment: .leading, spacing: 12) {
                row("界面语言") {
                    PCLComboBox(title: "界面语言", selection: Binding(
                        get: { store.preferences.interfaceLanguage ?? .system },
                        set: { store.preferences.interfaceLanguage = $0 }
                    ), options: InterfaceLanguage.allCases.map { .init(title: $0.label, value: $0) })
                }
                row("下载地区") {
                    let locale = store.interfaceLocale
                    let systemRegion = Locale.autoupdatingCurrent.region?.identifier ?? ""
                    let name = Self.regionName(systemRegion, locale: locale)
                    let systemLabel = name.isEmpty ? store.text("跟随系统") : "\(store.text("跟随系统")) · \(name)"
                    PCLComboBox(title: "下载地区", selection: Binding(
                        get: { store.preferences.downloadRegion ?? "" },
                        set: { store.preferences.downloadRegion = $0.isEmpty ? nil : $0 }
                    ), options: [.init(title: systemLabel, value: "")] + Self.downloadRegions(for: locale))
                    .disabled(store.isBusy)
                }
                Text("下载地区只影响启动器的地区检查。实际下载仍取决于你所在的网络。")
                    .foregroundStyle(.secondary)
                if !store.minecraftDownloadsAvailable {
                    PCLHint(text: store.minecraftDownloadRegionMessage, warning: true)
                }
            }
        }
    }

    private static func downloadRegions(for locale: Locale) -> [PCLComboBoxOption<String>] {
        let common = ["CN", "US", "JP", "GB", "SG", "AU", "CA"]
        let other = Locale.Region.isoRegions.map(\.identifier).filter { !common.contains($0) }
            .sorted { regionName($0, locale: locale).compare(regionName($1, locale: locale), options: .caseInsensitive, locale: locale) == .orderedAscending }
        return (common + other).map { .init(title: regionName($0, locale: locale), value: $0) }
    }

    private static func regionName(_ code: String, locale: Locale) -> String {
        code == "CN" ? InterfaceLanguage.text("中国大陆", locale: locale) : (locale.localizedString(forRegionCode: code) ?? code)
    }

    private func downloadSlider(
        _ title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        marks: [Int],
        label: (Int) -> String
    ) -> some View {
        let sliderValue = Binding<Double>(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Int($0.rounded()) }
        )
        let current = label(value.wrappedValue)
        let markLabels = marks.map(label)

        return row(title) {
            HStack(alignment: .top) {
                VStack(spacing: 3) {
                    Slider(value: sliderValue, in: Double(range.lowerBound)...Double(range.upperBound))
                        .accessibilityLabel(Text(store.text(title)))
                        .accessibilityValue(Text(current))
                    GeometryReader { geometry in
                        ForEach(marks.indices, id: \.self) { index in
                            let position = CGFloat(marks[index] - range.lowerBound)
                                / CGFloat(range.upperBound - range.lowerBound)
                            Text(markLabels[index])
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .position(x: position * geometry.size.width, y: geometry.size.height / 2)
                        }
                    }
                    .frame(height: 16)
                    .padding(.horizontal, 10)
                    .accessibilityHidden(true)
                }
                Text(current)
                    .monospacedDigit()
                    .frame(width: 85, height: 20)
                    .accessibilityHidden(true)
            }
        }
    }

    private func downloadSpeedLabel(_ value: Int) -> String {
        let bytes = DownloadPolicy.speedBytes(slider: value)
        guard bytes > 0 else { return store.text("无限制") }
        let mebibytes = (Double(bytes) / 1_048_576).formatted(
            .number.precision(.fractionLength(0...1)).locale(store.interfaceLocale)
        )
        return "\(mebibytes) M/s"
    }

    private var other: some View {
        Group {
            languageAndRegion
            PCLCard(title: "下载") {
                VStack(spacing: 15) {
                    row("目标文件夹") {
                        HStack { Text(store.preferences.gamePath).lineLimit(2).textSelection(.enabled); Spacer(); Button("更改") { store.chooseGameDirectory() }.disabled(store.isBusy || store.isGameRunning) }
                    }
                    row("版本列表") { Toggle("显示测试版", isOn: $store.preferences.showSnapshots).toggleStyle(.checkbox) }
                    downloadSlider("最大线程数", value: $store.globalSettings.downloadThreads,
                                   range: 1...256, marks: [1, 64, 128, 192, 256], label: String.init)
                    downloadSlider("速度限制", value: $store.globalSettings.downloadSpeed,
                                   range: 0...42, marks: [0, 9, 21, 31, 42], label: downloadSpeedLabel)
                    Text("线程数为所有文件下载共享的并发上限；速度限制为合计下载速度，缓存复制不计入网络流量。官方源及镜像候选仍按下载器规则选择。")
                        .foregroundStyle(.secondary)
                }
            }
            PCLCard(title: "启动器") {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Link("检查更新", destination: URL(string: "https://github.com/XY2006DATE/PCL-Mac/releases/latest")!)
                        Button("导出设置") { store.exportGlobalSettings() }
                        Button("导入设置") { store.importGlobalSettings() }.disabled(store.isBusy || store.isGameRunning)
                    }.buttonStyle(PCLActionStyle())
                    Text("导出仅包含启动和界面设置，不包含账户记录、游戏文件夹、Java 或媒体文件路径。导入保留本机账户和文件位置。")
                        .foregroundStyle(.secondary)
                    Button("打开下载缓存") {
                        let folder = store.gameDirectory.appendingPathComponent("PCL/download-cache")
                        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); NSWorkspace.shared.open(folder) }
                        catch { store.errorMessage = error.localizedDescription }
                    }.buttonStyle(PCLActionStyle())
                }
            }
            PCLCard(title: "调试选项") {
                HStack {
                    Button("启动日志") { store.page = .activity }
                    Button("导出日志") { store.exportLogs() }.disabled(store.logs.isEmpty)
                    Button("Microsoft 应用配置") { showsMicrosoftConfiguration = true }
                        .disabled(store.isBusy || store.isGameRunning || store.microsoftAccount.isSigningIn || store.microsoftAccount.isRefreshing)
                }.buttonStyle(PCLActionStyle())
                .sheet(isPresented: $showsMicrosoftConfiguration) {
                    MicrosoftClientConfigurationSheet(account: store.microsoftAccount)
                }
            }
        }
    }
}

private struct MicrosoftClientConfigurationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: MicrosoftAccountStore
    @State private var draft = ""
    @State private var confirmsAccountChange = false
    @State private var showsSaveError = false

    private var value: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Microsoft 应用配置").font(.custom("PCL English", size: 19)).foregroundStyle(Color.pclBlue)
            Text("输入已获 Minecraft 服务授权的应用程序（客户端）ID。留空时使用应用内置配置（如有）。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("应用程序（客户端）ID", text: $draft)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("应用程序（客户端）ID")
            if showsSaveError, let error = account.errorMessage {
                Text(LocalizedStringKey(error)).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .buttonStyle(PCLActionStyle()).keyboardShortcut(.cancelAction)
                Button("保存配置", action: requestSave)
                    .buttonStyle(PCLActionStyle(highlight: true)).keyboardShortcut(.defaultAction)
                    .disabled(value.caseInsensitiveCompare(account.clientID) == .orderedSame)
            }
        }
        .font(.custom("PCL English", size: 13))
        .padding(25).frame(width: 420)
        .onAppear { draft = account.clientID }
        .onChange(of: draft) { _, _ in showsSaveError = false }
        .alert("修改 Microsoft 应用 ID？", isPresented: $confirmsAccountChange) {
            Button("取消", role: .cancel) {}
            Button("保存应用 ID", action: save)
        } message: {
            Text("更换应用 ID 后，需要重新登录正版账号。")
        }
    }

    private func requestSave() {
        if account.isSignedIn {
            confirmsAccountChange = true
        } else {
            save()
        }
    }

    private func save() {
        if account.saveClientID(value) {
            dismiss()
        } else {
            showsSaveError = true
        }
    }
}
