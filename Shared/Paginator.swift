import Foundation
import CoreText
import CoreGraphics

struct TextPager {
    let text: NSString
    let ranges: [NSRange]
    private let framesetter: CTFramesetter
    private let path: CGPath
    private let fullScreen: Bool
    private let canvasWidth: CGFloat
    let size: CGSize
    let settings: ReaderSettings

    init(_ string: String, size: CGSize, settings: ReaderSettings, rounded: Bool = false) {
        self.fullScreen = rounded
        self.canvasWidth = max(20,size.width)
        self.text = string as NSString
        self.size = CGSize(width: max(20,size.width-2*settings.margin),height: rounded ? max(24,size.height) : max(24,size.height-2*settings.margin))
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
        let attr = NSAttributedString(string:string,attributes:attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        self.framesetter = framesetter
        let bounds = CGRect(origin:.zero,size:self.size)
        let radius = min(bounds.width/4, max(0, size.width * 0.205 - settings.margin))
        let path: CGPath
        if rounded {
            // Reserve space horizontally for the first/last lines, never a top or bottom bar.
            let w = bounds.width, h = bounds.height
            let cap = min(h * 0.18, fontSize * 0.86)
            let foot = min(h * 0.23,cap + fontSize + CGFloat(settings.lineSpacing))
            let contour = CGMutablePath()
            contour.addLines(between:[
                CGPoint(x:radius,y:0),CGPoint(x:w-radius,y:0),
                CGPoint(x:w-radius,y:foot),CGPoint(x:w,y:foot+cap*0.45),
                CGPoint(x:w,y:h-1.5*cap),CGPoint(x:w-radius,y:h-cap),
                CGPoint(x:w-radius,y:h),CGPoint(x:radius,y:h),
                CGPoint(x:radius,y:h-cap),CGPoint(x:0,y:h-1.5*cap),
                CGPoint(x:0,y:foot+cap*0.45),CGPoint(x:radius,y:foot)
            ])
            contour.closeSubpath()
            path = contour
        } else {
            path = CGPath(rect:bounds,transform:nil)
        }
        self.path = path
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
        var lo = 0, hi = ranges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ranges[mid].location <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    func pageText(_ index: Int) -> String {
        text.substring(with: ranges[min(max(index,0),ranges.count-1)])
    }

    func render(_ index: Int, scale: CGFloat = 2) -> CGImage? {
        let range = ranges[min(max(index,0),ranges.count-1)]
        // Only render ink. The watch draws one continuous background under the
        // entire viewport, including the margins and the curved corners.
        let w = max(1,Int(ceil(canvasWidth*scale))), h = max(1,Int(ceil(size.height*scale)))
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:space,bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x:0,y:0,width:w,height:h))
        ctx.translateBy(x:((CGFloat(w)-size.width*scale)/2).rounded(),y:0)
        ctx.scaleBy(x:scale,y:scale)
        ctx.textMatrix = .identity
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location:range.location,length:range.length),path,nil)
        if fullScreen { drawFullHeight(frame, in:ctx, scale:scale) }
        else { CTFrameDraw(frame,ctx) }
        return ctx.makeImage()
    }

    private func drawFullHeight(_ frame: CTFrame, in ctx: CGContext, scale: CGFloat) {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard !lines.isEmpty else { return }
        var origins = [CGPoint](repeating:.zero,count:lines.count)
        CTFrameGetLineOrigins(frame,CFRange(location:0,length:0),&origins)
        let ink = lines.indices.map { i in
            CTLineGetBoundsWithOptions(lines[i],.useGlyphPathBounds)
                .offsetBy(dx:origins[i].x,dy:origins[i].y)
        }
        let visible = lines.indices.filter { !ink[$0].isEmpty && ink[$0].height.isFinite }
        guard let first = visible.first, let last = visible.last else {
            CTFrameDraw(frame,ctx)
            return
        }
        let top = ink[first].maxY, bottom = ink[last].minY
        // Protect edge strokes from raster rounding without reserving a row.
        let pixel = 1 / scale
        let moveTop = size.height - pixel - top
        let moveBottom = pixel - bottom
        // Preserve a sparse final paragraph rather than stretching two lines across the display.
        let fill = last > first && top-bottom >= size.height*0.68
        for i in lines.indices {
            let fraction = fill ? min(1,max(0,CGFloat(i-first)/CGFloat(last-first))) : 0
            let shift = moveTop + (moveBottom-moveTop)*fraction
            let baseline = ((origins[i].y + shift)*scale).rounded()/scale
            // CTLineDraw may mutate the text matrix. All lines start with the
            // same transform. Only the baseline and horizontal origin change.
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x:(origins[i].x*scale).rounded()/scale,y:baseline)
            CTLineDraw(lines[i],ctx)
            ctx.restoreGState()
        }
    }
}
