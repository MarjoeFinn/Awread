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

enum PinchMode: String, Codable, CaseIterable, Identifiable {
    case off = "关闭", twice = "互点两下", once = "互点一下（辅助触控）"
    var id: Self { self }
}

enum FirstLine: String, Codable, CaseIterable, Identifiable {
    case flush = "不缩进", one = "缩进一字", two = "缩进两字", source = "保留原文"
    var id: Self { self }
    var count: CGFloat {
        switch self { case .one: return 1; case .two: return 2; default: return 0 }
    }
}

enum ParagraphFlow: String, Codable, CaseIterable, Identifiable {
    case source = "保留换行", compact = "去除空行", reflow = "合并中文断行"
    var id: Self { self }
}

enum HanScript: String, Codable, CaseIterable, Identifiable {
    case source = "原文", simplified = "简体", traditional = "繁體"
    var id: Self { self }

    func convert(_ text: String) -> String {
        guard self != .source else { return text }
        let name = self == .simplified ? "Traditional-Simplified" : "Simplified-Traditional"
        return text.applyingTransform(StringTransform(rawValue:name),reverse:false) ?? text
    }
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
    private var touch: TouchMode?
    private var touchEdited: Double?
    var touchMode: TouchMode {
        get { touch ?? .instant }
        set { touch = newValue }
    }
    private var gesture: PinchMode?
    private var indent: FirstLine?
    private var flow: ParagraphFlow?
    private var script: HanScript?
    private var gestureEdited: Double?
    private var indentEdited: Double?
    private var flowEdited: Double?
    private var scriptEdited: Double?
    var pinchMode: PinchMode {
        get { gesture ?? (doubleTap ? .twice : .off) }
        set { gesture = newValue; doubleTap = newValue == .twice }
    }
    var firstLine: FirstLine {
        get { indent ?? .flush }
        set { indent = newValue }
    }
    var paragraphFlow: ParagraphFlow {
        get { flow ?? .compact }
        set { flow = newValue }
    }
    var hanScript: HanScript {
        get { script ?? .source }
        set { script = newValue }
    }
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

    // Each shared control merges independently after offline changes.
    mutating func markEdits(from old: Self, at time: Double = Date().timeIntervalSince1970) {
        touchEdited = touchMode != old.touchMode ? time : old.touchEdited
        gestureEdited = pinchMode != old.pinchMode ? time : old.gestureEdited
        indentEdited = firstLine != old.firstLine ? time : old.indentEdited
        flowEdited = paragraphFlow != old.paragraphFlow ? time : old.flowEdited
        scriptEdited = hanScript != old.hanScript ? time : old.scriptEdited
        travelEdited = crownTravel != old.crownTravel ? time : old.travelEdited
        topEdited = pdfTop != old.pdfTop ? time : old.topEdited
        bottomEdited = pdfBottom != old.pdfBottom ? time : old.bottomEdited
    }

    mutating func mergeNewerControls(from other: Self) {
        if (other.touchEdited ?? 0) > (touchEdited ?? 0) {
            touch = other.touch
            touchEdited = other.touchEdited
        }
        if (other.scriptEdited ?? 0) > (scriptEdited ?? 0) {
            script = other.script
            scriptEdited = other.scriptEdited
        }
        if (other.flowEdited ?? 0) > (flowEdited ?? 0) {
            flow = other.flow
            flowEdited = other.flowEdited
        }
        if (other.indentEdited ?? 0) > (indentEdited ?? 0) {
            indent = other.indent
            indentEdited = other.indentEdited
        }
        if (other.gestureEdited ?? 0) > (gestureEdited ?? 0) {
            gesture = other.gesture
            gestureEdited = other.gestureEdited
            doubleTap = other.doubleTap
        }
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
        copy.touch = nil
        copy.touchEdited = nil
        copy.gesture = nil
        copy.gestureEdited = nil
        copy.indentEdited = nil
        copy.flowEdited = nil
        copy.scriptEdited = nil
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
