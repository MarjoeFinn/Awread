import Foundation

enum ReaderFont: String, CaseIterable, Codable, Identifiable {
    case system = "系统", sans = "苹方", serif = "宋体", kai = "楷体", mono = "等宽"
    var id: String { rawValue }
    var postScriptName: String? {
        switch self {
        case .system: return nil
        case .sans: return "PingFangSC-Regular"
        case .serif: return "STSongti-SC-Regular"
        case .kai: return "STKaitiSC-Regular"
        case .mono: return "Menlo-Regular"
        }
    }
}
enum ReaderTheme: String, CaseIterable, Codable, Identifiable {
    case black = "夜间黑", white = "日间白", parchment = "羊皮纸", green = "护眼绿"
    var id: String { rawValue }
    var background: (Double,Double,Double) {
        switch self {
        case .black: return (0,0,0)
        case .white: return (0.96,0.96,0.94)
        case .parchment: return (0.94,0.88,0.75)
        case .green: return (0.14,0.22,0.17)
        }
    }
    var foreground: (Double,Double,Double) {
        switch self {
        case .black: return (0.93,0.93,0.93)
        case .white,.parchment: return (0.12,0.12,0.11)
        case .green: return (0.84,0.92,0.84)
        }
    }
}
enum ReaderAlignment: String, CaseIterable, Codable, Identifiable {
    case left = "左对齐", justified = "两端对齐"
    var id: String { rawValue }
}

enum CrownTravel {
    // SwiftUI offsets are relative units, not physical degrees.
    static let standard = 8.0
    static let range = 0.25...256.0
    static func valid(_ value: Double) -> Double {
        guard value.isFinite else { return standard }
        return min(range.upperBound,max(range.lowerBound,value))
    }
}

struct ReaderSettings: Codable, Equatable {
    var font: ReaderFont = .system
    var fontSize: Double = 17
    var lineSpacing: Double = 2
    var paragraphSpacing: Double = 5
    var characterSpacing: Double = 0
    var margin: Double = 5
    var bold = false
    var alignment: ReaderAlignment = .left
    var theme: ReaderTheme = .black
    var doubleTap = true
    var crownPageTurn = true
    var showProgress = true
    // Legacy speed settings are ignored, so no older preferences are lost.
    private var travel: Double?
    var crownTravel: Double {
        get { CrownTravel.valid(travel ?? CrownTravel.standard) }
        set { travel = CrownTravel.valid(newValue) }
    }

    var layoutStyle: Self {
        var copy = self
        copy.travel = nil
        copy.crownPageTurn = true
        copy.doubleTap = true
        copy.showProgress = true
        return copy
    }

    static func load() -> Self {
        if let data = UserDefaults.standard.data(forKey: "reader.settings"), let settings = try? JSONDecoder().decode(Self.self, from: data) { return settings.clamped }
        return Self()
    }
    var clamped: Self {
        var copy = self
        copy.fontSize = min(max(copy.fontSize.isFinite ? copy.fontSize : 17, 11), 28)
        copy.lineSpacing = min(max(copy.lineSpacing.isFinite ? copy.lineSpacing : 2, 0), 12)
        copy.paragraphSpacing = min(max(copy.paragraphSpacing.isFinite ? copy.paragraphSpacing : 5, 0), 18)
        copy.characterSpacing = min(max(copy.characterSpacing.isFinite ? copy.characterSpacing : 0, 0), 3)
        copy.margin = min(max(copy.margin.isFinite ? copy.margin : 5, 0), 16)
        return copy
    }
    func save() {
        if let data = try? JSONEncoder().encode(clamped) { UserDefaults.standard.set(data, forKey: "reader.settings") }
    }
}
