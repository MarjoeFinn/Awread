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
    static let minimum = 0.25
    static func accepts(_ value: Double) -> Bool {
        value.isFinite && value >= minimum
    }
    static func valid(_ value: Double) -> Double {
        guard value.isFinite else { return standard }
        return max(minimum,value)
    }
}

/// Shared by the display and the PDF slicer, in watch points.
struct PDFWindow {
    static let steps = 0...44
    static let limits = Double(steps.lowerBound)...Double(steps.upperBound)
    static let standard = 24.0
    static func valid(_ value: Double) -> Double {
        value.isFinite ? min(limits.upperBound,max(0,value.rounded())) : standard
    }
    let top: CGFloat
    let bottom: CGFloat
    let size: CGSize

    init(screen: CGSize, immersive: Bool, pdf: Bool, settings: ReaderSettings) {
        let header: CGFloat = immersive ? 0 : max(27,ceil(screen.height*0.115))
        let footer: CGFloat = immersive ? 0 : max(12,ceil(screen.height*0.065))
        top = max(header, pdf ? CGFloat(settings.pdfTop) : 0)
        bottom = max(footer, pdf ? CGFloat(settings.pdfBottom) : 0)
        // An additional four points protect the outer ends of lines on curved glass.
        let side: CGFloat = pdf && (top > 0 || bottom > 0) ? 4 : (immersive ? 0 : 4)
        size = CGSize(width:max(1,screen.width-2*side),height:max(1,screen.height-top-bottom))
    }
}

struct ReadingWallpaper: Codable, Equatable {
    static let byteLimit = 40 * 1024
    let id: UUID
    let jpeg: Data
    let transparency: Double
    var opacity: Double { 1 - min(1,max(0,transparency)) }
}

struct ReaderSettings: Codable, Equatable {
    var wallpaper: ReadingWallpaper?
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

    // Optional storage keeps settings written before 0.3.2 decodable.
    private var topInset: Double?
    private var bottomInset: Double?
    var pdfTop: Double {
        get { PDFWindow.valid(topInset ?? PDFWindow.standard) }
        set { topInset = PDFWindow.valid(newValue) }
    }
    var pdfBottom: Double {
        get { PDFWindow.valid(bottomInset ?? PDFWindow.standard) }
        set { bottomInset = PDFWindow.valid(newValue) }
    }
    private var travelEdited: Double?
    private var topEdited: Double?
    private var bottomEdited: Double?

    // The phone owns typography. Each shared control can be edited offline
    // on either device without overwriting changes to the other two.
    mutating func markEdits(from old: Self, at time: Double = Date().timeIntervalSince1970) {
        travelEdited = crownTravel != old.crownTravel ? time : old.travelEdited
        topEdited = pdfTop != old.pdfTop ? time : old.topEdited
        bottomEdited = pdfBottom != old.pdfBottom ? time : old.bottomEdited
    }

    mutating func mergeNewerControls(from other: Self) {
        if (other.travelEdited ?? 0) > (travelEdited ?? 0) {
            travel = other.travel
            travelEdited = other.travelEdited
        }
        if (other.topEdited ?? 0) > (topEdited ?? 0) {
            topInset = other.topInset
            topEdited = other.topEdited
        }
        if (other.bottomEdited ?? 0) > (bottomEdited ?? 0) {
            bottomInset = other.bottomInset
            bottomEdited = other.bottomEdited
        }
    }

    var layoutStyle: Self {
        var copy = self
        copy.wallpaper = nil
        copy.travel = nil
        copy.travelEdited = nil
        copy.topInset = nil
        copy.bottomInset = nil
        copy.topEdited = nil
        copy.bottomEdited = nil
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
