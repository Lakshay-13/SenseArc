import SwiftUI

struct FanControlView: View {
    @ObservedObject var fans: FanController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Fan control").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text(fans.automatic ? "macOS automatic" : fans.snapshot == nil ? "Checking…" : "Manual mode")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("fan-status")
            }
            HStack(spacing: 18) {
                ForEach(0..<2, id: \.self) { index in
                    HStack(spacing: 5) {
                        Image(systemName: "fanblades.fill").foregroundStyle(Color.accentColor)
                        Text("Fan \(index + 1)")
                        Spacer()
                        Text(fans.snapshot.map { String(Int($0.fans[index].actual.rounded())) } ?? "—")
                            .fontWeight(.semibold).monospacedDigit()
                        Text("RPM").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            Picker("Fan session", selection: $fans.plan.mode) {
                ForEach(FanPlan.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(fans.busy)
            .accessibilityIdentifier("fan-profile")

            Group {
                switch fans.plan.mode {
                case .boost:
                    Text("Request 3,000 RPM on both fans for five minutes, then return control to macOS.")
                case .check:
                    Text("Request 2,900 RPM for 10 seconds, leaving room for speed fluctuations. Verify automatic control afterward.")
                case .manual:
                    VStack(spacing: 6) {
                        slider("Fan 1", $fans.plan.first, 1500...3000, step: 50, unit: "RPM")
                        slider("Fan 2", $fans.plan.second, 1500...3000, step: 50, unit: "RPM")
                    }
                case .curve:
                    VStack(spacing: 5) {
                        slider("1,800 RPM", $fans.plan.start, 40...70, step: 1, unit: "°C")
                        slider("3,000 RPM", $fans.plan.end, 75...90, step: 1, unit: "°C")
                        Text("Follows the warmer of CPU and GPU.").font(.caption)
                    }
                }
            }
            .disabled(fans.busy)
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
            Divider()
            Text("Sessions require admin approval and last up to \(fans.plan.duration == 10 ? "10 seconds" : "\(fans.plan.duration / 60) minutes"). Heat, missing readings, sleep or quitting will end the session.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(fans.busy || fans.message == FanStop.restoreFailed.message
                 ? fans.message : (fans.blocked?.message ?? fans.message))
                .font(.callout)
                .foregroundStyle(fans.message == FanStop.restoreFailed.message ? Color.red : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("fan-message")
            if fans.busy {
                Button("Return Fans to macOS") { fans.stop() }
                    .accessibilityIdentifier("fan-stop")
            } else if fans.snapshot?.fans.contains(where: { $0.mode == 1 }) == true {
                Button("Restore Automatic Control…") { fans.start(releaseOnly: true) }
                    .accessibilityIdentifier("fan-recover")
            } else {
                Button("Start \(fans.plan.mode.title)…") { fans.start() }
                    .disabled(fans.blocked != nil)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("fan-start")
            }
        }
        .controlSize(.regular)
        .task {
            while !Task.isCancelled {
                await fans.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func slider(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Double>,
                        step: Double, unit: String) -> some View {
        HStack {
            Text(label).frame(width: 74, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int($0.rounded()) }), in: range, step: step)
                .accessibilityLabel(label)
            Text("\(value.wrappedValue) \(unit)").monospacedDigit().frame(width: 80, alignment: .trailing)
        }
    }
}
