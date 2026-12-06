// Helper.swift
// How the app reaches the outside world: the privileged helper for anything
// that needs root, and a few unprivileged commands for everything else.
//
// Both sit behind small protocols so the same decision code can run against
// real drives or against image files in a test folder.

import Foundation

/// Runs a command and waits for it, off the main thread, with a time limit.
/// Returns the exit status (nil when it ran out of time) and what it printed.
func runProcess(_ path: String, _ args: [String], env: [String: String]? = nil, timeout: TimeInterval) async -> (status: Int32?, out: String) {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            if let env { p.environment = env }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch {
                cont.resume(returning: (127, ""))
                return
            }
            let expired = Flag()
            let killer = DispatchWorkItem { if p.isRunning { expired.set(); p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            cont.resume(returning: (expired.isSet ? nil : p.terminationStatus, String(data: data, encoding: .utf8) ?? ""))
        }
    }
}

/// A yes-or-no that two threads may touch.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Anything that can carry a request to the privileged helper.
protocol Mounter {
    func call(_ args: [String], timeout: TimeInterval) async -> HelperReply
    /// The device or image file behind a disk identifier, for matching driver processes.
    func node(for diskID: String) -> String
}

extension Mounter {
    func call(_ args: String...) async -> HelperReply { await call(args, timeout: 120) }
}

/// Reads the helper's one line of JSON, or explains why there was none.
func decodeReply(status: Int32?, out: String, helperExists: Bool) -> HelperReply {
    guard let status else {
        return HelperReply(code: HelperCode.timedOut, message: "The helper did not answer in time. Wait a moment and try again.")
    }
    if let line = out.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
       let reply = try? JSONDecoder().decode(HelperReply.self, from: Data(line.utf8)) {
        return reply
    }
    // No JSON means the helper never ran: it is not installed, or sudo would
    // not run it without a password.
    return HelperReply(code: HelperCode.notInstalled,
                       message: helperExists ? "macOS would not run the helper without a password (exit \(status))." : "The helper is not installed.")
}

/// The real thing: `sudo -n` on the one script setup allowed.
struct SudoMounter: Mounter {
    static let helperPath = "/Library/PrivilegedHelperTools/ntfsutil/ntfsutil-root"

    func call(_ args: [String], timeout: TimeInterval) async -> HelperReply {
        let exists = FileManager.default.isExecutableFile(atPath: Self.helperPath)
        guard exists else { return HelperReply(code: HelperCode.notInstalled, message: "The helper is not installed.") }
        let r = await runProcess("/usr/bin/sudo", ["-n", Self.helperPath] + args, timeout: timeout)
        return decodeReply(status: r.status, out: r.out, helperExists: true)
    }
    func node(for diskID: String) -> String { "/dev/\(diskID)" }
}

/// The helper in its development mode, where a disk is an image file in a folder.
struct DevMounter: Mounter {
    let helper: String
    let dir: String

    func call(_ args: [String], timeout: TimeInterval) async -> HelperReply {
        var env = ProcessInfo.processInfo.environment
        env["NTFSUTIL_DEVMODE_DIR"] = dir
        let r = await runProcess(helper, args, env: env, timeout: timeout)
        return decodeReply(status: r.status, out: r.out, helperExists: true)
    }
    func node(for diskID: String) -> String { "\(dir)/disks/\(diskID).img" }
}

/// The things that need no privilege: asking macOS to mount or eject, and
/// looking at what is mounted and which drivers are running.
protocol DiskOps {
    /// Put the macOS read-only mount back.
    func nativeMount(_ diskID: String) async -> Bool
    func eject(wholeDisk: String) async -> (ok: Bool, message: String)
    func reveal(_ path: String)
}

struct SystemDiskOps: DiskOps {
    func nativeMount(_ diskID: String) async -> Bool {
        await runProcess("/usr/sbin/diskutil", ["mount", diskID], timeout: 30).status == 0
    }
    func eject(wholeDisk: String) async -> (ok: Bool, message: String) {
        let r = await runProcess("/usr/sbin/diskutil", ["eject", wholeDisk], timeout: 60)
        return (r.status == 0, r.out.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    func reveal(_ path: String) {
        _ = Process.launchedProcess(launchPath: "/usr/bin/open", arguments: [path])
    }
}

/// Stand-ins for the test folder: the "macOS mount" is a marker file.
struct DevDiskOps: DiskOps {
    let dir: String
    func nativeMount(_ diskID: String) async -> Bool {
        FileManager.default.createFile(atPath: "\(dir)/disks/\(diskID).native", contents: nil)
    }
    func eject(wholeDisk: String) async -> (ok: Bool, message: String) {
        try? "ejected\n".write(toFile: "\(dir)/ejected-\(wholeDisk)", atomically: true, encoding: .utf8)
        return (true, "")
    }
    func reveal(_ path: String) {}
}

/// What can be seen without asking anyone: the mount table and the process list.
enum LocalProbe {
    /// The mount table, lowercased, because FUSE-T registers paths that way.
    static func mountTable() -> String {
        var buf: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&buf, MNT_NOWAIT)
        guard n > 0, let buf else { return "" }
        var lines: [String] = []
        for i in 0..<Int(n) {
            var s = buf[i]
            let on = withUnsafePointer(to: &s.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            let ro = (s.f_flags & UInt32(MNT_RDONLY)) != 0
            lines.append("\(on.lowercased())\t\(ro ? "ro" : "rw")")
        }
        return lines.joined(separator: "\n")
    }

    /// "rw", "ro", or nil when nothing is mounted at that path.
    static func mode(at mountPoint: String) -> String? {
        let want = canonical(mountPoint).lowercased()
        for line in mountTable().split(separator: "\n") {
            let parts = line.split(separator: "\t")
            if parts.count == 2, canonical(String(parts[0])).lowercased() == want { return String(parts[1]) }
        }
        return nil
    }

    /// /tmp and /private/tmp are one place; compare the real one.
    static func canonical(_ path: String) -> String {
        path.hasPrefix("/private/") ? path : (["/tmp", "/var", "/etc"].contains { path == $0 || path.hasPrefix($0 + "/") } ? "/private" + path : path)
    }

    /// Is an ntfs-3g process serving this device or image?
    static func driverRunning(node: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return serves(node, in: out)
    }

    /// The same look, off the main thread. The watchdog asks this once per drive
    /// every 15 s, and the sync form would hold the menu still while `ps` runs.
    static func driverIsRunning(node: String) async -> Bool {
        let r = await runProcess("/bin/ps", ["-axo", "args="], timeout: 10)
        return r.status == 0 && serves(node, in: r.out)
    }

    private static func serves(_ node: String, in psOutput: String) -> Bool {
        for line in psOutput.split(separator: "\n") {
            let a = line.split(separator: " ", omittingEmptySubsequences: true)
            if a.count >= 2, a[0].hasSuffix("ntfs-3g"), a[1] == node { return true }
        }
        return false
    }

    /// Free space on a mounted volume, or nil if it does not answer in time.
    static func freeBytes(at mountPoint: String, timeout: TimeInterval = 5) async -> Int64? {
        await withCheckedContinuation { cont in
            let lock = NSLock()
            var done = false
            func finish(_ v: Int64?) {
                lock.lock(); defer { lock.unlock() }
                if !done { done = true; cont.resume(returning: v) }
            }
            DispatchQueue.global(qos: .utility).async {
                var s = statfs()
                if statfs(mountPoint, &s) == 0 { finish(Int64(s.f_bavail) * Int64(s.f_bsize)) } else { finish(nil) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    /// The serial number in an NTFS boot sector, if this process may read it.
    /// That works for disk images, which belong to the user, and fails for a
    /// real drive, whose device belongs to root.
    static func readSerial(node: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: node) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 512), data.count == 512 else { return nil }
        guard String(data: data.subdata(in: 3..<11), encoding: .ascii) == "NTFS    " else { return nil }
        return data.subdata(in: 72..<80).map { String(format: "%02x", $0) }.joined()
    }
}
