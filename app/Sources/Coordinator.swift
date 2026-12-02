// Coordinator.swift
// The one place that knows the state of every NTFS drive and acts on it. It
// takes events (a drive appeared, the Mac is about to sleep, the owner clicked
// Eject), asks Engine.swift what should happen, carries that out through the
// helper, and publishes the result for the menu and the window to draw.
//
// It keeps no beliefs it cannot re-check. After every action, and on a timer,
// it looks at the mount table and the running drivers again, because a mount
// made in a terminal or a driver that died is only visible there.

import Foundation
import SwiftUI

/// One NTFS volume as the owner sees it.
struct Drive: Identifiable, Equatable {
    var facts: VolumeFacts
    var phase: Phase
    var rule: Rule
    /// The helper has a write session for this drive that never closed.
    var sessionOpen = false
    var sessionSince: String?
    /// When the action in progress started, if one is.
    var busySince: Date?
    /// The last thing that went wrong for this drive, in plain words.
    var failure: String?
    var freeBytes: Int64?
    var note: String?
    /// The result of the last quick check, ready to show.
    var checkResult: [String]?
    var stayedThroughSleep = false
    /// Mounted, but the last look at it got no answer in time.
    var unresponsive = false

    var id: String { facts.diskID }
    var mountPoint: String? {
        switch phase {
        case .writable(let mp), .driverReadOnly(let mp, _): return mp
        case .readOnly: return facts.nativeMountPoint
        default: return nil
        }
    }
    var blocker: Blocker? {
        switch phase {
        case .readOnly(let b): return b
        case .driverReadOnly(_, let b): return b
        default: return nil
        }
    }
    var isBusy: Bool { busySince != nil }
}

@MainActor
final class Coordinator: ObservableObject {
    @Published private(set) var drives: [Drive] = []
    @Published private(set) var setup = SetupState()
    /// The helper's own account of itself, for the Setup tab.
    @Published private(set) var setupDetail = HelperReply(code: HelperCode.notInstalled)
    @Published private(set) var paused = false
    @Published private(set) var defaultRule: Rule = .ask
    @Published private(set) var activity: [Activity] = []
    @Published private(set) var knownDrives: [(serial: String, label: String, rule: Rule)] = []
    @Published private(set) var selfTestRunning = false
    @Published private(set) var selfTestFailure: String?

    let store: Store
    let mounter: Mounter
    let ops: DiskOps
    /// Called with a title and a body when something is worth a notification.
    var notify: (String, String) -> Void = { _, _ in }

    private var busy: Set<String> = []
    private var tickCount = 0

    /// The whole budget for unmounting before sleep. macOS sleeps about 30 s
    /// after announcing it whatever an app does, so this stays well inside.
    nonisolated static let sleepBudget: TimeInterval = 20

    init(store: Store, mounter: Mounter, ops: DiskOps) {
        self.store = store
        self.mounter = mounter
        self.ops = ops
        paused = store.state.paused
        defaultRule = store.state.defaultRule
        activity = store.activity
        publishKnown()
    }

    var overall: Engine.Overall {
        Engine.overall(phases: drives.map(\.phase), paused: paused, setupBlocked: !setup.ready)
    }

    // ── Setup ───────────────────────────────────────────────────────────────

    func refreshSetup() async {
        let r = await mounter.call(["version"], timeout: 20)
        setupDetail = r
        setup = SetupState(helperInstalled: r.ok,
                           versionMatches: r.version == Engine.helperVersion,
                           driverProven: r.proven ?? false,
                           fusePresent: r.ok && r.fuseVersion != "missing",
                           librariesSafe: r.librariesSafe ?? false)
    }

    func runSelfTest() async {
        guard !selfTestRunning else { return }
        selfTestRunning = true
        selfTestFailure = nil
        let r = await mounter.call(["prove"], timeout: 240)
        selfTestRunning = false
        if r.ok {
            log(.good, "This Mac", "The driver passed its self-test.")
        } else {
            selfTestFailure = r.code == HelperCode.notInstalled ? Blocker.setupMissing.sentence : r.message
            log(.bad, "This Mac", "The self-test did not pass. \(selfTestFailure ?? "")")
        }
        await refreshSetup()
        await reconsiderBlocked()
    }

    /// After setup changes, drives that were only waiting on setup get another look.
    func reconsiderBlocked() async {
        for d in drives {
            guard let b = d.blocker, [.setupMissing, .setupOutdated, .driverUnproven, .fuseMissing, .fuseUnsafe, .unreadable].contains(b) else { continue }
            await diskAppeared(d.facts, trigger: .appStart)
        }
    }

    // ── A drive appears ─────────────────────────────────────────────────────

    /// Handle a volume that was plugged in, was found at launch, or needs
    /// looking at again. `facts` is whatever the system reported; the serial
    /// and anything about drivers and sessions is filled in here.
    func diskAppeared(_ reported: VolumeFacts, trigger: Trigger) async {
        var facts = reported
        if facts.isInternal { return }
        let allowImages = store.state.allowImages
        if facts.isDiskImage && !allowImages { return }
        guard !busy.contains(facts.diskID) else { return }

        // Identity and ground truth. A disk image can be read directly; a real
        // drive needs the helper, which also says whether a driver already
        // holds it and whether a write session was left open.
        var held: HelperReply?
        if setup.helperInstalled {
            let r = await mounter.call(["facts", facts.diskID], timeout: 30)
            if r.ok {
                held = r
                if let s = r.serial, !s.isEmpty { facts.serial = s }
                if let l = r.label, !l.isEmpty, facts.label.isEmpty { facts.label = l }
            }
        }
        if facts.serial == nil { facts.serial = LocalProbe.readSerial(node: mounter.node(for: facts.diskID)) }

        if trigger == .plug, let s = facts.serial {
            store.update { $0.held.remove(s); $0.resumeOnWake.remove(s) }
        }
        if let s = facts.serial {
            store.update { $0.labels[s] = facts.displayName }
            publishKnown()
        }
        let rule = store.rule(for: facts.serial)
        var drive = Drive(facts: facts, phase: .readOnly(nil), rule: rule)
        drive.sessionOpen = held?.sessionOpen ?? false
        drive.sessionSince = held?.sessionSince

        // Already mounted by a driver, from a terminal or before a restart of
        // this app: take it as found. Nothing is remounted.
        if held?.driverRunning == true, let mp = held?.mountPoint, !mp.isEmpty {
            drive.phase = held?.modeActual == "rw" ? .writable(mountPoint: mp) : .driverReadOnly(mountPoint: mp, .hibernated)
            put(drive)
            log(.info, facts.displayName, "Found already mounted at \(mp).")
            return
        }

        let situation = Situation(facts: facts, rule: rule, trigger: trigger, paused: paused,
                                  held: facts.serial.map { store.state.held.contains($0) } ?? false,
                                  sessionOpen: drive.sessionOpen, setup: setup, allowImages: allowImages)
        switch Engine.decide(situation) {
        case .leaveAlone:
            remove(facts.diskID)
        case .readOnly(let blocker):
            drive.phase = .readOnly(blocker)
            let had = drives.first { $0.id == facts.diskID }?.blocker
            put(drive)
            if let blocker, blocker != had {
                log(Engine.needsOwner(blocker) ? .caution : .info, facts.displayName, "Left read-only. \(blocker.sentence)")
                if trigger == .plug, Engine.needsOwner(blocker) {
                    notify("\(facts.displayName) is read-only", blocker.sentence)
                }
            }
        case .mountForWriting:
            put(drive)
            var accept = false
            if case .manual(let a) = trigger { accept = a }
            await performMount(facts.diskID, acceptRisk: accept)
        }
    }

    // ── Mounting ────────────────────────────────────────────────────────────

    /// The owner clicked "Mount for writing" (or "Mount for writing anyway").
    func mountForWriting(_ id: String, acceptRisk: Bool = false) async {
        guard let d = drive(id), !d.isBusy else { return }
        if let s = d.facts.serial { store.update { $0.held.remove(s) } }
        await diskAppeared(d.facts, trigger: .manual(acceptRisk: acceptRisk))
    }

    private func performMount(_ id: String, acceptRisk: Bool) async {
        guard var d = drive(id), let serial = d.facts.serial, begin(id) else { return }
        d.phase = .mounting
        d.busySince = Date()
        d.failure = nil
        d.checkResult = nil
        put(d)

        var args = ["mount", id, serial, "rw"]
        if d.facts.isDiskImage { args.append("--allow-image") }
        if acceptRisk { args.append("--accept-risk") }
        let r = await mounter.call(args, timeout: 150)
        end(id)

        guard var after = drive(id) else { return }   // unplugged meanwhile
        after.busySince = nil
        if r.code == HelperCode.goneOrChanged {
            remove(id)
            log(.caution, d.facts.displayName, "Unplugged before it could be mounted.")
            return
        }
        after.phase = Engine.phase(afterMount: r)
        after.note = (r.note?.isEmpty == false) ? r.note : nil
        switch after.phase {
        case .writable(let mp):
            after.sessionOpen = false
            after.facts.nativeMountPoint = nil
            log(.good, d.facts.displayName, "Mounted for writing at \(mp).")
            notify("\(d.facts.displayName) is ready", "Mounted for reading and writing.")
            if let s = after.facts.serial { store.update { $0.held.remove(s) } }
        case .driverReadOnly(_, let b):
            after.facts.nativeMountPoint = nil
            log(.caution, d.facts.displayName, "Mounted read-only. \(b.sentence)")
            notify("\(d.facts.displayName) is read-only", b.sentence)
        case .readOnly(let b):
            let why = b ?? .mountFailed
            // The reason is shown from the phase. A failure line is added only
            // when the helper said something more than that.
            after.failure = why == .mountFailed && !r.message.isEmpty ? r.message : nil
            if why == .unclosedSession { after.sessionOpen = true; after.sessionSince = r.sessionSince ?? after.sessionSince }
            log(.bad, d.facts.displayName, "Not mounted for writing. \(why.sentence) \(after.failure ?? "")")
            notify("\(d.facts.displayName) was not mounted for writing", why.sentence)
        default: break
        }
        put(after)
        await refreshFree(id)
    }

    // ── Unmounting and ejecting ─────────────────────────────────────────────

    /// Unmount the write mount and go back to the macOS read-only one. The
    /// drive is then held: it is not mounted for writing again until replugged.
    func unmount(_ id: String, force: Bool = false) async {
        _ = await release(id, force: force, wait: 30, hold: true, restoreNative: true)
    }

    /// Unmount everything on the drive and power it down, then say it is safe.
    func eject(_ id: String) async {
        guard let d = drive(id), !d.isBusy else { return }
        if d.mountPoint != nil, d.facts.nativeMountPoint == nil || isDriverMounted(d) {
            guard await release(id, force: false, wait: 30, hold: false, restoreNative: false) else { return }
        }
        guard var now = drive(id), begin(id) else { return }
        now.phase = .unmounting
        now.busySince = Date()
        put(now)
        let r = await ops.eject(wholeDisk: d.facts.wholeDisk)
        end(id)
        guard var after = drive(id) else { return }
        after.busySince = nil
        if r.ok {
            after.phase = .safeToUnplug
            after.failure = nil
            after.facts.nativeMountPoint = nil
            log(.good, d.facts.displayName, "Ejected. It is safe to unplug.")
            notify("\(d.facts.displayName) is safe to unplug", "It was unmounted and ejected.")
        } else {
            after.phase = .readOnly(.heldByOwner)
            after.failure = "It was unmounted for writing, but macOS could not eject the disk. \(r.message)"
            log(.caution, d.facts.displayName, after.failure ?? "")
        }
        put(after)
    }

    func ejectAll() async {
        for d in drives where !d.isBusy && d.phase != .safeToUnplug { await eject(d.id) }
    }

    /// Mount the macOS read-only view of a drive that has nothing mounted.
    func mountReadOnly(_ id: String) async {
        guard let d = drive(id), !d.isBusy else { return }
        if isDriverMounted(d) { await unmount(id); return }
        guard d.facts.nativeMountPoint == nil else { return }
        _ = await ops.nativeMount(id)
        log(.info, d.facts.displayName, "Mounted read-only.")
    }

    private func isDriverMounted(_ d: Drive) -> Bool {
        switch d.phase {
        case .writable, .driverReadOnly: return true
        default: return false
        }
    }

    /// The shared unmount. Returns true when the drive ended up unmounted.
    @discardableResult
    private func release(_ id: String, force: Bool, wait: Int, hold: Bool, restoreNative: Bool, quiet: Bool = false) async -> Bool {
        guard var d = drive(id), isDriverMounted(d), let serial = d.facts.serial, begin(id) else { return false }
        let before = d.phase
        d.phase = .unmounting
        d.busySince = Date()
        d.failure = nil
        put(d)

        var args = ["unmount", id, serial, "--wait", String(wait)]
        if force { args.append("--force") }
        let r = await mounter.call(args, timeout: TimeInterval(wait + 40))
        end(id)
        guard var after = drive(id) else { return true }
        after.busySince = nil

        switch r.code {
        case HelperCode.ok:
            if hold { store.update { $0.held.insert(serial) } }
            after.phase = .readOnly(hold ? .heldByOwner : nil)
            after.sessionOpen = r.sessionOpen ?? false
            after.freeBytes = nil
            if restoreNative, await ops.nativeMount(id) { after.facts.nativeMountPoint = "/Volumes/\(after.facts.label)" }
            if !quiet { log(.good, after.facts.displayName, force ? "Force-unmounted." : "Unmounted cleanly.") }
            put(after)
            return true
        case HelperCode.busy:
            after.phase = before
            after.failure = "Files on the drive are still open\(Self.appNames(r.holders)). Close them and try again."
            if !quiet { log(.caution, after.facts.displayName, after.failure ?? "") }
            put(after)
            return false
        case HelperCode.driverLingers:
            // Unmounted, but the driver is still finishing. The phase stays
            // "unmounting" until the watchdog sees the process gone.
            after.phase = .unmounting
            after.failure = "The drive is unmounted but still finishing its writes. Do not unplug it yet."
            log(.caution, after.facts.displayName, after.failure ?? "")
            put(after)
            return false
        default:
            after.phase = before
            after.failure = r.code == HelperCode.notInstalled ? Blocker.setupMissing.sentence : "Could not unmount. \(r.message)"
            log(.bad, after.facts.displayName, after.failure ?? "")
            put(after)
            return false
        }
    }

    /// " in Preview, Finder" from the helper's "Preview (4412);Finder (301)".
    /// Process numbers and system indexers mean nothing to the person reading,
    /// so the numbers go and macOS's own background readers are left out when
    /// a real app is also named.
    nonisolated static func appNames(_ holders: String?) -> String {
        guard let holders, !holders.isEmpty else { return "" }
        var names: [String] = []
        for part in holders.split(separator: ";") {
            let name = part.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        let background: Set<String> = ["mds", "mds_stores", "mdworker", "mdworker_shared", "fseventsd"]
        let apps = names.filter { !background.contains($0) }
        if apps.isEmpty { return names.isEmpty ? "" : " (macOS is still reading the drive)" }
        return " in " + apps.joined(separator: ", ")
    }

    // ── A drive disappears ──────────────────────────────────────────────────

    func diskDisappeared(_ id: String) async {
        guard let d = drive(id) else { return }
        let pulled = Engine.vanishingIsAPull(d.phase)
        remove(id)
        busy.remove(id)
        if let s = d.facts.serial { store.update { $0.held.remove(s) } }
        guard pulled, let serial = d.facts.serial else {
            if d.phase != .safeToUnplug { log(.info, d.facts.displayName, "Unplugged.") }
            return
        }
        log(.bad, d.facts.displayName, "Unplugged while it was open for writing. It will be read-only next time until you decide.")
        notify("\(d.facts.displayName) was unplugged while writable", "It will mount read-only next time until checked.")
        // Clear the mount that now points at nothing. The helper leaves the
        // session record open, because the device was not there to close it.
        _ = await mounter.call(["unmount", id, serial, "--force", "--wait", "5"], timeout: 40)
    }

    // ── Sleep and wake ──────────────────────────────────────────────────────

    /// Unmount every writable drive before the Mac sleeps, inside one budget.
    /// Returns when everything is done or the budget is spent, whichever is first.
    func willSleep() async {
        let deadline = Date().addingTimeInterval(Self.sleepBudget)
        sync()
        let targets = drives.filter { if case .writable = $0.phase { return !$0.isBusy }; return false }
        // A drive in the middle of mounting or unmounting cannot be helped in
        // time. It is flagged so the wake check looks at it.
        for d in drives where d.isBusy { mark(d.id) { $0.stayedThroughSleep = true } }
        let wait = Engine.sleepWait(deadline: deadline)
        await withTaskGroup(of: Void.self) { group in
            for d in targets {
                group.addTask { @MainActor in
                    let ok = await self.release(d.id, force: false, wait: wait, hold: false, restoreNative: false, quiet: true)
                    if ok, let s = d.facts.serial {
                        self.store.update { $0.resumeOnWake.insert(s) }
                        self.log(.info, d.facts.displayName, "Unmounted before sleep. It will be mounted again on wake.")
                    } else {
                        self.mark(d.id) { $0.stayedThroughSleep = true }
                        self.log(.caution, d.facts.displayName, "Stayed mounted through sleep because files were open. Its data was flushed first.")
                    }
                }
            }
        }
        sync()
    }

    func didWake() async {
        await refreshSetup()
        for d in drives {
            if let s = d.facts.serial, store.state.resumeOnWake.contains(s) {
                store.update { $0.resumeOnWake.remove(s) }
                await diskAppeared(d.facts, trigger: .wake)
            }
        }
        await tick()
        for d in drives where d.stayedThroughSleep { mark(d.id) { $0.stayedThroughSleep = false } }
    }

    /// Before shutdown, restart, logout or quitting: unmount what can be.
    func unmountAllForExit(wait: Int = 12) async {
        sync()
        let targets = drives.filter { isDriverMounted($0) && !$0.isBusy }
        await withTaskGroup(of: Void.self) { group in
            for d in targets {
                group.addTask { @MainActor in
                    _ = await self.release(d.id, force: false, wait: wait, hold: false, restoreNative: false, quiet: true)
                }
            }
        }
        sync()
    }

    var writableCount: Int { drives.filter { if case .writable = $0.phase { return true }; return false }.count }

    // ── The watchdog ────────────────────────────────────────────────────────

    /// Look again at what is really mounted. Runs every 15 s and after wake.
    func tick() async {
        tickCount += 1
        if writableCount > 0, tickCount % 2 == 0 { sync() }
        for d in drives where !d.isBusy {
            let node = mounter.node(for: d.id)
            switch d.phase {
            case .writable(let mp), .driverReadOnly(let mp, _):
                let mounted = LocalProbe.mode(at: mp) != nil
                let driver = LocalProbe.driverRunning(node: node)
                if mounted && driver {
                    await refreshFree(d.id)
                } else if !mounted && !driver {
                    await mountVanished(d)
                } else if mounted && !driver {
                    // The driver is gone but its mount is still listed.
                    if let s = d.facts.serial { _ = await mounter.call(["unmount", d.id, s, "--force", "--wait", "5"], timeout: 40) }
                    await mountVanished(d)
                }
            case .unmounting:
                // Waiting on a driver that was slow to exit.
                if !LocalProbe.driverRunning(node: node) {
                    mark(d.id) { $0.phase = .readOnly(.heldByOwner); $0.failure = nil }
                    log(.good, d.facts.displayName, "Finished unmounting.")
                }
            case .readOnly:
                // Mounted from a terminal since the last look.
                if LocalProbe.driverRunning(node: node) { await diskAppeared(d.facts, trigger: .appStart) }
            case .mounting, .safeToUnplug:
                break
            }
        }
    }

    /// A mount this app was showing is gone, and it did not unmount it.
    private func mountVanished(_ d: Drive) async {
        var open = false
        // Nothing is mounted any more, so this only tidies up: it stops a
        // leftover driver and removes the empty folder. It closes no session.
        if let s = d.facts.serial, setup.helperInstalled {
            _ = await mounter.call(["unmount", d.id, s, "--wait", "5"], timeout: 40)
        }
        if let s = d.facts.serial, setup.helperInstalled {
            let r = await mounter.call(["facts", d.id], timeout: 30)
            if r.code == HelperCode.goneOrChanged { await diskDisappeared(d.id); return }
            open = r.sessionOpen ?? false
            _ = s
        }
        if open {
            mark(d.id) { $0.phase = .readOnly(.driverStopped); $0.sessionOpen = true; $0.failure = nil; $0.freeBytes = nil; $0.unresponsive = false }
            log(.bad, d.facts.displayName, "The driver stopped while the drive was open for writing.")
            notify("\(d.facts.displayName): the driver stopped", "Check the drive before writing to it again.")
        } else {
            // Unmounted cleanly by someone else, most likely `ntfsutil off`.
            if let s = d.facts.serial { store.update { $0.held.insert(s) } }
            mark(d.id) { $0.phase = .readOnly(.heldByOwner); $0.freeBytes = nil }
            log(.info, d.facts.displayName, "Unmounted from outside the app.")
        }
        _ = await ops.nativeMount(d.id)
    }

    private func refreshFree(_ id: String) async {
        guard let d = drive(id), let mp = d.mountPoint else { return }
        let free = await LocalProbe.freeBytes(at: mp)
        mark(id) {
            if case .writable = $0.phase { $0.unresponsive = free == nil } else { $0.unresponsive = false }
            $0.freeBytes = free
        }
    }

    // ── Rules, switches, checks ─────────────────────────────────────────────

    func setRule(_ rule: Rule, serial: String) {
        store.update { $0.rules[serial] = rule }
        for d in drives where d.facts.serial == serial { mark(d.id) { $0.rule = rule } }
        publishKnown()
    }

    /// Choose a rule for an attached drive and act on it straight away.
    func answer(_ id: String, rule: Rule) async {
        guard let d = drive(id), let serial = d.facts.serial else { return }
        setRule(rule, serial: serial)
        switch rule {
        case .readWrite: await mountForWriting(id)
        case .readOnly:
            if isDriverMounted(d) { await unmount(id) } else { mark(id) { $0.phase = .readOnly(nil) } }
        case .ignore:
            // Never hide a drive that is still open for writing.
            if isDriverMounted(d) { await unmount(id) }
            if let now = drive(id), !isDriverMounted(now) { remove(id) }
        case .ask: break
        }
    }

    func forget(serial: String) {
        store.update { $0.rules[serial] = nil; $0.labels[serial] = nil; $0.held.remove(serial) }
        publishKnown()
    }

    func setPaused(_ on: Bool) async {
        store.update { $0.paused = on }
        paused = on
        log(.info, "This Mac", on ? "Automatic mounting paused." : "Automatic mounting resumed.")
        guard !on else { return }
        // Resuming means the drives that were only waiting on the pause get
        // mounted now, not at their next plug-in.
        for d in drives.filter({ $0.blocker == .paused }) { await diskAppeared(d.facts, trigger: .appStart) }
    }

    func setDefaultRule(_ rule: Rule) {
        store.update { $0.defaultRule = rule }
        defaultRule = rule
    }

    func quickCheck(_ id: String) async {
        guard let d = drive(id), let serial = d.facts.serial, begin(id) else { return }
        mark(id) { $0.busySince = Date(); $0.checkResult = nil }
        let r = await mounter.call(["check", id, serial], timeout: 300)
        end(id)
        var lines: [String] = []
        switch r.code {
        case HelperCode.ok, HelperCode.checkFoundProblems:
            lines.append(r.dirty == true ? "Windows has flagged this drive as needing a check." : "Windows has not flagged this drive.")
            if r.hibernated == true { lines.append("Windows is hibernated on this drive.") }
            lines.append(r.quickCheck == "ok" ? "The quick structure check found no problems." : "The quick structure check found problems. \(r.message)")
            lines.append("This is a quick look, not a full check. Only chkdsk on Windows examines every file.")
        case HelperCode.alreadyHeld:
            lines.append("Unmount the drive before checking it.")
        default:
            lines.append(r.code == HelperCode.notInstalled ? Blocker.setupMissing.sentence : "The drive could not be checked. \(r.message)")
        }
        mark(id) { $0.busySince = nil; $0.checkResult = lines }
        log(r.ok && r.dirty != true ? .info : .caution, d.facts.displayName, "Quick check: \(lines.dropLast().joined(separator: " "))")
    }

    func dismissFailure(_ id: String) { mark(id) { $0.failure = nil; $0.checkResult = nil } }

    func reveal(_ id: String) { if let mp = drive(id)?.mountPoint { ops.reveal(mp) } }

    /// Fill the model with made-up state, for drawing a picture of it.
    func applyFixture(drives: [Drive], setup: SetupState, detail: HelperReply, paused: Bool,
                      activity: [Activity], known: [(serial: String, label: String, rule: Rule)],
                      selfTestFailure: String? = nil) {
        self.drives = drives
        self.setup = setup
        self.setupDetail = detail
        self.paused = paused
        self.activity = activity
        self.knownDrives = known
        self.selfTestFailure = selfTestFailure
    }

    // ── Bookkeeping ─────────────────────────────────────────────────────────

    func drive(_ id: String) -> Drive? { drives.first { $0.id == id } }

    private func put(_ d: Drive) {
        if let i = drives.firstIndex(where: { $0.id == d.id }) { drives[i] = d } else {
            drives.append(d)
            drives.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        }
    }
    private func remove(_ id: String) { drives.removeAll { $0.id == id } }
    private func mark(_ id: String, _ change: (inout Drive) -> Void) {
        guard let i = drives.firstIndex(where: { $0.id == id }) else { return }
        change(&drives[i])
    }
    /// One action at a time per drive. False means one is already running.
    private func begin(_ id: String) -> Bool { busy.insert(id).inserted }
    private func end(_ id: String) { busy.remove(id) }

    private func log(_ kind: Activity.Kind, _ drive: String, _ text: String) {
        store.log(kind, drive: drive, text)
        activity = store.activity
    }
    private func publishKnown() {
        knownDrives = store.state.labels.keys.sorted { (store.state.labels[$0] ?? "") < (store.state.labels[$1] ?? "") }
            .map { ($0, store.state.labels[$0] ?? $0, store.rule(for: $0)) }
    }
    private func sync() { Darwin.sync() }
}
