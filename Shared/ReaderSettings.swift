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

enum CrownSpeed: String, CaseIterable, Codable, Identifiable {
    case single = "一次一屏"
    case slow = "慢速"
    case medium = "中速"
    case fast = "快速"
    var id: String { rawValue }

    var repeatInterval: TimeInterval? {
        switch self {
        case .single: return nil
        case .slow: return 0.8
        case .medium: return 0.45
        case .fast: return 0.25
        }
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
    // A missing key in previously saved settings keeps the one-page default.
    private var crownSpeed: CrownSpeed?
    var pageTurnSpeed: CrownSpeed {
        get { crownSpeed ?? .single }
        set { crownSpeed = newValue }
    }

    var layoutStyle: Self {
        var copy = self
        copy.crownSpeed = nil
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
