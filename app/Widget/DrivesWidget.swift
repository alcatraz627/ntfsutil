// DrivesWidget.swift
// The desktop widget: every NTFS drive that is plugged in, whether it can be
// written to, how full it is, and whether it is safe to unplug. The app writes
// the file it reads, only when something changed.

import SwiftUI
import WidgetKit

let app = "io.github.alcatraz627.ntfsutil"

struct DrivesEntry: TimelineEntry {
    let date: Date
    /// When the app's file was read. Later than that nothing here is certain.
    var read: Date?
    var state: DriveState?
    var cost: AppCost?
    static func now() -> DrivesEntry {
        DrivesEntry(date: Date(), read: Date(), state: WidgetFiles.state("ntfsutil", as: DriveState.self, while: app)?.value, cost: WidgetFiles.cost(of: app))
    }
}

struct DrivesProvider: TimelineProvider {
    func placeholder(in context: Context) -> DrivesEntry { DrivesEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (DrivesEntry) -> Void) { completion(.now()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DrivesEntry>) -> Void) {
        let now = DrivesEntry.now()
        let entries = now.state?.moments(from: now.date).map { DrivesEntry(date: $0.at, read: now.read, state: $0.state, cost: now.cost) } ?? [now]
        completion(Timeline(entries: entries, policy: .after(Date().addingTimeInterval(1800))))
    }
}

private func colour(_ tone: Int) -> Color { tone == 1 ? .green : tone == 2 ? .orange : tone == 3 ? .red : .secondary }
private func size(_ bytes: Int64) -> String { DriveState.amount(bytes) }

/// How full a drive is, as a grid of blocks: the app's own picture, small.
private struct Blocks: View {
    let full: Double, tint: Color, columns: Int, rows: Int
    var body: some View {
        let lit = Int((full * Double(columns * rows)).rounded())
        VStack(spacing: 2) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: 2) {
                    ForEach(0..<columns, id: \.self) { c in
                        RoundedRectangle(cornerRadius: 1.2).fill(c * rows + r < lit ? tint.opacity(0.85) : Color.primary.opacity(0.1))
                    }
                }
            }
        }
    }
}

extension WidgetBrand {
    /// A drive's block map, as in Settings.
    static let app = WidgetBrand(name: "NTFSUtil", tint: Color(red: 0.95, green: 0.60, blue: 0.20)) { c, size in
        for row in 0..<3 {
            for column in 0..<13 {
                let lit = (row * 7 + column * 5) % 11 < 6
                let block = CGRect(x: size.width - 10 - Double(column) * 11, y: 3 + Double(row) * 11, width: 8, height: 8)
                c.fill(Path(roundedRect: block, cornerRadius: 1.8), with: .color(lit ? .orange.opacity(0.7) : .primary.opacity(0.14)))
            }
        }
    }
}

struct DrivesView: View {
    let family: WidgetFamily
    let entry: DrivesEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = entry.state {
                // A small one has room for one drive: the one that needs a look most.
                let worst = s.drives.max { $0.tone < $1.tone }, one = family == .systemSmall || s.drives.count == 1
                // An ejected drive may be back by now, so the word comes with its time.
                let out = (one ? worst.map { [$0] } ?? [] : s.drives).contains { $0.word == DriveState.safe || $0.word == DriveState.ejected }
                WidgetHead(word: one ? worst?.name ?? s.word : s.word, color: colour(one ? worst?.tone ?? s.tone : s.tone), at: out ? entry.read : nil)
                if s.drives.isEmpty { empty(s) }
                else if family == .systemSmall, let worst { self.one(worst, more: s.drives.count - 1) }
                else { rows(s.drives) }
                if family != .systemSmall {
                    HStack(spacing: 6) {
                        if s.paused, !s.drives.isEmpty { Label("Mounting paused", systemImage: "pause.circle").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary) }
                        WidgetFoot(cost: entry.cost)
                    }
                }
            } else {
                note("externaldrive.badge.questionmark", "NTFSUtil is not running")
            }
        }
        .widget(of: .app)
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func empty(_ s: DriveState) -> some View { note("externaldrive", "Plug an NTFS drive in") }

    private func one(_ d: DriveState.One, more: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            state(d)
            Spacer(minLength: 0)
            Blocks(full: full(d), tint: colour(d.tone), columns: 14, rows: 4).frame(height: 38)
            HStack {
                Text(d.free.map { "\(size($0)) free" } ?? size(d.size)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                Spacer(minLength: 0)
                if more > 0 { Text("+\(more)").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
        }
    }

    private func rows(_ all: [DriveState.One]) -> some View {
        VStack(alignment: .leading, spacing: all.count == 1 ? 6 : 7) {
            ForEach(all.prefix(3)) { d in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        if all.count > 1 { Text(d.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1) }
                        state(d)
                        if all.count == 1, let why = d.why { Text(why).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(3) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 3) {
                        Blocks(full: full(d), tint: colour(d.tone), columns: all.count == 1 ? 22 : 26, rows: all.count == 1 ? 5 : 2)
                            .frame(width: 150, height: all.count == 1 ? 50 : 13)
                        Text(d.free.map { "\(size($0)) free of \(size(d.size))" } ?? size(d.size)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func full(_ d: DriveState.One) -> Double { d.free.map { 1 - Double($0) / Double(max(d.size, 1)) } ?? 0 }

    private func state(_ d: DriveState.One) -> some View {
        HStack(spacing: 4) {
            Image(systemName: d.tone == 1 ? (d.word == DriveState.safe ? "checkmark.circle.fill" : "pencil.circle.fill") : d.word == DriveState.ejected ? "eject.circle.fill" : d.tone == 3 ? "exclamationmark.triangle.fill" : "lock.circle.fill")
                .foregroundStyle(colour(d.tone))
            Text(d.word).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
    }
}

struct Sized: View {
    @Environment(\.widgetFamily) private var family
    let entry: DrivesEntry
    var body: some View { DrivesView(family: family, entry: entry) }
}

struct DrivesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "\(app).drives", provider: DrivesProvider()) { Sized(entry: $0) }
            .configurationDisplayName("NTFS drives")
            .description("Which drives can be written to, how full they are, and which are safe to unplug.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#if !WIDGET_PREVIEW
@main
struct NTFSWidgets: WidgetBundle {
    var body: some Widget { DrivesWidget() }
}
#endif
