// DesktopWidget.swift
// Keeps the desktop widget's file up to date. The widget has no buttons on
// purpose: unmounting or mounting a drive is done where the app can say what
// is still open on it.

import AppKit
import Combine

@MainActor
final class DesktopWidget {
    private let co: Coordinator
    private let host = WidgetHost(folder: "ntfsutil")
    private var feed: AnyCancellable?

    init?(co: Coordinator) {
        // The installed app speaks for the widget, and no test copy does.
        guard Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/") else { return nil }
        self.co = co
        host.start()
        feed = co.objectWillChange.debounce(for: .seconds(0.5), scheduler: DispatchQueue.main).sink { [weak self] _ in self?.publish() }
        publish()
    }

    private func publish() {
        let s = Self.state(of: co)
        host.publish(s, headline: s.headline)
    }

    static func state(of co: Coordinator) -> DriveState {
        let said = StatusLine(co: co).summary
        return DriveState(word: said.0, tone: said.1.level, paused: co.paused, drives: co.drives.map { d in
            // A gigabyte is as fine as the widget shows.
            .init(id: d.id, name: d.facts.label, word: d.chip.text, why: d.isWritable ? nil : d.chipHelp, tone: d.chip.tone.level,
                  free: d.freeBytes.map { $0 / 1_000_000_000 * 1_000_000_000 }, size: d.facts.sizeBytes)
        })
    }
}

private extension Tone {
    var level: Int { switch self { case .good: return 1; case .caution: return 2; case .bad: return 3; default: return 0 } }
}
