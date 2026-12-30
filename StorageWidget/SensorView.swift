import SwiftUI

@MainActor
final class SensorMonitor: ObservableObject {
    @Published private(set) var reading: SensorReading
    private var polling: Task<Void, Never>?

    init(reading: SensorReading = SensorReading()) {
        self.reading = reading
    }

    func setActive(_ active: Bool) {
        if !active {
            polling?.cancel()
            polling = nil
            if reading != SensorReading() { reading = SensorReading() }
            return
        }
        guard polling == nil else { return }
        polling = Task(priority: .utility) { [weak self] in
            let reader = SensorReader()
            while !Task.isCancelled {
                let sample = await reader.sample(includeCPUProbes: true)
                guard !Task.isCancelled, let self else { return }
                if reading != sample { reading = sample }
                try? await Task.sleep(for: .seconds(3), tolerance: .milliseconds(250))
            }
        }
    }
}

struct SensorView: View {
    @ObservedObject var monitor: SensorMonitor
    let accent: Color
    let compact: Bool
    var isStrip = false
    var standalone = false

    var body: some View {
        Group {
            if isStrip {
                VStack(spacing: 10) {
                    Divider()
                    HStack(spacing: 12) {
                        VStack(spacing: 6) {
                            fans.frame(maxHeight: .infinity)
                            temperature(.pmic)
                        }
                        .frame(width: 132)
                        Divider()
                        VStack(spacing: 6) {
                            HStack(spacing: 12) { temperature(.cpu); temperature(.gpu) }
                                .frame(maxHeight: .infinity)
                            HStack(spacing: 12) { temperature(.battery); temperature(.ssd) }
                        }
                    }
                }
            } else {
                VStack(spacing: compact ? 6 : 9) {
                    fans
                    Divider()
                    VStack(spacing: compact ? 4 : 7) {
                        ForEach(ThermalSource.allCases, id: \.self) { temperature($0) }
                    }
                }
                .padding(.leading, standalone ? 0 : 6)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    if !standalone {
                        Rectangle().fill(.separator).frame(width: 0.5)
                            .offset(x: -WidgetGrid.spacing / 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hardware-sensors")
    }

    private var fans: some View {
        HStack(spacing: 8) {
            if monitor.reading.fans.isEmpty {
                Label("No fan data", systemImage: "fanblades")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(monitor.reading.fans.enumerated()), id: \.offset) { index, rpm in
                    let label = "Fan \(index + 1)"
                    let number = rpm.map { String($0) } ?? "—"
                    VStack(spacing: 3) {
                        HStack(spacing: 5) {
                            FanRotor(rpm: rpm, accent: accent)
                                .frame(width: compact ? 16 : 19, height: compact ? 16 : 19)
                            Text(label)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(number).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            Text("RPM").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(rpm == nil ? "\(label), unavailable" : "\(label), \(number) RPM")
                    .accessibilityIdentifier("fan-\(index)")
                }
            }
        }
    }

    private func temperature(_ source: ThermalSource) -> some View {
        let value = monitor.reading.temperature(for: source)
        let highest = source == .cpu ? monitor.reading.cpuProbes?.highest : nil
        let degrees = value.map { "\(Int($0.rounded()))°C" } ?? "—"
        let summary = highest.map { "CPU average \(degrees), highest \(Int($0.rounded()))°C" }
        let title = Text(source.rawValue).foregroundStyle(.secondary)
        let number = Text(degrees).fontWeight(.semibold).monospacedDigit()
        let bar = TemperatureBar(fraction: value.map(source.fraction), peak: highest.map(source.fraction))
        return Group {
            if isStrip {
                VStack(spacing: 4) {
                    HStack(spacing: 2) { title; Spacer(minLength: 0); number }
                    bar
                }
            } else {
                HStack(spacing: 6) {
                    title.frame(width: 41, alignment: .leading)
                    bar
                    number.frame(width: 36, alignment: .trailing)
                }
            }
        }
        .font(.system(size: isStrip ? 10 : 11, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .contentShape(Rectangle())
        .help(summary ?? source.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary ?? "\(source.rawValue), \(value == nil ? "unavailable" : degrees)")
        .accessibilityIdentifier("temperature-\(source.rawValue)")
    }
}

struct TemperatureBar: View {
    let fraction: Double?
    let peak: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let dotSize: CGFloat = 4

    private static func hue(for fraction: Double) -> Double {
        max(0, 0.54 - 0.6 * fraction)
    }

    static func peakCenter(_ peak: Double, width: CGFloat) -> CGFloat {
        let inset = min(width / 2, dotSize / 2)
        return min(width - inset, max(inset, width * peak))
    }

    private func peakDot(_ peak: Double) -> some View {
        let hue = min(1.0 / 3, Self.hue(for: peak))
        let color = Color(hue: hue, saturation: 0.9, brightness: 1)
        return Circle().fill(color)
            .frame(width: Self.dotSize, height: Self.dotSize)
            .background(Circle().fill(.black.opacity(0.5)).padding(-0.5))
            .overlay {
                PeakSparkle(reduceMotion: reduceMotion)
                    .frame(width: 3, height: 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                if let fraction {
                    let hue = Self.hue(for: fraction)
                    Capsule().fill(Color(hue: hue, saturation: 0.76, brightness: 0.91))
                        .frame(width: max(3, proxy.size.width * fraction))
                }
                if let peak {
                    peakDot(peak)
                        .position(x: Self.peakCenter(peak, width: proxy.size.width), y: proxy.size.height / 2)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: fraction)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: peak)
        }
        .frame(height: 5)
        .clipShape(Capsule())
    }
}

// Animate just the sparkle's opacity without asking SwiftUI to lay out the widget every frame.
struct PeakSparkle: NSViewRepresentable {
    let reduceMotion: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.wantsLayer = true
        view.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.contentTintColor = .white
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        guard let layer = view.layer else { return }
        if reduceMotion {
            layer.removeAnimation(forKey: "pulse")
        } else if layer.animation(forKey: "pulse") == nil {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = 0.8
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: "pulse")
        }
    }
}

// Let Core Animation rotate the blades without redrawing the widget every frame.
private struct FanRotor: NSViewRepresentable {
    let rpm: Int?
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RotorView { RotorView() }

    func updateNSView(_ view: RotorView, context: Context) {
        view.update(color: NSColor(accent), speed: reduceMotion ? 0 : SensorReading.animationSpeed(rpm: rpm))
    }

    final class RotorView: NSView {
        private let rotor = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let icon = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 36, weight: .regular))
            let mask = CALayer()
            mask.contents = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            mask.contentsGravity = .resizeAspect
            rotor.mask = mask
            rotor.speed = 0
            layer?.addSublayer(rotor)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = Double.pi * 2
            spin.duration = 1
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            rotor.add(spin, forKey: "spin")
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rotor.bounds = bounds
            rotor.position = CGPoint(x: bounds.midX, y: bounds.midY)
            rotor.mask?.frame = bounds
            CATransaction.commit()
        }

        func update(color: NSColor, speed: Double) {
            rotor.backgroundColor = color.cgColor
            guard rotor.speed != Float(speed) else { return }
            // Retain the blade angle when the RPM changes, including a full stop.
            let now = CACurrentMediaTime()
            let phase = rotor.convertTime(now, from: nil)
            rotor.beginTime = now
            rotor.timeOffset = phase
            rotor.speed = Float(speed)
        }
    }
}
