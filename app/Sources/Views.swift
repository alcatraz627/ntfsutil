// Views.swift
// What the owner looks at: the panel under the menu bar icon, and the manager
// window with its Drives, Activity and Setup tabs.
//
// Both draw from the same Coordinator and share one description of a drive
// (its state word, its colour, its reason, its actions), so the small surface
// and the large one can never disagree about what a drive is doing.

import AppKit
import SwiftUI

// ── How a drive is described ────────────────────────────────────────────────

extension Drive {
    /// The one-word state and its colour.
    var chip: (text: String, tone: Tone, symbol: String?) {
        if unresponsive { return ("Not responding", .bad, nil) }
        switch phase {
        case .writable: return ("Writable", .good, nil)
        case .mounting: return ("Mounting", .caution, nil)
        case .unmounting: return ("Unmounting", .caution, nil)
        case .safeToUnplug: return ("Safe to unplug", .good, "checkmark.circle.fill")
        case .driverReadOnly: return ("Read-only", .caution, nil)
        case .readOnly(let b):
            guard let b else { return ("Read-only", .quiet, nil) }
            switch b {
            case .heldByOwner, .paused: return ("Read-only", .quiet, nil)
            case .awaitingAnswer: return ("New drive", .caution, "questionmark.circle.fill")
            case .unclosedSession, .driverStopped, .mountFailed, .unreadable: return ("Read-only", .bad, nil)
            default: return ("Read-only", .caution, nil)
            }
        }
    }

    var isWritable: Bool { if case .writable = phase { return true }; return false }
    var isDriverMounted: Bool {
        switch phase { case .writable, .driverReadOnly: return true; default: return false }
    }
    var inMotion: Bool {
        switch phase { case .mounting, .unmounting: return true; default: return isBusy }
    }

    /// Size and free space, as far as they are known.
    var capacity: String {
        let total = sizeText(facts.sizeBytes)
        if let free = freeBytes { return "\(sizeText(free)) free of \(total)" }
        return total
    }

    /// Whether a click can try a write mount now, and under what name.
    var mountOffer: (title: String, risky: Bool)? {
        guard case .readOnly(let b) = phase, !isBusy else { return nil }
        switch b {
        case .unclosedSession, .driverStopped: return ("Mount for writing anyway", true)
        case .hibernated, .dirty, .writeProtected, .unreadable, .setupMissing, .setupOutdated,
             .driverUnproven, .fuseMissing, .fuseUnsafe, .twinMounted, .awaitingAnswer:
            return nil
        default: return ("Mount for writing", false)
        }
    }

    var offersQuickCheck: Bool {
        guard case .readOnly(let b) = phase, !isBusy, let b else { return false }
        return [.unclosedSession, .driverStopped, .dirty, .hibernated].contains(b)
    }
}

/// The spinner that stands in for the state dot while something is in motion.
struct StateBadge: View {
    let drive: Drive
    var body: some View {
        let c = drive.chip
        HStack(spacing: sc(5)) {
            if drive.inMotion {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: si(10), height: si(10))
                Text(c.text).font(PT.strong)
            } else {
                StateChip(text: c.text, tone: c.tone, symbol: c.symbol)
            }
        }
    }
}

/// The reason a drive is not writable, and what clears it.
struct ReasonLines: View {
    let blocker: Blocker
    let tone: Tone
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(6)) {
            Image(systemName: tone == .bad ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.kitIcon(10.5)).foregroundStyle(tone.color)
            VStack(alignment: .leading, spacing: sc(2)) {
                Text(blocker.sentence).font(PT.label).fixedSize(horizontal: false, vertical: true)
                Text(blocker.fix).font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The red line a drive grows when an action did not work, with a way to clear it.
struct FailureLine: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(6)) {
            Image(systemName: "exclamationmark.triangle.fill").font(.kitIcon(10.5))
            Text(text).font(PT.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark").font(.kitIcon(9, weight: .semibold)) }
                .buttonStyle(.borderless).help("Dismiss")
        }
        .foregroundStyle(Tone.bad.color)
    }
}

// ── Actions ─────────────────────────────────────────────────────────────────

/// Every action offered for one drive, in the order of how often it is wanted.
struct DriveActions: View {
    @ObservedObject var co: Coordinator
    let drive: Drive
    var compact = false
    @State private var confirmRisk = false
    @State private var confirmForce = false

    var body: some View {
        let id = drive.id
        Flow(spacing: sc(6)) {
            if case .readOnly(.awaitingAnswer) = drive.phase {
                KitButton(title: "Always mount for writing", symbol: "pencil", help: "Mount this drive for reading and writing now, and every time it is plugged in") { run { await co.answer(id, rule: .readWrite) } }
                KitButton(title: "Keep read-only", symbol: "lock", help: "Leave this drive read-only every time") { run { await co.answer(id, rule: .readOnly) } }
                if !compact {
                    KitButton(title: "Ignore this drive", symbol: "eye.slash", help: "Never show or touch this drive. It can be brought back from Setup") { run { await co.answer(id, rule: .ignore) } }
                }
            } else {
                if drive.isWritable {
                    KitButton(title: "Eject", symbol: "eject", help: "Unmount, eject, and say when it is safe to unplug") { run { await co.eject(id) } }
                    KitButton(title: "Unmount", symbol: "lock", help: "Stop writing and go back to read-only. It stays that way until plugged in again") { run { await co.unmount(id) } }
                } else if let offer = drive.mountOffer {
                    KitButton(title: offer.title, symbol: offer.risky ? "exclamationmark.triangle" : "pencil", role: offer.risky ? .bad : .quiet,
                              help: offer.risky ? "Write to a drive whose last session never closed" : "Mount this drive for reading and writing") {
                        if offer.risky { confirmRisk = true } else { run { await co.mountForWriting(id) } }
                    }
                }
                if drive.offersQuickCheck {
                    KitButton(title: "Quick check", symbol: "stethoscope", help: "Look at the drive without changing it. Not a full check") { run { await co.quickCheck(id) } }
                }
                if !drive.isWritable, drive.phase != .safeToUnplug, drive.phase != .unmounting, drive.phase != .mounting {
                    KitButton(title: "Eject", symbol: "eject", help: "Eject so it is safe to unplug") { run { await co.eject(id) } }
                }
                if drive.mountPoint != nil {
                    KitButton(title: "Show in Finder", symbol: "folder", help: "Open the drive's folder") { co.reveal(id) }
                }
                // Offered only once an ordinary unmount has failed or the drive
                // has stopped answering, never as a first choice.
                if !compact, drive.isDriverMounted, drive.failure != nil || drive.unresponsive {
                    KitButton(title: "Force unmount", symbol: "bolt.trianglebadge.exclamationmark", role: .bad,
                              help: "Unmount even though files are open. Unsaved changes in those files are lost") { confirmForce = true }
                }
            }
        }
        .disabled(drive.inMotion)
        .confirmationDialog("Mount \(drive.facts.displayName) for writing anyway?", isPresented: $confirmRisk, titleVisibility: .visible) {
            Button("Mount for writing anyway", role: .destructive) { run { await co.mountForWriting(id, acceptRisk: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its last write session never closed, so some files may be incomplete. Writing more can make that worse. Checking it on Windows first is the safe choice.")
        }
        .confirmationDialog("Force unmount \(drive.facts.displayName)?", isPresented: $confirmForce, titleVisibility: .visible) {
            Button("Force unmount", role: .destructive) { run { await co.unmount(id, force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Files on it are still open. Anything those apps have not saved to the drive yet is lost.")
        }
    }

    private func run(_ work: @escaping () async -> Void) { Task { await work() } }
}

// ── The panel under the menu bar icon ───────────────────────────────────────

/// One line that says how things stand overall, with a coloured dot. Shared by
/// the panel header and the hover card so the two never disagree.
struct StatusLine: View {
    @ObservedObject var co: Coordinator

    var body: some View {
        let (text, tone) = summary
        HStack(spacing: sc(5)) {
            Circle().fill(tone.color).frame(width: si(6), height: si(6))
            Text(text).font(PT.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }

    private var summary: (String, Tone) {
        let n = co.drives.count
        let w = co.writableCount
        let drives = n == 1 ? "1 drive" : "\(n) drives"
        switch co.overall {
        case .attention:
            let bad = co.drives.contains { $0.chip.tone == .bad }
            return (co.setup.ready ? "\(drives), one needs you" : "\(drives), setup not finished", bad ? .bad : .caution)
        case .working: return ("Working…", .caution)
        case .paused: return (n == 0 ? "Auto-mount paused" : "\(drives), auto-mount paused", .quiet)
        case .none: return (co.setup.ready ? "No drive connected" : "Setup not finished", co.setup.ready ? .quiet : .caution)
        case .writable: return (w == n ? "\(drives), writable" : "\(drives), \(w) writable", .good)
        case .readOnly: return (co.setup.ready ? "\(drives), read-only" : "\(drives), read-only until setup", .caution)
        }
    }
}

/// The app's mark: a drive in a rounded tile.
struct AppMark: View {
    var size: CGFloat = 28
    var body: some View {
        RoundedRectangle(cornerRadius: si(size) * 0.26, style: .continuous)
            .fill(LinearGradient(colors: [Color(nsColor: .fromHex("#3B82C4")), Color(nsColor: .fromHex("#2A5D9F"))],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: si(size), height: si(size))
            .overlay(Image(systemName: "externaldrive.fill").font(.kitIcon(size * 0.46, weight: .semibold)).foregroundStyle(.white))
    }
}

/// A one-line notice with a coloured edge, optionally opening somewhere.
struct NoticeCard: View {
    let symbol: String
    let text: String
    let tone: Tone
    var action: (() -> Void)? = nil

    var body: some View {
        let row = HStack(alignment: .center, spacing: sc(8)) {
            Capsule().fill(tone.color).frame(width: 3, height: sc(18))
            Image(systemName: symbol).font(.kitIcon(11, weight: .semibold)).foregroundStyle(tone.color)
            Text(text).font(PT.caption).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if action != nil {
                Image(systemName: "chevron.right").font(.kitIcon(9, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .panelCard(padding: sc(8))
        if let action {
            Button(action: action) { row.contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            row
        }
    }
}

struct PanelCard: ViewModifier {
    var padding: CGFloat
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: PT.radius + 2, style: .continuous).fill(PT.card))
            .overlay(RoundedRectangle(cornerRadius: PT.radius + 2, style: .continuous).strokeBorder(PT.stroke))
    }
}

extension View {
    func panelCard(padding: CGFloat = sc(10)) -> some View { modifier(PanelCard(padding: padding)) }
}

struct MenuPanel: View {
    @ObservedObject var co: Coordinator
    var openManager: (ManagerTab) -> Void = { _ in }
    var quit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: sc(8)) {
            header.padding(.bottom, sc(2))
            if let b = co.setup.blocker {
                NoticeCard(symbol: "wrench.and.screwdriver.fill", text: b.sentence, tone: .caution) { openManager(.setup) }
                    .help("Open Setup")
            }
            if co.drives.isEmpty {
                HStack(spacing: sc(10)) {
                    Image(systemName: "cable.connector").font(.kitIcon(16)).foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: sc(2)) {
                        Text("No NTFS drive connected").font(PT.strong)
                        Text("Plug one in and it shows up here.").font(PT.caption).foregroundStyle(.secondary)
                    }
                }
                .panelCard()
            }
            ForEach(co.drives) { d in driveCard(d) }
            footer.padding(.top, sc(2))
        }
        .padding(sc(12))
        .frame(width: sw(360))
        .animation(.easeOut(duration: 0.18), value: co.drives.map(\.id))
    }

    private var header: some View {
        HStack(spacing: sc(9)) {
            AppMark()
            VStack(alignment: .leading, spacing: sc(1)) {
                Text("NTFSUtil").font(PT.title)
                StatusLine(co: co)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: sc(1)) {
                Toggle("Auto-mount", isOn: Binding(get: { !co.paused }, set: { on in Task { await co.setPaused(!on) } }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                Text("Auto-mount").font(.kit(9)).foregroundStyle(.tertiary)
            }
            .help(co.paused ? "Auto-mount is off: drives stay read-only until you choose"
                  : "Auto-mount is on: drives follow their rule when plugged in")
        }
    }

    private func driveCard(_ d: Drive) -> some View {
        VStack(alignment: .leading, spacing: sc(6)) {
            HStack(alignment: .center, spacing: sc(8)) {
                Image(systemName: d.isWritable ? "externaldrive.fill" : "externaldrive")
                    .font(.kitIcon(13)).foregroundStyle(d.isWritable ? Tone.good.color : .secondary).frame(width: si(20))
                VStack(alignment: .leading, spacing: sc(1)) {
                    Text(d.facts.displayName).font(PT.strong).lineLimit(1)
                    Text(d.capacity).font(PT.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                StateBadge(drive: d)
            }
            // A reason that is about this Mac's setup is already said once, above.
            if let b = d.blocker, Engine.needsOwner(b), b != co.setup.blocker {
                ReasonLines(blocker: b, tone: d.chip.tone == .bad ? .bad : .caution)
            }
            if d.unresponsive { ReasonLines(blocker: .notResponding, tone: .bad) }
            if let f = d.failure { FailureLine(text: f) { co.dismissFailure(d.id) } }
            DriveActions(co: co, drive: d, compact: true)
        }
        .panelCard()
    }

    private var footer: some View {
        HStack(spacing: sc(4)) {
            KitButton(title: "Manager", symbol: "macwindow", help: "Open the manager window: every action, the activity log and setup") { openManager(.drives) }
            if co.drives.count > 1 {
                KitButton(title: "Eject all", symbol: "eject", help: "Unmount and eject every NTFS drive") { Task { await co.ejectAll() } }
            }
            Spacer()
            IconButton(symbol: "list.bullet.rectangle", help: "Activity: every mount, unmount and refusal") { openManager(.activity) }
            IconButton(symbol: "gearshape", help: "Setup and rules") { openManager(.setup) }
            IconButton(symbol: "power", help: "Quit NTFSUtil") { quit() }
        }
    }
}

/// The card shown while the pointer rests on the menu bar icon: the state of
/// each drive at a glance, without a click.
struct HoverSummary: View {
    @ObservedObject var co: Coordinator

    var body: some View {
        VStack(alignment: .leading, spacing: sc(6)) {
            HStack(spacing: sc(8)) {
                AppMark(size: 22)
                VStack(alignment: .leading, spacing: sc(1)) {
                    Text("NTFSUtil").font(PT.strong)
                    StatusLine(co: co)
                }
            }
            .padding(.bottom, sc(2))
            if let b = co.setup.blocker {
                Text(b.sentence).font(PT.caption).foregroundStyle(Tone.caution.color).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(co.drives) { d in
                HStack(spacing: sc(8)) {
                    Text(d.facts.displayName).font(PT.caption).lineLimit(1)
                    Spacer(minLength: sc(12))
                    StateChip(text: d.chip.text, tone: d.chip.tone, symbol: d.chip.symbol)
                }
            }
        }
        .padding(sc(10))
        .frame(width: sw(260))
    }
}

/// A small borderless symbol button with a hover highlight.
struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.kitIcon(12, weight: .medium))
                .frame(width: si(24), height: si(22))
                .background(RoundedRectangle(cornerRadius: sc(5)).fill(Color.secondary.opacity(hover && enabled ? 0.18 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(!enabled ? Color.secondary.opacity(0.35) : hover ? Color.primary : Color.secondary)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// ── The manager window ──────────────────────────────────────────────────────

enum ManagerTab: String, CaseIterable, Identifiable {
    case drives, activity, setup
    var id: String { rawValue }
    var title: String { switch self { case .drives: return "Drives"; case .activity: return "Activity"; case .setup: return "Setup" } }
    var symbol: String { switch self { case .drives: return "externaldrive"; case .activity: return "list.bullet.rectangle"; case .setup: return "wrench.and.screwdriver" } }
}

final class ManagerState: ObservableObject {
    @Published var tab: ManagerTab = .drives
}

struct ManagerView: View {
    @ObservedObject var co: Coordinator
    @ObservedObject var state: ManagerState
    /// The command that installs the privileged helper, shown in Setup.
    var installCommand = "ntfsutil install-helper"
    var loginItemInstalled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: sc(4)) {
                ForEach(ManagerTab.allCases) { t in
                    Button { state.tab = t } label: {
                        HStack(spacing: sc(5)) {
                            Image(systemName: t.symbol).font(.kitIcon(11.5, weight: .medium))
                            Text(t.title).font(PT.strong)
                        }
                        .padding(.horizontal, sc(10)).padding(.vertical, sc(6))
                        .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(state.tab == t ? 0.10 : 0)))
                        .foregroundStyle(state.tab == t ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.plain).help(t.title)
                }
                Spacer()
                if co.paused { StateChip(text: "Automatic mounting paused", tone: .quiet, symbol: "pause.circle") }
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, sc(8))
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: PT.gap) {
                    if state.tab != .setup, let b = co.setup.blocker { SetupBanner(blocker: b) { state.tab = .setup } }
                    switch state.tab {
                    case .drives: DrivesTab(co: co)
                    case .activity: ActivityTab(co: co)
                    case .setup: SetupTab(co: co, installCommand: installCommand, loginItemInstalled: loginItemInstalled)
                    }
                }
                .padding(PT.rowH)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: sw(640), minHeight: sc(420))
    }
}

struct SetupBanner: View {
    let blocker: Blocker
    let open: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(8)) {
            Image(systemName: "wrench.and.screwdriver.fill").font(.kitIcon(11)).foregroundStyle(Tone.caution.color)
            VStack(alignment: .leading, spacing: sc(2)) {
                Text(blocker.sentence).font(PT.label).fixedSize(horizontal: false, vertical: true)
                Text("Until then, drives are mounted read-only.").font(PT.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            KitButton(title: "Open Setup", symbol: "arrow.right.circle", action: open)
        }
        .padding(sc(10))
        .background(RoundedRectangle(cornerRadius: PT.radius).fill(Tone.caution.color.opacity(0.12)))
    }
}

struct DrivesTab: View {
    @ObservedObject var co: Coordinator
    var body: some View {
        if co.drives.isEmpty {
            VStack(alignment: .leading, spacing: sc(4)) {
                Text("No NTFS drive is connected.").font(PT.title)
                Text("Plug one in and it appears here. Drives in other formats are left to macOS.")
                    .font(PT.label).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, sc(24))
        }
        ForEach(co.drives) { d in DriveCard(co: co, drive: d) }
    }
}

struct DriveCard: View {
    @ObservedObject var co: Coordinator
    let drive: Drive

    var body: some View {
        VStack(alignment: .leading, spacing: sc(9)) {
            HStack(alignment: .firstTextBaseline, spacing: sc(8)) {
                Image(systemName: drive.isWritable ? "externaldrive.fill" : "externaldrive").font(.kitIcon(14))
                    .foregroundStyle(.secondary)
                Text(drive.facts.displayName).font(PT.title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                StateBadge(drive: drive)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: sc(12), verticalSpacing: sc(4)) {
                fact("Space", drive.capacity)
                fact("Connection", "\(drive.facts.bus.isEmpty ? "External" : drive.facts.bus), \(drive.facts.diskID)")
                fact("Folder", drive.mountPoint ?? "Not mounted", mono: drive.mountPoint != nil)
                GridRow {
                    Text("Your rule").font(PT.caption).foregroundStyle(.secondary)
                    // Choosing a rule for a drive that is attached acts on it now:
                    // "Read only" on a writable drive unmounts it straight away.
                    RulePicker(rule: drive.rule) { r in Task { await co.answer(drive.id, rule: r) } }
                        .disabled(drive.facts.serial == nil || drive.inMotion)
                }
            }
            // A reason that is about this Mac's setup is already said once, in the banner.
            if let b = drive.blocker, b != co.setup.blocker, b != .heldByOwner || drive.failure == nil {
                ReasonLines(blocker: b, tone: drive.chip.tone == .bad ? .bad : (Engine.needsOwner(b) ? .caution : .quiet))
            }
            if drive.unresponsive { ReasonLines(blocker: .notResponding, tone: .bad) }
            if drive.stayedThroughSleep {
                Text("Stayed mounted through sleep because files were open.").font(PT.caption).foregroundStyle(Tone.caution.color)
            }
            if let n = drive.note {
                Text(n).font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let f = drive.failure { FailureLine(text: f) { co.dismissFailure(drive.id) } }
            if let lines = drive.checkResult {
                VStack(alignment: .leading, spacing: sc(3)) {
                    Text("Quick check").font(PT.section).foregroundStyle(.secondary)
                    ForEach(lines, id: \.self) { Text($0).font(PT.caption).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(sc(8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(0.05)))
            }
            DriveActions(co: co, drive: drive)
        }
        .padding(sc(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
    }

    private func fact(_ name: String, _ value: String, mono: Bool = false) -> some View {
        GridRow {
            Text(name).font(PT.caption).foregroundStyle(.secondary)
            Text(value).font(mono ? PT.mono : PT.label).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The rule for a drive, as a control that shows it can be opened.
struct RulePicker: View {
    let rule: Rule
    let set: (Rule) -> Void
    var body: some View {
        Menu {
            ForEach(Rule.allCases, id: \.self) { r in
                Button { set(r) } label: {
                    if r == rule { Label(r.title, systemImage: "checkmark") } else { Text(r.title) }
                }
            }
        } label: {
            // One Text, because a menu label moves a separate image to the front.
            Text("\(rule.title)  \(Image(systemName: "chevron.up.chevron.down"))").font(PT.label)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("What to do with this drive when it is plugged in")
    }
}

struct ActivityTab: View {
    @ObservedObject var co: Coordinator
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm:ss"; return f
    }()

    var body: some View {
        if co.activity.isEmpty {
            Text("Nothing has happened yet. Every mount, unmount and refusal is listed here with its reason.")
                .font(PT.label).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, sc(24))
        } else {
            HStack {
                Text("Newest first. The last \(Store.activityLimit) events are kept.").font(PT.caption).foregroundStyle(.secondary)
                Spacer()
                KitButton(title: "Copy all", symbol: "doc.on.doc", help: "Copy the whole log") {
                    let text = co.activity.map { "\(Self.stamp.string(from: $0.at))\t\($0.drive)\t\($0.text)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(co.activity.enumerated()), id: \.element.id) { i, a in
                    if i > 0 { Hairline() }
                    HStack(alignment: .firstTextBaseline, spacing: sc(10)) {
                        Circle().fill(tone(a.kind).color).frame(width: si(7), height: si(7))
                        Text(Self.stamp.string(from: a.at)).font(PT.mono).foregroundStyle(.secondary).frame(width: sw(104), alignment: .leading)
                        Text(a.drive).font(PT.strong).frame(width: sw(96), alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        Text(a.text).font(PT.label).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, sc(10)).padding(.vertical, PT.rowV)
                }
            }
            .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
        }
    }

    private func tone(_ k: Activity.Kind) -> Tone {
        switch k { case .good: return .good; case .caution: return .caution; case .bad: return .bad; case .info: return .quiet }
    }
}

struct SetupTab: View {
    @ObservedObject var co: Coordinator
    let installCommand: String
    let loginItemInstalled: Bool
    @ObservedObject private var scale = UIScale.shared
    @State private var copied = false
    @AppStorage(DockPresence.switcherKey) private var showsInSwitcher = true

    var body: some View {
        Card(title: "This Mac", symbol: "desktopcomputer") {
            row("Helper", co.setup.helperInstalled ? (co.setup.versionMatches ? "Installed" : "Installed, but older than this app") : "Not installed",
                co.setup.helperInstalled && co.setup.versionMatches ? .good : .caution,
                "The one part that runs as root. It mounts and unmounts external NTFS drives and nothing else.")
            if !co.setup.helperInstalled || !co.setup.versionMatches {
                VStack(alignment: .leading, spacing: sc(6)) {
                    Text("Run this once in Terminal. It asks for your password one time.").font(PT.caption).foregroundStyle(.secondary)
                    HStack(spacing: sc(8)) {
                        Text(installCommand).font(PT.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .padding(sc(8)).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(0.07)))
                        KitButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy the command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(installCommand, forType: .string)
                            copied = true
                        }
                        KitButton(title: "Check again", symbol: "arrow.clockwise", help: "Look for the helper again") {
                            Task { await co.refreshSetup(); await co.reconsiderBlocked() }
                        }
                    }
                }
                .padding(.horizontal, PT.rowH).padding(.bottom, sc(10))
            }
            Hairline()
            row("FUSE-T", co.setup.helperInstalled ? (co.setup.fusePresent ? "Version \(co.setupDetail.fuseVersion ?? "unknown")" : "Not installed") : "Checked once the helper is installed",
                !co.setup.helperInstalled ? .quiet : (co.setup.fusePresent && co.setup.librariesSafe ? .good : .bad),
                "The layer the driver runs on. Installed separately, from fuse-t.org.")
            Hairline()
            HStack(alignment: .firstTextBaseline) {
                rowText("Driver self-test",
                        "Writes to a temporary file, unmounts, checks it and reads it back. Needed again whenever the driver or FUSE-T changes.")
                Spacer(minLength: 8)
                if co.selfTestRunning {
                    ProgressView().controlSize(.small)
                    Text("Running").font(PT.strong)
                } else {
                    StateChip(text: co.setup.driverProven ? "Passed \(co.setupDetail.provenAt ?? "")" : "Not passed",
                              tone: !co.setup.helperInstalled ? .quiet : (co.setup.driverProven ? .good : .caution))
                    KitButton(title: "Run self-test", symbol: "checkmark.seal", help: "Prove the driver on a temporary file. Takes a few seconds") { Task { await co.runSelfTest() } }
                        .disabled(!co.setup.helperInstalled)
                }
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
            if let f = co.selfTestFailure {
                Text(f).font(PT.caption).foregroundStyle(Tone.bad.color).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PT.rowH).padding(.bottom, sc(8))
            }
            Hairline()
            row("Starts at login", loginItemInstalled ? "Yes" : "No", loginItemInstalled ? .good : .quiet,
                "While the app is not running, drives are not unmounted before sleep.")
        }

        Card(title: "Automatic mounting", symbol: "bolt.horizontal") {
            HStack(alignment: .firstTextBaseline) {
                rowText("Mount drives automatically", "When off, every drive is left read-only until you choose otherwise.")
                Spacer(minLength: 8)
                Toggle("Mount drives automatically", isOn: Binding(get: { !co.paused }, set: { on in Task { await co.setPaused(!on) } })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
            Hairline()
            HStack(alignment: .firstTextBaseline) {
                rowText("A drive never seen before", "\"Ask each time\" leaves it read-only until you answer once.")
                Spacer(minLength: 8)
                RulePicker(rule: co.defaultRule) { co.setDefaultRule($0) }
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
            Hairline()
            HStack(alignment: .firstTextBaseline) {
                rowText("Text size", "Applies to this window and the menu.")
                Spacer(minLength: 8)
                Picker("Text size", selection: $scale.size) {
                    ForEach(UISize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
            Hairline()
            HStack(alignment: .firstTextBaseline) {
                rowText("Show in Dock and app switcher", "While this window is open. macOS shows the two together.")
                Spacer(minLength: 8)
                Toggle("Show in Dock and app switcher", isOn: $showsInSwitcher).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .onChange(of: showsInSwitcher) { DockPresence.apply() }
            }
            .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
        }

        Card(title: "Known drives", symbol: "externaldrive.badge.checkmark") {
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
                        .buttonStyle(.borderless).help("Forget this drive. It is treated as new next time")
                }
                .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
            }
        }
    }

    private func rowText(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: sc(2)) {
            Text(name).font(PT.label)
            Text(detail).font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ name: String, _ value: String, _ tone: Tone, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            rowText(name, detail)
            Spacer(minLength: 8)
            StateChip(text: value, tone: tone)
        }
        .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
    }
}
