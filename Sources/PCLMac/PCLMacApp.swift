import AppKit
import PCLCore
import SwiftUI

private let launcherWindowID = "launcher"

@main struct PCLMacApp: App {
    init() { PCLResources.registerFont() }
    @StateObject private var store = LauncherStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("PCL Mac版", id: launcherWindowID) {
            LauncherView().environmentObject(store)
                .environment(\.locale, store.interfaceLocale)
                .frame(minWidth: 940, minHeight: 600)
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .topLeading) {
                    PCLWindowChrome().frame(width: 80, height: ClassicHeader.height)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .modifier(LauncherWindowLifecycle(store: store, appDelegate: appDelegate))
        }
        .defaultSize(width: 1080, height: 640)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(store.text("关于 PCL Mac版")) { store.page = .about }.keyboardShortcut("i", modifiers: [.command, .option])
            }
            CommandGroup(after: .newItem) {
                Button(store.text("打开游戏文件夹")) { store.revealGameDirectory() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button(store.text("刷新本地版本")) { Task { await store.refreshLocal() } }.keyboardShortcut("r")
            }
            CommandGroup(replacing: .appSettings) {
                Button(store.text("设置…")) { store.page = .settings }.keyboardShortcut(",")
            }
        }
    }
}

private struct LauncherWindowLifecycle: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let store: LauncherStore
    let appDelegate: AppDelegate

    func body(content: Content) -> some View {
        content.task { [openWindow] in
            appDelegate.attachStore(store, reopenWindow: { openWindow(id: launcherWindowID) })
            await store.start()
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var store: LauncherStore?
    private var pendingLaunchURL: URL?
    private var reopenWindow: (() -> Void)?

    func attachStore(_ store: LauncherStore, reopenWindow: @escaping () -> Void) {
        self.store = store
        self.reopenWindow = reopenWindow
        if let url = pendingLaunchURL {
            pendingLaunchURL = nil
            routeLaunchURL(url, to: store)
            showLauncherWindow(in: .shared)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last(where: { $0.scheme == VersionLaunchRequest.scheme }) else { return }
        guard let store else {
            pendingLaunchURL = url
            return
        }
        showLauncherWindow(in: application)
        routeLaunchURL(url, to: store)
    }

    private func showLauncherWindow(in application: NSApplication) {
        application.activate()
        if let window = application.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            reopenWindow?()
        }
    }

    private func routeLaunchURL(_ url: URL, to store: LauncherStore) {
        do { try store.requestVersionLaunch(VersionLaunchRequest(url: url)) }
        catch { store.report(error) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PCLResources.registerFont()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store?.isLaunching == true {
            let alert = NSAlert()
            alert.messageText = "游戏正在准备启动"
            alert.informativeText = "请等待启动完成后再退出启动器。"
            alert.runModal()
            return .terminateCancel
        }
        if store?.multiplayerState.isActive == true || store?.isGameRunning == true || store?.installingID != nil || store?.versionExportState.isExporting == true || store?.versionModState.mutating == true {
            let alert = NSAlert()
            alert.messageText = "结束当前任务并退出？"
            alert.informativeText = "退出将停止运行中的游戏、关闭联机房间并取消下载。已完成的下载文件会保留。"
            alert.addButton(withTitle: "停止并退出")
            alert.addButton(withTitle: "取消")
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        store?.prepareToQuit()
        return .terminateNow
    }
}

/// Forward SwiftUI's window delegate while supplying the fullscreen presentation policy.
@MainActor final class FullscreenWindowDelegate: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?

    func attach(to window: NSWindow) {
        guard window.delegate !== self else { return }
        var delegate = window.delegate
        while let proxy = delegate as? FullscreenWindowDelegate {
            guard proxy !== self else { return }
            delegate = proxy.original
        }
        original = delegate
        window.delegate = self
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if original?.responds(to: selector) == true { return original }
        return super.forwardingTarget(for: selector)
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        var options = original?.window?(window, willUseFullScreenPresentationOptions: proposedOptions) ?? proposedOptions
        // Keep the Dock and system menu bar's normal fullscreen edge reveal.
        // Only the launcher's separate titlebar overlay is suppressed.
        options.subtract([.autoHideToolbar, .hideMenuBar, .hideDock])
        options.formUnion([.fullScreen, .autoHideMenuBar, .autoHideDock])
        return options
    }
}
