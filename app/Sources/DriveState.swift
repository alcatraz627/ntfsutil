// DriveState.swift
// What the desktop widget shows, written by the app. The widget compiles this
// file too, so it uses nothing else of the app.

import Foundation

struct DriveState: Codable, Equatable {
    struct One: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        /// The state in the words the app uses: "Writable", "Read-only".
        var word: String
        /// Why, when it is not writable.
        var why: String?
        /// 0 quiet, 1 good, 2 worth a look, 3 bad.
        var tone: Int
        var free: Int64?
        var size: Int64
    }
    var word: String
    var tone: Int
    var paused: Bool
    var drives: [One]

    /// Everything a redraw is worth. Free space changes all day and is not.
    var headline: String {
        "\(word)|\(paused)" + drives.map { "|\($0.name)|\($0.word)|\($0.tone)|\($0.why ?? "")" }.joined()
    }

    // ── Safe to unplug, but not for ever ────────────────────────────────────

    /// The word for a drive that can be pulled out.
    static let safe = "Safe to unplug"
    /// The word it gets later: what happened, which stays true.
    static let ejected = "Ejected"
    /// How long a drawing may say so. Shorter than the 30 s macOS can take to
    /// draw again, in which the drive can be back and open for writing.
    static let safeFor: TimeInterval = 20

    /// What to draw from `now` on. A drive that is safe to unplug is called
    /// only ejected after a while, because nothing takes the old drawing
    /// away when the drive comes back.
    func moments(from now: Date) -> [(at: Date, state: DriveState)] {
        guard drives.contains(where: { $0.word == Self.safe }) else { return [(now, self)] }
        var later = self
        for i in drives.indices where drives[i].word == Self.safe {
            (later.drives[i].word, later.drives[i].why, later.drives[i].tone) = (Self.ejected, nil, 0)
        }
        // The line over them all grows old the same way.
        if later.drives.allSatisfy({ $0.word == Self.ejected }) { (later.word, later.tone) = (Self.ejected, 0) }
        return [(now, self), (now.addingTimeInterval(Self.safeFor), later)]
    }

    // ── Amounts ─────────────────────────────────────────────────────────────

    /// Free space no finer than a drawing shows it: whole gigabytes, or a
    /// hundredth of a small volume.
    static func rough(_ free: Int64, of size: Int64) -> Int64 {
        let step = max(1, min(1_000_000_000, size / 100))
        return free / step * step
    }

    static func amount(_ bytes: Int64) -> String {
        let g = Double(bytes) / 1e9
        return g >= 1000 ? String(format: "%.1f TB", g / 1000) : g >= 1 ? "\(Int(g.rounded())) GB" : "\(Int((g * 1000).rounded())) MB"
    }
}
