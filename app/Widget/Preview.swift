// Preview.swift
// Draws the widget to pictures, in each state, dark and light.

import SwiftUI
import WidgetKit

@main
struct Preview {
    @MainActor static func main() {
        let out = CommandLine.arguments.dropFirst().first ?? "."
        let cost = AppCost(id: "a", name: "NTFSUtil", cpu: 0.002, mem: 60, hours: [.init(h: 1, c: 8, w: 0, s: 3600)])
        let tb: Int64 = 2_000_000_000_000
        let good = DriveState.One(id: "a", name: "Elements", word: "Writable", why: nil, tone: 1, free: 612_000_000_000, size: tb)
        let bad = DriveState.One(id: "b", name: "Backup 2024 long label", word: "Read-only", why: "Windows did not shut down fully, so writing could lose data", tone: 3, free: 90_000_000_000, size: tb / 2)
        let safe = DriveState.One(id: "c", name: "Old", word: "Safe to unplug", why: "Unmounted and ejected, safe to unplug", tone: 1, free: nil, size: tb / 4)
        let all: [(String, DriveState?)] = [
            ("good", .init(word: "1 drive, writable", tone: 1, paused: false, drives: [good])),
            ("bad", .init(word: "1 drive needs attention", tone: 3, paused: false, drives: [bad])),
            ("safe", .init(word: "1 drive", tone: 1, paused: false, drives: [safe])),
            ("ejected", DriveState(word: "1 drive", tone: 1, paused: false, drives: [safe]).moments(from: Date()).last?.state),
            ("three", .init(word: "1 drive needs attention", tone: 3, paused: true, drives: [good, bad, safe])),
            ("empty", .init(word: "No NTFS drive connected", tone: 0, paused: false, drives: [])), ("none", nil)]
        for (n, s) in all { WidgetShots.draw(n, [.systemSmall, .systemMedium], to: out) { DrivesView(family: $0, entry: .init(date: Date(), read: Date(), state: s, cost: cost)) } }
    }
}
