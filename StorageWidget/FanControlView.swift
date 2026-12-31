import SwiftUI

struct FanControlView: View {
    @ObservedObject var fans: FanController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Fan control").font(.system(size: 18, weight: .semibold))
                Spacer()
                Text(status)
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("fan-status")
                Toggle("Fan control", isOn: Binding(get: { fans.enabled }, set: fans.setEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!fans.enabled && (fans.busy || fans.configuring || !fans.helperReady || fans.blocked != nil))
                    .accessibilityIdentifier("fan-enabled")
                    .help("Unexpected stops retry every five minutes. Turn off to cancel retries and return both fans to macOS.")
                if fans.hasHelper {
                    Menu {
                        Button("Open Fan Log…") { fans.showLog() }
                        Divider()
                        Button("Repair Fan Helper…") { fans.configureHelper() }
                            .disabled(fans.busy)
                        Button("Remove Fan Helper…") { fans.configureHelper(removing: true) }
                            .disabled(fans.busy)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Manage fan helper")
                    .disabled(fans.configuring)
                }
            }
            HStack(spacing: 18) {
                let targets = displayedTargets
                ForEach(0..<2, id: \.self) { index in
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: "fanblades.fill").foregroundStyle(Color.accentColor)
                            Text("Fan \(index + 1)")
                            Spacer()
                            Text(fans.snapshot.map { String(Int($0.fans[index].actual.rounded())) } ?? "—")
                                .fontWeight(.semibold).monospacedDigit()
                            Text("RPM").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text(fans.state == .idle ? "macOS target" : (index == 0 ? "Target" : "Target · 1.08×"))
                            Spacer()
                            Text(targets.map { "\($0[index]) RPM" } ?? "—")
                                .monospacedDigit()
                                .accessibilityIdentifier("fan-target-\(index)")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Picker("Fan session", selection: $fans.plan.mode) {
                    ForEach(FanPlan.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(fans.configuring || !fans.state.canEdit)
                .accessibilityIdentifier("fan-profile")
                Spacer()
                if let duration = fans.plan.duration {
                    Text("\(duration / 60) min")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityIdentifier("fan-summary")
                }
            }

            Group {
                switch fans.plan.mode {
                case .boost:
                    EmptyView()
                case .manual:
                    rpmSlider
                case .curve:
                    FanCurveEditor(curve: $fans.plan.curve, temperature: processorTemperature,
                                   usesCPUAverage: fans.snapshot?.reading.cpuProbes != nil)
                }
            }
            .disabled(fans.configuring || !fans.state.canEdit)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let minimumHint {
                Text(minimumHint)
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("fan-minimums")
            }
            let message = fans.busy || fans.configuring || !fans.helperReady || fans.message == FanStop.restoreFailed.message
                ? fans.message : (fans.blocked?.message ?? fans.message)
            if !message.isEmpty {
                Divider()
                Text(message)
                    .font(.callout)
                    .foregroundStyle(fans.message == FanStop.restoreFailed.message ? Color.red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fan-message")
            }
            if fans.configuring {
                ProgressView().controlSize(.small)
            } else if !fans.helperReady && !fans.busy {
                Button(fans.hasHelper ? "Reconnect Fan Helper…" : "Install Fan Helper…") { fans.configureHelper() }
                    .accessibilityIdentifier("fan-install")
                    .disabled(fans.snapshot == nil)
            } else if !fans.busy && fans.snapshot?.fans.contains(where: { $0.mode == 1 }) == true {
                Button("Restore Automatic Control…") { fans.recover() }
                    .accessibilityIdentifier("fan-recover")
            }
        }
        .controlSize(.regular)
        .alert("Fan fault log", isPresented: Binding(get: { fans.logNotice != nil }, set: {
            if !$0 { fans.logNotice = nil }
        })) {
            Button("OK") { fans.logNotice = nil }
        } message: {
            Text(fans.logNotice ?? "")
        }
        .task {
            await fans.checkHelper()
            while !Task.isCancelled {
                await fans.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var status: String {
        if fans.state == .idle { return "Curve idle · macOS" }
        if fans.state == .waiting { return fans.automatic ? "macOS · Retry pending" : "Retry pending" }
        if fans.state == .switching { return "Switching…" }
        if fans.state == .stopping || fans.state == .recovering || fans.state == .pausing { return "Releasing…" }
        if fans.automatic { return fans.enabled ? "Starting…" : "macOS automatic" }
        if fans.snapshot == nil { return "Checking…" }
        return fans.enabled ? "SenseArc" : "Manual mode"
    }

    private var processorTemperature: Double? {
        guard let snapshot = fans.snapshot, snapshot.reading.temperatures[.cpu] != nil,
              snapshot.reading.temperatures[.gpu] != nil else { return nil }
        return snapshot.hottestProcessor
    }

    private var displayedTargets: [Int]? {
        // While running, show the controller's targets, including the session's starting floor.
        if let snapshot = fans.snapshot,
           fans.state == .idle || (fans.state == .running && snapshot.fans.allSatisfy({ $0.mode == 1 })) {
            return snapshot.fans.map { Int($0.target.rounded()) }
        }
        if fans.plan.mode == .curve && processorTemperature == nil { return nil }
        return fans.plan.targets(at: processorTemperature ?? 0, minimumFirstRPM: fans.snapshot?.minimumFirstRPM ?? 0)
    }

    private var minimumHint: String? {
        if fans.plan.mode == .curve { return "0 RPM lets macOS decide when to stop the fans." }
        guard let snapshot = fans.snapshot, fans.plan.mode != .boost else { return nil }
        let first = snapshot.minimumFirstRPM
        guard fans.plan.targets(at: Double(FanCurve.temperatures.lowerBound))[0] < first else { return nil }
        return "Minimum linked speeds · Fan 1 \(first.formatted()) · Fan 2 \(FanPlan.secondRPM(for: first).formatted()) RPM"
    }

    private var rpmSlider: some View {
        let range = FanPlan.adjustableRPM
        return HStack {
            Text("Fan 1")
            Slider(value: Binding(get: { Double(fans.plan.manualRPM) },
                                  set: { fans.plan.manualRPM = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(FanPlan.rpmStep))
                .accessibilityLabel("Fan 1")
                .accessibilityValue("\(fans.plan.manualRPM) RPM")
                .accessibilityIdentifier("fan-manual-rpm")
                .help("Fan 2 follows at 1.08 times Fan 1’s target.")
            Text("\(fans.plan.manualRPM) RPM").monospacedDigit().frame(width: 76, alignment: .trailing)
        }
    }
}
