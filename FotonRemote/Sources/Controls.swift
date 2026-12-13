import FotonCore
import SwiftUI
import UIKit

enum Palette {
    static let background = Color(white: 0.04)
    static let panel = Color(white: 0.09)
    static let well = Color(white: 0.14)
    static let line = Color(white: 0.22)
    static let text = Color(white: 0.92)
    static let dim = Color(white: 0.55)
    static let go = Color(red: 0.2, green: 0.85, blue: 0.4)
    static let flash = Color(red: 1, green: 0.85, blue: 0.3)
    static let off = Color(red: 0.95, green: 0.35, blue: 0.3)
    static let master = Color(red: 0.95, green: 0.6, blue: 0.2)
    static let speed = Color(red: 0.35, green: 0.7, blue: 1)
    static let blinder = Color(red: 1, green: 0.75, blue: 0.35)
    static let chase = Color(red: 0.3, green: 0.9, blue: 0.95)
    static let preset = Color(red: 0.7, green: 0.5, blue: 1)
}

/// Interface scale: 1 on a 13" iPad in landscape, smaller on smaller screens (see ContentView).
private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    var ui: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

/// Big vertical touch fader. Drags are relative (grab anywhere, no jumps), so a stray touch doesn't snap the level.
struct Fader: View {
    var value: Double
    var range: ClosedRange<Double> = 0...1
    var tint: Color
    var label: (Double) -> String = { "\(Int(($0 * 100).rounded()))" }
    var onChange: (Double) -> Void
    var onRelease: () -> Void = {}
    /// Inside a scroll view the fader only takes vertical drags, so sideways swipes scroll instead.
    var inScroll = false

    @State private var start: Double?
    @Environment(\.ui) private var ui

    private func move(by dy: CGFloat, height h: CGFloat) {
        let delta = -dy / h * (range.upperBound - range.lowerBound)
        let v = min(max((start ?? value) + delta, range.lowerBound), range.upperBound)
        if v != value { onChange(v) }
    }

    private func end() {
        start = nil
        onRelease()
    }

    var body: some View {
        GeometryReader { geo in
            let h = max(geo.size.height, 1)
            let fraction = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound)
                / (range.upperBound - range.lowerBound)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12).fill(Palette.well)
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.8)], startPoint: .bottom, endPoint: .top))
                    .frame(height: h * fraction)
                // Cap
                RoundedRectangle(cornerRadius: 6)
                    .fill(start == nil ? Palette.text : tint)
                    .frame(height: 10)
                    .padding(.horizontal, 6)
                    .offset(y: -min(max(h * fraction - 5, 0), h - 10))
                Text(label(value))
                    .font(.system(size: 18 * ui, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .shadow(radius: 3)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 10 * ui)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if start == nil { start = value; Haptics.soft() }
                    move(by: g.translation.height, height: h)
                }
                .onEnded { _ in end() }, including: inScroll ? .subviews : .all)
            .overlay {
                // In a scroll view a UIKit pan that only starts on vertical movement: sideways swipes scroll.
                if inScroll {
                    PanSurface(axis: .vertical,
                               onBegan: { start = value; Haptics.soft() },
                               onChanged: { t in move(by: t.height, height: h) },
                               onEnded: { end() })
                }
            }
        }
    }
}

/// A big button that reports press and release (flash, momentary FX).
struct PadButton<Label: View>: View {
    var lit: Bool
    var tint: Color
    var onPress: () -> Void
    var onRelease: () -> Void = {}
    @ViewBuilder var label: () -> Label

    @State private var down = false
    @Environment(\.ui) private var ui

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(lit ? tint : Palette.well)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(lit ? tint : Palette.line, lineWidth: 1.5))
            .overlay(
                label()
                    .font(.system(size: 17 * ui, weight: .heavy, design: .rounded))
                    .foregroundStyle(lit ? Color.black : Palette.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                    .padding(4)
            )
            .scaleEffect(down ? 0.95 : 1)
            .brightness(down ? 0.12 : 0)
            .animation(.easeOut(duration: 0.08), value: down)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !down else { return }
                        down = true
                        Haptics.tap()
                        onPress()
                    }
                    .onEnded { _ in
                        down = false
                        onRelease()
                    }
            )
            .accessibilityAddTraits(.isButton)
    }
}

/// Tap to latch on/off, hold for momentary (off when released).
struct LatchButton<Label: View>: View {
    var lit: Bool
    var tint: Color
    var set: (Bool) -> Void
    @ViewBuilder var label: () -> Label

    @State private var pressedAt: Date?
    @State private var wasOn = false

    var body: some View {
        PadButton(lit: lit, tint: tint, onPress: {
            pressedAt = Date()
            wasOn = lit
            if !lit { set(true) }
        }, onRelease: {
            let held = Date().timeIntervalSince(pressedAt ?? Date()) > 0.35
            if held || wasOn { set(false) }
            pressedAt = nil
        }, label: label)
    }
}

/// Tab / page selector: a capsule, filled when chosen. Every tab row of the app uses it, so they all look alike.
struct TabChip: View {
    var title: String
    var lit: Bool
    var tint: Color = Palette.text
    /// Dimmed label (an empty pool).
    var faded = false
    var action: () -> Void
    @Environment(\.ui) private var ui

    var body: some View {
        Button {
            Haptics.soft()
            action()
        } label: {
            Text(title)
                .font(.system(size: 15 * ui, weight: .bold, design: .rounded))
                .lineLimit(1)
                .foregroundStyle(lit ? Color.black : faded ? Palette.dim : Palette.text)
                .padding(.horizontal, 16 * ui).frame(height: 40 * ui)
                .background(Capsule().fill(lit ? tint : Palette.well))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Plain tap button inside scroll views (presets, groups), where a drag must scroll instead.
struct TileButton: View {
    var title: String
    var subtitle: String = ""
    var lit: Bool
    var tint: Color
    var action: () -> Void
    @Environment(\.ui) private var ui

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 16 * ui, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption2.monospacedDigit()).opacity(0.6)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(lit ? Color.black : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 64 * ui)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 12).fill(lit ? tint : Palette.well))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(lit ? tint : Palette.line, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}

/// Transparent UIKit pan surface. SwiftUI drag gestures swallow the swipes of the scroll view around them;
/// a UIKit pan that refuses to begin on sideways movement (`.vertical`) leaves those to the scroll view.
struct PanSurface: UIViewRepresentable {
    enum Axis { case vertical, free }
    var axis: Axis
    var onBegan: () -> Void
    var onChanged: (CGSize) -> Void
    var onEnded: () -> Void
    /// Double tap at a point of the surface (point, surface size).
    var onDoubleTap: ((CGPoint, CGSize) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        view.addGestureRecognizer(double)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PanSurface

        init(_ parent: PanSurface) { self.parent = parent }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            switch g.state {
            case .began:
                parent.onBegan()
                parent.onChanged(CGSize(width: t.x, height: t.y))
            case .changed:
                parent.onChanged(CGSize(width: t.x, height: t.y))
            case .ended, .cancelled, .failed:
                parent.onEnded()
            default:
                break
            }
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            parent.onDoubleTap?(g.location(in: view), view.bounds.size)
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard parent.axis == .vertical, let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.y) > abs(v.x)
        }
    }
}
