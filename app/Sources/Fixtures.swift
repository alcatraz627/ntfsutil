// Fixtures.swift
// Made-up situations for drawing pictures of the app: one for every state a
// drive or the Mac's setup can be in, including the ones that are hard to
// cause on purpose (a pulled drive, a hibernated one, a failed self-test).
//
// `--snapshot out.png --fixture <name> --view <view>` draws the real views with
// one of these and writes a PNG, in either appearance, without showing a
// window or taking focus. Reading those images is how the UI is checked.

import AppKit
import SwiftUI

@MainActor
enum Snapshot {
    static func write(fixture: String, view: String, dark: Bool, hint: String = "", to out: String) -> Bool {
        guard let co = Fixtures.make(fixture) else {
            print("unknown fixture \(fixture). Try --list-fixtures")
            return false
        }
        let state = ManagerState()
        let content: AnyView
        switch view {
        // The hanging surfaces sit on a desktop-grey backdrop so their rounded edge and shadow line show.
        case "menu": content = AnyView(MenuPanel(co: co, hint: hint).panelSurface().padding(14).background(Color.gray.opacity(0.35)))
        case "hover": content = AnyView(HoverSummary(co: co).panelSurface().padding(14).background(Color.gray.opacity(0.35)))
        case "quit": content = AnyView(QuitNotice(wait: Coordinator.exitWait).padding(14).background(Color.gray.opacity(0.35)))
        case "activity": state.tab = .activity; content = AnyView(manager(co, state))
        case "setup": state.tab = .setup; content = AnyView(manager(co, state))
        case _ where view.hasPrefix("settings-"):
            let page = String(view.dropFirst(9))
            guard page == "about" || ManagerView.settings.contains(where: { $0.id == page }) else {
                print("unknown settings page \(page)")
                return false
            }
            state.place = page; content = AnyView(manager(co, state, height: sw(640)))
        default: state.tab = .drives; content = AnyView(manager(co, state))
        }
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = host.appearance
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: out))) != nil
    }

    static func rehearse(fixture: String, into dir: String, steps: String) -> Int32 {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let co = Fixtures.make(fixture) else { print("unknown fixture \(fixture)"); return 1 }
        return puttingBack {
            let state = ManagerState()
            let w = KitRehearsal.stage(ScaledRoot { ManagerView(co: co, state: state) }, NSSize(width: 700, height: 620))
            let play = KitRehearsal(into: dir) { w }
            play.state = { "at \(state.place), search \"\(ManagerView.search.query)\", on \(ManagerView.search.lit ?? "nothing"), \(UIScale.current.rawValue)" }
            play.wait(1)
            return play.run(steps)
        }
    }

    /// Runs `work`, then puts back every choice the window can change: the page,
    /// the search, the look, the size and the Dock switch.
    static func puttingBack<T>(in d: UserDefaults = .standard, _ work: () -> T) -> T {
        let kept = ["settings.last", "settings.search", "ui.look", UIScale.key, DockPresence.switcherKey].map { ($0, d.object(forKey: $0)) }
        defer { for (k, v) in kept { d.set(v, forKey: k) } }
        return work()
    }

    /// The manager at its natural height for the content, so nothing is cut off in a picture.
    private static func manager(_ co: Coordinator, _ state: ManagerState, height: CGFloat? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ManagerView(co: co, state: state, installCommand: "bash ~/Code/Personal/ntfsutil/ntfsutil.sh install-helper",
                        loginItemInstalled: co.setup.helperInstalled)
                .frame(width: sw(680), height: height ?? sc(state.tab == .drives ? 560 : 800))
        }
    }
}

@MainActor
enum Fixtures {
    nonisolated static let names = ["empty", "healthy", "read-only-by-choice", "new-drive", "hibernated", "dirty", "unclosed-session",
                        "unclosed-checked", "files-open", "mounting", "unmounting-slow", "safe-to-unplug", "setup-missing",
                        "driver-unproven", "self-test-failed", "two-drives", "paused", "long-label", "driver-stopped",
                        "not-responding", "native-busy", "write-protected", "clone", "large-text",
                        "checking-helper", "helper-late", "drive-arriving", "mounting-long", "ejecting", "eject-queued",
                        "quick-checking", "self-testing", "waking"]

    static func facts(_ id: String = "disk4s1", _ label: String = "Elements", size: Int64 = 2_000_398_934_016,
                      native: String? = nil) -> VolumeFacts {
        VolumeFacts(diskID: id, serial: "5c08f4c03e77ebfe", label: label, sizeBytes: size, bus: "USB", isInternal: false,
                    isWritableMedia: true, nativeMountPoint: native, wholeDisk: String(id.prefix(5)))
    }
    private static func drive(_ phase: Phase, rule: Rule = .readWrite, id: String = "disk4s1", label: String = "Elements",
                              free: Int64? = nil, _ edit: (inout Drive) -> Void = { _ in }) -> Drive {
        var native: String?
        if case .readOnly = phase { native = "/Volumes/\(label)" }
        var d = Drive(facts: facts(id, label, native: native), phase: phase, rule: rule)
        d.freeBytes = free
        edit(&d)
        return d
    }
    private static let ready = HelperReply(code: 0).with { $0.version = "1"; $0.proven = true; $0.provenAt = "2026-12-02 17:40"; $0.fuseVersion = "1.2.9"; $0.librariesSafe = true }
    private static let home = "/Users/you/ntfs-Elements"
    private static func t(_ minutesAgo: Double) -> Date { Date().addingTimeInterval(-minutesAgo * 60) }

    private static let log: [Activity] = [
        Activity(at: t(1), drive: "Elements", kind: .good, text: "Mounted for writing at /Users/you/ntfs-Elements."),
        Activity(at: t(34), drive: "Elements", kind: .info, text: "Unmounted before sleep. It will be mounted again on wake."),
        Activity(at: t(190), drive: "Media", kind: .caution, text: "Left read-only. Windows did not shut down fully on this drive."),
        Activity(at: t(300), drive: "Elements", kind: .bad, text: "Unplugged while it was open for writing. It will be read-only next time until you decide."),
        Activity(at: t(301), drive: "Elements", kind: .caution, text: "Files on the drive are still open in Preview (4412), mds (512). Close them and try again."),
        Activity(at: t(1500), drive: "This Mac", kind: .good, text: "The driver passed its self-test."),
        Activity(at: t(1501), drive: "This Mac", kind: .info, text: "Automatic mounting resumed."),
    ]
    private static let known: [(serial: String, label: String, rule: Rule)] = [
        ("5c08f4c03e77ebfe", "Elements", .readWrite), ("41f77c032d93836e", "Media", .readOnly), ("fda30f0f3f5d0141", "Old laptop", .ask),
    ]

    static func make(_ name: String) -> Coordinator? {
        guard names.contains(name) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsutil-fixture-\(ProcessInfo.processInfo.processIdentifier)")
        let co = Coordinator(store: Store(dir: dir), mounter: DevMounter(helper: "/usr/bin/false", dir: dir.path), ops: DevDiskOps(dir: dir.path))
        var drives: [Drive] = []
        var setup = SetupState.ready
        var detail = ready
        var paused = false
        var testFailure: String?
        var checked = true, late = false, checking = false
        var arriving: [String: String] = [:]
        var selfTestSince: Date?
        let tb: Int64 = 1_000_000_000_000

        switch name {
        case "empty": break
        case "healthy": drives = [drive(.writable(mountPoint: home), free: 1_240 * 1_000_000_000)]
        case "read-only-by-choice": drives = [drive(.readOnly(nil), rule: .readOnly)]
        case "new-drive": drives = [drive(.readOnly(.awaitingAnswer), rule: .ask)]
        case "hibernated": drives = [drive(.readOnly(.hibernated))]
        case "dirty": drives = [drive(.readOnly(.dirty))]
        case "unclosed-session": drives = [drive(.readOnly(.unclosedSession)) { $0.sessionOpen = true }]
        case "unclosed-checked":
            drives = [drive(.readOnly(.unclosedSession)) {
                $0.sessionOpen = true
                $0.checkResult = ["Windows has not flagged this drive.", "The quick structure check found no problems.",
                                  "This is a quick look, not a full check. Only chkdsk on Windows examines every file."]
            }]
        case "files-open":
            drives = [drive(.writable(mountPoint: home), free: tb) {
                $0.failure = "Files on the drive are still open in Preview (4412), mds (512). Close them and try again."
            }]
        case "mounting": drives = [drive(.mounting) { $0.startWork("Mounting", limit: Coordinator.mountLimit) }]
        case "mounting-long":
            drives = [drive(.mounting) { $0.startWork("Mounting", limit: Coordinator.mountLimit); $0.busySince = Date().addingTimeInterval(-14) }]
        case "ejecting":
            drives = [drive(.unmounting) { $0.startWork("Ejecting", limit: Coordinator.ejectLimit) }]
        case "eject-queued":
            drives = [drive(.unmounting) { $0.startWork("Unmounting", limit: 70) },
                      drive(.writable(mountPoint: "/Users/you/ntfs-Media"), id: "disk5s2", label: "Media", free: tb) { $0.queued = true }]
        case "quick-checking":
            drives = [drive(.readOnly(.unclosedSession)) {
                $0.sessionOpen = true
                $0.startWork("Checking the drive", limit: Coordinator.checkLimit)
                $0.busySince = Date().addingTimeInterval(-37)
            }]
        case "checking-helper": checked = false; setup = SetupState(); detail = HelperReply(code: HelperCode.notInstalled)
        case "helper-late": late = true; setup = SetupState(); detail = HelperReply(code: HelperCode.notInstalled)
        case "drive-arriving": arriving = ["disk4s1": "Elements"]
        case "self-testing":
            setup.driverProven = false; detail.proven = false; detail.provenAt = ""
            selfTestSince = Date().addingTimeInterval(-14)
            drives = [drive(.readOnly(.driverUnproven))]
        case "waking": checking = true; drives = [drive(.writable(mountPoint: home), free: 1_240 * 1_000_000_000)]
        case "unmounting-slow":
            drives = [drive(.unmounting) { $0.failure = "The drive is unmounted but still finishing its writes. Do not unplug it yet." }]
        case "safe-to-unplug": drives = [drive(.safeToUnplug)]
        case "setup-missing":
            setup = SetupState(); detail = HelperReply(code: HelperCode.notInstalled)
            drives = [drive(.readOnly(.setupMissing))]
        case "driver-unproven":
            co.setDefaultRule(.readWrite)
            setup.driverProven = false; detail.proven = false; detail.provenAt = ""
            drives = [drive(.readOnly(.driverUnproven))]
        case "self-test-failed":
            setup.driverProven = false; detail.proven = false; detail.provenAt = ""
            testFailure = "The driver failed its self-test: a file was different after unmounting and mounting again. Writing to drives stays off until it passes."
            drives = [drive(.readOnly(.driverUnproven))]
        case "two-drives":
            drives = [drive(.writable(mountPoint: home), free: 1_240 * 1_000_000_000),
                      drive(.readOnly(.hibernated), id: "disk5s2", label: "Media")]
        case "paused": paused = true; drives = [drive(.readOnly(.paused))]
        case "long-label":
            drives = [drive(.writable(mountPoint: "/Users/you/ntfs-Family_photos_and_scans_1998-2019_do_not_delete"),
                            label: "Family photos and scans 1998-2019 do not delete", free: 12 * 1_000_000_000) {
                $0.note = nil
            }]
        case "driver-stopped": drives = [drive(.readOnly(.driverStopped)) { $0.sessionOpen = true }]
        case "not-responding": drives = [drive(.writable(mountPoint: home)) { $0.unresponsive = true }]
        case "native-busy": drives = [drive(.readOnly(.nativeBusy))]
        case "write-protected": drives = [drive(.readOnly(.writeProtected))]
        case "clone": drives = [drive(.writable(mountPoint: home), free: tb), drive(.readOnly(.twinMounted), id: "disk5s1", label: "Elements")]
        case "large-text":
            UIScale.override = .lg
            drives = [drive(.writable(mountPoint: home), free: tb), drive(.readOnly(.unclosedSession), id: "disk5s2", label: "Media")]
        default: return nil
        }
        co.applyFixture(drives: drives, setup: setup, detail: detail, paused: paused,
                        activity: name == "empty" ? [] : log, known: name == "empty" ? [] : known, selfTestFailure: testFailure,
                        checked: checked, late: late, arriving: arriving, selfTestSince: selfTestSince, checking: checking)
        return co
    }
}

extension HelperReply {
    func with(_ edit: (inout HelperReply) -> Void) -> HelperReply { var c = self; edit(&c); return c }
}

// ── What the screens say ────────────────────────────────────────────────────

/// Checks what the window and the desktop widget say about a drive, on made-up
/// ones and without drawing them. Run with `--probe-engine`.
@MainActor
func probeScreens() -> [String] {
    var lines: [String] = []
    func check<T: Equatable>(_ name: String, _ got: T, _ want: T) { lines.append(got == want ? "ok   \(name)" : "FAIL \(name)  (got: \(got))") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfsutil-probe-\(ProcessInfo.processInfo.processIdentifier)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let one = DriveState.One(id: "a", name: "Elements", word: "Writable", tone: 1, free: 0, size: 1)
    func shown(_ edit: (inout DriveState) -> Void) -> DriveState { var s = DriveState(word: "1 drive", tone: 1, paused: false, drives: [one]); edit(&s); return s }
    let safe = shown { $0.drives[0].word = Drive(facts: Fixtures.facts(), phase: .safeToUnplug, rule: .ask).chip.text }
    let moments = safe.moments(from: Date(timeIntervalSince1970: 0))
    check("widget: safe to unplug is said at first, and stops before a redraw can be late", moments.map { "\($0.state.drives[0].word) \($0.at.timeIntervalSince1970 < WidgetHost.gap)" }, ["Safe to unplug true", "Ejected true"])
    check("widget: any other word stays until it changes", shown { _ in }.moments(from: Date()).count, 1)
    check("widget: pausing with a drive open for writing draws again", shown { $0.paused = true }.headline == shown { _ in }.headline, false)
    check("widget: a new reason under the same word draws again", shown { $0.drives[0].why = "Windows left it hibernated" }.headline == shown { _ in }.headline, false)
    check("widget: free space alone does not", shown { $0.drives[0].free = 9 }.headline == shown { _ in }.headline, true)
    check("widget: a small volume keeps its free space", DriveState.amount(DriveState.rough(750_000_000, of: 800_000_000)), "744 MB")
    check("widget: a large one is told in gigabytes", DriveState.amount(DriveState.rough(612_400_000_000, of: 2_000_000_000_000)), "612 GB")

    let gb: Int64 = 1_000_000_000
    let row = SpaceRow(free: 99 * gb, size: 100 * gb, blocks: 44)
    check("space: a lit block says what is used, a dark one what is free", [row?.says(0), row?.says(1)], ["\(sizeText(gb)) used, 1% full", "\(sizeText(99 * gb)) free"])
    check("space: a drive that reports no size has no blocks", SpaceRow(free: 0, size: 0, blocks: 44)?.says(0), nil)

    var unproven = SetupState.ready
    unproven.driverProven = false
    check("preview: a new drive with writing on", PlugPreview(paused: false, rule: .readWrite, setup: .ready).outcome.words, "Read and write")
    check("preview: no writing is promised before the driver is proven", PlugPreview(paused: false, rule: .readWrite, setup: unproven).outcome.words, Blocker.driverUnproven.short)

    let store = Store(dir: dir)
    store.update { $0.labels = ["1": "Elements", "2": "Private"]; $0.rules = ["2": .ignore]; $0.defaultRule = .readOnly }
    let co = Coordinator(store: store, mounter: DevMounter(helper: "/usr/bin/false", dir: dir.path), ops: DevDiskOps(dir: dir.path))
    co.applyFixture(drives: [Drive(facts: Fixtures.facts(), phase: .readOnly(nil), rule: .readOnly)], setup: .ready, detail: HelperReply(code: 0), paused: false, activity: [], known: co.knownDrives)
    check("no drive connected: an ignored one is not named", co.awayDrives.map(\.label), ["Elements"])
    co.setDefaultRule(.readWrite)
    check("a new default is at once the rule of a drive without its own", [co.knownDrives.first { $0.serial == "1" }?.rule, co.drives[0].rule], [.readWrite, .readWrite])

    let old = dir.appendingPathComponent("app.lock").path
    if case .mine(let fd) = SingleInstance.lock(old) {
        check("one copy: a version with the old lock counts as running", AppDelegate.isOnlyCopy(in: dir, id: "ntfsutil-probe"), false)
        close(fd)
    }
    SingleInstance.release()
    check("one copy: with neither lock taken it starts", AppDelegate.isOnlyCopy(in: dir, id: "ntfsutil-probe"), true)

    let name = dir.lastPathComponent, d = UserDefaults(suiteName: name)!
    Snapshot.puttingBack(in: d) { d.set(true, forKey: DockPresence.switcherKey) }
    check("a rehearsal leaves the Dock switch as it was", d.object(forKey: DockPresence.switcherKey) == nil, true)
    d.removePersistentDomain(forName: name)
    return lines
}
