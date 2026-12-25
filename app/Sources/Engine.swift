// Engine.swift
// The decisions, with nothing else attached: given what is known about a drive
// and what the owner has asked for, should it be mounted for writing, left
// read-only, or left alone, and if not for writing, why not.
//
// These functions read no disks and start nothing, so every rule about when a
// drive may be written to can be checked in a table of cases. The code that
// acts on the answers is in Coordinator.swift, and the helper re-checks the
// rules that protect data, so a mistake here cannot by itself reach a drive.

import Foundation

/// What prompted a decision. Only these may lead to an automatic mount.
enum Trigger: Equatable {
    /// The drive was just plugged in.
    case plug
    /// The Mac woke, and this drive was unmounted by the app before sleeping.
    case wake
    /// The app started and found the drive already attached.
    case appStart
    /// The owner clicked "Mount for writing".
    case manual(acceptRisk: Bool)
}

/// Whether this Mac is able to mount for writing at all.
struct SetupState: Equatable {
    var helperInstalled = false
    var versionMatches = false
    var driverProven = false
    var fusePresent = false
    var librariesSafe = false

    var blocker: Blocker? {
        if !helperInstalled { return .setupMissing }
        if !versionMatches { return .setupOutdated }
        if !fusePresent { return .fuseMissing }
        if !librariesSafe { return .fuseUnsafe }
        if !driverProven { return .driverUnproven }
        return nil
    }
    var ready: Bool { blocker == nil }

    static let ready = SetupState(helperInstalled: true, versionMatches: true, driverProven: true,
                                  fusePresent: true, librariesSafe: true)
}

/// Everything a decision depends on.
struct Situation: Equatable {
    var facts: VolumeFacts
    var rule: Rule
    var trigger: Trigger
    var paused = false
    /// The owner unmounted this drive by hand and has not replugged it.
    var held = false
    /// The helper has a write session for this drive that never closed.
    var sessionOpen = false
    /// Why the helper could not read the drive, when it could not.
    var cannotRead = Blocker.unreadable
    var setup = SetupState.ready
    /// Disk images are only handled when a test turns this on.
    var allowImages = false
}

enum Decision: Equatable {
    /// Not ours to handle: say nothing and do nothing.
    case leaveAlone
    /// Leave it on the macOS read-only mount, for this reason if there is one.
    case readOnly(Blocker?)
    case mountForWriting
}

enum Engine {
    /// The helper version this app was built to talk to.
    static let helperVersion = "3"

    static func decide(_ s: Situation) -> Decision {
        if s.facts.isInternal { return .leaveAlone }
        if s.facts.isDiskImage && !s.allowImages { return .leaveAlone }

        if case .manual(let acceptRisk) = s.trigger {
            // A click overrides the rule, the pause and a manual hold. It does
            // not override anything that protects the drive.
            if let b = s.setup.blocker { return .readOnly(b) }
            if s.facts.serial == nil { return .readOnly(s.cannotRead) }
            if !s.facts.isWritableMedia { return .readOnly(.writeProtected) }
            if s.sessionOpen && !acceptRisk { return .readOnly(.unclosedSession) }
            return .mountForWriting
        }

        // A rule belongs to a serial number, so with none there is nothing to
        // ask about: an answer could not be kept.
        if s.facts.serial == nil { return .readOnly(s.setup.blocker ?? s.cannotRead) }
        switch s.rule {
        case .ignore: return .leaveAlone
        case .readOnly: return .readOnly(nil)
        case .ask: return .readOnly(.awaitingAnswer)
        case .readWrite: break
        }
        // A plug-in is a fresh start, so it clears a manual hold; an app
        // restart or a wake does not.
        if s.held && s.trigger != .plug { return .readOnly(.heldByOwner) }
        if s.paused { return .readOnly(.paused) }
        if let b = s.setup.blocker { return .readOnly(b) }
        if s.sessionOpen { return .readOnly(.unclosedSession) }
        if !s.facts.isWritableMedia { return .readOnly(.writeProtected) }
        return .mountForWriting
    }

    /// What a helper reply to a write-mount request means for the drive.
    static func phase(afterMount r: HelperReply) -> Phase {
        switch r.code {
        case HelperCode.ok:
            let mp = r.mountPoint ?? ""
            if r.modeActual == "rw" { return .writable(mountPoint: mp) }
            // The driver declined to write and mounted read-only by itself.
            return .driverReadOnly(mountPoint: mp, r.reason == "hibernated" ? .hibernated : r.reason == "unclean" ? .unfinished : .mountFailed)
        case HelperCode.unproven: return .readOnly(.driverUnproven)
        case HelperCode.nativeBusy: return .readOnly(.nativeBusy)
        case HelperCode.writeProtected: return .readOnly(.writeProtected)
        case HelperCode.unsafeLibrary: return .readOnly(.fuseUnsafe)
        case HelperCode.mountPointUnusable: return .readOnly(.mountPointUnusable)
        case HelperCode.unclosedSession: return .readOnly(.unclosedSession)
        case HelperCode.probeFailed: return .readOnly(unread(r))
        case HelperCode.checkFoundProblems: return .readOnly(.damaged)
        case HelperCode.dirty: return .readOnly(r.reason == "unfinished" ? .unfinished : .dirty)
        case HelperCode.hibernated: return .readOnly(.hibernated)
        case HelperCode.twinMounted: return .readOnly(.twinMounted)
        case HelperCode.notInstalled: return .readOnly(.setupMissing)
        default: return .readOnly(.mountFailed)
        }
    }

    /// Which of the two "could not read it" reasons a helper answer means.
    static func unread(_ r: HelperReply?) -> Blocker { r?.readWhy == "denied" ? .notAllowed : .unreadable }

    /// Was the drive in a state where vanishing means a write session was cut off?
    static func vanishingIsAPull(_ phase: Phase) -> Bool {
        switch phase {
        case .writable, .mounting, .unmounting: return true
        case .readOnly, .driverReadOnly, .safeToUnplug: return false
        }
    }

    /// How long each volume may take to unmount before sleep, given one shared
    /// deadline. Everything is unmounted at once, so each gets the whole of
    /// what is left, less a margin to sync and report.
    static func sleepWait(deadline: Date, now: Date = Date()) -> Int {
        max(0, Int(deadline.timeIntervalSince(now)) - 2)
    }

    /// The single state the menu bar icon shows for all drives together.
    enum Overall: Equatable { case none, readOnly, writable, working, attention, fault, safe, paused }

    /// The worst thing true of any drive comes first.
    static func overall(_ drives: [Drive], paused: Bool) -> Overall {
        if drives.contains(where: { $0.health == .bad }) { return .fault }
        if drives.contains(where: \.inMotion) { return .working }
        if drives.contains(where: { $0.health == .caution }) { return .attention }
        if drives.isEmpty { return paused ? .paused : .none }
        if drives.allSatisfy({ $0.phase == .safeToUnplug }) { return .safe }
        if drives.contains(where: \.isWritable) { return .writable }
        return paused ? .paused : .readOnly
    }

    /// Does this reason call for the owner, as opposed to being the settled
    /// state of a drive they chose to keep read-only?
    static func needsOwner(_ b: Blocker) -> Bool {
        switch b {
        case .paused, .heldByOwner: return false
        default: return true
        }
    }
}

// ── The table of cases ──────────────────────────────────────────────────────

/// Checks every decision rule against a named case. Run with `--probe-engine`.
func probeEngine() -> [String] {
    var lines: [String] = []
    func check(_ name: String, _ ok: Bool, _ got: String = "") {
        lines.append("\(ok ? "ok  " : "FAIL") \(name)\(ok || got.isEmpty ? "" : "  (got: \(got))")")
    }
    let usb = VolumeFacts(diskID: "disk4s1", serial: "00aa00aa00aa00aa", label: "Elements", sizeBytes: 2_000_000_000_000,
                          bus: "USB", isInternal: false, isWritableMedia: true, nativeMountPoint: "/Volumes/Elements", wholeDisk: "disk4")
    func sit(_ rule: Rule, _ trig: Trigger, _ edit: (inout Situation) -> Void = { _ in }) -> Decision {
        var s = Situation(facts: usb, rule: rule, trigger: trig)
        edit(&s)
        return Engine.decide(s)
    }
    func eq(_ name: String, _ got: Decision, _ want: Decision) { check(name, got == want, "\(got)") }

    eq("rule read-write, healthy, plugged in: mount for writing", sit(.readWrite, .plug), .mountForWriting)
    eq("rule read-write, app start: mount for writing", sit(.readWrite, .appStart), .mountForWriting)
    eq("rule read-write, wake: mount for writing", sit(.readWrite, .wake), .mountForWriting)
    eq("a drive never seen is left read-only and asked about", sit(.ask, .plug), .readOnly(.awaitingAnswer))
    eq("rule read-only stays on the macOS mount with nothing to fix", sit(.readOnly, .plug), .readOnly(nil))
    eq("rule ignore is left alone", sit(.ignore, .plug), .leaveAlone)
    eq("an internal disk is left alone whatever the rule", sit(.readWrite, .plug) { $0.facts.isInternal = true }, .leaveAlone)
    eq("an internal disk is left alone even on a click", sit(.readWrite, .manual(acceptRisk: true)) { $0.facts.isInternal = true }, .leaveAlone)
    eq("a disk image is left alone", sit(.readWrite, .plug) { $0.facts.bus = "Disk Image" }, .leaveAlone)
    eq("a disk image is handled when a test allows it", sit(.readWrite, .plug) { $0.facts.bus = "Disk Image"; $0.allowImages = true }, .mountForWriting)
    eq("paused: read-only", sit(.readWrite, .plug) { $0.paused = true }, .readOnly(.paused))
    eq("setup missing: read-only", sit(.readWrite, .plug) { $0.setup = SetupState() }, .readOnly(.setupMissing))
    eq("helper older than the app: read-only", sit(.readWrite, .plug) { $0.setup.versionMatches = false }, .readOnly(.setupOutdated))
    eq("driver unproven: read-only", sit(.readWrite, .plug) { $0.setup.driverProven = false }, .readOnly(.driverUnproven))
    eq("FUSE-T missing: read-only", sit(.readWrite, .plug) { $0.setup.fusePresent = false }, .readOnly(.fuseMissing))
    eq("FUSE-T changeable by others: read-only", sit(.readWrite, .plug) { $0.setup.librariesSafe = false }, .readOnly(.fuseUnsafe))
    eq("unclosed write session: read-only", sit(.readWrite, .plug) { $0.sessionOpen = true }, .readOnly(.unclosedSession))
    eq("unclosed write session at app start (after a power cut): read-only", sit(.readWrite, .appStart) { $0.sessionOpen = true }, .readOnly(.unclosedSession))
    eq("write-protected: read-only", sit(.readWrite, .plug) { $0.facts.isWritableMedia = false }, .readOnly(.writeProtected))
    eq("serial unreadable: read-only", sit(.readWrite, .plug) { $0.facts.serial = nil }, .readOnly(.unreadable))
    eq("macOS refused the read: says that, not that the drive is at fault", sit(.ask, .plug) { $0.facts.serial = nil; $0.cannotRead = .notAllowed }, .readOnly(.notAllowed))
    eq("serial unreadable, no rule: no question whose answer could not be kept", sit(.ask, .plug) { $0.facts.serial = nil }, .readOnly(.unreadable))
    eq("serial unreadable because setup is missing: says so", sit(.ask, .plug) { $0.facts.serial = nil; $0.setup = SetupState() }, .readOnly(.setupMissing))
    eq("unmounted by hand, app restarts: stays unmounted", sit(.readWrite, .appStart) { $0.held = true }, .readOnly(.heldByOwner))
    eq("unmounted by hand, Mac wakes: stays unmounted", sit(.readWrite, .wake) { $0.held = true }, .readOnly(.heldByOwner))
    eq("unmounted by hand, then replugged: mounts again", sit(.readWrite, .plug) { $0.held = true }, .mountForWriting)

    eq("a click mounts a drive whose rule is ask", sit(.ask, .manual(acceptRisk: false)), .mountForWriting)
    eq("a click mounts while paused", sit(.readOnly, .manual(acceptRisk: false)) { $0.paused = true }, .mountForWriting)
    eq("a click mounts a held drive", sit(.readWrite, .manual(acceptRisk: false)) { $0.held = true }, .mountForWriting)
    eq("a click does not override an unclosed session", sit(.readWrite, .manual(acceptRisk: false)) { $0.sessionOpen = true }, .readOnly(.unclosedSession))
    eq("only 'mount anyway' overrides an unclosed session", sit(.readWrite, .manual(acceptRisk: true)) { $0.sessionOpen = true }, .mountForWriting)
    eq("a click does not override missing setup", sit(.readWrite, .manual(acceptRisk: true)) { $0.setup = SetupState() }, .readOnly(.setupMissing))
    eq("a click does not override an unproven driver", sit(.readWrite, .manual(acceptRisk: true)) { $0.setup.driverProven = false }, .readOnly(.driverUnproven))
    eq("a click does not override write protection", sit(.readWrite, .manual(acceptRisk: true)) { $0.facts.isWritableMedia = false }, .readOnly(.writeProtected))

    func reply(_ code: Int, mode: String? = nil, reason: String? = nil) -> Phase {
        Engine.phase(afterMount: HelperReply(code: code, mountPoint: "/m", modeActual: mode, reason: reason))
    }
    check("helper mounted read-write: writable", reply(0, mode: "rw") == .writable(mountPoint: "/m"))
    check("helper says ok but the driver fell back to read-only on hibernation", reply(0, mode: "ro", reason: "hibernated") == .driverReadOnly(mountPoint: "/m", .hibernated))
    check("fell back for an unclean journal", reply(0, mode: "ro", reason: "unclean") == .driverReadOnly(mountPoint: "/m", .unfinished))
    check("fell back with no reason given: none is made up", reply(0, mode: "ro", reason: "none") == .driverReadOnly(mountPoint: "/m", .mountFailed))
    check("code 24 is a dirty volume", reply(24) == .readOnly(.dirty))
    check("code 24 for unfinished work says so, and offers no button that cannot work", reply(24, reason: "unfinished") == .readOnly(.unfinished))
    check("code 25 is a hibernated volume", reply(25) == .readOnly(.hibernated))
    check("code 23 is an unreadable volume", reply(23) == .readOnly(.unreadable))
    check("code 23 with macOS refusing is a permission, not the drive", Engine.phase(afterMount: { var r = HelperReply(code: 23); r.readWhy = "denied"; return r }()) == .readOnly(.notAllowed))
    check("code 30 on a mount is a damaged volume", reply(30) == .readOnly(.damaged))
    check("code 22 is an unclosed session", reply(22) == .readOnly(.unclosedSession))
    check("code 27 is a clone already open for writing", reply(27) == .readOnly(.twinMounted))
    check("code 14 is macOS still using the drive", reply(14) == .readOnly(.nativeBusy))
    check("code 12 is an unproven driver", reply(12) == .readOnly(.driverUnproven))
    check("code 19 is an unusable folder", reply(19) == .readOnly(.mountPointUnusable))
    check("code 100 is missing setup", reply(100) == .readOnly(.setupMissing))
    check("any other failure is a failed mount", reply(16) == .readOnly(.mountFailed) && reply(101) == .readOnly(.mountFailed))

    check("vanishing while writable is a pull", Engine.vanishingIsAPull(.writable(mountPoint: "/m")))
    check("vanishing while mounting is a pull", Engine.vanishingIsAPull(.mounting))
    check("vanishing while unmounting is a pull", Engine.vanishingIsAPull(.unmounting))
    check("vanishing after 'safe to unplug' is not", !Engine.vanishingIsAPull(.safeToUnplug))
    check("vanishing while read-only is not", !Engine.vanishingIsAPull(.readOnly(nil)))

    let t0 = Date(timeIntervalSince1970: 1000)
    check("sleep: 20 s deadline leaves 18 s to unmount", Engine.sleepWait(deadline: t0.addingTimeInterval(20), now: t0) == 18)
    check("sleep: past the deadline leaves none", Engine.sleepWait(deadline: t0, now: t0.addingTimeInterval(5)) == 0)

    typealias O = Engine.Overall
    func ov(_ p: [Phase], paused: Bool = false) -> O { Engine.overall(p.map { Drive(facts: usb, phase: $0, rule: .ask) }, paused: paused) }
    check("icon: no drives", ov([]) == .none)
    check("icon: paused with no drives", ov([], paused: true) == .paused)
    check("icon: read-only by choice is calm", ov([.readOnly(nil)]) == .readOnly)
    check("icon: writable", ov([.writable(mountPoint: "/m")]) == .writable)
    check("icon: working wins while anything is in motion", ov([.writable(mountPoint: "/m"), .mounting]) == .working)
    check("icon: a drive needing the owner outranks a healthy one", ov([.writable(mountPoint: "/m"), .readOnly(.hibernated)]) == .attention)
    check("icon: mounted read-only from a terminal is calm", ov([.driverReadOnly(mountPoint: "/m", nil)]) == .readOnly)
    check("icon: a drive held by the owner is not an alarm", ov([.readOnly(.heldByOwner)]) == .readOnly)
    check("icon: a new drive awaiting an answer asks for attention", ov([.readOnly(.awaitingAnswer)]) == .attention)
    return lines
}
