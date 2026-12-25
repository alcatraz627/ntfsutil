// Models.swift
// The vocabulary the rest of the app speaks: what is known about a drive, what
// the owner has decided about it, where it is in its life from plugged in to
// safely gone, and the reasons a request can be turned down.
//
// Nothing here does any work. These are the values the decision code takes in
// and hands back, which is what lets that code be tested without a real drive.

import Foundation

/// What the owner wants done with one particular drive when it is plugged in.
enum Rule: String, Codable, CaseIterable {
    /// Leave it read-only and ask. The setting for a drive never seen before.
    case ask
    case readWrite
    case readOnly
    /// Do not touch it and do not mention it.
    case ignore

    var title: String {
        switch self {
        case .ask: return "Ask once"
        case .readWrite: return "Read and write"
        case .readOnly: return "Read only"
        case .ignore: return "Ignore this drive"
        }
    }
}

/// What can be read about an NTFS volume without mounting it.
struct VolumeFacts: Equatable, Codable {
    /// The system's name for the partition, such as "disk4s1". It can be handed
    /// to a different drive after a replug, so it is never trusted by itself.
    var diskID: String
    /// The volume's own serial number, which follows the drive between
    /// plug-ins. Nil when it could not be read, which happens for a real drive
    /// until setup is finished, because reading it needs root.
    var serial: String?
    var label: String
    var sizeBytes: Int64
    /// "USB", "Thunderbolt", "Disk Image" and so on.
    var bus: String
    var isInternal: Bool
    var isWritableMedia: Bool
    /// Where macOS has it mounted read-only, if it does.
    var nativeMountPoint: String?
    /// The whole disk this partition belongs to, such as "disk4".
    var wholeDisk: String

    var isDiskImage: Bool { bus == "Disk Image" }
    var displayName: String { label.isEmpty ? "Untitled (\(diskID))" : label }
}

/// Why a drive is not mounted for writing. One of these is shown whenever the
/// answer to "can I write to it" is no, with the fix that goes with it.
enum Blocker: String, Codable, Equatable {
    case setupMissing
    case setupOutdated
    case driverUnproven
    case fuseMissing
    case fuseUnsafe
    case unclosedSession
    case unreadable
    case notAllowed
    case damaged
    case twinMounted
    case writeProtected
    case hibernated
    case dirty
    case unfinished
    case nativeBusy
    case mountFailed
    case mountPointUnusable
    case paused
    case awaitingAnswer
    case heldByOwner
    case notResponding
    case driverStopped

    /// What happened, in the owner's words.
    var sentence: String {
        switch self {
        case .setupMissing: return "Setup is not finished, so this Mac cannot mount drives for writing yet."
        case .setupOutdated: return "The installed helper is an older version than this app."
        case .driverUnproven: return "The driver has not passed its self-test on this Mac since it last changed."
        case .fuseMissing: return "FUSE-T is not installed."
        case .fuseUnsafe: return "FUSE-T files can be changed by other accounts."
        case .unclosedSession: return "Its last write session never closed."
        case .unreadable: return "The drive could not be read."
        case .notAllowed: return "macOS has not allowed NTFSUtil to read this drive."
        case .damaged: return "The quick structure check found problems."
        case .twinMounted: return "A drive with the same serial number is open for writing."
        case .writeProtected: return "The drive reports itself write-protected."
        case .hibernated: return "Windows did not shut down fully on this drive."
        case .dirty: return "Windows marked this drive as needing a check."
        case .unfinished: return "Windows left unfinished work on this drive."
        case .nativeBusy: return "macOS is still using the drive, so it could not be switched over."
        case .mountFailed: return "The drive could not be mounted for writing."
        case .mountPointUnusable: return "The folder this drive mounts at cannot be used."
        case .paused: return "Automatic mounting is paused."
        case .awaitingAnswer: return "This drive has no rule yet."
        case .heldByOwner: return "Closed for writing until it is plugged in again."
        case .notResponding: return "The drive has stopped answering."
        case .driverStopped: return "The driver stopped unexpectedly."
        }
    }

    /// The state in a few words, for the tooltip on the state chip.
    var short: String {
        switch self {
        case .setupMissing: return "Read-only until setup is finished"
        case .setupOutdated: return "Read-only until the helper is updated"
        case .driverUnproven: return "Read-only until the driver passes its self-test"
        case .fuseMissing: return "Read-only until FUSE-T is installed"
        case .fuseUnsafe: return "Read-only until FUSE-T is reinstalled"
        case .unclosedSession: return "Read-only, its last write session never closed"
        case .unreadable: return "Read-only, the drive could not be read"
        case .notAllowed: return "Read-only until macOS allows NTFSUtil to read it"
        case .damaged: return "Read-only, the quick check found problems"
        case .twinMounted: return "Read-only, a clone is open for writing"
        case .writeProtected: return "Read-only, the drive is write-protected"
        case .hibernated: return "Read-only, Windows left it hibernated"
        case .dirty: return "Read-only, Windows marked it as needing a check"
        case .unfinished: return "Read-only, Windows left work unfinished on it"
        case .nativeBusy: return "Read-only, macOS is still using the drive"
        case .mountFailed: return "Read-only, the last mount for writing failed"
        case .mountPointUnusable: return "Read-only, its mount folder cannot be used"
        case .paused: return "Read-only while auto-mount is off"
        case .awaitingAnswer: return "Read-only until you choose a rule"
        case .heldByOwner: return "Closed for writing until it is plugged in again"
        case .notResponding: return "The drive has stopped answering"
        case .driverStopped: return "Read-only, the driver stopped unexpectedly"
        }
    }

    /// What clears it.
    var fix: String {
        switch self {
        case .setupMissing, .setupOutdated: return "Open Setup and run the one command shown there."
        case .driverUnproven: return "Run the self-test from Setup. It uses a temporary file."
        case .fuseMissing: return "Install FUSE-T from fuse-t.org, then run the self-test."
        case .fuseUnsafe: return "Reinstall FUSE-T so its files belong to the system."
        case .unclosedSession: return "Check it with chkdsk on Windows, or mount it for writing anyway. A quick check is offered here."
        case .unreadable: return "Unplug it, plug it back in and try again."
        case .notAllowed: return "Turn on NTFSUtil under Full Disk Access, then try again."
        case .damaged: return "Run chkdsk on Windows. This app never repairs a drive."
        case .twinMounted: return "Eject the other drive first. Only one of the pair can be open for writing at a time."
        case .writeProtected: return "Look for a lock switch on the drive or its enclosure."
        case .hibernated: return "Start Windows with this drive attached and choose Shut down. Restart and Sleep leave it locked."
        case .dirty: return "Mount it for writing anyway, or run chkdsk on Windows to clear it."
        case .unfinished: return "Plug it into a Windows PC once and eject it there. That finishes the work."
        case .nativeBusy: return "Close Finder windows and previews on the drive, then choose Mount for writing."
        case .mountFailed: return "Unplug the drive, plug it back in and try again. The Activity tab has the driver's own message."
        case .mountPointUnusable: return "Move or rename the folder named in the Activity tab."
        case .paused: return "Resume it, or choose Mount for writing."
        case .awaitingAnswer: return "It is read-only until you choose. Your choice is remembered."
        case .heldByOwner: return "Choose Mount for writing, or plug it in again."
        case .notResponding: return "Wait a moment. If it does not recover, use Force unmount, which can lose unsaved changes."
        case .driverStopped: return "Check the drive before writing to it again."
        }
    }
}

/// Where a drive is in its life, as the owner would describe it.
enum Phase: Equatable {
    /// Attached, and either unmounted or on the macOS read-only mount.
    case readOnly(Blocker?)
    case mounting
    case writable(mountPoint: String)
    /// Mounted by the third-party driver but read-only, because the driver
    /// itself declined to write (a hibernated volume, for instance) or because
    /// that is what was asked for in a terminal. The reason is nil when unknown.
    case driverReadOnly(mountPoint: String, Blocker?)
    case unmounting
    /// Unmounted and the driver has exited. The only state called safe.
    case safeToUnplug
}

/// What a quick check found, in the words shown under the drive.
struct CheckResult: Equatable {
    var lines: [String]
    /// The check ran and nothing was wrong.
    var clean = false
    /// What the result is worth. Shown with it, and left out of the log.
    var note: String?

    init(lines: [String], clean: Bool = false, note: String? = nil) { (self.lines, self.clean, self.note) = (lines, clean, note) }

    init(_ r: HelperReply) {
        switch r.code {
        case HelperCode.ok, HelperCode.checkFoundProblems:
            lines = [r.dirty == true ? "Windows has flagged this drive as needing a check." : "Windows has not flagged this drive."]
            if r.hibernated == true { lines.append("Windows is hibernated on this drive.") }
            lines.append(r.quickCheck == "ok" ? "The quick structure check found no problems." : "The quick structure check found problems. \(r.message)")
            clean = r.quickCheck == "ok" && r.dirty != true && r.hibernated != true
            note = "This is a quick look, not a full check. Only chkdsk on Windows examines every file."
        case HelperCode.alreadyHeld: lines = ["The drive is open, so it was not checked. Make it read-only first."]
        case HelperCode.notInstalled: lines = [Blocker.setupMissing.sentence]
        default: lines = ["The drive could not be checked. \(r.message)"]
        }
    }
}

/// One line in the Activity tab.
struct Activity: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case info, good, caution, bad }
    var id = UUID()
    var at: Date
    var drive: String
    var kind: Kind
    var text: String
}

/// A write session the helper recorded as opened and never closed.
struct OpenSession: Codable, Equatable {
    var serial: String
    var id: String
    var label: String
    var mountPoint: String
    var since: String
    var live: Bool

    enum CodingKeys: String, CodingKey {
        case serial, id, label, since, live
        case mountPoint = "mount_point"
    }
}

/// How the privileged helper answers. The number is the contract: the app
/// branches on `code`, never on the wording of `message`.
struct HelperReply: Codable, Equatable {
    var code: Int
    var message: String = ""
    var mountPoint: String? = nil
    var modeActual: String? = nil
    var reason: String? = nil
    var holders: String? = nil
    var version: String? = nil
    var driverSHA: String? = nil
    var proven: Bool? = nil
    var provenAt: String? = nil
    var fuseVersion: String? = nil
    var dirty: Bool? = nil
    var hibernated: Bool? = nil
    var note: String? = nil
    var serial: String? = nil
    var label: String? = nil
    var ntfs: Bool? = nil
    var driverRunning: Bool? = nil
    var sessionOpen: Bool? = nil
    var sessionSince: String? = nil
    var sessionClosed: Bool? = nil
    var wasMounted: Bool? = nil
    var quickCheck: String? = nil
    var librariesSafe: Bool? = nil
    var sessions: [OpenSession]? = nil
    var nativeMountPoint: String? = nil
    /// Why the drive could not be read, in macOS's words, and as a word to branch on.
    var readError: String? = nil
    var readWhy: String? = nil

    var ok: Bool { code == 0 }

    // Written out by hand because the helper leaves out `message` when it has
    // nothing to say, and a generated decoder would reject the whole reply.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(Int.self, forKey: .code)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        mountPoint = try c.decodeIfPresent(String.self, forKey: .mountPoint)
        modeActual = try c.decodeIfPresent(String.self, forKey: .modeActual)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        holders = try c.decodeIfPresent(String.self, forKey: .holders)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        driverSHA = try c.decodeIfPresent(String.self, forKey: .driverSHA)
        proven = try c.decodeIfPresent(Bool.self, forKey: .proven)
        provenAt = try c.decodeIfPresent(String.self, forKey: .provenAt)
        fuseVersion = try c.decodeIfPresent(String.self, forKey: .fuseVersion)
        dirty = try c.decodeIfPresent(Bool.self, forKey: .dirty)
        hibernated = try c.decodeIfPresent(Bool.self, forKey: .hibernated)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        serial = try c.decodeIfPresent(String.self, forKey: .serial)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        ntfs = try c.decodeIfPresent(Bool.self, forKey: .ntfs)
        driverRunning = try c.decodeIfPresent(Bool.self, forKey: .driverRunning)
        sessionOpen = try c.decodeIfPresent(Bool.self, forKey: .sessionOpen)
        sessionSince = try c.decodeIfPresent(String.self, forKey: .sessionSince)
        sessionClosed = try c.decodeIfPresent(Bool.self, forKey: .sessionClosed)
        wasMounted = try c.decodeIfPresent(Bool.self, forKey: .wasMounted)
        quickCheck = try c.decodeIfPresent(String.self, forKey: .quickCheck)
        librariesSafe = try c.decodeIfPresent(Bool.self, forKey: .librariesSafe)
        sessions = try c.decodeIfPresent([OpenSession].self, forKey: .sessions)
        nativeMountPoint = try c.decodeIfPresent(String.self, forKey: .nativeMountPoint)
        readError = try c.decodeIfPresent(String.self, forKey: .readError)
        readWhy = try c.decodeIfPresent(String.self, forKey: .readWhy)
    }

    init(code: Int, message: String = "", mountPoint: String? = nil, modeActual: String? = nil, reason: String? = nil) {
        self.code = code
        self.message = message
        self.mountPoint = mountPoint
        self.modeActual = modeActual
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case code, message, reason, holders, version, proven, dirty, hibernated, note, serial, label, ntfs, sessions
        case driverRunning = "driver_running"
        case sessionOpen = "session_open"
        case sessionSince = "session_since"
        case sessionClosed = "session_closed"
        case wasMounted = "was_mounted"
        case quickCheck = "quick_check"
        case librariesSafe = "libraries_safe"
        case nativeMountPoint = "native_mount_point"
        case readError = "read_error"
        case readWhy = "read_why"
        case mountPoint = "mount_point"
        case modeActual = "mode_actual"
        case driverSHA = "driver_sha256"
        case provenAt = "proven_at"
        case fuseVersion = "fuse_version"
    }
}

/// The helper's exit codes, named. Kept in step with `root/ntfsutil-root`.
enum HelperCode {
    static let ok = 0
    static let usage = 2
    static let internalDisk = 10
    static let notNTFS = 11
    static let unproven = 12
    static let alreadyHeld = 13
    static let nativeBusy = 14
    static let writeProtected = 15
    static let mountFailed = 16
    static let goneOrChanged = 17
    static let unsafeLibrary = 18
    static let mountPointUnusable = 19
    static let busy = 20
    static let driverLingers = 21
    static let unclosedSession = 22
    static let probeFailed = 23
    static let dirty = 24
    static let hibernated = 25
    static let diskImage = 26
    static let twinMounted = 27
    static let checkFoundProblems = 30
    static let proveFailed = 31
    /// Not from the helper: sudo refused to run it without a password.
    static let notInstalled = 100
    /// Not from the helper: the call ran past its time limit.
    static let timedOut = 101
}
