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

    /// Free space changes all day and is not worth a redraw by itself.
    var headline: String { word + drives.map { "|\($0.name)\($0.word)" }.joined() }
}
