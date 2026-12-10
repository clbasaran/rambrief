import BellekCore
import SwiftUI

struct PressureOverview: View {
    let reading: MonitorReading?
    let monitoringState: MonitoringState
    let palette: ConsolePalette

    @Environment(\.appLanguage) private var language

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
                        Text(language.text("Kullanım tahmini", "Estimated usage"))
                    }
                }
                .font(DashboardType.badge)
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(memoryTitle)
            .accessibilityValue([memoryValue ?? language.text("Bekleniyor", "Waiting"),
                                 reading?.memoryDetails == nil ? nil : language.text("Kullanım tahmini", "Estimated usage")]
                .compactMap { $0 }.joined(separator: ". "))
            .help(memoryHelp)
        }
    }

    private var metricRail: some View {
        HStack(alignment: .top, spacing: 0) {
            metric(language.text("Sıkıştırılmış", "Compressed"),
                   value: DashboardFormat.memory(reading?.compressedMemory, language: language), divided: false)
            metric(language.text("Kullanılan swap", "Swap used"),
                   value: DashboardFormat.memory(reading?.swapUsed, language: language), note: swapNote,
                   interval: reading?.swapActivity.map {
                       let elapsed = DashboardFormat.span($0.observedFor, language: language)
                       return language.text("Son \(elapsed)", "Last \(elapsed)")
                   })
                .help(swapHelp)
            metric(language.text("Toplam CPU", "Total CPU"),
                   value: DashboardFormat.cpu(reading?.systemCPU, language: language),
                   note: language.text("Tüm çekirdekler", "All cores"))
                .help(language.text("Mac’in tüm işlemci çekirdekleri üzerinden hesaplanan kullanım oranı",
                                    "CPU usage across all of the Mac’s processor cores"))
            metric(language.text("Son ölçüm", "Last sample"),
                   value: reading.map { DashboardFormat.time($0.date, language: language) })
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

            Text(value ?? (reading == nil ? "—" : unavailable))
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
        .accessibilityValue([value ?? (reading == nil ? language.text("Bekleniyor", "Waiting") : unavailable), interval, note]
            .compactMap { $0 }.joined(separator: ". "))
    }

    private var title: String {
        if monitoringState == .paused { return language.text("Bellek izlemesi duraklatıldı", "Memory monitoring paused") }
        if monitoringState == .refreshing, reading != nil { return language.text("Bellek yeniden ölçülüyor", "Refreshing memory readings") }
        if reading == nil { return language.text("Bellek ölçülüyor", "Measuring memory") }
        switch reading?.pressure {
        case .normal: return language.text("Bellek baskısı normal", "Normal memory pressure")
        case .warning: return language.text("Bellek baskısı yükseldi", "High memory pressure")
        case .critical: return language.text("Bellek baskısı kritik", "Critical memory pressure")
        case nil: return language.text("Bellek baskısı ölçülemedi", "Memory pressure unavailable")
        }
    }

    private var statusDetail: String? {
        if monitoringState != .live {
            return reading == nil ? nil : language.text("Son ölçümün değerleri gösteriliyor", "Showing the last measured values")
        }
        return reading?.pressure == .normal ? language.text("Bellek için müdahale gerekmiyor", "No action needed for memory") : nil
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
        reading?.memoryDetails == nil ? language.text("Fiziksel RAM", "Physical RAM")
            : language.text("Kullanılan / Fiziksel RAM", "Used / physical RAM")
    }

    private var unavailable: String { language.text("Ölçülemedi", "Unavailable") }

    private var memoryValue: String? {
        guard let reading else { return nil }
        if let details = reading.memoryDetails {
            return DashboardFormat.capacity(used: details.usedEstimate, physical: reading.physicalMemory, language: language)
        }
        return DashboardFormat.memory(reading.physicalMemory, language: language)
    }

    private var memoryHelp: String {
        guard let details = reading?.memoryDetails else {
            return language.text("Mac’in fiziksel bellek kapasitesi", "The Mac’s physical memory capacity")
        }
        let wired = DashboardFormat.memory(details.wiredBytes, language: language) ?? unavailable
        let files = DashboardFormat.memory(details.fileBackedBytes, language: language) ?? unavailable
        return language.text("Ayrılmış bellek \(wired), dosya destekli bellek \(files)",
                             "Wired memory \(wired), file-backed memory \(files)")
    }

    private var swapNote: String? {
        guard let reading else { return nil }
        guard let swap = reading.swapActivity else {
            return reading.memoryDetails == nil ? language.text("Hareket ölçülemedi", "Swap activity unavailable")
                : language.text("Geçmiş birikiyor", "Collecting history")
        }
        if swap.inBytes == 0, swap.outBytes == 0 { return language.text("Hareket yok", "No swap activity") }
        let incoming = DashboardFormat.memory(swap.inBytes, language: language) ?? "—"
        let outgoing = DashboardFormat.memory(swap.outBytes, language: language) ?? "—"
        return language.text("\(incoming) giriş / \(outgoing) çıkış", "\(incoming) in / \(outgoing) out")
    }

    private var swapHelp: String {
        guard let swap = reading?.swapActivity else {
            return language.text("Swap dosyalarında şu anda kullanılan alan", "Space currently used by swap files")
        }
        let elapsed = DashboardFormat.span(swap.observedFor, language: language)
        return language.text("Son \(elapsed) içinde swap’tan RAM’e giriş ve RAM’den swap’a çıkış",
                             "Swap read into RAM and written from RAM over the last \(elapsed)")
    }
}

private struct PressureTimeline: View {
    let reading: MonitorReading?
    let monitoringState: MonitoringState
    let palette: ConsolePalette
    @Environment(\.appLanguage) private var language
    private let axisWidth: CGFloat = 48
    private let axisGap: CGFloat = 8

    var body: some View {
        let series = monitoredSeries
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(historyTitle).layoutPriority(1)
                if series?.hasGap == true {
                    Image(systemName: "pause.circle")
                        .help(language.text("Çizgideki boşluklarda ölçüm yok", "Gaps mark intervals without a reading"))
                }
                Spacer(minLength: 4)
                if let series {
                    Text(series.peak.peakText(in: language))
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
                            Text(level.axisLabel(in: language)).frame(maxHeight: .infinity)
                        }
                    }
                    .font(DashboardType.badge)
                    .foregroundStyle(palette.secondary)
                    .frame(width: axisWidth)
                    PressurePlot(series: series, palette: palette)
                }
                .frame(height: 53)

                HStack {
                    Text(DashboardFormat.historyStart(series.duration, language: language))
                    Spacer(minLength: 5)
                    Text(language.text("Son ölçüm", "Last sample"))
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
        .accessibilityLabel(historyTitle)
        .accessibilityValue(series?.accessibilityDescription(in: language) ?? placeholder)
        .help(series?.help(in: language) ?? placeholder)
    }

    private var historyTitle: String { language.text("Bellek baskısı geçmişi", "Memory pressure history") }

    private var monitoredSeries: PressureSeries? {
        guard monitoringState == .live, let reading else { return nil }
        return PressureSeries(points: reading.history, sampledAt: reading.date)
    }

    private var placeholder: String {
        if monitoringState == .paused { return language.text("Geçmiş izlemesi duraklatıldı", "History recording paused") }
        if reading == nil { return language.text("İlk ölçüm bekleniyor", "Waiting for the first sample") }
        if monitoringState == .refreshing { return language.text("Geçmiş yeniden ölçülüyor", "Refreshing history") }
        if reading?.pressure == nil { return language.text("Baskı geçmişi ölçülemedi", "Pressure history unavailable") }
        return language.text("Geçmiş birikiyor", "Collecting history")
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

    func accessibilityDescription(in language: AppLanguage) -> String {
        let observed = DashboardFormat.span(duration, language: language)
        let highest = peak.axisLabel(in: language).lowercased(with: language.locale)
        let latest = last.axisLabel(in: language).lowercased(with: language.locale)
        var description = [language.text("Son \(observed). En yüksek \(highest). Son kayıt \(latest)",
                                         "Last \(observed). Peak pressure \(highest). Latest reading \(latest)")]
        if hasGap { description.append(language.text("Geçmişte ölçüm boşluğu var", "There are gaps in the readings")) }
        if trailing > 0 {
            let elapsed = DashboardFormat.span(trailing, language: language)
            description.append(language.text("Son \(elapsed) içinde yeni baskı değeri yok", "No pressure reading in the last \(elapsed)"))
        }
        return description.joined(separator: ". ")
    }

    func help(in language: AppLanguage) -> String {
        if trailing > 0 {
            let elapsed = DashboardFormat.span(trailing, language: language)
            return language.text("Son \(elapsed) içinde baskı ölçülemedi", "No pressure reading in the last \(elapsed)")
        }
        if hasGap { return language.text("Çizgideki boşluklarda ölçüm yok", "Gaps mark intervals without a reading") }
        return language.text("Alt sıra normal, orta sıra yüksek, üst sıra kritik bellek baskısını gösterir",
                             "Bottom is normal, middle is high, and top is critical memory pressure")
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
    func peakText(in language: AppLanguage) -> String {
        switch self {
        case .normal: language.text("Normal baskı görüldü", "Normal pressure recorded")
        case .warning: language.text("Yüksek baskı görüldü", "High pressure recorded")
        case .critical: language.text("Kritik baskı görüldü", "Critical pressure recorded")
        }
    }

    func axisLabel(in language: AppLanguage) -> String {
        switch self {
        case .critical: language.text("Kritik", "Critical")
        case .warning: language.text("Yüksek", "High")
        case .normal: language.text("Normal", "Normal")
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
