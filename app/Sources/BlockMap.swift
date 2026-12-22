// BlockMap.swift
// The picture behind the app's name in Settings: a drive seen as blocks, the
// way a disk map used to show one.

import AppKit
import SwiftUI

/// As many blocks are lit as the fullest drive is full, and a read head passes
/// over them, faster while a drive is being worked on. The blocks the pointer
/// crosses light up and fade behind it.
struct BlockMap: NSViewRepresentable {
    /// 0 to 1, or nil with no drive plugged in.
    let full: Double?
    let working: Bool

    func makeNSView(context: Context) -> BlockMapView { BlockMapView() }
    func updateNSView(_ v: BlockMapView, context: Context) { v.show(full: full, working: working) }
}

final class BlockMapView: SettingsKit.BannerView {
    private var blocks: [CALayer] = []
    private let head = CAGradientLayer()
    private var full: Double?, working = false
    private var lit: Int?
    private let rows = 6
    private var step: CGFloat { bounds.height / CGFloat(rows) }

    override init() {
        super.init()
        head.startPoint = CGPoint(x: 0, y: 0.5)
        head.endPoint = CGPoint(x: 1, y: 0.5)
        stage.addSublayer(head)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(full f: Double?, working w: Bool) {
        guard f != full || w != working else { return }
        let restart = w != working
        (full, working) = (f, w)
        refresh(restart: restart)
    }

    /// Filled from the left, with a ragged edge, because no real drive is tidy.
    private func used(_ i: Int) -> Bool {
        guard let full else { return false }
        let ragged = Double((i * 7919) % 101) / 101 - 0.5
        return Double(i) / Double(max(blocks.count, 1)) + ragged * 0.16 < full
    }
    private func dim(_ i: Int) -> Float { used(i) ? 0.30 : 0.07 }

    override func place() {
        guard step > 0 else { return }
        let n = (Int(bounds.width / step) + 1) * rows
        while blocks.count < n { let b = CALayer(); stage.insertSublayer(b, below: head); blocks.append(b) }
        while blocks.count > n { blocks.removeLast().removeFromSuperlayer() }
        for (i, b) in blocks.enumerated() {
            b.position = CGPoint(x: (CGFloat(i / rows) + 0.5) * step, y: bounds.height - (CGFloat(i % rows) + 0.5) * step)
            b.bounds = CGRect(x: 0, y: 0, width: step * 0.78, height: step * 0.78)
            b.cornerRadius = step * 0.2
            b.backgroundColor = (used(i) ? NSColor.systemBlue : .labelColor).cgColor
            b.opacity = dim(i)
        }
        let beam = NSColor.systemTeal
        head.colors = [beam.withAlphaComponent(0).cgColor, beam.withAlphaComponent(0.34).cgColor]
        head.frame = CGRect(x: -step * 5, y: 0, width: step * 5, height: bounds.height)
    }

    override func move() {
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        (a.fromValue, a.toValue) = (0, bounds.width + step * 5)
        a.duration = working ? 1.8 : 7
        (a.repeatCount, a.isRemovedOnCompletion) = (.infinity, false)
        head.add(a, forKey: "pass")
    }

    override func pointer(at point: CGPoint?) {
        let now = point.flatMap { p -> Int? in
            guard step > 0, bounds.contains(p) else { return nil }
            let i = Int(p.x / step) * rows + min(Int((bounds.height - p.y) / step), rows - 1)
            return blocks.indices.contains(i) ? i : nil
        }
        guard now != lit else { return }
        lit = now
        guard let now else { return }
        for (i, b) in blocks.enumerated() {
            let away = max(abs(i / rows - now / rows), abs(i % rows - now % rows))
            guard away < 2 else { continue }
            let glow = CABasicAnimation(keyPath: "opacity"), pop = CABasicAnimation(keyPath: "transform.scale")
            let tint = CABasicAnimation(keyPath: "backgroundColor")
            (glow.fromValue, glow.toValue) = (away == 0 ? 1 : 0.6, dim(i))
            (pop.fromValue, pop.toValue) = (away == 0 ? 1.22 : 1.06, 1)
            (tint.fromValue, tint.toValue) = (NSColor.systemCyan.cgColor, b.backgroundColor)
            for a in [glow, pop, tint] {
                a.duration = 0.9
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                b.add(a, forKey: a.keyPath)
            }
        }
    }
}
