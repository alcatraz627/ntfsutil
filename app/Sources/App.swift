// App.swift
// The running app: an icon in the menu bar that shows the state of the NTFS
// drives at a glance, a panel under it for the everyday actions, and a manager
// window for everything else.
//
// This file only wires things together. The watchers report events, the
// Coordinator decides and acts, and the views draw what it publishes.

import AppKit
import Combine
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var co: Coordinator!
    private var disks: DiskWatcher?
    private let power = PowerWatcher()
    private var status: StatusController!
    private var window: NSWindow?
    private let managerState = ManagerState()
    private var widget: DesktopWidget?
    private var timer: Timer?
    private var watching: Set<AnyCancellable> = []
    private var lockFD: Int32 = -1
    /// Set when macOS has said it is shutting down, restarting or logging out.
    private var systemIsLeaving = false
    private var quitConfirmed = false

    func applicationDidFinishLaunching(_ note: Notification) {
        guard takeSingleInstanceLock() else {
            // Another copy is already in the menu bar. Ask it to show itself and leave.
            DistributedNotificationCenter.default().postNotificationName(.init("io.github.alcatraz627.ntfsutil.show"), object: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        co = Coordinator(store: Store(dir: Store.defaultDir), mounter: SudoMounter(), ops: SystemDiskOps())
        co.notify = { [weak self] title, body in self?.post(title, body) }

        status = StatusController(co: co, openSettings: { [weak self] in self?.openSettings() }) { [weak self] tab in self?.showManager(tab) }
        LookStore.shared.look.apply()
        AppMenu.install(appName: "NTFSUtil", settings: (self, #selector(openSettings)))

        DistributedNotificationCenter.default().addObserver(forName: .init("io.github.alcatraz627.ntfsutil.show"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showManager(.drives) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.systemIsLeaving = true }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }

        widget = DesktopWidget(co: co)

        Task {
            await co.refreshSetup()
            startWatching()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.co.tick() }
        }
    }

    private func startWatching() {
        disks = DiskWatcher()
        disks?.onAppear = { [weak self] facts, atLaunch in
            Task { @MainActor in await self?.co.diskAppeared(facts, trigger: atLaunch ? .appStart : .plug) }
        }
        disks?.onDisappear = { [weak self] id in
            Task { @MainActor in await self?.co.diskDisappeared(id) }
        }
        disks?.onSeen = { [weak self] facts in
            Task { @MainActor in self?.co.diskSeen(facts) }
        }
        disks?.onSeenGone = { [weak self] id in
            Task { @MainActor in self?.co.diskSeenGone(id) }
        }
        disks?.start()

        power.onWillSleep = { [weak self] allow in
            Task { @MainActor in
                await self?.co.willSleep()
                allow()
            }
        }
        power.onDidWake = { [weak self] in
            // Drives take a moment to come back after wake. Until they are
            // looked at again, what is shown is the state from before sleep.
            Task { @MainActor in self?.co.wakeBegan() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Task { @MainActor in await self?.co.didWake() } }
        }
        power.start()
    }

    // ── The manager window ──────────────────────────────────────────────────

    private func showManager(_ tab: ManagerTab?) {
        status.closeMenu()
        if let tab { managerState.tab = tab }
        if window == nil {
            let repo = (Bundle.main.url(forResource: "repo-path", withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let command = repo.isEmpty ? "ntfsutil install-helper" : "bash \"\(repo)/ntfsutil.sh\" install-helper"
            let agent = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/io.github.alcatraz627.ntfsutil.plist")
            let root = ScaledRoot {
                ManagerView(co: self.co, state: self.managerState, installCommand: command, loginItemInstalled: agent)
                    .background(VisualEffect(material: .underWindowBackground).ignoresSafeArea())
            }
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 660),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "NTFSUtil"
            // The translucent backdrop runs up under a see-through title bar.
            w.titlebarAppearsTransparent = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentViewController = NSHostingController(rootView: root)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("manager")
            DockPresence.decorate(w)
            w.center()
            window = w
        }
        Task { await co.refreshSetup(); await co.tick() }
        DockPresence.windowOpened()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Settings is a tab of the one window, on the page that was open last.
    @objc private func openSettings() {
        let page = SettingsKit.settingsPage(in: ManagerView.settings)
        showManager(nil)
        managerState.place = page
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar-only app, with no Dock icon.
        DockPresence.windowClosed()
    }

    /// Clicking the Dock icon with the window closed opens it again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showManager(.drives) }
        return true
    }

    // ── Quitting ────────────────────────────────────────────────────────────

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let co, co.writableCount > 0, !quitConfirmed else { return .terminateNow }
        if !systemIsLeaving {
            let alert = NSAlert()
            let n = co.writableCount
            alert.messageText = n == 1 ? "A drive is open for writing." : "\(n) drives are open for writing."
            alert.informativeText = "While NTFSUtil is not running, drives are not unmounted before the Mac sleeps."
            alert.addButton(withTitle: "Unmount and quit")
            alert.addButton(withTitle: "Quit and leave mounted")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertSecondButtonReturn: return .terminateNow
            case .alertThirdButtonReturn: return .terminateCancel
            default: break
            }
        }
        // Shutdown, restart, logout, or "Unmount and quit": unmount first.
        // The alert has closed and the app is still alive for a while, so say so.
        let notice = QuitNotice.Panel(wait: Coordinator.exitWait)
        notice.showSoon()
        Task {
            await co.unmountAllForExit(wait: Coordinator.exitWait)
            notice.close()
            self.quitConfirmed = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // ── Odds and ends ───────────────────────────────────────────────────────

    private func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Only one copy may run: two would each try to mount the same drive.
    private func takeSingleInstanceLock() -> Bool {
        try? FileManager.default.createDirectory(at: Store.defaultDir, withIntermediateDirectories: true)
        lockFD = open(Store.defaultDir.appendingPathComponent("app.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lockFD >= 0 else { return true }
        return flock(lockFD, LOCK_EX | LOCK_NB) == 0
    }
}
