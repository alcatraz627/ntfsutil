// main.swift
// Where the program starts. With no arguments it is the menu bar app. With a
// flag it runs one of the checks or draws one picture and exits, which is how
// the app is tested without clicking on it:
//
//   --probe-engine                       the table of decision cases, and what the screens say
//   --sim <folder> <script>              a scripted scenario on image files
//   --snapshot <out.png> --fixture <name> [--view menu|hover|drives|activity|setup|quit|settings-<page>] [--light] [--size xs|sm|md|lg|xl] [--hint <text>]
//   --rehearse <folder> "steps" [--fixture <name>] [--view menu]   the window, or the panel, used by keys and clicks (KitRehearsal)
//   --list-fixtures

import AppKit
import SwiftUI

/// The flags this program takes. Anything else is answered with the list, so a
/// mistyped flag never starts the app.
enum Flags {
    static let help = """
    NTFSUtil, the menu bar app. With no flags it starts.

      --help                         this list
      --probe-engine                 check the decisions and what the screens say
      --list-fixtures                the made-up situations a picture can show
      --snapshot <out.png>           draw one picture and end
          --fixture <name>  --view menu|hover|drives|activity|setup|quit|settings-<page>
          --light  --size xs|sm|md|lg|xl  --hint <text>
      --rehearse <folder> <steps>    use the window by keys and clicks, out of sight
          --fixture <name>  --view menu
      --sim <folder> <script>        play a script on image files
          --helper <path>

    """
    /// The flags that do something, with how many words follow each.
    private static let verbs = ["--probe-engine": 0, "--list-fixtures": 0, "--snapshot": 1, "--rehearse": 2, "--sim": 2]
    private static let options = ["--fixture": 1, "--view": 1, "--size": 1, "--hint": 1, "--helper": 1, "--light": 0]

    /// What to print and end with, or nil to go on.
    static func answer(_ args: [String]) -> (text: String, code: Int32)? {
        // macOS starts apps with settings of its own.
        guard let first = args.first, !["-NS", "-Apple", "-psn"].contains(where: first.hasPrefix) else { return nil }
        if args.contains("--help") || args.contains("-h") { return (help, 0) }
        var i = 0, verb = false
        while i < args.count {
            guard let takes = verbs[args[i]] ?? options[args[i]] else { return ("Unknown: \(args[i])\n\n" + help, 2) }
            guard i + takes < args.count else { return ("\(args[i]) needs \(takes == 1 ? "a value" : "\(takes) values")\n\n" + help, 2) }
            if verbs[args[i]] != nil { verb = true }
            i += takes + 1
        }
        return verb ? nil : (help, 2)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
if let said = Flags.answer(args) {
    print(said.text, terminator: "")
    exit(said.code)
}
func argAfter(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

if args.contains("--probe-engine") {
    let lines = probeEngine() + MainActor.assumeIsolated { probeScreens() }
    let failed = lines.filter { $0.hasPrefix("FAIL") }.count
    print(lines.joined(separator: "\n"))
    print("\n\(lines.count - failed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}

if let i = args.firstIndex(of: "--sim"), i + 2 < args.count {
    let dir = args[i + 1]
    let helper = argAfter("--helper") ?? ""
    guard let script = try? String(contentsOfFile: args[i + 2], encoding: .utf8) else {
        print("FAIL cannot read the script \(args[i + 2])")
        exit(2)
    }
    Task { @MainActor in
        let sim = Sim(dir: dir, helper: helper)
        let rc = await sim.run(script: script)
        exit(rc)
    }
    RunLoop.main.run()
}

if args.contains("--list-fixtures") {
    print(Fixtures.names.joined(separator: "\n"))
    exit(0)
}

// Uses the real window by keys and clicks, out of sight, on made-up drives.
if let i = args.firstIndex(of: "--rehearse"), i + 2 < args.count {
    exit(MainActor.assumeIsolated { Snapshot.rehearse(fixture: argAfter("--fixture") ?? "two-drives", menu: argAfter("--view") == "menu", into: args[i + 1], steps: args[i + 2]) })
}

if let out = argAfter("--snapshot") {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    if let s = argAfter("--size"), let size = UISize(rawValue: s) { UIScale.override = size }
    let ok = MainActor.assumeIsolated {
        Snapshot.write(fixture: argAfter("--fixture") ?? "healthy", view: argAfter("--view") ?? "drives",
                       dark: !args.contains("--light"), hint: argAfter("--hint") ?? "", to: out)
    }
    print(ok ? "wrote \(out)" : "snapshot failed")
    exit(ok ? 0 : 1)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
