// Store.swift
// What the app remembers between launches: the rule for each drive, which
// drives the owner unmounted by hand, which were unmounted for sleep, the
// global switches, and the activity log.
//
// It is saved after every change, because the moments that matter most (a
// crash, a power cut) are the ones where nothing gets a chance to save later.

import Foundation

struct SavedState: Codable, Equatable {
    /// Rule per volume serial.
    var rules: [String: Rule] = [:]
    /// The last label seen for each serial, so a rule can be shown by name
    /// while its drive is unplugged.
    var labels: [String: String] = [:]
    /// Drives unmounted by hand. They stay unmounted until plugged in again.
    var held: Set<String> = []
    /// Drives the app unmounted before sleep, to mount again on wake.
    var resumeOnWake: Set<String> = []
    /// Drives the owner chose to write to although Windows asks for a check.
    /// Kept so the choice is made once, not at every plug-in.
    var dirtyAccepted: Set<String> = []
    var paused = false
    var defaultRule: Rule = .ask
    /// Off unless a test turns it on.
    var allowImages = false

    init() {}

    // Written out by hand so a file saved by an older version, which lacks
    // whatever was added since, still loads. A generated decoder would reject
    // the whole file over one missing key and silently forget every rule.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = try c.decodeIfPresent([String: Rule].self, forKey: .rules) ?? [:]
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        held = try c.decodeIfPresent(Set<String>.self, forKey: .held) ?? []
        resumeOnWake = try c.decodeIfPresent(Set<String>.self, forKey: .resumeOnWake) ?? []
        dirtyAccepted = try c.decodeIfPresent(Set<String>.self, forKey: .dirtyAccepted) ?? []
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        defaultRule = try c.decodeIfPresent(Rule.self, forKey: .defaultRule) ?? .ask
        allowImages = try c.decodeIfPresent(Bool.self, forKey: .allowImages) ?? false
    }
}

final class Store {
    let dir: URL
    private(set) var state = SavedState()
    private(set) var activity: [Activity] = []
    static let activityLimit = 500

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: stateFile), let s = try? JSONDecoder.iso.decode(SavedState.self, from: d) { state = s }
        if let d = try? Data(contentsOf: activityFile), let a = try? JSONDecoder.iso.decode([Activity].self, from: d) { activity = a }
    }

    static var defaultDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ntfsutil")
    }

    private var stateFile: URL { dir.appendingPathComponent("state.json") }
    private var activityFile: URL { dir.appendingPathComponent("activity.json") }

    func update(_ change: (inout SavedState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        state = s
        if let d = try? JSONEncoder.iso.encode(s) { try? d.write(to: stateFile, options: .atomic) }
    }

    func rule(for serial: String?) -> Rule {
        guard let serial else { return .ask }
        return state.rules[serial] ?? state.defaultRule
    }

    func log(_ kind: Activity.Kind, drive: String, _ text: String) {
        activity.insert(Activity(at: Date(), drive: drive, kind: kind, text: text), at: 0)
        if activity.count > Self.activityLimit { activity.removeLast(activity.count - Self.activityLimit) }
        if let d = try? JSONEncoder.iso.encode(activity) { try? d.write(to: activityFile, options: .atomic) }
    }
}

extension JSONEncoder {
    static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }
}
extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
