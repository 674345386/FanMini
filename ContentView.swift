import SwiftUI

struct TempTile: Identifiable {
    var id: String { title }
    var title: String
    var celsius: Double
}

@MainActor
final class FanModel: ObservableObject {
    @Published var fans: [FanReading] = []
    @Published var tiles: [TempTile] = []
    @Published var draftAuto = true
    @Published var draftRPM = 3200.0
    @Published var busy = false
    @Published var status = "正在读取风扇"
    @Published var statusIsError = false

    private var timer: Timer?
    private var didSyncDraft = false
    private var refreshInFlight = false

    var fan: FanReading? { fans.first }

    var rpmRange: ClosedRange<Double> {
        guard let fan, fan.maximum > fan.minimum else { return 1000...4900 }
        return fan.minimum...fan.maximum
    }

    var liveAuto: Bool { fan?.mode == 0 }

    var dirty: Bool {
        guard let fan else { return false }
        if draftAuto { return fan.mode != 0 }
        if fan.mode != 1 { return true }
        return abs(draftRPM - fan.target) > 40
    }

    var applyTitle: String {
        if busy { return "等待确认" }
        if draftAuto { return liveAuto ? "当前已是自动" : "恢复自动" }
        let rpm = Int(draftRPM.rounded())
        if !dirty { return "已固定在 \(rpm)" }
        return "固定到 \(rpm) RPM"
    }

    func loadNow() {
        applySnapshot(SMCClient.snapshot())
    }

    func start() {
        if fans.isEmpty { loadNow() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        Task.detached {
            let snap = SMCClient.snapshot()
            await self.applySnapshot(snap)
        }
    }

    func choosePreset(_ rpm: Double) {
        draftAuto = false
        draftRPM = clamp(rpm)
    }

    func apply() {
        guard dirty, !busy, fan != nil else { return }
        busy = true
        statusIsError = false
        status = draftAuto ? "正在改回自动" : "正在固定转速"
        let auto = draftAuto
        let rpm = Int(clamp(draftRPM).rounded())
        Task.detached {
            let outcome = PrivilegedFan.apply(auto: auto, rpm: rpm)
            await self.finish(outcome)
        }
    }

    private func finish(_ outcome: PrivilegedFan.Outcome) {
        busy = false
        switch outcome {
        case .ok(let text):
            status = text
            statusIsError = false
            didSyncDraft = false
        case .cancelled:
            status = "已取消"
            statusIsError = false
        case .failed(let text):
            status = text
            statusIsError = true
        }
        refresh()
    }

    private func applySnapshot(_ snap: MachineSnapshot) {
        refreshInFlight = false
        if let error = snap.error {
            fans = []
            tiles = []
            status = error
            statusIsError = true
            return
        }
        fans = snap.fans
        let summary = TempSummary.make(from: snap.temps)
        tiles = [
            summary.hot.map { TempTile(title: "热点", celsius: $0) },
            summary.performance.map { TempTile(title: "性能核", celsius: $0) },
            summary.efficiency.map { TempTile(title: "能效核", celsius: $0) },
            summary.gpu.map { TempTile(title: "图形", celsius: $0) },
            summary.skin.map { TempTile(title: "外壳", celsius: $0) },
        ].compactMap { $0 }
        guard let fan else {
            status = "这台 Mac 没有可控风扇"
            statusIsError = true
            return
        }
        if !didSyncDraft && !busy {
            draftAuto = fan.mode == 0
            draftRPM = clamp(fan.mode == 1 ? fan.target : fan.actual)
            didSyncDraft = true
        }
        if !busy && !statusIsError && status != "已取消" && !status.hasPrefix("已") {
            status = fan.mode == 0 ? "系统正在按温度调节" : "转速已固定，不会随温度继续升高"
        }
    }

    private func clamp(_ rpm: Double) -> Double {
        min(max(rpm, rpmRange.lowerBound), rpmRange.upperBound)
    }
}

struct ContentView: View {
    @ObservedObject var model: FanModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            rpmBlock
            if !model.tiles.isEmpty {
                tempGrid
            }
            controls
            Text(model.status)
                .font(.callout)
                .foregroundStyle(model.statusIsError ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20))
        .frame(width: 380)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("风扇")
                .font(.title2.weight(.semibold))
            Spacer()
            Text(model.liveAuto ? "自动" : "手动")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(model.liveAuto ? Color.green.opacity(0.18) : Color.orange.opacity(0.2), in: Capsule())
                .foregroundStyle(model.liveAuto ? Color.green : Color.orange)
        }
    }

    private var rpmBlock: some View {
        VStack(spacing: 2) {
            Text(rpmText)
                .font(.system(size: 68, weight: .medium, design: .rounded))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
            Text("RPM")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(1.5)
            if let fan = model.fan {
                Text("目标 \(shownRPM(fan.target)) · \(fan.mode == 0 ? "跟随温度" : "固定转速")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    private var rpmText: String {
        guard let fan = model.fan, fan.actual >= 0 else { return "—" }
        return shownRPM(fan.actual)
    }

    private func shownRPM(_ value: Double) -> String {
        "\(Int((value / 10).rounded() * 10))"
    }

    private var tempGrid: some View {
        let bodyTiles = model.tiles.filter { $0.title != "外壳" }
        let skinTiles = model.tiles.filter { $0.title == "外壳" }
        return VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(bodyTiles) { tile in
                    tempCard(tile)
                }
            }
            ForEach(skinTiles) { tile in
                tempCard(tile)
            }
        }
    }

    private func tempCard(_ tile: TempTile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tile.title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(Int(tile.celsius.rounded()))°")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(heatColor(tile.celsius))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                modeButton("自动", selected: model.draftAuto) { model.draftAuto = true }
                modeButton("手动", selected: !model.draftAuto) { model.draftAuto = false }
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .disabled(model.busy || model.fan == nil)

            if !model.draftAuto {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(Int(model.rpmRange.lowerBound.rounded()))")
                        Spacer()
                        Text("\(Int(model.draftRPM.rounded())) RPM")
                            .monospacedDigit()
                            .fontWeight(.semibold)
                        Spacer()
                        Text("\(Int(model.rpmRange.upperBound.rounded()))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Slider(value: $model.draftRPM, in: model.rpmRange, step: 50)
                        .disabled(model.busy)
                    HStack(spacing: 8) {
                        preset("安静", 2000)
                        preset("均衡", 3200)
                        preset("强力", 4200)
                    }
                }
            }

            Button(action: model.apply) {
                Text(model.applyTitle)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(applyEnabled ? Color.white : Color.secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(applyFill)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!applyEnabled)
            .keyboardShortcut(.defaultAction)

            Text(model.draftAuto
                 ? "自动模式由系统按温度调节。更改时需要输入登录密码。"
                 : "固定后，温度再升高也不会自动加快。重启后回到自动。更改时需要输入登录密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                        .shadow(color: selected ? Color.black.opacity(0.12) : Color.clear, radius: 1, y: 1)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.primary : Color.secondary)
    }

    private func preset(_ title: String, _ rpm: Double) -> some View {
        let available = model.rpmRange.contains(rpm)
        let selected = !model.draftAuto && abs(model.draftRPM - rpm) < 1
        return Button(title) { model.choosePreset(rpm) }
            .buttonStyle(.plain)
            .font(.body.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.orange : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.orange.opacity(0.18) : Color.primary.opacity(0.06))
            )
            .disabled(!available || model.busy)
    }

    private var applyEnabled: Bool {
        model.dirty && !model.busy && model.fan != nil
    }

    private var applyFill: Color {
        guard applyEnabled else { return Color.primary.opacity(0.08) }
        return model.draftAuto ? Color.accentColor : Color.orange
    }

    private func heatColor(_ celsius: Double) -> Color {
        if celsius >= 95 { return .red }
        if celsius >= 80 { return .orange }
        return .primary
    }
}
