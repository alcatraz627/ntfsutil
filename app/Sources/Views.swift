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
        if queued { return ("Waiting", .quiet, "clock") }
        // The action in progress names itself ("Ejecting", "Checking the drive").
        if let verb = workVerb { return (verb, .caution, nil) }
        if unresponsive { return ("Not responding", .bad, nil) }
        switch phase {
        case .writable: return ("Writable", .good, nil)
        case .mounting: return ("Mounting", .caution, nil)
        case .unmounting: return ("Unmounting", .caution, nil)
        case .safeToUnplug: return (DriveState.safe, .good, "checkmark.circle.fill")
        case .driverReadOnly(_, let b): return ("Read-only", b == nil ? .quiet : .caution, nil)
        case .readOnly(let b):
            if b == .heldByOwner, facts.nativeMountPoint == nil { return ("Not mounted", .quiet, nil) }
            guard let b else { return ("Read-only", .quiet, nil) }
            switch b {
            case .heldByOwner, .paused: return ("Read-only", .quiet, nil)
            case .awaitingAnswer: return ("Choose a rule", .caution, "questionmark.circle.fill")
            case .unclosedSession, .driverStopped, .mountFailed, .unreadable, .damaged: return ("Read-only", .bad, nil)
            default: return ("Read-only", .caution, nil)
            }
        }
    }

    var isWritable: Bool { if case .writable = phase { return true }; return false }
    var isDriverMounted: Bool {
        switch phase { case .writable, .driverReadOnly: return true; default: return false }
    }
    var inMotion: Bool {
        if queued { return true }
        switch phase { case .mounting, .unmounting: return true; default: return isBusy }
    }

    /// The worst thing true of the drive, which is what the header and the
    /// lights show. An action that failed counts until it is dismissed.
    var health: Tone { failure != nil ? .bad : inMotion ? .caution : chip.tone }

    /// The drive's name where there is little room, or "1 drive" for a long one.
    var shortName: String { facts.displayName.count > 20 ? "1 drive" : facts.displayName }

    /// What the state chip means, in words, for its tooltip.
    var chipHelp: String {
        if queued { return "Waiting for the drive before it to finish" }
        if let verb = workVerb { return verb }
        if unresponsive { return Blocker.notResponding.short }
        switch phase {
        case .writable: return "Open for reading and writing"
        case .mounting: return "Mounting the drive for writing"
        case .unmounting: return "Unmounting the drive"
        case .safeToUnplug: return "Unmounted and ejected, safe to unplug"
        case .driverReadOnly(_, let b): return b?.short ?? "Mounted read-only"
        case .readOnly(let b): return b?.short ?? "Read-only, as you chose for this drive"
        }
    }

    /// Size and free space, as far as they are known.
    var capacity: String {
        let total = sizeText(facts.sizeBytes)
        if let free = freeBytes { return "\(sizeText(free)) free of \(total)" }
        return freeUnknown ? "\(total), free space unavailable" : total
    }

    /// Whether a click can try a write mount now, and under what name.
    var mountOffer: (title: String, risky: Bool)? {
        guard case .readOnly(let b) = phase, !isBusy else { return nil }
        switch b {
        case .unclosedSession, .driverStopped, .dirty: return ("Mount for writing anyway", true)
        case .hibernated, .unfinished, .damaged, .writeProtected, .unreadable, .notAllowed, .setupMissing, .setupOutdated,
             .driverUnproven, .fuseMissing, .fuseUnsafe, .twinMounted, .awaitingAnswer:
            return nil
        default: return ("Mount for writing", false)
        }
    }

    var offersQuickCheck: Bool {
        guard case .readOnly(let b) = phase, !isBusy, let b else { return false }
        return [.unclosedSession, .driverStopped, .dirty, .damaged, .hibernated].contains(b)
    }
}

/// The spinner that stands in for the state dot while something is in motion.
struct StateBadge: View {
    let drive: Drive
    var body: some View {
        let c = drive.chip
        HStack(spacing: sc(5)) {
            if drive.inMotion && !drive.queued {
                Spinner()
                Text(c.text).font(PT.strong)
            } else {
                StateChip(text: c.text, tone: c.tone, symbol: c.symbol)
            }
        }
        .tip(drive.chipHelp)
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
                .buttonStyle(.borderless).tip("Dismiss").accessibilityLabel("Dismiss")
        }
        .foregroundStyle(Tone.bad.color)
    }
}

/// What a quick check found, under the drive it was run on.
struct CheckLines: View {
    let result: CheckResult
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(6)) {
            Image(systemName: result.clean ? "stethoscope" : "exclamationmark.triangle.fill").font(.kitIcon(10.5))
                .foregroundStyle(result.clean ? Tone.quiet.color : Tone.caution.color)
            VStack(alignment: .leading, spacing: sc(2)) {
                ForEach(result.lines, id: \.self) { Text($0).font(PT.caption).fixedSize(horizontal: false, vertical: true) }
                if let n = result.note { Text(n).font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark").font(.kitIcon(9, weight: .semibold)) }
                .buttonStyle(.borderless).tip("Dismiss").accessibilityLabel("Dismiss")
        }
        .padding(sc(8))
        .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(0.05)))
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
        let asks = drive.blocker == .awaitingAnswer, again = [.unreadable, .notAllowed].contains(drive.blocker), offer = drive.mountOffer
        // Eject is the main action unless the drive has something of its own to ask for.
        let ejectLeads = !asks && !again && !drive.offersQuickCheck && offer == nil
        Flow(spacing: sc(6)) {
            if asks {
                KitButton(title: "Always mount for writing", symbol: "pencil", help: "Mount now and on every plug-in", shade: true) { run { await co.answer(id, rule: .readWrite) } }
                KitButton(title: "Keep read-only", symbol: "lock", help: "Leave this drive read-only every time", shade: true) { run { await co.answer(id, rule: .readOnly) } }
                if !compact {
                    KitButton(title: "Ignore this drive", symbol: "eye.slash", help: "Hide this drive, reversible in Settings") { run { await co.answer(id, rule: .ignore) } }
                }
            }
            if let offer, !offer.risky {
                KitButton(title: offer.title, symbol: "pencil", help: "Allow writes to this drive", shade: true) { run { await co.mountForWriting(id) } }
            }
            if drive.offersQuickCheck {
                KitButton(title: "Quick check", symbol: "stethoscope", help: "Read-only look, not a full check", shade: true) { run { await co.quickCheck(id) } }
            }
            if drive.blocker == .notAllowed {
                KitButton(title: "Open System Settings", symbol: "gear", help: "The Full Disk Access list", shade: true) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
            }
            if again {
                KitButton(title: "Try again", symbol: "arrow.clockwise", help: "Read the drive again", shade: true) { run { await co.lookAgain(id) } }
            }
            if drive.phase != .safeToUnplug, drive.phase != .unmounting, drive.phase != .mounting {
                KitButton(title: "Eject", symbol: "eject", help: "Unmount, eject, and say when it is safe to unplug", shade: ejectLeads) { run { await co.eject(id) } }
            }
            if drive.isWritable {
                KitButton(title: "Make read-only", symbol: "lock", help: "Stop writing until the next plug-in") { run { await co.unmount(id) } }
            }
            if drive.mountPoint != nil {
                KitButton(title: compact ? "Finder" : "Show in Finder", symbol: "folder", help: "Open the drive's folder") { co.reveal(id) }
            }
            if let offer, offer.risky {
                KitButton(title: offer.title, symbol: "exclamationmark.triangle", role: .bad, help: drive.blocker == .dirty ? "Write to a drive Windows wants to check" : "Write to a drive whose last session never closed") { confirmRisk = true }
            }
            // Offered only once an ordinary unmount has failed or the drive
            // has stopped answering, never as a first choice.
            if drive.isDriverMounted, drive.failure != nil || drive.unresponsive {
                KitButton(title: "Force unmount", symbol: "bolt.trianglebadge.exclamationmark", role: .bad,
                          help: "Unmount now and lose unsaved changes") { confirmForce = true }
            }
        }
        .environment(\.disabledReason, "Waiting for the current action to finish")
        .disabled(drive.inMotion)
        .confirmationDialog("Mount \(drive.facts.displayName) for writing anyway?", isPresented: $confirmRisk, titleVisibility: .visible) {
            Button("Mount for writing anyway", role: .destructive) { run { await co.mountForWriting(id, acceptRisk: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(drive.blocker == .dirty
                 ? "Windows marked it as needing a check. If something on it is damaged, writing can make that worse. Checking it on Windows first is the safe choice. A quick check runs before every mount."
                 : "Its last write session never closed, so some files may be incomplete. Writing more can make that worse. Checking it on Windows first is the safe choice.")
        }
        .confirmationDialog("Force unmount \(drive.facts.displayName)?", isPresented: $confirmForce, titleVisibility: .visible) {
            Button("Force unmount", role: .destructive) { run { await co.unmount(id, force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(drive.unresponsive ? "The drive is not responding. Anything not saved to it yet is lost."
                 : "Files on it may still be open. Anything those apps have not saved to the drive yet is lost.")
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
        let (text, tone, spinning) = summary
        HStack(spacing: sc(5)) {
            if spinning { Spinner() } else { Circle().fill(tone.color).frame(width: si(6), height: si(6)) }
            Text(text).font(PT.caption).foregroundStyle(tone == .bad ? .primary : .secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var summary: (String, Tone, Bool) {
        // No summary word until the helper has answered: it decides what the rest means.
        if !co.setupChecked { return ("Checking the helper", .quiet, true) }
        // The worst thing true of any drive is said before anything else.
        if co.overall == .fault { return (trouble, .bad, false) }
        if co.helperLate { return ("The helper did not answer", .caution, false) }
        // An ejected drive is still plugged in, but it is neither writable nor read-only.
        let n = co.drives.filter { $0.phase != .safeToUnplug }.count
        let w = co.writableCount
        let drives = n == 1 ? "1 drive" : "\(n) drives"
        let moving = co.drives.filter(\.inMotion)
        if !moving.isEmpty {
            let words = moving.count == 1 ? (moving[0].queued ? "Waiting" : moving[0].chip.text) : "Working on \(moving.count) drives"
            return (words, .caution, true)
        }
        if !co.arrivingNames.isEmpty { return ("Reading a drive", .caution, true) }
        switch co.overall {
        case .fault, .working: return (trouble, .caution, false)
        case .attention:
            let setup = co.setup.blocker != nil && troubled.allSatisfy { $0.blocker == co.setup.blocker }
            return (setup ? "\(drives), setup not finished" : trouble, .caution, false)
        case .paused: return (n == 0 ? "Auto-mount off" : "\(drives), auto-mount off", .quiet, false)
        case .none: return (co.setup.ready ? "No NTFS drive connected" : "Setup not finished", co.setup.ready ? .quiet : .caution, false)
        case .safe: return (co.drives.count == 1 ? DriveState.safe : "\(co.drives.count) drives safe to unplug", .good, false)
        case .writable: return ((w == n ? "\(drives), writable" : "\(drives), \(w) writable") + (co.paused ? ", auto-mount off" : ""), .good, false)
        case .readOnly: return ("\(drives), read-only", .quiet, false)
        }
    }

    private var troubled: [Drive] { co.drives.filter { $0.health == .bad || ($0.health == .caution && !$0.inMotion) } }

    /// Which drive needs the owner, or how many do. One that has stopped answering is said first.
    private var trouble: String {
        let silent = troubled.filter(\.unresponsive), all = silent.isEmpty ? troubled : silent
        let who = all.count == 1 ? all[0].shortName : "\(all.count) drives"
        return silent.isEmpty ? "\(who) \(all.count == 1 ? "needs" : "need") attention" : "\(who) not responding"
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

/// The note under a drive that has been busy for ten seconds, or nothing before that.
struct DriveWorkNote: View {
    let drive: Drive
    var body: some View {
        if let since = drive.busySince, let verb = drive.workVerb, let limit = drive.workLimit {
            WorkNote(verb: verb, since: since, limit: limit)
        }
    }
}

/// A row standing where a drive will be: its name once macOS has announced it,
/// bars for what is still being read. With no name it stands for the first look
/// at the helper, before anything is known.
struct ArrivingCard: View {
    let name: String?
    /// Drawn flat for the manager window, on a card for the panel.
    var flat = false

    var body: some View {
        let row = HStack(alignment: .center, spacing: sc(8)) {
            Image(systemName: "externaldrive").font(.kitIcon(13)).foregroundStyle(.tertiary).frame(width: si(20))
            VStack(alignment: .leading, spacing: sc(4)) {
                if let name { Text(name).font(PT.strong).lineLimit(1) } else { SkeletonBar(width: sw(110), height: sc(10)) }
                SkeletonBar(width: sw(78), height: sc(8))
            }
            Spacer(minLength: 6)
            if name != nil {
                HStack(spacing: sc(5)) { Spinner(); Text("Reading the drive").font(PT.strong) }
            } else {
                SkeletonBar(width: sw(58), height: sc(10))
            }
        }
        Group {
            if flat {
                row.padding(sc(12)).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
            } else {
                row.panelCard()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.map { "\($0), reading the drive" } ?? "Checking the helper")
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
    /// Settings, on the page named or else on the one that was open last.
    var openSettings: (String?) -> Void = { _ in }
    var quit: () -> Void = {}
    /// What the pointer is over says its phrase here, because a panel like this
    /// never shows a tooltip.
    @State private var hint: String

    init(co: Coordinator, openManager: @escaping (ManagerTab) -> Void = { _ in },
         openSettings: @escaping (String?) -> Void = { _ in }, quit: @escaping () -> Void = {}, hint: String = "") {
        self.co = co
        self.openManager = openManager
        self.openSettings = openSettings
        self.quit = quit
        _hint = State(initialValue: hint)
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: sc(8)) {
            header.padding(.bottom, sc(2))
            if !co.setupChecked {
                ArrivingCard(name: nil)
            } else {
                if co.helperLate {
                    NoticeCard(symbol: "exclamationmark.triangle.fill", text: "The helper did not answer in time. Open Setup to check again.", tone: .caution) { openManager(.setup) }
                        .tip("Open Setup")
                } else if let b = co.setup.blocker {
                    NoticeCard(symbol: "wrench.and.screwdriver.fill", text: b.sentence, tone: .caution) { openManager(.setup) }
                        .tip("Open Setup")
                }
                if co.drives.isEmpty && co.arriving.isEmpty { awayCard }
            }
            ForEach(co.arrivingNames, id: \.id) { ArrivingCard(name: $0.name) }
            ForEach(co.drives) { d in driveCard(d) }
            footer.padding(.top, sc(2))
            hintLine
        }
        .padding(sc(12))
        .frame(width: sw(360))
        .environment(\.hintSink, $hint)
        .animation(Motion.slow, value: co.drives.map(\.id))
    }

    /// With no drive in, the ones this Mac knows and what each will do when it is back.
    @ViewBuilder private var awayCard: some View {
        let known = co.awayDrives
        if known.isEmpty {
            HStack(spacing: sc(10)) {
                Image(systemName: "cable.connector").font(.kitIcon(16)).foregroundStyle(.tertiary)
                Text("Plug one in and it shows up here.").font(PT.label).foregroundStyle(.secondary)
            }
            .panelCard()
        } else {
            Button { openSettings("known") } label: {
                VStack(alignment: .leading, spacing: sc(5)) {
                    HStack {
                        Text("On next connection").font(PT.section).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.kitIcon(9, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    ForEach(known.prefix(4), id: \.serial) { k in
                        HStack(spacing: sc(8)) {
                            Image(systemName: k.rule.symbol).font(.kitIcon(11)).foregroundStyle(.secondary).frame(width: si(16))
                            Text(k.label).font(PT.label).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(k.rule.title).font(PT.caption).foregroundStyle(.secondary)
                        }
                    }
                    if known.count > 4 { Text("\(known.count - 4) more").font(PT.caption).foregroundStyle(.secondary) }
                }
                .panelCard().contentShape(Rectangle())
            }
            .buttonStyle(.plain).tip("Open the rules for known drives")
        }
    }

    /// The panel's tooltip line. With nothing under the pointer it says when the
    /// drives were last read, so the line is never empty.
    private var hintLine: some View {
        Text(hint.isEmpty ? restingHint : hint)
            .font(PT.caption)
            .foregroundStyle(hint.isEmpty ? .secondary : .primary)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sc(2))
            .animation(Motion.fast, value: hint)
    }

    private var restingHint: String {
        if !co.setupChecked { return "Checking the helper" }
        if co.checking || co.settling { return "Checking drives" }
        if let at = co.checkedAt { return "Checked at \(Self.clock.string(from: at))" }
        return "Point at a control to see what it does"
    }

    private var header: some View {
        HStack(spacing: sc(9)) {
            AppMark()
            VStack(alignment: .leading, spacing: sc(1)) {
                Text("NTFSUtil").font(PT.title)
                StatusLine(co: co)
            }
            .layoutPriority(1)
            Spacer()
            VStack(alignment: .trailing, spacing: sc(1)) {
                Toggle("Auto-mount", isOn: Binding(get: { !co.paused }, set: { on in Task { await co.setPaused(!on) } }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                Text("Auto-mount").font(PT.caption).foregroundStyle(.secondary).fixedSize()
            }
            .tip(co.paused ? "Off: no automatic mounts for writing" : "On: drives follow their rule when plugged in")
        }
    }

    private func driveCard(_ d: Drive) -> some View {
        VStack(alignment: .leading, spacing: sc(6)) {
            HStack(alignment: .center, spacing: sc(8)) {
                Image(systemName: d.isWritable ? "externaldrive.fill" : "externaldrive")
                    .font(.kitIcon(13)).foregroundStyle(d.chip.tone.color).frame(width: si(20))
                    .tip(d.chipHelp)
                VStack(alignment: .leading, spacing: sc(1)) {
                    Text(d.facts.displayName).font(PT.strong).lineLimit(1).tip(d.facts.displayName)
                    Text(d.capacity).font(PT.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                StateBadge(drive: d)
            }
            DriveWorkNote(drive: d)
            // A reason that is about this Mac's setup is already said once, above.
            if let b = d.blocker, Engine.needsOwner(b), b != co.setup.blocker {
                ReasonLines(blocker: b, tone: d.chip.tone == .bad ? .bad : .caution)
            }
            if d.unresponsive { ReasonLines(blocker: .notResponding, tone: .bad) }
            if let f = d.failure { FailureLine(text: f) { co.dismissFailure(d.id) } }
            if let r = d.checkResult { CheckLines(result: r) { co.dismissFailure(d.id) } }
            DriveActions(co: co, drive: d, compact: true)
        }
        .panelCard()
    }

    private var footer: some View {
        HStack(spacing: sc(4)) {
            KitButton(title: "Manager", symbol: "macwindow", help: "Open the manager window", shade: true) { openManager(.drives) }
            if co.drives.count > 1 {
                KitButton(title: "Eject all", symbol: "eject", help: "Unmount and eject every NTFS drive") { Task { await co.ejectAll() } }
            }
            Spacer()
            IconButton(symbol: "list.bullet.rectangle", label: "Activity", help: "Open the activity log") { openManager(.activity) }
            IconButton(symbol: "gearshape", label: "Settings", help: "Open Settings and rules") { openSettings(nil) }
            IconButton(symbol: "power", label: "Quit", help: "Quit NTFSUtil") { quit() }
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
            if co.setupChecked {
                if co.helperLate {
                    Text("The helper did not answer in time.").font(PT.caption).foregroundStyle(Tone.caution.color)
                } else if let b = co.setup.blocker {
                    Text(b.sentence).font(PT.caption).foregroundStyle(Tone.caution.color).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(co.drives) { d in
                HStack(spacing: sc(8)) {
                    // A card nobody can point at has no tooltip, so a long name gets a second line.
                    Text(d.facts.displayName).font(PT.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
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
    /// The short name VoiceOver reads. The tooltip says what a click does.
    let label: String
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
        .tip(help)
        .accessibilityLabel(label)
    }
}

// ── The manager window ──────────────────────────────────────────────────────

enum ManagerTab: String, CaseIterable, Identifiable {
    case drives, activity, setup
    var id: String { rawValue }
    var title: String { switch self { case .drives: return "Drives"; case .activity: return "Activity"; case .setup: return "Setup" } }
    var symbol: String { switch self { case .drives: return "externaldrive"; case .activity: return "list.bullet.rectangle"; case .setup: return "wrench.and.screwdriver" } }
}

/// Where the window is: a tab, or a page of its Settings tab.
final class ManagerState: ObservableObject {
    @Published var place = ManagerTab.drives.rawValue
    var tab: ManagerTab? {
        get { ManagerTab(rawValue: place) }
        set { place = newValue?.rawValue ?? place }
    }
}

/// The app's one window: the banner, then its tabs. The drives, what happened,
/// what this Mac still needs, Settings and About.
struct ManagerView: View {
    @ObservedObject var co: Coordinator
    @ObservedObject var state: ManagerState
    /// The command that installs the privileged helper, shown in Setup.
    var installCommand = "ntfsutil install-helper"
    var loginItemInstalled = false
    @ObservedObject private var looks = LookStore.shared
    @ObservedObject private var scale = UIScale.shared

    static let tabs: [SettingsKit.Page] = [
        .init("drives", "Drives", "externaldrive", .blue),
        .init("activity", "Activity", "list.bullet.rectangle", .orange),
        .init("setup", "Setup", "wrench.and.screwdriver", .teal),
        .init("about", "About", "info.circle", .indigo),
    ]
    static let settings: [SettingsKit.Page] = [
        .init("mounting", "Mounting", "bolt.horizontal.fill", .orange),
        .init("known", "Known drives", "externaldrive.fill", .teal),
        .init("general", "General", "gearshape.fill", .gray),
        .init("look", "Look", "paintbrush.fill", .blue),
    ]
    /// Every setting by name. The row with the same id is lit when the search is on it.
    static let search = SettingsKit.Search([
        .init("auto", "Mount drives automatically", page: "mounting", words: "pause plug in"),
        .init("new", "A drive never seen before", page: "mounting", words: "default rule ask read-only write unknown"),
        .init("rules", "Rules", page: "known", words: "drive forget serial read-only write ignore"),
        .init("dock", "Show in Dock and app switcher", page: "general", words: "cmd tab icon window"),
        .init("theme", "Theme", page: "look", words: "dark light appearance"),
        .init("size", "Text size", page: "look", words: "larger smaller zoom scale"),
    ], pages: settings, kept: "settings.search")
    private var size: Binding<SettingsKit.Size> {
        Binding(get: { UIScale.current.kit }, set: { scale.size = UISize($0) })
    }

    var body: some View {
        let said = StatusLine(co: co).summary
        VStack(alignment: .leading, spacing: 0) {
            SettingsKit.TopBar(AppFacts.kit, state: said.0, tone: said.1.color, tabs: Self.tabs, settings: Self.settings,
                               place: $state.place, look: $looks.look, size: size, search: Self.search,
                               icon: { LiveMark(co: co) }, back: { map })
            content.id(state.place).transition(.opacity).finds(Self.search)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(Motion.fast, value: state.place)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.settingsKitScale, UIScale.text)
        .frame(minWidth: sw(660), minHeight: sc(460))
    }

    @ViewBuilder private var content: some View {
        switch state.place {
        case "mounting": MountingPage(co: co)
        case "known": KnownDrivesPage(co: co)
        case "general": GeneralPage()
        case "look": LookPage(co: co, look: $looks.look, size: size)
        case "about":
            // The map is in the banner just above.
            SettingsKit.About(AppFacts.kit, icon: { LiveMark(co: co) }, back: { Color.clear }, checker: { SettingsKit.UpdateButton(AppFacts.kit) })
        default: work
        }
    }

    private var work: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PT.gap) {
                if state.tab != .setup, co.setupChecked {
                    if co.helperLate {
                        SetupBanner(text: "The helper did not answer in time.", note: "Until it does, what was last known is shown.") { state.tab = .setup }
                    } else if let b = co.setup.blocker {
                        SetupBanner(text: b.sentence, note: "Until then, drives are mounted read-only.") { state.tab = .setup }
                    }
                }
                if co.paused {
                    HStack(spacing: sc(8)) {
                        StateChip(text: "Automatic mounting paused", tone: .quiet, symbol: "pause.circle")
                        KitButton(title: "Resume", symbol: "play", help: "Mount drives by their rule again", shade: true) { Task { await co.setPaused(false) } }
                    }
                }
                switch state.tab {
                case .activity: ActivityTab(co: co)
                case .setup: SetupTab(co: co, installCommand: installCommand, loginItemInstalled: loginItemInstalled)
                default: DrivesTab(co: co)
                }
            }
            .padding(.horizontal, sw(20)).padding(.vertical, PT.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var map: some View {
        let full = co.drives.compactMap { d in d.freeBytes.map { 1 - Double($0) / Double(max(d.facts.sizeBytes, 1)) } }.max()
        return BlockMap(full: full, working: co.drives.contains(where: \.inMotion))
    }
}

struct SetupBanner: View {
    let text: String
    let note: String
    let open: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(8)) {
            Image(systemName: "wrench.and.screwdriver.fill").font(.kitIcon(11)).foregroundStyle(Tone.caution.color)
            VStack(alignment: .leading, spacing: sc(2)) {
                Text(text).font(PT.label).fixedSize(horizontal: false, vertical: true)
                Text(note).font(PT.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            KitButton(title: "Open Setup", symbol: "arrow.right.circle", help: "Go to the Setup tab", shade: true, action: open)
        }
        .padding(sc(10))
        .background(RoundedRectangle(cornerRadius: PT.radius).fill(Tone.caution.color.opacity(0.12)))
    }
}

struct DrivesTab: View {
    @ObservedObject var co: Coordinator
    var body: some View {
        if !co.setupChecked { ArrivingCard(name: nil, flat: true) }
        ForEach(co.arrivingNames, id: \.id) { ArrivingCard(name: $0.name, flat: true) }
        if co.drives.isEmpty && co.arriving.isEmpty && co.setupChecked { NoDrives(known: co.awayDrives) }
        ForEach(co.drives) { d in DriveCard(co: co, drive: d) }
    }
}

/// Nothing plugged in: an empty bay, and the drives this Mac knows, each with
/// the rule it will get when it comes back.
struct NoDrives: View {
    let known: [(serial: String, label: String, rule: Rule)]
    @State private var over: String?
    @State private var near = false

    var body: some View {
        VStack(spacing: sc(14)) {
            ZStack {
                RoundedRectangle(cornerRadius: sc(16), style: .continuous)
                    .strokeBorder(Color.primary.opacity(near ? 0.4 : 0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                    .frame(width: sc(150), height: sc(84))
                Image(systemName: "externaldrive.fill").font(.kitIcon(34)).foregroundStyle(Color.blue.opacity(near ? 0.75 : 0.35))
                    .offset(x: near ? 0 : sc(26))
                HStack(spacing: sc(3)) {
                    ForEach(0..<3, id: \.self) { i in
                        Image(systemName: "chevron.left").font(.kitIcon(10, weight: .bold)).foregroundStyle(Color.blue.opacity(near ? 0 : 0.55 - Double(i) * 0.16))
                    }
                }
                .offset(x: -sc(30))
            }
            .contentShape(Rectangle())
            .onHover { near = $0 }
            .animation(Motion.move, value: near)
            VStack(spacing: sc(3)) {
                Text("Plug in an NTFS drive").font(PT.title)
                Text("It appears here. Drives in other formats are left to macOS.")
                    .font(PT.label).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            if !known.isEmpty {
                VStack(spacing: sc(6)) {
                    Text("Known drives").font(PT.section).foregroundStyle(.secondary)
                    Flow(spacing: sc(6)) {
                        ForEach(known.prefix(8), id: \.serial) { k in
                            HStack(spacing: sc(5)) {
                                Image(systemName: k.rule.symbol)
                                    .font(.kitIcon(11)).foregroundStyle(.blue)
                                Text(k.label).font(PT.label)
                                if over == k.serial { Text(k.rule.title).font(PT.caption).foregroundStyle(.secondary).transition(.opacity) }
                            }
                            .padding(.horizontal, sc(9)).padding(.vertical, sc(5))
                            .background(Capsule().fill(Color.primary.opacity(over == k.serial ? 0.1 : 0.05)))
                            .onHover { if $0 { over = k.serial } else if over == k.serial { over = nil } }
                            .tip("When plugged in: \(k.rule.title)")
                        }
                    }
                    .animation(Motion.fast, value: over)
                }
                .padding(.top, sc(6))
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, sc(28))
    }
}

/// A drive's space laid over a row of blocks. A block that is only partly used
/// is lit, so it counts as used. Nil when the drive's size is not known.
struct SpaceRow {
    let used: Int64, free: Int64, part: Double, lit: Int

    init?(free: Int64, size: Int64, blocks: Int) {
        guard size > 0 else { return nil }
        self.free = free
        used = max(size - free, 0)
        part = Double(used) / Double(size)
        lit = Int((part * Double(blocks)).rounded(.up))
    }

    /// What a block stands for: the used space, or the free space.
    func says(_ block: Int) -> String {
        block < lit ? "\(sizeText(used)) used, \(Int((part * 100).rounded()))% full" : "\(sizeText(free)) free"
    }
}

/// How full a drive is, as a row of blocks. Pointing at one says how much of the
/// drive lies up to there. While the drive is being worked on, light runs along it.
struct SpaceBlocks: View {
    let drive: Drive
    @State private var over: Int?
    private let count = 44

    var body: some View {
        let row = drive.freeBytes.flatMap { SpaceRow(free: $0, size: drive.facts.sizeBytes, blocks: count) }
        VStack(alignment: .leading, spacing: sc(4)) {
            if let row {
                let tint: Color = row.part > 0.95 ? Tone.bad.color : row.part > 0.85 ? Tone.caution.color : .blue
                HStack(spacing: 2) {
                    ForEach(0..<count, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(i < row.lit ? tint.opacity(over.map { i <= $0 } == true ? 1 : 0.7) : Color.primary.opacity(over.map { i <= $0 } == true ? 0.24 : 0.1))
                            .scaleEffect(y: over == i ? 1.35 : 1)
                    }
                }
                .frame(height: sc(11))
                .overlay { if drive.inMotion { RunningLight() } }
                .contentShape(Rectangle())
                .overlay {
                    GeometryReader { g in
                        Color.clear.contentShape(Rectangle()).onContinuousHover { p in
                            if case .active(let at) = p { over = min(max(Int(at.x / g.size.width * CGFloat(count)), 0), count - 1) } else { over = nil }
                        }
                    }
                }
                .animation(Motion.fast, value: over)
                .accessibilityHidden(true)
            }
            Text(over.flatMap { row?.says($0) } ?? drive.capacity).font(PT.label).monospacedDigit().textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A soft light that runs from left to right for as long as it is shown.
private struct RunningLight: View {
    @State private var on = false
    var body: some View {
        GeometryReader { g in
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.55), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.3).offset(x: on ? g.size.width : -g.size.width * 0.3)
                    .animation(.linear(duration: 1.3).repeatForever(autoreverses: false), value: on)
                    .onAppear { on = true }
            }
        }
        .clipped().allowsHitTesting(false)
    }
}

struct DriveCard: View {
    @ObservedObject var co: Coordinator
    let drive: Drive

    var body: some View {
        VStack(alignment: .leading, spacing: sc(9)) {
            HStack(alignment: .firstTextBaseline, spacing: sc(8)) {
                Image(systemName: drive.isWritable ? "externaldrive.fill" : "externaldrive").font(.kitIcon(14))
                    .foregroundStyle(drive.chip.tone.color)
                Text(drive.facts.displayName).font(PT.title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                StateBadge(drive: drive)
            }
            DriveWorkNote(drive: drive)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: sc(12), verticalSpacing: sc(4)) {
                GridRow {
                    Text("Space").font(PT.caption).foregroundStyle(.secondary)
                    SpaceBlocks(drive: drive)
                }
                fact("Connection", "\(drive.facts.bus.isEmpty ? "External" : drive.facts.bus), \(drive.facts.diskID)",
                     help: "The bus, and the disk identifier Disk Utility shows")
                fact("Folder", drive.mountPoint ?? "Not mounted", mono: drive.mountPoint != nil)
                GridRow {
                    Text("Your rule").font(PT.caption).foregroundStyle(.secondary)
                    // Choosing a rule for a drive that is attached acts on it now:
                    // "Read only" on a writable drive closes it for writing straight away.
                    RulePicker(rule: drive.rule, help: ruleHelp) { r in Task { await co.answer(drive.id, rule: r) } }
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
            if let r = drive.checkResult { CheckLines(result: r) { co.dismissFailure(drive.id) } }
            DriveActions(co: co, drive: drive)
        }
        .padding(sc(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
    }

    /// The rule picker says why it is disabled when it is.
    private var ruleHelp: String {
        if drive.facts.serial == nil { return "This drive has no readable serial" }
        if drive.inMotion { return "Waiting for the drive to finish" }
        return "What to do with this drive when it is plugged in"
    }

    private func fact(_ name: String, _ value: String, mono: Bool = false, help: String? = nil) -> some View {
        GridRow {
            Text(name).font(PT.caption).foregroundStyle(.secondary)
            Text(value).font(mono ? PT.mono : PT.label).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .tip(help)
        }
    }
}

extension Rule {
    var symbol: String {
        switch self { case .ask: return "questionmark.circle"; case .readWrite: return "pencil.circle"; case .readOnly: return "lock.circle"; case .ignore: return "eye.slash" }
    }
}

/// The rule for a drive, as a control that shows it can be opened.
struct RulePicker: View {
    let rule: Rule
    var help = "What to do with this drive when it is plugged in"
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
        .tip(help)
    }
}

extension Activity.Kind {
    /// What the coloured dot on an activity row stands for.
    var words: String {
        switch self { case .good: return "Succeeded"; case .caution: return "Needs a look"; case .bad: return "Failed"; case .info: return "Information" }
    }
}

/// Which events the log shows.
enum ActivityFilter: String, CaseIterable {
    case all = "All", warnings = "Warnings", errors = "Errors"
    func shows(_ a: Activity) -> Bool {
        switch self { case .all: return true; case .warnings: return a.kind == .caution; case .errors: return a.kind == .bad }
    }
    var symbol: String { switch self { case .all: return "list.bullet"; case .warnings: return "exclamationmark.circle"; case .errors: return "exclamationmark.triangle" } }
}

extension Activity {
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm:ss"; return f
    }()
    var when: String { Self.stamp.string(from: at) }
    /// The whole event on one line, for the clipboard.
    var line: String { "\(when)\t\(drive)\t\(text)" }
}

private func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct ActivityTab: View {
    @ObservedObject var co: Coordinator
    @State private var filter = ActivityFilter.all
    /// Only this drive's events, or every drive's.
    @State private var only: String?

    var body: some View {
        if co.activity.isEmpty {
            Text("Nothing has happened yet. Every mount, unmount and refusal is listed here with its reason.")
                .font(PT.label).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, sc(24))
        } else {
            let mine = co.activity.filter { only == nil || $0.drive == only }
            let shown = mine.filter(filter.shows)
            HStack(spacing: sc(4)) {
                ForEach(ActivityFilter.allCases, id: \.self) { f in
                    KitButton(title: "\(f.rawValue)  \(mine.filter(f.shows).count)", symbol: f.symbol, shade: f == filter) { filter = f }
                        .accessibilityAddTraits(f == filter ? .isSelected : [])
                }
                Menu {
                    Button("All drives") { only = nil }
                    ForEach(Set(co.activity.map(\.drive)).sorted(), id: \.self) { d in Button(d) { only = d } }
                } label: {
                    Text("\(only ?? "All drives")  \(Image(systemName: "chevron.up.chevron.down"))").font(PT.label)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.leading, sc(6))
                .tip("Show one drive's events")
                Spacer(minLength: 0)
                KitButton(title: shown.count == co.activity.count ? "Copy all" : "Copy shown", symbol: "doc.on.doc", help: "Copy the events listed here") {
                    copyText(shown.map(\.line).joined(separator: "\n"))
                }
                .environment(\.disabledReason, "Nothing to copy").disabled(shown.isEmpty)
            }
            if shown.isEmpty {
                Text(filter == .errors ? "No errors" : filter == .warnings ? "No warnings" : "No events")
                    .font(PT.label).foregroundStyle(.secondary).padding(.vertical, sc(16))
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { a in
                    if a.id != shown.first?.id { Hairline() }
                    ActivityRow(event: a)
                }
            }
            .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
            Text("Newest first. The last \(Store.activityLimit) events are kept.").font(PT.caption).foregroundStyle(.secondary)
        }
    }
}

/// One event. A failure has a red symbol and heavier words, so it is found by
/// eye. The copy button is there while the pointer is on the row.
private struct ActivityRow: View {
    let event: Activity
    @State private var over = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: sc(10)) {
            mark.frame(width: si(13)).tip(event.kind.words).accessibilityLabel(event.kind.words)
            Text(event.when).font(PT.mono).foregroundStyle(.secondary).frame(width: sw(104), alignment: .leading)
            Text(event.drive).font(PT.strong).frame(width: sw(88), alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Text(event.text).font(event.kind == .bad ? PT.strong : PT.label).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, sc(10)).padding(.trailing, sc(34)).padding(.vertical, PT.rowV)
        .background(Color.primary.opacity(over ? 0.04 : 0))
        .overlay(alignment: .topTrailing) {
            IconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: "Copy this event", help: copied ? "Copied" : "Copy this event") {
                copyText(event.line)
                copied = true
            }
            .opacity(over ? 1 : 0).padding(.top, sc(3)).padding(.trailing, sc(6))
        }
        .onHover { over = $0; if !$0 { copied = false } }
    }

    @ViewBuilder private var mark: some View {
        switch event.kind {
        case .bad: Image(systemName: "exclamationmark.triangle.fill").font(.kitIcon(11)).foregroundStyle(Tone.bad.color)
        case .caution: Image(systemName: "exclamationmark.circle.fill").font(.kitIcon(11)).foregroundStyle(Tone.caution.color)
        case .good, .info: Circle().fill(event.kind == .good ? Tone.good.color : Tone.quiet.color).frame(width: si(7), height: si(7))
        }
    }
}

/// Hands a command to Terminal, where it is shown and waits for Return. Nothing
/// runs until the owner presses it, and sudo asks for the password there.
enum TerminalCommand {
    static func script(_ command: String) -> String {
        """
        #!/bin/zsh
        cat <<'NTFSUTIL_COMMAND'
        NTFSUtil setup. The command:

          \(command)

        NTFSUTIL_COMMAND
        read -r "?Press Return to run it, or close this window. " || exit 1
        \(command)

        """
    }

    static func open(_ command: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsutil-setup.command")
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal"),
              (try? script(command).write(to: file, atomically: true, encoding: .utf8)) != nil,
              (try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)) != nil else { return }
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct SetupTab: View {
    @ObservedObject var co: Coordinator
    let installCommand: String
    let loginItemInstalled: Bool
    @State private var copied = false
    private static let helperAbout = "Mounts and checks drives and tests the driver, with administrator access."

    var body: some View {
        Card(title: "This Mac", symbol: "desktopcomputer") {
            if co.setupChecked {
                row("Helper", helperValue, helperTone, Self.helperAbout)
            } else {
                pendingRow("Helper", Self.helperAbout)
            }
            if co.helperLate {
                HStack(spacing: sc(8)) {
                    Text("The helper did not answer in time. Check again in a moment.").font(PT.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    checkAgain
                }
                .padding(.horizontal, PT.rowH).padding(.bottom, sc(10))
            } else if co.setupChecked && (!co.setup.helperInstalled || !co.setup.versionMatches) {
                VStack(alignment: .leading, spacing: sc(6)) {
                    Text("Run this once in Terminal. It asks for your password one time.").font(PT.caption).foregroundStyle(.secondary)
                    Text(installCommand).font(PT.mono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(sc(8)).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(0.07)))
                    HStack(spacing: sc(6)) {
                        KitButton(title: "Open in Terminal", symbol: "terminal", help: "The command waits there for Return", shade: true) {
                            TerminalCommand.open(installCommand)
                        }
                        KitButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy the command") {
                            copyText(installCommand)
                            copied = true
                        }
                        checkAgain
                    }
                }
                .padding(.horizontal, PT.rowH).padding(.bottom, sc(10))
            }
            Hairline()
            if co.setupChecked {
                row("FUSE-T", fuseValue,
                    !co.setup.helperInstalled ? .quiet : (co.setup.fusePresent && co.setup.librariesSafe ? .good : .bad),
                    "The layer the driver runs on. Installed separately, from fuse-t.org.")
            } else {
                pendingRow("FUSE-T", "The layer the driver runs on. Installed separately, from fuse-t.org.")
            }
            Hairline()
            VStack(alignment: .leading, spacing: sc(6)) {
                HStack(alignment: .firstTextBaseline) {
                    rowText("Driver self-test",
                            "Writes to a temporary file, unmounts, checks it and reads it back. Needed again whenever the driver or FUSE-T changes.")
                    Spacer(minLength: 8)
                    if co.selfTestRunning {
                        Spinner()
                        Text("Testing the driver").font(PT.strong)
                    } else if !co.setupChecked {
                        SkeletonBar(width: sw(70), height: sc(10))
                    } else {
                        StateChip(text: co.setup.driverProven ? "Passed \(co.setupDetail.provenAt ?? "")" : "Not passed",
                                  tone: !co.setup.helperInstalled ? .quiet : (co.setup.driverProven ? .good : .caution))
                        KitButton(title: "Run self-test", symbol: "checkmark.seal", help: "Test the driver on a temporary file", shade: true) { Task { await co.runSelfTest() } }
                            .environment(\.disabledReason, co.helperLate ? "The helper has not answered yet" : "Install the helper first")
                            .disabled(!co.setup.helperInstalled)
                    }
                }
                if co.selfTestRunning, let since = co.selfTestSince {
                    WorkNote(verb: "Testing the driver", since: since, limit: Coordinator.selfTestLimit)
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
    }

    private var checkAgain: some View {
        KitButton(title: "Check again", symbol: "arrow.clockwise", help: "Look for the helper again") {
            Task { await co.refreshSetup(); await co.reconsiderBlocked() }
        }
    }

    private var helperValue: String {
        if co.helperLate && !co.setup.helperInstalled { return "No answer" }
        return co.setup.helperInstalled ? (co.setup.versionMatches ? "Installed" : "Installed, but older than this app") : "Not installed"
    }
    private var helperTone: Tone {
        if co.helperLate && !co.setup.helperInstalled { return .caution }
        return co.setup.helperInstalled && co.setup.versionMatches ? .good : .caution
    }
    private var fuseValue: String {
        if co.setup.helperInstalled { return co.setup.fusePresent ? "Version \(co.setupDetail.fuseVersion ?? "unknown")" : "Not installed" }
        return co.helperLate ? "Checked once the helper answers" : "Checked once the helper is installed"
    }

    /// A row whose answer has not arrived: the name and what it is show at once.
    private func pendingRow(_ name: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            rowText(name, detail)
            Spacer(minLength: 8)
            SkeletonBar(width: sw(70), height: sc(10))
        }
        .padding(.horizontal, PT.rowH).padding(.vertical, PT.rowV)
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

// ── Quitting ────────────────────────────────────────────────────────────────

/// What the owner sees while the app unmounts their drives before it quits. It
/// is the only surface in that moment: the alert has closed and no window is open.
struct QuitNotice: View {
    let wait: Int

    var body: some View {
        HStack(spacing: sc(10)) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: sc(2)) {
                Text("Unmounting your drives before quitting").font(PT.strong)
                Text("Waiting up to \(wait) s for open files to close.").font(PT.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, sc(16)).padding(.vertical, sc(12))
        .panelSurface()
    }

    /// The small floating panel that carries it. It appears only if the wait
    /// outlasts half a second, so a quick unmount quits with no flash.
    @MainActor
    final class Panel {
        private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        private var work: DispatchWorkItem?
        private let wait: Int

        init(wait: Int) { self.wait = wait }

        func showSoon() {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.show() } }
            work = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
        }

        private func show() {
            let host = NSHostingView(rootView: ScaledRoot { QuitNotice(wait: self.wait) })
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            if let vis = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: vis.midX - panel.frame.width / 2, y: vis.maxY - panel.frame.height - 80))
            }
            panel.orderFrontRegardless()
        }

        func close() {
            work?.cancel()
            panel.orderOut(nil)
        }
    }
}
