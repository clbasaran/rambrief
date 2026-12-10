import BellekCore
import SwiftUI

struct PressureOverview: View {
    let reading: MonitorReading?
    let monitoringState: MonitoringState
    let palette: ConsolePalette

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 26) {
                summary
                    .frame(minWidth: 232, idealWidth: 316, maxWidth: 345, alignment: .leading)
                PressureTimeline(reading: reading, monitoringState: monitoringState, palette: palette)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(palette.traceBackground, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.vertical, 2)

            metricRail
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: statusSymbol)
                        .font(DashboardType.workTitle)
                        .foregroundStyle(statusColor)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(DashboardType.pressure)
                        .foregroundStyle(palette.ink)
                        .tracking(-0.45)
                        .lineLimit(2)
                        .minimumScaleFactor(0.76)
                        .accessibilityAddTraits(.isHeader)
                }
                if let statusDetail {
                    Text(statusDetail)
                        .font(DashboardType.badge)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(memoryValue ?? "—")
                    .font(DashboardType.pressureValue)
                    .monospacedDigit()
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                HStack(spacing: 6) {
                    Text(memoryTitle)
                    if reading?.memoryDetails != nil {
                        Rectangle()
                            .fill(palette.rule)
                            .frame(width: 1, height: 9)
                            .accessibilityHidden(true)
                        Text("Kullanım tahmini")
                    }
                }
                .font(DashboardType.badge)
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(memoryTitle)
            .accessibilityValue([memoryValue ?? "Bekleniyor", reading?.memoryDetails == nil ? nil : "Kullanım tahmini"]
                .compactMap { $0 }.joined(separator: ". "))
            .help(memoryHelp)
        }
    }

    private var metricRail: some View {
        HStack(alignment: .top, spacing: 0) {
            metric("Sıkıştırılmış", value: DashboardFormat.memory(reading?.compressedMemory), divided: false)
            metric("Kullanılan swap", value: DashboardFormat.memory(reading?.swapUsed), note: swapNote,
                   interval: reading?.swapActivity.map { "Son \(DashboardFormat.span($0.observedFor))" })
                .help(swapHelp)
            metric("Toplam CPU", value: DashboardFormat.cpu(reading?.systemCPU), note: "Tüm çekirdekler")
                .help("Mac’in tüm işlemci çekirdekleri üzerinden hesaplanan kullanım oranı")
            metric("Son ölçüm", value: reading.map { DashboardFormat.time($0.date) })
        }
        .padding(.vertical, 4)
        .frame(height: 53)
    }

    private func metric(
        _ name: String, value: String?, note: String? = nil, interval: String? = nil, divided: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(name).layoutPriority(1)
                if let interval { Text(interval).font(DashboardType.badge).monospacedDigit() }
            }
            .font(DashboardType.annotation)
            .foregroundStyle(palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            Text(value ?? (reading == nil ? "—" : "Ölçülemedi"))
                .font(DashboardType.figure)
                .monospacedDigit()
                .foregroundStyle(value == nil ? palette.secondary : palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if let note {
                Text(note)
                    .font(DashboardType.badge)
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .leading) {
            if divided {
                Rectangle().fill(palette.rule).frame(width: 1, height: 34).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([value ?? (reading == nil ? "Bekleniyor" : "Ölçülemedi"), interval, note]
            .compactMap { $0 }.joined(separator: ". "))
    }

    private var title: String {
        if monitoringState == .paused { return "Bellek izlemesi duraklatıldı" }
        if monitoringState == .refreshing, reading != nil { return "Bellek yeniden ölçülüyor" }
        if reading == nil { return "Bellek ölçülüyor" }
        switch reading?.pressure {
        case .normal: return "Bellek baskısı normal"
        case .warning: return "Bellek baskısı yükseldi"
        case .critical: return "Bellek baskısı kritik"
        case nil: return "Bellek baskısı ölçülemedi"
        }
    }

    private var statusDetail: String? {
        if monitoringState != .live { return reading == nil ? nil : "Son ölçümün değerleri gösteriliyor" }
        return reading?.pressure == .normal ? "Bellek için müdahale gerekmiyor" : nil
    }

    private var statusSymbol: String {
        if monitoringState == .paused { return "pause.circle" }
        if monitoringState == .refreshing || reading == nil { return "clock" }
        switch reading?.pressure {
        case .normal: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "exclamationmark.octagon.fill"
        case nil: return "questionmark.circle"
        }
    }

    private var statusColor: Color {
        guard monitoringState == .live else { return palette.secondary }
        switch reading?.pressure {
        case .normal: return palette.trace
        case .warning, .critical: return palette.decision
        case nil: return palette.secondary
        }
    }

    private var memoryTitle: String {
        reading?.memoryDetails == nil ? "Fiziksel RAM" : "Kullanılan / Fiziksel RAM"
    }

    private var memoryValue: String? {
        guard let reading else { return nil }
        if let details = reading.memoryDetails {
            return DashboardFormat.capacity(used: details.usedEstimate, physical: reading.physicalMemory)
        }
        return DashboardFormat.memory(reading.physicalMemory)
    }

    private var memoryHelp: String {
        guard let details = reading?.memoryDetails else { return "Mac’in fiziksel bellek kapasitesi" }
        let wired = DashboardFormat.memory(details.wiredBytes) ?? "Ölçülemedi"
        let files = DashboardFormat.memory(details.fileBackedBytes) ?? "Ölçülemedi"
        return "Ayrılmış bellek \(wired), dosya destekli bellek \(files)"
    }

    private var swapNote: String? {
        guard let reading else { return nil }
        guard let swap = reading.swapActivity else {
            return reading.memoryDetails == nil ? "Hareket ölçülemedi" : "Geçmiş birikiyor"
        }
        if swap.inBytes == 0, swap.outBytes == 0 { return "Hareket yok" }
        let incoming = DashboardFormat.memory(swap.inBytes) ?? "—"
        let outgoing = DashboardFormat.memory(swap.outBytes) ?? "—"
        return "\(incoming) giriş / \(outgoing) çıkış"
    }

    private var swapHelp: String {
        guard let swap = reading?.swapActivity else { return "Swap dosyalarında şu anda kullanılan alan" }
        return "Son \(DashboardFormat.span(swap.observedFor)) içinde swap’tan RAM’e giriş ve RAM’den swap’a çıkış"
    }
}

private struct PressureTimeline: View {
    let reading: MonitorReading?
    let monitoringState: MonitoringState
    let palette: ConsolePalette
    private let axisWidth: CGFloat = 48
    private let axisGap: CGFloat = 8

    var body: some View {
        let series = monitoredSeries
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("Bellek baskısı geçmişi").layoutPriority(1)
                if series?.hasGap == true {
                    Image(systemName: "pause.circle")
                        .help("Çizgideki boşluklarda ölçüm yok")
                }
                Spacer(minLength: 4)
                if let series {
                    Text(series.peak.peakText)
                        .foregroundStyle(palette.ink)
                }
            }
            .font(DashboardType.badge)
            .foregroundStyle(palette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: 15)

            if let series {
                HStack(spacing: axisGap) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach([MemoryPressure.critical, .warning, .normal], id: \.rawValue) { level in
                            Text(level.axisLabel).frame(maxHeight: .infinity)
                        }
                    }
                    .font(DashboardType.badge)
                    .foregroundStyle(palette.secondary)
                    .frame(width: axisWidth)
                    PressurePlot(series: series, palette: palette)
                }
                .frame(height: 53)

                HStack {
                    Text(DashboardFormat.historyStart(series.duration))
                    Spacer(minLength: 5)
                    Text("Son ölçüm")
                }
                .font(DashboardType.badge)
                .monospacedDigit()
                .foregroundStyle(palette.secondary)
                .padding(.leading, axisWidth + axisGap)
                .frame(height: 15)
            } else {
                Text(placeholder)
                    .font(DashboardType.annotation)
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 71)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bellek baskısı geçmişi")
        .accessibilityValue(series?.accessibilityDescription ?? placeholder)
        .help(series?.help ?? placeholder)
    }

    private var monitoredSeries: PressureSeries? {
        guard monitoringState == .live, let reading else { return nil }
        return PressureSeries(points: reading.history, sampledAt: reading.date)
    }

    private var placeholder: String {
        if monitoringState == .paused { return "Geçmiş izlemesi duraklatıldı" }
        if reading == nil { return "İlk ölçüm bekleniyor" }
        if monitoringState == .refreshing { return "Geçmiş yeniden ölçülüyor" }
        if reading?.pressure == nil { return "Baskı geçmişi ölçülemedi" }
        return "Geçmiş birikiyor"
    }
}

private struct PressureSeries {
    let points: [PressurePoint]
    let start: Date
    let duration: TimeInterval
    let trailing: TimeInterval
    let peak: MemoryPressure
    let last: MemoryPressure

    init?(points: [PressurePoint], sampledAt: Date) {
        let observed = points.filter { (0...300).contains(sampledAt.timeIntervalSince($0.date)) }
        guard observed.count >= 3, let first = observed.first, let lastPoint = observed.last, sampledAt > first.date else { return nil }
        self.points = observed
        start = first.date
        duration = sampledAt.timeIntervalSince(first.date)
        trailing = sampledAt.timeIntervalSince(lastPoint.date)
        peak = observed.map(\.pressure).max { $0.rawValue < $1.rawValue } ?? lastPoint.pressure
        last = lastPoint.pressure
    }

    var hasGap: Bool {
        trailing > 0 || zip(points, points.dropFirst()).contains { !Self.connects($0.0, $0.1) }
    }

    var accessibilityDescription: String {
        let base = "Son \(DashboardFormat.span(duration)). En yüksek \(peak.axisLabel.lowercased(with: DashboardFormat.locale)). Son kayıt \(last.axisLabel.lowercased(with: DashboardFormat.locale))"
        let gaps = hasGap ? ". Geçmişte ölçüm boşluğu var" : ""
        let missing = trailing > 0 ? ". Son \(DashboardFormat.span(trailing)) içinde yeni baskı değeri yok" : ""
        return base + gaps + missing
    }

    var help: String {
        if trailing > 0 { return "Son \(DashboardFormat.span(trailing)) içinde baskı ölçülemedi" }
        if hasGap { return "Çizgideki boşluklarda ölçüm yok" }
        return "Alt sıra normal, orta sıra yüksek, üst sıra kritik bellek baskısını gösterir"
    }

    static func connects(_ first: PressurePoint, _ second: PressurePoint) -> Bool {
        first.segment == second.segment && (0...RecommendationEngine.maximumSampleGap).contains(second.date.timeIntervalSince(first.date))
    }
}

private struct PressurePlot: View {
    let series: PressureSeries
    let palette: ConsolePalette

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 0)
            var grid = Path()
            for level in [MemoryPressure.critical, .warning, .normal] {
                let y = rect.minY + rect.height * level.axisPosition
                grid.move(to: CGPoint(x: rect.minX, y: y))
                grid.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(grid, with: .color(palette.chartGrid), lineWidth: 1)

            var trace = Path()
            var marks = Path()
            var previous: CGPoint?
            for (index, point) in series.points.enumerated() {
                let x = rect.minX + rect.width * point.date.timeIntervalSince(series.start) / series.duration
                let y = rect.minY + rect.height * point.pressure.axisPosition
                let position = CGPoint(x: x, y: y)
                let joinsPrevious = index > 0 && PressureSeries.connects(series.points[index - 1], point)
                let joinsNext = index + 1 < series.points.count && PressureSeries.connects(point, series.points[index + 1])
                if let previous, joinsPrevious {
                    trace.addLine(to: CGPoint(x: x, y: previous.y))
                    trace.addLine(to: position)
                } else {
                    trace.move(to: position)
                }
                if (!joinsPrevious && !joinsNext) || index == series.points.count - 1 {
                    marks.addEllipse(in: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5))
                }
                previous = position
            }
            context.stroke(trace, with: .color(palette.trace), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            context.fill(marks, with: .color(palette.trace))
        }
        .accessibilityHidden(true)
    }
}

private extension MemoryPressure {
    var peakText: String {
        switch self {
        case .normal: "Normal seyretti"
        case .warning: "Yüksek baskı görüldü"
        case .critical: "Kritik baskı görüldü"
        }
    }

    var axisLabel: String {
        switch self {
        case .critical: "Kritik"
        case .warning: "Yüksek"
        case .normal: "Normal"
        }
    }

    var axisPosition: CGFloat {
        switch self {
        case .critical: 1.0 / 6
        case .warning: 0.5
        case .normal: 5.0 / 6
        }
    }
}
