// Hallmark · v2.0.0 · redesign: full · scope: app · warm paper and sage · light + dark
// Critique: status and work reasons lead; a quiet trace gives the status a time dimension.
// Native SwiftUI tokens and system type; release uses live readings, separate debug fixtures are labelled.
import BellekCore
import SwiftUI

struct ConsolePalette {
    let dark: Bool

    var paper: Color { color(light: 0xF8F7F4, dark: 0x1D201F) }
    var overview: Color { color(light: 0xEFEDE8, dark: 0x252826) }
    var field: Color { color(light: 0xFBFAF7, dark: 0x222523) }
    var detail: Color { color(light: 0xF0EFE9, dark: 0x262B28) }
    var hover: Color { color(light: 0xF0F0EB, dark: 0x282E2A) }
    var selection: Color { color(light: 0xE7EDE6, dark: 0x2C3B34) }
    var ink: Color { color(light: 0x282D29, dark: 0xF0F1EB) }
    var secondary: Color { color(light: 0x555E56, dark: 0xB5BEB6) }
    var rule: Color { color(light: 0xDADBD2, dark: 0x363F38) }
    var controlRule: Color { color(light: 0x818B80, dark: 0x6F8075) }
    var focus: Color { color(light: 0x3D6E59, dark: 0x9BCBB3) }
    var action: Color { color(light: 0x2E5748, dark: 0xA3C8B2) }
    var actionInk: Color { color(light: 0xF6FAF5, dark: 0x1B2F24) }
    var decision: Color { color(light: 0x784716, dark: 0xE7BB85) }
    var decisionBackground: Color { color(light: 0xF4EADB, dark: 0x393124) }
    var decisionRule: Color { color(light: 0xB68D62, dark: 0x91734D) }
    var trace: Color { color(light: 0x3D6E59, dark: 0x9FC4AE) }
    var traceBackground: Color { color(light: 0xEEF1E9, dark: 0x282F2A) }
    var chartGrid: Color { color(light: 0xD4DCD1, dark: 0x414D44) }

    private func color(light: UInt32, dark darkValue: UInt32) -> Color {
        let value = dark ? darkValue : light
        return Color(
            red: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255
        )
    }
}

enum DashboardLayout {
    static let maximumWidth: CGFloat = 1120
    static let gutter: CGFloat = 28
    static let workIcon: CGFloat = 32
    static let memoryColumn: CGFloat = 112
    static let cpuColumn: CGFloat = 94
    static let metricGap: CGFloat = 12
    static let rowInset: CGFloat = 10
    static let detailInset: CGFloat = 74
}

enum DashboardType {
    static let pressure = Font.system(size: 26, weight: .semibold)
    static let pressureValue = Font.system(size: 31, weight: .medium)
    static let figure = Font.system(size: 17, weight: .medium)
    static let section = Font.system(size: 18, weight: .semibold)
    static let workTitle = Font.system(size: 15, weight: .semibold)
    static let systemNumber = Font.system(size: 15, weight: .medium, design: .monospaced)
    static let reading = Font.system(size: 14, weight: .medium)
    static let smallReading = Font.system(size: 12, weight: .regular)
    static let body = Font.system(size: 13)
    static let annotation = Font.system(size: 12)
    static let badge = Font.system(size: 11, weight: .medium)
}

struct DashboardRule: View {
    let palette: ConsolePalette

    var body: some View {
        Rectangle()
            .fill(palette.rule)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

enum DashboardFormat {
    private static let mebibyte = 1_048_576.0
    private static let gibibyte = 1_073_741_824.0

    static func projectFolderLabels(_ paths: [String]) -> [String] {
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let counts = folders.reduce(into: [String: Int]()) { result, folder in
            result[folder.lastPathComponent, default: 0] += 1
        }
        return folders.map { folder in
            let name = folder.lastPathComponent
            guard (counts[name] ?? 0) > 1 else { return name }
            let parent = folder.deletingLastPathComponent().path as NSString
            return "\(name) (\(parent.abbreviatingWithTildeInPath))"
        }
    }

    static func memory(_ bytes: UInt64?, language: AppLanguage = .turkish) -> String? {
        guard let bytes else { return nil }
        if bytes == 0 { return "0 MB" }
        let value = Double(bytes)
        if value >= gibibyte {
            return valueText(value / gibibyte, fractionDigits: 0...2, language: language) + " GB"
        }
        if value < mebibyte { return "< 1 MB" }
        return valueText(value / mebibyte, fractionDigits: 0...0, language: language) + " MB"
    }

    static func cpu(_ cpu: Double?, language: AppLanguage = .turkish) -> String? {
        guard let cpu, cpu.isFinite, cpu >= 0 else { return nil }
        return (cpu / 100).formatted(.percent.precision(.fractionLength(0...1)).locale(language.locale))
    }

    static func capacity(used: UInt64, physical: UInt64, language: AppLanguage = .turkish) -> String {
        let usedGB = valueText(Double(used) / gibibyte, fractionDigits: 0...1, language: language)
        let physicalGB = valueText(Double(physical) / gibibyte, fractionDigits: 0...1, language: language)
        return "\(usedGB) / \(physicalGB) GB"
    }

    static func delta(_ bytes: Int64, language: AppLanguage = .turkish) -> String {
        let sign = bytes == 0 ? "" : bytes > 0 ? "+" : "−"
        return sign + (memory(bytes.magnitude, language: language) ?? "—")
    }

    static func span(_ seconds: TimeInterval, language: AppLanguage = .turkish) -> String {
        let elapsed = max(1, Int(seconds.rounded()))
        if elapsed < 60 { return language.text("\(elapsed) sn", "\(elapsed) sec") }
        let minutes = elapsed / 60
        let remainder = elapsed % 60
        return remainder == 0
            ? language.text("\(minutes) dk", "\(minutes) min")
            : language.text("\(minutes) dk \(remainder) sn", "\(minutes) min \(remainder) sec")
    }

    static func time(_ date: Date, language: AppLanguage = .turkish) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(language.locale))
    }

    static func historyStart(_ seconds: TimeInterval, language: AppLanguage = .turkish) -> String {
        let elapsed = max(1, Int(seconds.rounded()))
        return elapsed >= 60
            ? language.text("\(elapsed / 60) dk önce", "\(elapsed / 60) min ago")
            : language.text("\(elapsed) sn önce", "\(elapsed) sec ago")
    }

    static func uptime(started: Date, sampled: Date, language: AppLanguage = .turkish) -> String? {
        let interval = sampled.timeIntervalSince(started)
        guard interval >= 0 else { return nil }
        let minutes = Int(interval / 60)
        let hours = minutes / 60
        if hours >= 24 {
            let days = hours / 24
            let remaining = hours % 24
            return remaining == 0
                ? language.text("\(days) gündür açık", "Open for \(days) d")
                : language.text("\(days) gün \(remaining) sa açık", "Open for \(days) d \(remaining) hr")
        }
        if hours >= 1 {
            let remaining = minutes % 60
            return remaining == 0
                ? language.text("\(hours) saattir açık", "Open for \(hours) hr")
                : language.text("\(hours) sa \(remaining) dk açık", "Open for \(hours) hr \(remaining) min")
        }
        if minutes >= 1 { return language.text("\(minutes) dk açık", "Open for \(minutes) min") }
        return language.text("1 dakikadan kısa süredir açık", "Open for less than 1 min")
    }

    private static func valueText(_ value: Double, fractionDigits: ClosedRange<Int>, language: AppLanguage) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(language.locale))
    }
}
