import SwiftUI

struct FanCurveEditor: View {
    @Binding var curve: FanCurve
    let temperature: Double?
    let usesCPUAverage: Bool
    @State private var selection = 2
    @Environment(\.isEnabled) private var editable

    private var index: Int { min(selection, curve.points.count - 1) }
    private var point: FanCurve.Point { curve.points[index] }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                Text(usesCPUAverage ? "Warmer of CPU and GPU averages" : "Warmer of CPU die and GPU")
                    .foregroundStyle(.secondary)
                Spacer()
                if let temperature {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                    Text("\(Int(temperature.rounded()))°C")
                        .monospacedDigit()
                        .help("Fan 1 follows the curve. Fan 2 follows at 1.08 times Fan 1’s target.")
                }
            }
            .font(.callout)

            GeometryReader { proxy in
                let plot = Plot(size: proxy.size)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        plot.draw(curve, temperature: temperature, in: &context)
                    }
                    .accessibilityHidden(true)
                    ForEach(curve.points.indices, id: \.self) { i in
                        let p = curve.points[i]
                        let selected = i == index
                        Circle()
                            .fill(selected ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .frame(width: selected ? 12 : 9, height: selected ? 12 : 9)
                            .background(Circle().fill(Color.accentColor.opacity(0.2)).padding(-4))
                            .position(plot.position(p))
                            .accessibilityElement()
                            .accessibilityLabel("Point \(i + 1)")
                            .accessibilityValue("\(p.temperature)°C, \(p.rpm) RPM")
                            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                            .accessibilityAction { selection = i }
                    }
                }
                .overlay {
                    if editable {
                        PlotInput(curve: $curve, selection: $selection, plot: plot)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("curve-plot")
                .help("Select a point or drag it left and right for temperature, up and down for RPM.")
            }
            .frame(height: 176)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                Text("Point \(index + 1) of \(curve.points.count)")
                    .font(.callout.weight(.medium)).monospacedDigit()
                ControlGroup {
                    Button {
                        if let added = curve.insert(after: index) { selection = added }
                    } label: { Label("Add point", systemImage: "plus") }
                    .disabled(curve.points.count >= FanCurve.pointCount.upperBound)
                    .accessibilityIdentifier("curve-add")
                    Button {
                        let current = index
                        curve.remove(at: current)
                        selection = min(current, curve.points.count - 1)
                    } label: { Label("Remove point", systemImage: "minus") }
                    .disabled(curve.points.count <= FanCurve.pointCount.lowerBound)
                    .accessibilityIdentifier("curve-remove")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                Spacer()
                Button("Reset curve") {
                    curve = FanCurve()
                    selection = 2
                }
                .disabled(curve == FanCurve())
                .accessibilityIdentifier("curve-reset")
            }
            .controlSize(.small)
            HStack(spacing: 10) {
                Stepper(value: Binding(get: { point.temperature }, set: {
                    curve.move(index, temperature: $0, rpm: point.rpm)
                }), in: curve.temperatureRange(at: index)) {
                    Text("\(point.temperature) °C")
                }
                .accessibilityLabel("Point temperature")
                .accessibilityIdentifier("curve-temperature")
                let speeds = curve.speedSteps(at: index)
                Stepper(value: Binding(get: { speeds.firstIndex(of: point.rpm) ?? 0 }, set: {
                    guard speeds.indices.contains($0) else { return }
                    curve.move(index, temperature: point.temperature, rpm: speeds[$0])
                }), in: 0...(speeds.count - 1)) {
                    Text("\(point.rpm) RPM")
                }
                .accessibilityLabel("Fan 1 point speed")
                .accessibilityValue("\(point.rpm) RPM")
                .accessibilityIdentifier("curve-speed")
                .help("0 RPM lets macOS decide when to stop the fans.")
            }
            .monospacedDigit()
        }
    }

    // Keep tracking the grabbed point even when the pointer leaves the plot.
    private struct PlotInput: NSViewRepresentable {
        @Binding var curve: FanCurve
        @Binding var selection: Int
        let plot: Plot

        func makeNSView(context: Context) -> MouseView { MouseView() }
        func updateNSView(_ view: MouseView, context: Context) { view.input = self }

        final class MouseView: NSView {
            var input: PlotInput?
            private var origin: (index: Int, point: FanCurve.Point, location: CGPoint)?
            override var isFlipped: Bool { true }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

            override func mouseDown(with event: NSEvent) {
                origin = nil
                guard let input else { return }
                let location = convert(event.locationInWindow, from: nil)
                let points = input.curve.points
                func distance(_ i: Int) -> CGFloat {
                    let center = input.plot.position(points[i])
                    return hypot(center.x - location.x, center.y - location.y)
                }
                guard let nearest = points.indices.min(by: { distance($0) < distance($1) }),
                      distance(nearest) <= 18 else { return }
                input.selection = nearest
                origin = (nearest, points[nearest], location)
            }

            override func mouseDragged(with event: NSEvent) {
                guard let input, let origin else { return }
                let location = convert(event.locationInWindow, from: nil)
                let dx = (location.x - origin.location.x) / input.plot.xScale
                let dy = (location.y - origin.location.y) / input.plot.yScale
                input.curve.move(origin.index, temperature: origin.point.temperature + Int(dx.rounded()),
                                 rpm: origin.point.rpm - Int(dy.rounded()))
            }

            override func mouseUp(with event: NSEvent) { origin = nil }
        }
    }

    private struct Plot {
        let area: CGRect
        let xScale: CGFloat
        let yScale: CGFloat

        init(size: CGSize) {
            area = CGRect(x: 46, y: 14, width: max(1, size.width - 64), height: max(1, size.height - 43))
            xScale = area.width / CGFloat(FanCurve.temperatures.upperBound - FanCurve.temperatures.lowerBound)
            yScale = area.height / CGFloat(FanPlan.adjustableRPM.upperBound)
        }

        func position(_ point: FanCurve.Point) -> CGPoint {
            CGPoint(x: area.minX + CGFloat(point.temperature - FanCurve.temperatures.lowerBound) * xScale,
                    y: area.maxY - CGFloat(point.rpm) * yScale)
        }

        func draw(_ curve: FanCurve, temperature: Double?, in context: inout GraphicsContext) {
            var grid = Path()
            let temperatures = FanCurve.temperatures
            for speed in [0, FanCurve.minimumRPM, 2000, 3000, 4000, 5000] {
                let y = position(.init(temperature: temperatures.lowerBound, rpm: speed)).y
                grid.move(to: CGPoint(x: area.minX, y: y))
                grid.addLine(to: CGPoint(x: area.maxX, y: y))
                let label = Text("\(speed)").font(.caption2).foregroundStyle(.secondary)
                context.draw(label, at: CGPoint(x: area.minX - 9, y: y), anchor: .trailing)
            }
            for value in stride(from: temperatures.lowerBound, through: temperatures.upperBound, by: 10) {
                let x = position(.init(temperature: value, rpm: 0)).x
                grid.move(to: CGPoint(x: x, y: area.minY))
                grid.addLine(to: CGPoint(x: x, y: area.maxY))
                let label = Text("\(value)°").font(.caption2).foregroundStyle(.secondary)
                context.draw(label, at: CGPoint(x: x, y: area.maxY + 15))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 0.6)
            var line = Path()
            line.move(to: CGPoint(x: area.minX, y: position(curve.points[0]).y))
            for point in curve.points {
                line.addLine(to: position(point))
                if point.temperature == curve.idleThrough, curve.points.last?.rpm != 0 {
                    line.addLine(to: position(.init(temperature: point.temperature, rpm: FanCurve.minimumRPM)))
                }
            }
            line.addLine(to: CGPoint(x: area.maxX, y: position(curve.points[curve.points.count - 1]).y))
            var fill = line
            fill.addLine(to: CGPoint(x: area.maxX, y: area.maxY))
            fill.addLine(to: CGPoint(x: area.minX, y: area.maxY))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(Gradient(colors: [.accentColor.opacity(0.26), .accentColor.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: area.minY), endPoint: CGPoint(x: 0, y: area.maxY)))
            context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineJoin: .round))

            if let temperature {
                let x = min(area.maxX, max(area.minX, area.minX + (temperature - Double(temperatures.lowerBound)) * xScale))
                let y = position(.init(temperature: temperatures.lowerBound, rpm: curve.rpm(at: temperature))).y
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: area.minY))
                marker.addLine(to: CGPoint(x: x, y: area.maxY))
                context.stroke(marker, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(.orange))
            }
        }
    }
}
