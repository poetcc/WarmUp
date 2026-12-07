import SwiftUI
import AppKit

let ember = Color(red: 1, green: 0.48, blue: 0.24)
let mint = Color(red: 0.38, green: 0.88, blue: 0.79)
let lilac = Color(red: 0.66, green: 0.60, blue: 1)
let card = Color.white.opacity(0.045)

private extension HeatLevel {
    var accent: Color {
        switch self {
        case .gentle: return Color(red: 1, green: 0.76, blue: 0.42)
        case .balanced: return ember
        case .warm: return Color(red: 1, green: 0.37, blue: 0.35)
        }
    }
}

struct WarmPage: View {
    @Environment(\.dashboardDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: AppModel
    @State private var showProtection = false
    @State private var startupNeedle: Double?
    @AppStorage("warm.memoryGaugeShowsGB") private var memoryShowsGB = false

    var body: some View {
        let initialNeedle: Double? = model.hasStartedGaugeSweep ? nil : 0
        VStack(alignment: .leading, spacing: density.points(12)) {
            console
            Label(model.notice, systemImage: model.phase == .paused ? "shield.fill" : "info.circle")
                .font(density.font(.caption)).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            let sample = model.sample
            let points = model.history.recent(60)
            HStack(spacing: 10) {
                ForEach(ResourceMetric.allCases) { metric in
                    ResourceGauge(metric: metric, data: metric.read(from: model), points: points,
                                  memoryShowsGB: metric == .memory ? $memoryShowsGB : nil,
                                  startupNeedle: startupNeedle ?? initialNeedle) {
                        model.page = metric == .power ? .power : .monitor
                    }
                }
            }
            settings
            let cpuTemperature = sample.temperature.map { _ in model.temperatureText }
            let gpuTemperature = sample.gpuTemperature.map { _ in model.gpuTemperatureText }
            let hasFanStatus = model.fanText != "不可用"
            HStack(spacing: 0) {
                Button { model.page = .device } label: {
                    SmallMetric(icon: sample.batteryPresent ? "battery.75percent" : "powerplug",
                                title: sample.batteryPresent ? "电量" : "电源",
                                value: sample.batteryPresent ? (sample.battery.map { "\($0)%" } ?? "—") : "外部供电")
                }.help("查看电池与设备")
                if hasFanStatus {
                    Divider()
                    SmallMetric(icon: "fan", title: "风扇 · 自动", value: model.fanText)
                }
                if let cpuTemperature, let gpuTemperature {
                    Divider()
                    SmallMetric(icon: "thermometer.medium", title: "CPU / GPU 温度",
                                value: cpuTemperature + " / " + gpuTemperature)
                        .help(sample.temperatureLabel + "；GPU 显示已读测点最高温度")
                } else if let value = cpuTemperature ?? gpuTemperature {
                    Divider()
                    SmallMetric(icon: "thermometer.medium",
                                title: cpuTemperature == nil ? "GPU 温度" : "CPU 温度", value: value)
                }
            }.padding(.vertical, 12).buttonStyle(.plain)
                .background(card, in: RoundedRectangle(cornerRadius: 15))
            DisclosureGroup("更多系统信息与保护状态", isExpanded: $showProtection) {
                VStack(spacing: 8) {
                    LabeledContent("系统热压力", value: model.thermalText)
                    LabeledContent("本轮新增交换 / 换出速率", value: String(format: "%.0f MB / %.1f MB/s", model.swapGrowthMB, model.swapRateMB))
                    if let watts = sample.energy.system { LabeledContent("整机功耗", value: watts.text) }
                    HStack {
                        Button("系统监控") { model.page = .monitor }
                        Button("Power Flow") { model.page = .power }
                        Spacer()
                    }
                }.padding(.top, 8)
            }.font(density.font(.callout)).padding(14).background(card, in: RoundedRectangle(cornerRadius: 15))
        }
        .animation(.easeOut(duration: 0.35), value: model.phase)
        .task(id: reduceMotion) { await sweepGaugesOnLaunch() }
    }

    @MainActor private func sweepGaugesOnLaunch() async {
        guard !model.hasStartedGaugeSweep else { return }
        model.hasStartedGaugeSweep = true
        guard !reduceMotion else { return }

        startupNeedle = 0
        defer { startupNeedle = nil }
        do {
            try await Task.sleep(for: .milliseconds(140))
            try Task.checkCancellation()
            startupNeedle = 1
            try await Task.sleep(for: .seconds(ResourceGauge.startupSweepDuration + 0.12))
        } catch { return }
    }

    private var console: some View {
        let accent = model.phase == .holding && !model.manualHold ? model.level.accent : ember
        let time = model.active ? model.clockText : String(format: "%02d:%02d", model.warmSeconds / 60, model.warmSeconds % 60)
        return HStack(spacing: density.points(26)) {
            ZStack {
                SessionDial(progress: model.active || model.phase == .finished ? model.progress : 0, accent: accent)
                    .animation(.easeOut(duration:0.45),value:model.active ? model.progress : 0)
                VStack(spacing: 4) {
                    Image(systemName: model.phase == .holding ? "waveform" : "flame.fill")
                        .foregroundStyle(accent)
                    Text(time).font(density.font(size: 44, weight: .medium, design: .rounded)).monospacedDigit()
                    Text(model.active ? "本轮剩余" : "暖机时长").font(density.font(.caption)).foregroundStyle(.secondary)
                }
            }.frame(width: density.points(202), height: density.points(202))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle().fill(accent).frame(width: 6, height: 6)
                    Text(model.sample.pluggedIn ? "外接电源" : "电池供电")
                    Text("·")
                    Text("热状态 " + model.thermalText)
                }.font(density.font(.caption)).foregroundStyle(.secondary)
                Text(model.phase.rawValue).font(density.font(size: 29, weight: .semibold))
                if model.active {
                    Text(model.phase == .holding
                         ? "\(model.holdLabel) · 执行 \(Int(model.duty * 100))%"
                         : "计算强度  \(Int(model.duty * 100))%").monospacedDigit()
                } else {
                    Picker("暖机时长", selection: $model.warmSeconds) {
                        ForEach([30, 60, 90, 120], id: \.self) { Text("\($0) 秒").tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Button { if model.active { model.stop() } else { model.start() } } label: {
                    Label(model.active ? "停止计算" : "开始暖机", systemImage: model.active ? "stop.fill" : "play.fill")
                        .font(density.font(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(accent.gradient, in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(.black.opacity(0.85))
                }.buttonStyle(.plain).keyboardShortcut(.return, modifiers: [])
                Text("高负载期间可能卡顿，建议暂时停止其他操作。")
                    .font(density.font(.caption2)).foregroundStyle(.secondary)
            }.frame(maxWidth: density.points(330), alignment: .leading)
        }
        .padding(.horizontal, density.points(22)).padding(.vertical, density.points(12)).frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [accent.opacity(0.14), card, Color.white.opacity(0.025)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(accent.opacity(0.2)))
    }
    private var settings: some View {
        VStack(spacing: density.points(15)) {
            HStack {
                Toggle("结束后保温", isOn: $model.holdAfter)
                    .toggleStyle(HoldToggleStyle(accent: model.manualHold ? ember : model.level.accent))
                    .font(density.font(size: 12))
                Spacer()
                Picker("保温时限", selection: $model.holdMinutes) {
                    Text("15 分钟").tag(15); Text("30 分钟").tag(30); Text("60 分钟").tag(60)
                }.frame(width: density.points(175)).disabled(model.active)
            }
            HStack(spacing: 9) {
                ForEach(HeatLevel.allCases) { level in
                    Button { model.selectLevel(level) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(level.rawValue).font(density.font(size: 12, weight: .semibold))
                                Spacer()
                                if !model.manualHold && level == model.level { Image(systemName: "checkmark.circle.fill").font(density.font(size: 11)) }
                            }
                            Text("\(Int(level.duty * 100))%  目标强度").font(density.font(.caption2).monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth: .infinity)
                            .background(!model.manualHold && level == model.level ? level.accent.opacity(0.11) : card, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(!model.manualHold && level == model.level ? level.accent.opacity(0.5) : .clear, lineWidth: 1))
                            .foregroundStyle(!model.manualHold && level == model.level ? level.accent : .primary)
                    }.buttonStyle(.plain)
                }
            }
            HoldStrengthControl(model: model)
        }.padding(density.points(17)).background(card, in: RoundedRectangle(cornerRadius: 17))
    }

}
private struct HoldToggleStyle: ToggleStyle {
    @Environment(\.dashboardDensity) private var density
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Capsule().fill(configuration.isOn ? accent.opacity(0.78) : Color(white: 0.22))
                    .frame(width: density.points(36), height: density.points(17))
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: density.points(13), height: density.points(13)).padding(.horizontal, 2)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: configuration.isOn)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
    }
}
struct HoldStrengthControl: View {
    @Environment(\.dashboardDensity) private var density
    @ObservedObject var model: AppModel
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("无级调节", isOn: $model.manualHold).toggleStyle(.switch)
                Spacer()
                Text(model.manualHold ? "设定 \(Int(model.holdStrength * 100))%" : "自动 · \(Int(model.level.duty * 100))%")
                    .monospacedDigit().foregroundStyle(model.manualHold ? ember : model.level.accent)
            }.font(density.font(size: 12, weight: .medium))
            if model.manualHold {
                Slider(value: $model.holdStrength, in: 0...1) {
                    Text("保温计算强度")
                } minimumValueLabel: {
                    Text("0%").font(density.font(size: 10)).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("100%").font(density.font(size: 10)).foregroundStyle(ember)
                }.tint(ember)
                HStack {
                    Text(model.phase == .holding ? "当前执行 \(Int(model.duty * 100))%" : "暖机结束后应用此强度")
                    Spacer(minLength: 4)
                    Text("0% 暂停产热")
                }.font(density.font(size: 10)).foregroundStyle(.secondary)
                if !compact {
                    Text("保温时实时生效；强度越高，耗电与卡顿可能越明显。热状态和内存保护仍会限制实际负载。")
                        .font(density.font(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(.top, 4)
    }
}
private struct SessionDial: View, Animatable {
    @Environment(\.dashboardDensity) private var density
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    let accent: Color

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            context.translateBy(x: size.width / 2, y: size.height / 2)
            let face = Path(ellipseIn: CGRect(x: -radius + 1, y: -radius + 1, width: 2 * radius - 2, height: 2 * radius - 2))
            context.fill(face, with: .radialGradient(Gradient(colors: [Color(white: 0.16), Color(white: 0.075), Color(white: 0.12)]), center: .zero, startRadius: 0, endRadius: radius))
            context.stroke(face, with: .color(.white.opacity(0.16)), lineWidth: 1)
            for i in 0...60 {
                let fraction = Double(i) / 60
                let angle = (135 + 270 * fraction) * .pi / 180
                let major = i.isMultiple(of: 5)
                let outside = radius - 9
                let inside = outside - (major ? 14 : 7)
                var tick = Path()
                tick.move(to: CGPoint(x: inside * cos(angle), y: inside * sin(angle)))
                tick.addLine(to: CGPoint(x: outside * cos(angle), y: outside * sin(angle)))
                let lit = fraction <= progress
                context.stroke(tick, with: .color(lit ? accent : .white.opacity(major ? 0.62 : 0.24)), lineWidth: major ? 2.5 : 1.5)
            }
            let percent = Text("\(Int(progress * 100))%").font(density.font(.caption).monospacedDigit()).foregroundColor(accent)
            context.draw(percent, at: CGPoint(x: 0, y: radius * 0.71))
        }
        .accessibilityLabel("本轮进度 \(Int(progress * 100))%")
    }
}
struct SmallMetric: View {
    @Environment(\.dashboardDensity) private var density
    let icon: String, title: String, value: String
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(density.font(size: 9)).foregroundStyle(.secondary)
                Text(value).font(density.font(size: 12, weight: .medium)).monospacedDigit()
            }
        }.frame(maxWidth: .infinity)
    }
}
