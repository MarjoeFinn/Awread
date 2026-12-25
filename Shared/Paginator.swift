import Foundation
import CoreText
import CoreGraphics

struct TextPager {
    let text: NSString
    let ranges: [NSRange]
    let attributed: NSAttributedString
    let size: CGSize
    let settings: ReaderSettings

    init(_ string: String, size: CGSize, settings: ReaderSettings) {
        self.text = string as NSString
        self.size = CGSize(width: max(20,size.width-2*settings.margin),height: max(24,size.height-2*settings.margin))
        self.settings = settings
        let fontSize = CGFloat(settings.fontSize)
        let regular = settings.font.postScriptName.map { CTFontCreateWithName($0 as CFString,fontSize,nil) }
            ?? CTFontCreateUIFontForLanguage(.system,fontSize,nil)
            ?? CTFontCreateWithName("Helvetica" as CFString,fontSize,nil)
        let font = settings.bold ? (CTFontCreateCopyWithSymbolicTraits(regular, fontSize, nil, .boldTrait, .boldTrait) ?? regular) : regular
        let fg = settings.theme.foreground
        var alignment: CTTextAlignment = settings.alignment == .justified ? .justified : .left
        var line: CGFloat = settings.lineSpacing, para: CGFloat = settings.paragraphSpacing
        let style = withUnsafePointer(to: &alignment) { a in
            withUnsafePointer(to: &line) { l in
                withUnsafePointer(to: &para) { p in
                    let specs = [CTParagraphStyleSetting(spec: .alignment,valueSize: MemoryLayout<CTTextAlignment>.size,value: a),
                                 CTParagraphStyleSetting(spec: .lineSpacingAdjustment,valueSize: MemoryLayout<CGFloat>.size,value: l),
                                 CTParagraphStyleSetting(spec: .paragraphSpacing,valueSize: MemoryLayout<CGFloat>.size,value: p)]
                    return CTParagraphStyleCreate(specs, specs.count)
                }
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String):font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(red:fg.0,green:fg.1,blue:fg.2,alpha:1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String):style,
            NSAttributedString.Key(kCTKernAttributeName as String):settings.characterSpacing
        ]
        let attr = NSAttributedString(string:string,attributes:attributes); self.attributed = attr
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let path = CGPath(rect: CGRect(origin:.zero,size:self.size), transform:nil)
        let ns = string as NSString
        var start = 0, pages: [NSRange] = []
        while start < ns.length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location:start,length:0),path,nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            var end = min(ns.length,start+max(0,visible.length))
            if end < ns.length && end > start {
                let composed = ns.rangeOfComposedCharacterSequence(at:end)
                if composed.location < end { end = composed.location }
            }
            if end <= start { end = NSMaxRange(ns.rangeOfComposedCharacterSequence(at:start)) }
            pages.append(NSRange(location:start,length:end-start)); start = end
        }
        self.ranges = pages.isEmpty ? [NSRange(location:0,length:0)] : pages
    }

    func pageIndex(offset: Int) -> Int {
        ranges.lastIndex(where: { $0.location <= offset }) ?? 0
    }

    func pageText(_ index: Int) -> String {
        text.substring(with: ranges[min(max(index,0),ranges.count-1)])
    }

    func render(_ index: Int, scale: CGFloat = 2) -> CGImage? {
        let range = ranges[min(max(index,0),ranges.count-1)]
        let bg = settings.theme.background
        let w = max(1,Int(ceil(size.width*scale))), h = max(1,Int(ceil(size.height*scale)))
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x:scale,y:scale)
        ctx.setFillColor(CGColor(red:bg.0,green:bg.1,blue:bg.2,alpha:1)); ctx.fill(CGRect(origin:.zero,size:size))
        ctx.textMatrix = .identity
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location:range.location,length:range.length),CGPath(rect:CGRect(origin:.zero,size:size),transform:nil),nil)
        CTFrameDraw(frame,ctx)
        return ctx.makeImage()
    }
}
