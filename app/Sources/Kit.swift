// Kit.swift
// The shared look of the menu and the manager window: one size setting, one
// type scale, and one closed set of state colours. Views ask for a meaning
// (a caption, the warning colour), never a literal size or hex value, so the
// two surfaces stay one design and a size change moves both together.
//
// Adapted from Switchboard's design kit, so the two menu bar apps read alike.

import AppKit
import SwiftUI

// ── Size ────────────────────────────────────────────────────────────────────

/// How big everything is drawn: Small for a laptop, Medium for a wide monitor,
/// Large for a screen share. Text grows most, icons a little less, and inputs
/// and spacing least, so a control never looks swollen beside its label.
enum UISize: String, CaseIterable {
    case sm, md, lg

    var title: String {
        switch self { case .sm: return "Small"; case .md: return "Medium"; case .lg: return "Large" }
    }
    var text: CGFloat { switch self { case .sm: return 1; case .md: return 1.18; case .lg: return 1.36 } }
    var icon: CGFloat { 1 + (text - 1) * 0.85 }
    var control: CGFloat { 1 + (text - 1) * 0.6 }
}

final class UIScale: ObservableObject {
    static let shared = UIScale()
    static let key = "ui.size"
    @Published var size: UISize = UISize(rawValue: UserDefaults.standard.string(forKey: UIScale.key) ?? "") ?? .sm {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: Self.key) }
    }
    /// A snapshot can draw at a size without touching the saved choice.
    static var override: UISize?
    static var current: UISize { override ?? shared.size }
    static var text: CGFloat { current.text }
    static var icon: CGFloat { current.icon }
    static var control: CGFloat { current.control }
}

extension Font {
    static func kit(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * UIScale.text, weight: weight)
    }
    static func kitIcon(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * UIScale.icon, weight: weight)
    }
}

/// A width that holds text, at the chosen size.
func sw(_ v: CGFloat) -> CGFloat { (v * UIScale.text).rounded() }
/// A width that holds an icon.
func si(_ v: CGFloat) -> CGFloat { (v * UIScale.icon).rounded() }
/// Padding, gaps and control lengths.
func sc(_ v: CGFloat) -> CGFloat { (v * UIScale.control).rounded() }

/// Redraws its content from scratch when the size changes, so every size read
/// while drawing is read again.
struct ScaledRoot<Content: View>: View {
    @ObservedObject private var scale = UIScale.shared
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View { content.id(scale.size) }
}

// ── Type and spacing ────────────────────────────────────────────────────────

enum PT {
    static var title: Font   { .kit(14, weight: .semibold) }
    static var label: Font   { .kit(12.5) }
    static var strong: Font  { .kit(12.5, weight: .medium) }
    static var caption: Font { .kit(11) }
    static var section: Font { .kit(11, weight: .semibold) }
    static var mono: Font    { .kit(11.5, weight: .medium).monospacedDigit() }
    static var rowV: CGFloat { sc(7) }
    static var rowH: CGFloat { sc(12) }
    static var gap: CGFloat  { sc(12) }
    static var radius: CGFloat { sc(8) }
    /// The hairline round a card or a hanging panel, visible in both appearances.
    static let stroke = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.08) })
    /// A card on the panel backdrop: a step up in dark mode, lighter in light mode.
    static let card = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 1, alpha: 0.85) })
}

// ── State colours ───────────────────────────────────────────────────────────

/// The only colours that carry meaning. Green is "writable and healthy", amber
/// is "working, or needs a look", red is "something is wrong or was refused".
/// Nothing else in the app uses these three hues.
enum Tone {
    case good, caution, bad, quiet

    var color: Color {
        switch self {
        case .good:    return Color(nsColor: NSColor(name: nil) { $0.isDark ? .fromHex("#4CB877") : .fromHex("#22834A") })
        case .caution: return Color(nsColor: NSColor(name: nil) { $0.isDark ? .fromHex("#E0A63A") : .fromHex("#A56E05") })
        case .bad:     return Color(nsColor: NSColor(name: nil) { $0.isDark ? .fromHex("#EC6A61") : .fromHex("#C23B33") })
        case .quiet:   return Color(nsColor: .secondaryLabelColor)
        }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSColor {
    static func fromHex(_ s: String) -> NSColor {
        var hex = s
        if hex.hasPrefix("#") { hex.removeFirst() }
        let v = UInt32(hex, radix: 16) ?? 0x808080
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

// ── Shared pieces ───────────────────────────────────────────────────────────

/// A small filled dot plus a word: the one way a state is shown anywhere.
struct StateChip: View {
    let text: String
    let tone: Tone
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: sc(5)) {
            if let symbol {
                Image(systemName: symbol).font(.kitIcon(10.5, weight: .semibold)).foregroundStyle(tone.color)
            } else {
                Circle().fill(tone.color).frame(width: si(7), height: si(7))
            }
            Text(text).font(PT.strong).foregroundStyle(tone == .quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
    }
}

/// A plain button: an icon and a word, shaded on hover, no border at rest.
struct KitButton: View {
    let title: String
    let symbol: String
    var role: Tone = .quiet
    /// What clicking does, said once. Nil when the label already says it.
    var help: String? = nil
    /// Show the icon alone. The title then lives in the tooltip and the label.
    var iconOnly = false
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.disabledReason) private var reason

    var body: some View {
        let said = help ?? (iconOnly ? title : nil)
        Button(action: action) {
            HStack(spacing: sc(5)) {
                Image(systemName: symbol).font(.kitIcon(11.5, weight: .medium))
                if !iconOnly { Text(title).font(PT.label).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(role == .bad ? AnyShapeStyle(Tone.bad.color) : AnyShapeStyle(.primary))
            .padding(.horizontal, sc(9)).padding(.vertical, sc(5))
            .background(RoundedRectangle(cornerRadius: sc(6)).fill(Color.primary.opacity(hover && enabled ? 0.10 : 0.05)))
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .tip(enabled ? said : (reason ?? said))
        .accessibilityLabel(title)
    }
}

// ── Tooltips ────────────────────────────────────────────────────────────────
//
// A window shows a tooltip with `.help`. The menu panel is a non-activating
// panel, where macOS never shows one, so there the same phrase goes to the
// hint line at the foot of the panel. `tip` picks the right one from where the
// view sits, so a control says its phrase once and works in both places.

private struct HintSinkKey: EnvironmentKey { static let defaultValue: Binding<String>? = nil }
private struct DisabledReasonKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// Set by the panel. Where it is present, tooltips go to its hint line.
    var hintSink: Binding<String>? {
        get { self[HintSinkKey.self] }
        set { self[HintSinkKey.self] = newValue }
    }
    /// Why the buttons below are disabled, said in place of their usual phrase.
    var disabledReason: String? {
        get { self[DisabledReasonKey.self] }
        set { self[DisabledReasonKey.self] = newValue }
    }
}

struct Tip: ViewModifier {
    let text: String?
    @Environment(\.hintSink) private var sink
    @State private var inside = false

    func body(content: Content) -> some View {
        if let text, let sink {
            content
                .onHover { now in
                    inside = now
                    if now { sink.wrappedValue = text } else if sink.wrappedValue == text { sink.wrappedValue = "" }
                }
                .onChange(of: text) { old, new in
                    if inside { sink.wrappedValue = new } else if sink.wrappedValue == old { sink.wrappedValue = "" }
                }
                .onDisappear { if sink.wrappedValue == text { sink.wrappedValue = "" } }
        } else if let text {
            content.help(text)
        } else {
            content
        }
    }
}

extension View {
    func tip(_ text: String?) -> some View { modifier(Tip(text: text)) }
}

// ── Loading ─────────────────────────────────────────────────────────────────

/// A grey bar standing where a value has not arrived yet. It pulses unless the
/// Mac asks for reduced motion.
struct SkeletonBar: View {
    var width: CGFloat
    var height: CGFloat = sc(9)
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.primary.opacity(0.12))
            .frame(width: width, height: height)
            .opacity(dim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
    }
}

/// A small spinner. Drawn by the system, so it keeps still when motion is reduced.
struct Spinner: View {
    var body: some View {
        ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: si(10), height: si(10))
    }
}

/// "2 min 30 s", "70 s": a time limit as a person would say it.
func boundText(_ seconds: TimeInterval) -> String {
    let s = Int(seconds)
    if s < 120 { return "\(s) s" }
    return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s"
}

/// Under a wait of ten seconds nothing is said. Past it, the line says how long
/// it has been and when the app gives up, so a long wait is not a silent one.
struct WorkNote: View {
    let verb: String
    let since: Date
    let limit: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { ctx in
            let s = Int(ctx.date.timeIntervalSince(since))
            if s >= 10 {
                Text("Still \(verb.prefix(1).lowercased() + verb.dropFirst()), \(s) s so far. It gives up after \(boundText(limit)).")
                    .font(PT.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Lays its children out left to right and starts a new row when the next one
/// does not fit, so a row of buttons wraps instead of squeezing its labels.
struct Flow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, max(width, 0)) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if var last = rows.last, last.width + spacing + size.width <= width {
                last.items.append(i); last.width += spacing + size.width; last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(([i], size.width, size.height))
            }
        }
        return rows
    }
}

/// A group of rows in one rounded card under a small heading with an icon.
struct Card<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: sc(6)) {
            HStack(spacing: sc(5)) {
                Image(systemName: symbol).font(.kitIcon(10.5, weight: .semibold))
                Text(title).font(PT.section)
            }
            .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: PT.radius).fill(Color.primary.opacity(0.045)))
        }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
}

/// "just now", "4m ago", "3h ago", "2d ago".
func age(_ d: Date, now: Date = Date()) -> String {
    let s = Int(now.timeIntervalSince(d))
    if s < 45 { return "just now" }
    if s < 3600 { return "\(max(1, s / 60))m ago" }
    if s < 86400 { return "\(s / 3600)h ago" }
    return "\(s / 86400)d ago"
}

/// "1.8 TB", "64 MB". Decimal units, the way Finder shows a drive.
func sizeText(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}
