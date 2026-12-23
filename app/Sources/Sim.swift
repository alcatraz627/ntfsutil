// Sim.swift
// Plays out a scripted day in the life of a drive (plugged in, written to,
// pulled, the Mac sleeping, the app crashing) against image files, and checks
// after each step that the app ended up where it should.
//
// It drives the same Coordinator the real app uses, through the helper's
// development mode, so the mounts are real ntfs-3g mounts. What it replaces is
// only the outside world: the script stands in for the USB port, the power
// button and the owner's clicks. Run with `--sim <folder> <script>`.

import Foundation

@MainActor
final class Sim {
    let dir: String
    let helper: String
    var co: Coordinator
    var attached: [String] = []
    var held: [String: FileHandle] = [:]
    var failures = 0
    var notes: [String] = []

    init(dir: String, helper: String) {
        self.dir = dir
        self.helper = helper
        co = Sim.makeCoordinator(dir: dir, helper: helper)
    }

    static func makeCoordinator(dir: String, helper: String) -> Coordinator {
        let store = Store(dir: URL(fileURLWithPath: "\(dir)/appstate"))
        let co = Coordinator(store: store, mounter: DevMounter(helper: helper, dir: dir), ops: DevDiskOps(dir: dir))
        return co
    }

    func img(_ id: String) -> String { "\(dir)/disks/\(id).img" }

    /// What "the system" would report for a disk: read from the test folder.
    func facts(_ id: String) -> VolumeFacts? {
        guard let text = try? String(contentsOfFile: "\(dir)/disks/\(id).facts", encoding: .utf8),
              FileManager.default.fileExists(atPath: img(id)) else { return nil }
        var kv: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(separator: "=", maxSplits: 1)
            if p.count == 2 { kv[String(p[0])] = String(p[1]) }
        }
        let label = kv["label"] ?? ""
        let size = (try? FileManager.default.attributesOfItem(atPath: img(id))[.size] as? Int64) ?? 0
        return VolumeFacts(diskID: id, serial: LocalProbe.readSerial(node: img(id)), label: label, sizeBytes: size,
                           bus: kv["bus"] ?? "USB", isInternal: kv["internal"] == "true",
                           isWritableMedia: kv["writable"] != "false",
                           nativeMountPoint: FileManager.default.fileExists(atPath: "\(dir)/disks/\(id).native") ? "/Volumes/\(label)" : nil,
                           wholeDisk: id.range(of: "^disk[0-9]+", options: .regularExpression).map { String(id[$0]) } ?? id)
    }

    func shell(_ cmd: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", cmd]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    func helperCall(_ args: [String]) async -> HelperReply {
        await DevMounter(helper: helper, dir: dir).call(args, timeout: 120)
    }

    func startApp() async {
        co = Sim.makeCoordinator(dir: dir, helper: helper)
        await co.refreshSetup()
        for id in attached { if let f = facts(id) { await co.diskAppeared(f, trigger: .appStart) } }
    }

    func describe(_ d: Drive?) -> [String: String] {
        guard let d else { return ["phase": "absent"] }
        var out: [String: String] = [:]
        switch d.phase {
        case .readOnly(let b): out["phase"] = "readonly"; out["blocker"] = b?.rawValue ?? "none"
        case .mounting: out["phase"] = "mounting"
        case .writable(let mp): out["phase"] = "writable"; out["mp"] = mp
        case .driverReadOnly(let mp, let b): out["phase"] = "driver-ro"; out["blocker"] = b?.rawValue ?? "none"; out["mp"] = mp
        case .unmounting: out["phase"] = "unmounting"
        case .safeToUnplug: out["phase"] = "safe"
        }
        out["session"] = d.sessionOpen ? "open" : "closed"
        out["rule"] = d.rule.rawValue
        out["failure"] = d.failure == nil ? "no" : "yes"
        out["native"] = FileManager.default.fileExists(atPath: "\(dir)/disks/\(d.id).native") ? "yes" : "no"
        if let s = d.facts.serial { out["held"] = co.store.state.held.contains(s) ? "yes" : "no" }
        out["driver"] = LocalProbe.driverRunning(node: img(d.id)) ? "yes" : "no"
        return out
    }

    func run(script: String) async -> Int32 {
        await co.refreshSetup()
        for (n, raw) in script.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let w = line.split(separator: " ").map(String.init)
            let cmd = w[0], id = w.count > 1 ? w[1] : ""
            switch cmd {
            case "plug":
                // macOS mounts an NTFS volume read-only by itself on plug-in.
                FileManager.default.createFile(atPath: "\(dir)/disks/\(id).native", contents: nil)
                if !attached.contains(id) { attached.append(id) }
                if let f = facts(id) { await co.diskAppeared(f, trigger: .plug) } else { fail(n, line, "no such test disk") }
            case "start", "restart":
                await startApp()
            case "powercut":
                // Everything dies at once: drivers, the app, with no chance to record anything.
                shell("pkill -9 -f 'ntfs-3g \(dir)/disks/'; sleep 1")
                for id in attached { FileManager.default.createFile(atPath: "\(dir)/disks/\(id).native", contents: nil) }
                await startApp()
            case "pull":
                shell("pkill -9 -f 'ntfs-3g \(img(id))'; sleep 1")
                try? FileManager.default.moveItem(atPath: img(id), toPath: img(id) + ".gone")
                try? FileManager.default.removeItem(atPath: "\(dir)/disks/\(id).native")
                attached.removeAll { $0 == id }
                await co.diskDisappeared(id)
            case "replug":
                try? FileManager.default.moveItem(atPath: img(id) + ".gone", toPath: img(id))
                FileManager.default.createFile(atPath: "\(dir)/disks/\(id).native", contents: nil)
                attached.append(id)
                if let f = facts(id) { await co.diskAppeared(f, trigger: .plug) }
            case "unplug":
                try? FileManager.default.removeItem(atPath: "\(dir)/disks/\(id).native")
                attached.removeAll { $0 == id }
                await co.diskDisappeared(id)
            case "rule":
                if let f = facts(id), let s = f.serial, let r = ruleNamed(w.count > 2 ? w[2] : "") { co.setRule(r, serial: s) } else { fail(n, line, "bad rule") }
            case "answer":
                if let r = ruleNamed(w.count > 2 ? w[2] : "") { await co.answer(id, rule: r) }
            case "choose":
                // The same choice from Settings, which knows a drive only by its serial.
                if let s = facts(id)?.serial, let r = ruleNamed(w.count > 2 ? w[2] : "") { await co.choose(r, serial: s) }
            case "mount": await co.mountForWriting(id, acceptRisk: w.contains("risk"))
            case "unmount": await co.unmount(id)
            case "force-unmount": await co.unmount(id, force: true)
            case "eject": await co.eject(id)
            case "check": await co.quickCheck(id)
            case "sleep": await co.willSleep()
            case "wake": await co.didWake()
            case "exit": await co.unmountAllForExit()
            case "tick": await co.tick()
            case "selftest": await co.runSelfTest()
            case "pause": await co.setPaused(id == "on")
            case "hold":
                if let mp = co.drive(id)?.mountPoint {
                    let path = "\(mp)/held-open.txt"
                    FileManager.default.createFile(atPath: path, contents: nil)
                    held[id] = FileHandle(forWritingAtPath: path)
                }
            case "drop":
                try? held[id]?.close(); held[id] = nil
            case "kill-driver":
                shell("pkill -9 -f 'ntfs-3g \(img(id))'; sleep 1")
            case "cli-off":
                if let s = facts(id)?.serial { _ = await helperCall(["unmount", id, s]) }
            case "cli-mount":
                if let s = facts(id)?.serial { _ = await helperCall(["mount", id, s, w.count > 2 ? w[2] : "rw"]) }
            case "native-busy":
                if w.count > 2, w[2] == "off" { try? FileManager.default.removeItem(atPath: "\(dir)/disks/\(id).native-busy") }
                else { FileManager.default.createFile(atPath: "\(dir)/disks/\(id).native-busy", contents: nil) }
            case "native-fails":
                FileManager.default.createFile(atPath: "\(dir)/disks/\(id).native-fails", contents: nil)
            case "write":
                if let mp = co.drive(id)?.mountPoint {
                    do { try "data\n".write(toFile: "\(mp)/\(w.count > 2 ? w[2] : "file.txt")", atomically: false, encoding: .utf8) }
                    catch { fail(n, line, "write failed: \(error.localizedDescription)") }
                } else { fail(n, line, "not mounted") }
            case "expect":
                let got = describe(co.drive(id))
                var bad: [String] = []
                for pair in w.dropFirst(2) {
                    let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2, got[kv[0]] != kv[1] { bad.append("\(kv[0]) is \(got[kv[0]] ?? "unset"), wanted \(kv[1])") }
                }
                if bad.isEmpty { print("ok   \(line)") } else {
                    // What the app itself said about it, so a failure that only
                    // shows up once in a while can still be explained.
                    let said = co.activity.prefix(2).map(\.text).joined(separator: " | ")
                    fail(n, line, bad.joined(separator: "; ") + "\n     app said: \(co.drive(id)?.failure ?? "-") / \(said)")
                }
            case "expect-log":
                let needle = w.dropFirst().joined(separator: " ")
                if co.activity.contains(where: { $0.text.localizedCaseInsensitiveContains(needle) }) { print("ok   \(line)") }
                else { fail(n, line, "latest: \(co.activity.first?.text ?? "nothing logged")") }
            case "expect-file":
                // expect-file <path relative to the test folder> yes|no
                let exists = FileManager.default.fileExists(atPath: "\(dir)/\(id)")
                if exists == (w.count > 2 && w[2] == "yes") { print("ok   \(line)") } else { fail(n, line, "exists=\(exists)") }
            case "expect-setup":
                let want = id
                let got = co.setup.blocker?.rawValue ?? "ready"
                if got == want { print("ok   \(line)") } else { fail(n, line, "setup is \(got)") }
            default:
                fail(n, line, "unknown step")
            }
        }
        for (_, fh) in held { try? fh.close() }
        return failures == 0 ? 0 : 1
    }

    func ruleNamed(_ s: String) -> Rule? {
        switch s { case "rw": return .readWrite; case "ro": return .readOnly; case "ask": return .ask; case "ignore": return .ignore; default: return nil }
    }

    func fail(_ n: Int, _ line: String, _ why: String) {
        failures += 1
        print("FAIL \(line)\n     line \(n + 1): \(why)")
    }
}
