// SettingsPages.swift
// The pages of the window's Settings tab: how drives are mounted, the rule for
// each known drive, the app's own switches and its look.
//
// Whether this Mac is ready to write to drives is not a setting. That is the
// Setup tab, where the notices about it lead.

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
    private static let pairs: [(UISize, SettingsKit.Size)] = [(.xs, .smallest), (.sm, .small), (.md, .medium), (.lg, .large), (.xl, .largest)]
    var kit: SettingsKit.Size { Self.pairs.first { $0.0 == self }!.1 }
    init(_ s: SettingsKit.Size) { self = Self.pairs.first { $0.1 == s }!.0 }
}

enum AppFacts {
    static let kit = SettingsKit.Facts(
        name: "NTFSUtil", line: "Write to NTFS drives, safely",
        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
        repo: URL(string: "https://github.com/alcatraz627/ntfsutil")!,
        places: [.init("App", "app", Bundle.main.bundlePath),
                 .init("Rules", "folder", Store.defaultDir.path),
                 .init("Log", "text.alignleft", "~/Library/Logs/ntfsutil/app.log"),
                 .init("Helper", "lock.shield", "/Library/PrivilegedHelperTools/ntfsutil")])
}

/// The app's mark, with a light for each connected drive in the colour of its
/// state: green, amber when it needs a look, red for a fault, white when calm.
struct LiveMark: View {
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
                            Circle().fill(Self.light(d)).frame(width: s * 0.1, height: s * 0.1)
                        }
                    }
                    .padding(.bottom, s * 0.1)
                }
        }
        .accessibilityHidden(true)
    }

    static func light(_ d: Drive) -> Color {
        switch d.health { case .good: return .green; case .caution: return .orange; case .bad: return .red; case .quiet: return .white.opacity(0.7) }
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
    let id: String, name: String, detail: String, symbol: String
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
        .setting(id)
        .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
    }
}

struct MountingPage: View {
    @ObservedObject var co: Coordinator

    /// What the switch does. It never closes a drive that is already open for writing.
    static func about(paused: Bool, writable n: Int) -> String {
        guard paused else { return "Off stops automatic mounts for writing. Open drives stay open." }
        return "No automatic mounts for writing." + (n == 0 ? "" : " \(n) \(n == 1 ? "drive" : "drives") still writable.")
    }

    var body: some View {
        PageBody { PlugPreview(paused: co.paused, rule: co.defaultRule, setup: co.setupChecked ? co.setup : .ready) } content: {
            Card(title: "Automatic mounting", symbol: "bolt.horizontal") {
                SettingLine(id: "auto", name: "Mount drives automatically", detail: Self.about(paused: co.paused, writable: co.writableCount), symbol: "bolt.horizontal") {
                    Toggle("Mount drives automatically", isOn: Binding(get: { !co.paused }, set: { on in Task { await co.setPaused(!on) } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Hairline()
                SettingLine(id: "new", name: "A drive never seen before", detail: "\"Ask once\" keeps it read-only until you choose. Your choice is remembered.", symbol: "questionmark.circle") {
                    RulePicker(rule: co.defaultRule, help: "Rule for drives not seen before") { co.setDefaultRule($0) }
                }
            }
        }
    }
}

/// What a new drive does when it is plugged in, with the settings as they are now.
struct PlugPreview: View {
    let paused: Bool, rule: Rule, setup: SetupState

    /// The answer the app itself would give for a healthy drive.
    var outcome: (symbol: String, words: String, tone: Tone) {
        let healthy = VolumeFacts(diskID: "", serial: "new", label: "", sizeBytes: 1, bus: "USB", isInternal: false, isWritableMedia: true, wholeDisk: "")
        switch Engine.decide(Situation(facts: healthy, rule: rule, trigger: .plug, paused: paused, setup: setup)) {
        case .mountForWriting: return ("pencil.circle.fill", "Read and write", .good)
        case .leaveAlone: return ("eye.slash", "Left alone", .quiet)
        case .readOnly(.paused): return ("pause.circle", "Read-only", .caution)
        case .readOnly(.awaitingAnswer): return ("lock.circle", "Read-only until you choose", .caution)
        case .readOnly(let b): return ("lock.circle", b?.short ?? "Read-only", .caution)
        }
    }

    var body: some View {
        let (symbol, words, tone) = outcome
        HStack(spacing: sc(8)) {
            step("externaldrive.badge.plus", "New drive", .secondary)
            arrow
            step(paused ? "pause.circle" : "bolt.horizontal.circle", paused ? "Mounting is off" : rule.title, .secondary)
            arrow
            step(symbol, words, tone.color)
        }
        .padding(sc(14)).frame(maxWidth: .infinity)
        .modifier(SettingsKit.Surface())
        .animation(Motion.slow, value: words)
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

struct KnownDrivesPage: View {
    @ObservedObject var co: Coordinator
    @State private var forgetting: (serial: String, label: String, rule: Rule)?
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
                    let here = co.attached(k.serial)
                    HStack(spacing: sc(12)) {
                        VStack(alignment: .leading, spacing: sc(2)) {
                            Text(k.label).font(PT.label)
                            Text("Serial \(k.serial)").font(PT.mono).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        // A drive that is in acts on a new rule now, so its state is beside it.
                        if let d = here.first { StateBadge(drive: d) } else { Text("On next connection").font(PT.caption).foregroundStyle(.secondary) }
                        RulePicker(rule: k.rule, help: here.isEmpty ? "What to do when it is next plugged in" : "Takes effect now") { r in
                            Task { await co.choose(r, serial: k.serial) }
                        }
                        .disabled(here.contains(where: \.inMotion))
                        IconButton(symbol: "trash", label: "Forget \(k.label)", help: "Forget this drive and its rule") { forgetting = k }
                    }
                    .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
                }
            }
            .setting("rules")
        }
        .confirmationDialog("Forget \(forgetting?.label ?? "this drive")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { k in
            Button("Forget", role: .destructive) { co.forget(serial: k.serial) }
            Button("Cancel", role: .cancel) {}
        } message: { k in
            Text("Its rule now: \(k.rule.title). When it is next plugged in it gets the rule for a new drive: \(co.defaultRule.title).")
        }
    }
}

struct GeneralPage: View {
    @AppStorage(DockPresence.switcherKey) private var inSwitcher = DockPresence.switcherDefault
    var body: some View {
        PageBody { EmptyView() } content: {
            Card(title: "Windows", symbol: "macwindow") {
                SettingLine(id: "dock", name: "Show in Dock and app switcher", detail: "While a window is open. macOS shows the two together.", symbol: "dock.rectangle") {
                    Toggle("Show in Dock and app switcher", isOn: $inSwitcher).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: inSwitcher) { DockPresence.apply() }
                }
            }
        }
    }
}

struct LookPage: View {
    @ObservedObject var co: Coordinator
    @Binding var look: SettingsKit.Look
    @Binding var size: SettingsKit.Size
    @Environment(\.colorScheme) private var scheme
    /// A drive with a warning and its actions, made up, so there is something to judge.
    private static let example = Fixtures.make("hibernated")
    private var words: String {
        let dark = scheme == .dark ? "Dark" : "Light"
        return "Example, \(look == .system ? "System (\(dark))" : look.title), \(size.title) text"
    }
    var body: some View {
        PageBody { EmptyView() } content: {
            Card(title: "Look", symbol: "paintbrush") {
                SettingLine(id: "theme", name: "Theme", detail: "System follows the Mac.", symbol: "circle.lefthalf.filled") { SettingsKit.LookPicker($look) }
                Hairline()
                SettingLine(id: "size", name: "Text size", detail: "The panel, the hover card and this window.", symbol: "textformat.size") { SettingsKit.SizePicker($size) }
            }
            // The real panel, so a change shows on what it changes. It cannot be clicked.
            if let example = Self.example {
                Card(title: words, symbol: "eye") {
                    MenuPanel(co: example).panelSurface().padding(sc(14)).frame(maxWidth: .infinity)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }
}
