// StatusPanel.swift
// The menu bar icon and the two things that hang from it: a small summary card
// on hover, and the panel of everyday actions on click.
//
// Both are borderless panels placed flush under the icon, the way audio-doctor
// does it, instead of an NSPopover, whose arrow and gap leave the panel floating
// away from the menu bar.

import AppKit
import Combine
import SwiftUI

/// A borderless panel that hangs from the menu bar.
///
/// It can take key, so its controls work, without activating the app. Its top
/// edge stays put once placed, so when the content grows or shrinks the panel
/// extends downward instead of drifting up off the menu bar.
final class AnchoredPanel: NSPanel {
    var onCancel: (() -> Void)?
    var keepsTopEdge = false
    private let interactive: Bool

    init(interactive: Bool) {
        self.interactive = interactive
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        ignoresMouseEvents = !interactive
    }

    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var r = frameRect
        if keepsTopEdge, frame.height > 0, r.height != frame.height { r.origin.y = frame.maxY - r.height }
        super.setFrame(r, display: flag)
    }

    /// Place the panel just below `button`, centred on it but kept on screen.
    func anchor(below button: NSStatusBarButton) {
        guard let bw = button.window, let screen = bw.screen ?? NSScreen.main else { return }
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let size = contentView?.fittingSize ?? frame.size
        let vis = screen.visibleFrame
        let x = min(max(b.midX - size.width / 2, vis.minX + 6), vis.maxX - size.width - 6)
        keepsTopEdge = false
        setFrame(NSRect(x: x, y: b.minY - size.height - 5, width: size.width, height: size.height), display: true)
        keepsTopEdge = true
    }
}

/// The rounded, translucent backdrop every hanging surface sits on, with the
/// hairline edge that keeps it apart from a similar-coloured desktop.
struct PanelSurface: ViewModifier {
    var material: NSVisualEffectView.Material = .popover

    func body(content: Content) -> some View {
        content
            .background(VisualEffect(material: material, cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PT.stroke))
    }
}

extension View {
    func panelSurface(_ material: NSVisualEffectView.Material = .popover) -> some View { modifier(PanelSurface(material: material)) }
}

/// Owns the menu bar icon, the hover card and the click panel.
@MainActor
final class StatusController: NSObject {
    private let co: Coordinator
    private let openManager: (ManagerTab) -> Void
    private let openSettings: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menuPanel = AnchoredPanel(interactive: true)
    private let hoverPanel = AnchoredPanel(interactive: false)
    private lazy var outside = OutsideClick(icon: statusItem) { [weak self] in
        MainActor.assumeIsolated { self?.closeMenu() }
    }
    private var hoverWork: DispatchWorkItem?
    private var watching: Set<AnyCancellable> = []

    init(co: Coordinator, openSettings: @escaping () -> Void, openManager: @escaping (ManagerTab) -> Void) {
        self.co = co
        self.openManager = openManager
        self.openSettings = openSettings
        super.init()
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(clicked)
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
        menuPanel.onCancel = { [weak self] in self?.closeMenu() }
        // A display change can strand an open panel on the wrong screen.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closeMenu()
                self?.hideHover()
            }
        }
        co.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshIcon() }
        }.store(in: &watching)
        refreshIcon()
    }

    // ── The icon ────────────────────────────────────────────────────────────

    private func refreshIcon() {
        let (symbol, words): (String, String)
        switch co.overall {
        case .none: (symbol, words) = ("externaldrive", "NTFSUtil: no NTFS drive connected")
        case .readOnly: (symbol, words) = ("externaldrive", "NTFSUtil: connected read-only")
        case .writable: (symbol, words) = ("externaldrive.fill", "NTFSUtil: a drive is open for writing")
        case .working: (symbol, words) = ("arrow.triangle.2.circlepath", "NTFSUtil: working")
        case .attention: (symbol, words) = ("externaldrive.badge.exclamationmark", "NTFSUtil: a drive needs you")
        case .paused: (symbol, words) = ("pause.circle", "NTFSUtil: automatic mounting paused")
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: words)
            ?? NSImage(systemSymbolName: "externaldrive", accessibilityDescription: words)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.alphaValue = co.overall == .none ? 0.5 : 1
        statusItem.button?.toolTip = nil   // the hover card says it instead
        statusItem.button?.setAccessibilityLabel(words)
    }

    // ── The hover card ──────────────────────────────────────────────────────

    // The names are spelled out because macOS calls these two and Swift would export others.
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
        guard !menuPanel.isVisible else { return }
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.showHover() } }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) {
        hoverWork?.cancel()
        hideHover()
    }

    private func showHover() {
        guard !menuPanel.isVisible, let button = statusItem.button else { return }
        hoverPanel.contentView = NSHostingView(rootView: ScaledRoot { HoverSummary(co: self.co).panelSurface(.toolTip) })
        hoverPanel.anchor(below: button)
        hoverPanel.alphaValue = 0
        hoverPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; hoverPanel.animator().alphaValue = 1 }
    }

    private func hideHover() {
        guard hoverPanel.isVisible else { return }
        hoverPanel.orderOut(nil)
        hoverPanel.contentView = nil
    }

    // ── The click panel ─────────────────────────────────────────────────────

    @objc private func clicked() {
        hoverWork?.cancel()
        hideHover()
        if menuPanel.isVisible { closeMenu() } else if !outside.justClosed { openMenu() }
    }

    /// Open the panel; used by a second launch asking the running copy to show itself.
    func openMenu() {
        guard let button = statusItem.button, !menuPanel.isVisible else { return }
        Task { await co.tick() }
        let view = ScaledRoot {
            MenuPanel(co: self.co,
                      openManager: { [weak self] tab in self?.closeMenu(); self?.openManager(tab) },
                      openSettings: { [weak self] in self?.closeMenu(); self?.openSettings() },
                      quit: { NSApp.terminate(nil) })
                .panelSurface()
                .background(SettingsKit.FirstFocus().frame(width: 0, height: 0).accessibilityHidden(true))
        }
        // The window follows the content's preferred size, so the panel grows
        // and shrinks with it (downward, thanks to keepsTopEdge).
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        menuPanel.contentViewController = host
        menuPanel.anchor(below: button)
        menuPanel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        outside.start()
    }

    func closeMenu() {
        outside.stop()
        guard menuPanel.isVisible else { return }
        menuPanel.orderOut(nil)
        menuPanel.contentViewController = nil
        statusItem.button?.highlight(false)
    }
}
