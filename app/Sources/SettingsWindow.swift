// SettingsWindow.swift
// The Settings window: how drives are mounted, the rule for each known drive,
// the app's own switches, its look, and what it is.
//
// Whether this Mac is ready to write to drives is not a setting. That stays on
// the manager window's Setup tab, where the notices about it lead.

import AppKit
import SwiftUI

/// The theme the owner chose. The text size is `UIScale`.
@MainActor
final class LookStore: ObservableObject {
    static let shared = LookStore()
    @Published var look = SettingsKit.Look(rawValue: UserDefaults.standard.string(forKey: "ui.look") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(look.rawValue, forKey: "ui.look"); look.apply() }
    }
}

extension UISize {
    var kit: SettingsKit.Size { self == .sm ? .small : self == .md ? .medium : .large }
    init(_ s: SettingsKit.Size) { self = s == .small ? .sm : s == .medium ? .md : .lg }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let co: Coordinator
    private var window: NSWindow?
    init(co: Coordinator) { self.co = co }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "NTFSUtil Settings"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentViewController = NSHostingController(rootView: ScaledRoot { SettingsView(co: self.co) })
            w.setContentSize(NSSize(width: 740, height: 560))
            w.center()
            w.setFrameAutosaveName("settings")
            DockPresence.decorate(w)
            window = w
        }
        DockPresence.windowOpened()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { DockPresence.windowClosed() }
}

struct SettingsView: View {
    @ObservedObject var co: Coordinator
    @ObservedObject private var looks = LookStore.shared
    @ObservedObject private var scale = UIScale.shared
    @AppStorage("settingsPage") private var saved = "mounting"
    /// One page whatever was open last, for a picture.
    var fixed: String?

    nonisolated static let pages: [SettingsKit.Page] = [
        .init("mounting", "Mounting", "bolt.horizontal.fill", .orange),
        .init("drives", "Known drives", "externaldrive.fill", .teal),
        .init("general", "General", "gearshape.fill", .gray),
        .init("look", "Look", "paintbrush.fill", .blue),
        .init("about", "About", "info.circle.fill", .indigo),
    ]
    static let facts = SettingsKit.Facts(
        name: "NTFSUtil", line: "Write to NTFS drives, safely",
        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
        repo: URL(string: "https://github.com/alcatraz627/ntfsutil")!,
        places: [.init("App", "app", Bundle.main.bundlePath),
                 .init("Rules", "folder", Store.defaultDir.path),
                 .init("Log", "text.alignleft", "~/Library/Logs/ntfsutil/app.log"),
                 .init("Helper", "lock.shield", "/Library/PrivilegedHelperTools/ntfsutil")])

    var body: some View {
        SettingsKit.Shell(Self.facts, pages: Self.pages, chosen: fixed.map(Binding.constant) ?? $saved,
                          look: $looks.look, size: size, icon: { mark }, back: { waves }) { page in
            switch page {
            case "drives": KnownDrivesPage(co: co)
            case "general": GeneralPage()
            case "look": LookPage(co: co, look: $looks.look, size: size)
            case "about": SettingsKit.About(Self.facts, icon: { mark }, back: { waves }, checker: { SettingsKit.UpdateButton(Self.facts) })
            default: MountingPage(co: co)
            }
        }
        .environment(\.settingsKitScale, UIScale.text)
        .frame(minWidth: sw(660), minHeight: sw(440))
    }

    private var size: Binding<SettingsKit.Size> {
        Binding(get: { UIScale.current.kit }, set: { scale.size = UISize($0) })
    }
    private var mark: some View { LiveMark(co: co) }

    /// One wave as high as the fullest writable drive, one that rises while a drive is being worked on.
    private var waves: some View {
        let full = co.drives.compactMap { d in d.freeBytes.map { 1 - Double($0) / Double(max(d.facts.sizeBytes, 1)) } }.max()
        return SettingsKit.Backdrop(levels: [full ?? 0.15, co.overall == .working ? 0.8 : 0.35], tints: [.systemBlue, .systemTeal])
    }
}

/// The app's mark, with a light for each connected drive: green when it can be
/// written to, amber when it is read-only.
private struct LiveMark: View {
    @ObservedObject var co: Coordinator
    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            RoundedRectangle(cornerRadius: s * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color(nsColor: .fromHex("#3B82C4")), Color(nsColor: .fromHex("#2A5D9F"))],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(Image(systemName: "externaldrive.fill").font(.system(size: s * 0.44, weight: .semibold)).foregroundStyle(.white)
                    .offset(y: co.drives.isEmpty ? 0 : -s * 0.06))
                .overlay(alignment: .bottom) {
                    HStack(spacing: s * 0.06) {
                        ForEach(co.drives.prefix(4)) { d in
                            Circle().fill(d.isWritable ? Color.green : .orange).frame(width: s * 0.1, height: s * 0.1)
                        }
                    }
                    .padding(.bottom, s * 0.1)
                }
        }
        .accessibilityHidden(true)
    }
}

// ── Pages ───────────────────────────────────────────────────────────────────

/// A page whose preview stays put while the controls scroll under it.
private struct PageBody<Preview: View, Content: View>: View {
    @ViewBuilder var preview: Preview
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            preview.padding(.horizontal, sw(20)).padding(.top, PT.gap)
            ScrollView {
                VStack(alignment: .leading, spacing: PT.gap) { content }.padding(.horizontal, sw(20)).padding(.vertical, PT.gap)
            }
        }
    }
}

private struct SettingLine<C: View>: View {
    let name: String, detail: String, symbol: String
    @ViewBuilder var control: C
    var body: some View {
        HStack(spacing: sc(10)) {
            Image(systemName: symbol).font(.kitIcon(13)).foregroundStyle(.secondary).frame(width: si(20))
            VStack(alignment: .leading, spacing: sc(2)) {
                Text(name).font(PT.label)
                Text(detail).font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
    }
}

private struct MountingPage: View {
    @ObservedObject var co: Coordinator
    var body: some View {
        PageBody { PlugPreview(paused: co.paused, rule: co.defaultRule) } content: {
            Card(title: "Automatic mounting", symbol: "bolt.horizontal") {
                SettingLine(name: "Mount drives automatically", detail: "When off, every drive is left read-only until you choose otherwise.", symbol: "bolt.horizontal") {
                    Toggle("Mount drives automatically", isOn: Binding(get: { !co.paused }, set: { on in Task { await co.setPaused(!on) } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Hairline()
                SettingLine(name: "A drive never seen before", detail: "\"Ask each time\" leaves it read-only until you answer once.", symbol: "questionmark.circle") {
                    RulePicker(rule: co.defaultRule, help: "Rule for drives not seen before") { co.setDefaultRule($0) }
                }
            }
        }
    }
}

/// What a new drive does when it is plugged in, with the settings as they are now.
private struct PlugPreview: View {
    let paused: Bool, rule: Rule
    var body: some View {
        let (symbol, words, tone): (String, String, Color) =
            paused ? ("pause.circle", "Read-only", Tone.caution.color)
            : rule == .readWrite ? ("pencil.circle.fill", "Read and write", Tone.good.color)
            : rule == .ignore ? ("eye.slash", "Left alone", Tone.quiet.color)
            : ("lock.circle", rule == .ask ? "Read-only until you answer" : "Read-only", Tone.caution.color)
        HStack(spacing: sc(8)) {
            step("externaldrive.badge.plus", "New drive", .secondary)
            arrow
            step(paused ? "pause.circle" : "bolt.horizontal.circle", paused ? "Mounting is off" : rule.title, .secondary)
            arrow
            step(symbol, words, tone)
        }
        .padding(sc(14)).frame(maxWidth: .infinity)
        .modifier(SettingsKit.Surface())
        .animation(.easeInOut(duration: 0.2), value: words)
        .accessibilityElement(children: .combine)
    }
    private var arrow: some View {
        Image(systemName: "chevron.right").font(.kitIcon(11, weight: .semibold)).foregroundStyle(.tertiary)
    }
    private func step(_ symbol: String, _ words: String, _ tint: Color) -> some View {
        VStack(spacing: sc(6)) {
            Image(systemName: symbol).font(.kitIcon(22)).foregroundStyle(tint).frame(height: si(26))
            Text(words).font(PT.caption).multilineTextAlignment(.center).lineLimit(2)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct KnownDrivesPage: View {
    @ObservedObject var co: Coordinator
    var body: some View {
        PageBody { EmptyView() } content: {
            Card(title: "Rules", symbol: "externaldrive.badge.checkmark") {
                if co.knownDrives.isEmpty {
                    Text("Drives are listed here once they have been plugged in, so their rule can be changed while they are away.")
                        .font(PT.label).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
                }
                ForEach(Array(co.knownDrives.enumerated()), id: \.element.serial) { i, k in
                    if i > 0 { Hairline() }
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: sc(2)) {
                            Text(k.label).font(PT.label)
                            Text("Serial \(k.serial)").font(PT.mono).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        RulePicker(rule: k.rule) { co.setRule($0, serial: k.serial) }
                        Button { co.forget(serial: k.serial) } label: { Image(systemName: "trash").font(.kitIcon(11)) }
                            .buttonStyle(.borderless).tip("Forget this drive and its rule").accessibilityLabel("Forget this drive")
                    }
                    .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
                }
            }
        }
    }
}

private struct GeneralPage: View {
    @AppStorage(DockPresence.switcherKey) private var inSwitcher = DockPresence.switcherDefault
    var body: some View {
        PageBody { EmptyView() } content: {
            Card(title: "Windows", symbol: "macwindow") {
                SettingLine(name: "Show in Dock and app switcher", detail: "While a window is open. macOS shows the two together.", symbol: "dock.rectangle") {
                    Toggle("Show in Dock and app switcher", isOn: $inSwitcher).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: inSwitcher) { DockPresence.apply() }
                }
            }
        }
    }
}

private struct LookPage: View {
    @ObservedObject var co: Coordinator
    @Binding var look: SettingsKit.Look
    @Binding var size: SettingsKit.Size
    var body: some View {
        PageBody {
            // The real hover card, so a change shows on what it changes.
            HoverSummary(co: co).panelSurface().padding(sc(14)).frame(maxWidth: .infinity).modifier(SettingsKit.Surface())
        } content: {
            Card(title: "Look", symbol: "paintbrush") {
                SettingLine(name: "Theme", detail: "System follows the Mac.", symbol: "circle.lefthalf.filled") { SettingsKit.LookPicker($look) }
                Hairline()
                SettingLine(name: "Text size", detail: "The panel, the hover card and both windows.", symbol: "textformat.size") { SettingsKit.SizePicker($size) }
            }
        }
    }
}
