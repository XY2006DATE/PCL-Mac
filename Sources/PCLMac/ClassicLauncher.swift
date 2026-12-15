import AppKit
import PCLCore
import SwiftUI

enum ClassicTheme {
    static var blue: Color { ThemePalette.blue }
    static let text = Color(red: 0.35, green: 0.37, blue: 0.39)
    static let panel = Color(red: 0.993, green: 0.993, blue: 1)
    static var background: LinearGradient { ThemePalette.background }
}

struct ClassicHeader: View {
    static let height: CGFloat = 60
    @EnvironmentObject private var store: LauncherStore

    var body: some View {
        ZStack {
            HStack {
                if hasInnerTitle {
                    Button(action: goBack) {
                        HStack(spacing: 14) { PCLIcon("ArrowLeft").frame(width: 18, height: 18); Text(store.text(innerTitle)).lineLimit(1) }
                            .font(.custom("PCL English", size: 18)).foregroundStyle(.white)
                    }.buttonStyle(.plain).padding(.leading, 90)
                } else {
                    let customTitle = store.globalSettings.title
                    let showsBrand = customTitle.isEmpty || customTitle == "PCL"
                    HStack(spacing: 8) {
                        Text(showsBrand ? "PCL" : customTitle)
                            .font(.custom("PCL English", size: 25)).tracking(1)
                        if showsBrand {
                            Text("Mac").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ClassicTheme.blue)
                                .padding(.horizontal, 8).frame(height: 20)
                                .background(.white, in: Capsule())
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.leading, 90)
                }
                Spacer()
            }.foregroundStyle(.white)
            if !hasInnerTitle {
                HStack(spacing: 12.5) {
                    tab("启动", icon: .launch, selected: store.page == .launch) { store.page = .launch }
                    tab("下载", icon: .download, selected: store.page == .downloads) { store.page = .downloads }
                    tab("联机", icon: .online, selected: store.page == .multiplayer) { store.page = .multiplayer }
                    tab("设置", icon: .settings, selected: store.page == .settings) { store.page = .settings }
                    tab("更多", icon: .more, selected: store.page == .activity || store.page == .about) { store.page = .about }
                }
            }
        }
        .frame(height: Self.height)
        .background(ThemePalette.header)
    }

    private var hasInnerTitle: Bool {
        store.page == .library || store.page == .versionSettings ||
            (store.page == .downloads && store.communityState.selectedProject != nil) ||
            (store.page == .activity && store.showsClassicInstallProgress)
    }

    private var innerTitle: String {
        if store.page == .library { return "版本选择" }
        if store.page == .versionSettings { return "版本设置 · \(store.versionSettingsTarget?.id ?? store.preferences.selectedVersion)" }
        if store.page == .activity { return "任务管理" }
        if store.page == .downloads, let project = store.communityState.selectedProject { return project.name }
        return "安装游戏"
    }

    private func goBack() {
        switch store.page {
        case .versionSettings: store.closeVersionSettings()
        case .downloads:
            if store.communityState.selectedProject != nil { store.closeCommunityProject() }
            else { store.backToDownloadList() }
        default: store.page = .launch
        }
    }

    private func tab(_ name: LocalizedStringKey, icon: ClassicTopNavigationIcon, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.image.frame(width: 20, height: 20).scaleEffect(icon.logoScale).accessibilityHidden(true)
                Text(name).font(.custom("PCL English", size: 16))
            }
            .foregroundStyle(selected ? ClassicTheme.blue : .white)
            .padding(.horizontal, store.interfaceLocale.language.languageCode?.identifier == "en" ? 10 : 17.5).frame(height: 34)
            .background(selected ? Color.white : .clear, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

/// FormMain's filled geometries, with MyRadioButton's original per-icon scale.
/// The 20-point box is its 16-point source box at this launcher's 1.25 UI scale.
private enum ClassicTopNavigationIcon: String, CaseIterable {
    case launch = "Launch", download = "Download", online = "Online", settings = "Settings", more = "More"
    var logoScale: CGFloat {
        switch self { case .launch, .download: return 0.9; case .settings: return 1.1; case .more: return 0.93; case .online: return 1.05 }
    }
    private static let templates: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for icon in Self.allCases {
            if let url = PCLResources.url(icon.rawValue, extension: "pdf", subdirectory: "TopNavigation"),
               let image = NSImage(contentsOf: url) {
                image.isTemplate = true
                result[icon.rawValue] = image
            }
        }
        return result
    }()
    @ViewBuilder var image: some View {
        if let template = Self.templates[rawValue] ?? (self == .online ? PCLSourceIcons.image("Online") : nil) { Image(nsImage: template).resizable().renderingMode(.template).scaledToFit() }
        else { Color.clear }
    }
}

struct ClassicLaunchPanel: View {
    @EnvironmentObject private var store: LauncherStore

    @State private var showOfflineSkinSettings = false
    private var account: MicrosoftAccountStore { store.microsoftAccount }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                loginButton(.microsoft, title: "正版登录", icon: "AccountPremium")
                loginButton(.offline, title: "离线模式", icon: "AccountOffline", scale: 0.85)
            }
            .frame(maxWidth: 280)
            .padding(.horizontal, 19).padding(.top, 28)
            .disabled(!store.canSwitchLoginMode)
            Spacer(minLength: 16)
            Group {
                if store.versionModState.isUpdating {
                    VersionModUpdateProgress(state: store.versionModState)
                } else if store.loginMode == .offline {
                    offlineLogin.disabled(!store.canSwitchLoginMode)
                } else {
                    MicrosoftAccountPanel(account: account)
                        .disabled(store.isLaunching || store.isGameRunning)
                }
            }
            .padding(.horizontal, 25).padding(.bottom, 6)
            Spacer(minLength: 28)
            VStack(spacing: 12) {
                Button {
                    if store.isGameRunning { store.page = .activity } else { store.requestLaunch() }
                } label: {
                    VStack(spacing: 5) {
                        HStack(spacing: 8) {
                            if store.isLaunching { ProgressView().controlSize(.mini) }
                            Text(store.text(launchTitle)).font(.custom("PCL English", size: 16))
                        }.foregroundStyle(ClassicTheme.blue)
                        Text(store.text(launchSubtitle)).font(.custom("PCL English", size: 12)).foregroundStyle(.gray).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity).frame(height: 68)
                    .background(Color.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(ClassicTheme.blue, lineWidth: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isBusy || store.scanning || (!store.canLaunchWithCurrentIdentity && store.selectedVersion != nil && !store.isGameRunning))
                HStack(spacing: 12) {
                    outlineButton("版本选择") { store.page = .library }
                    if let version = store.selectedVersion { outlineButton("版本设置") { store.openVersionSettings(version) } }
                }.disabled(store.scanning)
            }.padding(.horizontal, 19).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(ClassicTheme.panel)
    }

    private func loginButton(_ mode: LauncherLoginMode, title: String, icon: String, scale: CGFloat = 1) -> some View {
        let selected = store.loginMode == mode
        return Button {
            if !selected { store.selectLoginMode(mode) }
        } label: {
            HStack(spacing: 8) {
                PCLIcon(icon).frame(width: 20, height: 20).scaleEffect(scale).accessibilityHidden(true)
                Text(store.text(title)).font(.custom("PCL English", size: 16)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? Color.white : ClassicTheme.blue)
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 34)
            .background(ClassicTheme.blue.opacity(selected ? 1 : 0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var offlineLogin: some View {
        VStack(spacing: 18) {
            Button { showOfflineSkinSettings = true } label: {
                PCLSkinAvatar(image: store.offlineSkinImage, isSlim: store.offlineSkinIsSlim)
                    .frame(width: 72, height: 72).contentShape(Rectangle())
                    .shadow(color: ClassicTheme.blue.opacity(0.20), radius: 6)
            }
            .buttonStyle(.plain).help("皮肤设置").accessibilityLabel("皮肤设置")
            .popover(isPresented: $showOfflineSkinSettings) {
                OfflineSkinSettings().frame(width: 398, alignment: .leading).padding(18)
            }
            VStack(spacing: 8) {
                PCLOfflineNameField()
                if let warning = store.offlineNameWarning {
                    Text(store.text(warning)).font(.custom("PCL English", size: 12)).lineSpacing(3)
                        .foregroundStyle(Color(red: 0.74, green: 0.25, blue: 0.23))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(red: 1, green: 0.93, blue: 0.92), in: RoundedRectangle(cornerRadius: 3))
                }
            }
        }
    }

    private var launchTitle: String {
        if store.scanning { return "正在加载" }
        if store.isGameRunning { return "游戏运行中" }
        if store.isLaunching { return "正在启动" }
        return store.selectedVersion == nil ? "下载游戏" : "启动游戏"
    }

    private var launchSubtitle: String {
        if let version = store.installingID { return "正在安装 \(version) · \(Int((store.installProgress?.fraction ?? 0) * 100))%" }
        if store.scanning { return "正在加载中，请稍候" }
        if !store.isGameRunning && store.selectedVersion != nil {
            if store.loginMode == .microsoft && account.isRefreshing { return "正在续期正版会话" }
            if !store.canLaunchWithCurrentIdentity {
                if store.loginMode == .microsoft { return "请先登录正版账号" }
                return store.offlineName.isEmpty ? "请输入游戏用户名" : "请检查游戏用户名"
            }
        }
        return store.selectedVersion?.id ?? "未找到可用的游戏版本"
    }

    private func outlineButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(store.text(name)).font(.custom("PCL English", size: 15)).foregroundStyle(ClassicTheme.text)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.gray.opacity(0.85), lineWidth: 1) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct MicrosoftAccountPanel: View {
    @ObservedObject var account: MicrosoftAccountStore
    @State private var showSkin = false

    var body: some View {
        VStack(spacing: 14) {
            switch account.signInPhase {
            case .idle:
                if let name = account.profileName {
                    player(name)
                } else if account.isConfigured {
                    Button(action: account.signIn) {
                        Label("使用 Microsoft 登录", systemImage: "arrow.up.forward.square")
                            .frame(minWidth: 175, minHeight: 40)
                    }
                    .buttonStyle(PCLActionStyle(highlight: true))
                    Text("登录码将自动复制。\n请在微软网页粘贴并登录自己的账号。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("此版本未配置 Microsoft 登录，请联系启动器开发者。")
                        .foregroundStyle(.secondary)
                }
            case .requestingCode:
                ProgressView("正在请求登录代码…").controlSize(.small)
            case .waitingForPlayer(let code):
                verification(code)
            case .verifyingMinecraft:
                ProgressView("正在验证 Minecraft Java 版游玩资格…").controlSize(.small)
            }
            if account.isSigningIn {
                Button("取消登录", action: account.cancelSignIn)
                    .buttonStyle(.plain).foregroundStyle(Color.pclBlue)
            }
            if let error = account.errorMessage {
                Text(LocalizedStringKey(error)).font(.system(size: 12)).foregroundStyle(.red)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.custom("PCL English", size: 13))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func player(_ name: String) -> some View {
        Button { showSkin = true } label: {
            PCLSkinAvatar(image: account.skinImage, isSlim: account.skinIsSlim)
                .frame(width: 64, height: 64)
                .overlay(alignment: .bottomTrailing) {
                    if account.hasVerifiedSession {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.pclBlue)
                            .font(.system(size: 18)).background(.white, in: Circle())
                    }
                }
        }.buttonStyle(.plain).help("查看 3D 皮肤").accessibilityLabel("查看 3D 皮肤")
        .sheet(isPresented: $showSkin) {
            VStack(spacing: 12) {
                PlayerSkinPreview(account: account, enlarged: true)
                Button("关闭") { showSkin = false }.buttonStyle(PCLActionStyle()).keyboardShortcut(.cancelAction)
            }.padding(20).frame(width: 370).background(ClassicTheme.background)
        }
        Text(verbatim: name).font(.custom("PCL English", size: 19)).textSelection(.enabled)
        if account.isRefreshing {
            ProgressView("正在续期正版会话").controlSize(.small)
        } else if account.hasVerifiedSession {
            Text("已验证 Minecraft Java 版游玩资格").foregroundStyle(.secondary)
        } else {
            Text("启动游戏或联机前会重新验证账号。").foregroundStyle(.secondary)
        }
        Button("退出登录", action: account.signOut).buttonStyle(PCLActionStyle()).disabled(account.isRefreshing)
    }

    @ViewBuilder private func verification(_ code: MicrosoftDeviceCode) -> some View {
        if account.copiedCode {
            Text("代码已复制，请在微软网页粘贴并登录。")
        } else {
            Text("请在微软网页输入以下代码并登录。")
        }
        Text(verbatim: code.userCode)
            .font(.system(size: 24, weight: .semibold, design: .monospaced))
            .textSelection(.enabled)
        if account.errorMessage != nil {
            Text(verbatim: code.verificationURL.absoluteString)
                .font(.system(size: 12)).textSelection(.enabled)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) { actions }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("复制代码", action: account.copyCode).buttonStyle(PCLActionStyle())
        Button("重新打开网页", action: account.openVerificationPage)
            .buttonStyle(PCLActionStyle(highlight: true))
    }
}

struct ClassicSectionSidebar: View {
    @EnvironmentObject private var store: LauncherStore
    @ObservedObject var multiplayer: MultiplayerState

    var body: some View {
        if store.page == .activity && store.showsClassicInstallProgress {
            PCLInstallProgressSidebar()
        } else {
            navigation
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: store.page == .versionSettings ? 4 : 0) {
                    switch store.page {
                    case .versionSettings:
                        instanceRow(.overview, icon: "Overview")
                        instanceRow(.settings, icon: "LaunchSettings", accessory: "Reset", accessoryTitle: "初始化") { store.requestResetVersionSettings() }
                        instanceRow(.modify, icon: "Modify", accessory: "Refresh", accessoryTitle: "刷新") { store.prepareVersionModification(force: true) }
                        instanceRow(.mods, icon: "Mods", accessory: "Refresh", accessoryTitle: "刷新") { store.refreshVersionMods() }
                        instanceRow(.export, icon: "Export", accessory: "Refresh", accessoryTitle: "刷新") { store.refreshVersionExport() }
                    case .library:
                        section("文件夹列表")
                        row(store.gameDirectory.lastPathComponent, icon: nil, active: true) { store.revealGameDirectory() }
                        section("添加或导入")
                        row("添加已有文件夹", icon: "AddFolder") { store.chooseGameDirectory() }.disabled(store.isBusy || store.isGameRunning)
                        row("导入整合包", icon: "ImportPack") { store.chooseModpackArchive() }.disabled(store.isBusy || store.isGameRunning)
                        row("刷新", icon: "Refresh") { Task { await store.refreshLocal() } }
                    case .downloads:
                        row("原版游戏", icon: "Vanilla", active: store.communityState.kind == nil) { store.showVanillaDownloads() }
                        row("导入整合包", icon: "ImportPack") { store.chooseModpackArchive() }.disabled(store.isBusy || store.isGameRunning)
                        section("社区资源")
                        row("Mod", icon: "Mod", active: store.communityState.kind == .mod) { store.openCommunity(.mod) }
                        row("整合包", icon: "Modpack", active: store.communityState.kind == .modpack) { store.openCommunity(.modpack) }
                        row("数据包", icon: "Datapack", active: store.communityState.kind == .datapack) { store.openCommunity(.datapack) }
                        row("资源包", icon: "Resourcepack", active: store.communityState.kind == .resourcepack) { store.openCommunity(.resourcepack) }
                        row("光影包", icon: "Shader", active: store.communityState.kind == .shader) { store.openCommunity(.shader) }
                    case .multiplayer:
                        ForEach(MultiplayerState.Section.allCases, id: \.self) { section in
                            let selected = multiplayer.section == section
                            row(section.rawValue, icon: section.icon, active: selected) { multiplayer.selectSection(section) }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .disabled(multiplayer.isActive)
                        }
                    case .settings:
                        row("启动", icon: "SetupLaunch", active: store.settingsTab == "启动") { store.settingsTab = "启动" }
                        row("个性化", icon: "Personalize", active: store.settingsTab == "个性化") { store.settingsTab = "个性化" }
                        row("其他", icon: "SetupOther", active: store.settingsTab == "其他") { store.settingsTab = "其他" }
                    default:
                        row("关于与鸣谢", icon: "About", active: store.page == .about) { store.page = .about }
                        row("启动日志", icon: "Log", active: store.page == .activity) { store.page = .activity }
                    }
                }.padding(.top, store.page == .versionSettings ? 18 : 15)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).background(ClassicTheme.panel)
    }

    private func section(_ name: String) -> some View {
        Text(store.text(name)).font(.custom("PCL English", size: 12)).foregroundStyle(ClassicTheme.text.opacity(0.6))
            .padding(.leading, 16).padding(.top, 22).padding(.bottom, 5)
    }

    private func row(_ name: String, icon: String?, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { PCLIcon(icon).frame(width: 20, height: 20).scaleEffect(sidebarLogoScale(icon)) }
                Text(store.text(name))
            }.font(.custom("PCL English", size: 14))
                .foregroundStyle(active ? ClassicTheme.blue : ClassicTheme.text)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 23).frame(height: 45)
                .background(active ? ClassicTheme.blue.opacity(0.08) : .clear)
                .overlay(alignment: .leading) { if active { Rectangle().fill(ClassicTheme.blue).frame(width: 3) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// MyListItem's per-page LogoScale values from the original left sidebars.
    private func sidebarLogoScale(_ icon: String) -> CGFloat {
        switch icon {
        case "Mod", "Help", "Tools": return 0.97
        case "Modpack", "About": return 0.98
        case "Datapack": return 0.96
        case "Resourcepack": return 0.81
        case "Shader": return 1.04
        case "SetupLaunch", "SetupOther": return 0.8
        case "Online": return 0.77
        case "Personalize", "Feedback": return 0.9
        case "Vote": return 0.92
        default: return 1
        }
    }

    private func instanceRow(_ tab: VersionSettingsTab, icon: String, accessory: String? = nil,
                             accessoryTitle: String? = nil, accessoryAction: @escaping () -> Void = {}) -> some View {
        PCLInstanceNavigationRow(title: tab.rawValue, icon: icon, selected: store.versionSettingsTab == tab,
                                 accessory: accessory, accessoryTitle: accessoryTitle,
                                 action: { store.selectVersionSettingsTab(tab) }, accessoryAction: accessoryAction)
            .disabled(store.isBusy)
    }
}
