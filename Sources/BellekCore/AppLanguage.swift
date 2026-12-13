import Foundation

public enum AppLanguage: String, CaseIterable, Sendable {
    case turkish = "tr"
    case english = "en"

    public static func initial(preferred: [String] = Locale.preferredLanguages) -> Self {
        guard let first = preferred.first else { return .english }
        return Locale(identifier: first).language.languageCode?.identifier == "tr" ? .turkish : .english
    }

    @TaskLocal public static var current: AppLanguage = .turkish

    public var locale: Locale {
        Locale(identifier: self == .turkish ? "tr_TR" : "en_US")
    }

    public func text(_ turkish: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        switch self {
        case .turkish: turkish()
        case .english: english()
        }
    }
}
