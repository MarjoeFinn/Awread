import Foundation
import CoreText
import CoreGraphics

/// Format a display copy only. Bookmarks stay in the original UTF-16 coordinate
/// space even when whitespace is removed or a conversion changes text length.
struct DisplayProse {
    let string: String
    private let spans: [(display: Int, source: Int, sourceLength: Int, length: Int)]

    init(_ input: String, style: ReaderSettings) {
        let original = input as NSString
        var output = ""
        var map: [(Int,Int,Int,Int)] = []
        var position = 0, cursor = 0
        var previous: String?
        var blank = false
        var separator = NSRange(location:0,length:0)
        let spaces = CharacterSet.whitespaces.union(CharacterSet(charactersIn:"\u{FEFF}\u{200B}"))
        func append(_ text: String, from range: NSRange) {
            let length = text.utf16.count
            guard length > 0 else { return }
            map.append((position,range.location,range.length,length))
            position += length
            output += text
        }
        while cursor < original.length {
            var start = cursor, end = cursor, stop = cursor
            original.getLineStart(&start,end:&end,contentsEnd:&stop,for:NSRange(location:cursor,length:0))
            guard end > cursor else { break }
            cursor = end
            let body = NSRange(location:start,length:stop-start)
            let content = original.rangeOfCharacter(from:spaces.inverted,options:[],range:body)
            if content.location == NSNotFound && style.paragraphFlow != .source {
                blank = true
                continue
            }
            let first = content.location == NSNotFound ? stop : content.location
            let from = style.firstLine == .source ? start : first
            let range = NSRange(location:from,length:stop-from)
            let line = original.substring(with:range)
            let join = style.paragraphFlow == .reflow && !blank && first == start
                && Self.han(previous?.unicodeScalars.last) && Self.han(line.unicodeScalars.first)
            if separator.length > 0 && !join {
                append(original.substring(with:separator),from:separator)
            }
            append(style.hanScript.convert(line),from:range)
            previous = line
            separator = NSRange(location:stop,length:end-stop)
            blank = false
        }
        if separator.length > 0 { append(original.substring(with:separator),from:separator) }
        string = output
        spans = map
    }

    private static func han(_ scalar: Unicode.Scalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        return (0x3400...0x9fff).contains(value) || (0x20000...0x323af).contains(value)
    }

    func sourceOffset(_ display: Int) -> Int {
        guard display > 0, !spans.isEmpty else { return 0 }
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo+hi)/2
            if spans[mid].display <= display { lo = mid+1 } else { hi = mid }
        }
        let span = spans[max(0,lo-1)]
        return span.source + min(span.length,display-span.display) * span.sourceLength / span.length
    }
}

struct TextPager {
    let text: NSString
    let ranges: [NSRange]
    let sourceStarts: [Int]
    private let framesetter: CTFramesetter
    private let path: CGPath
    private let fullScreen: Bool
    private let continuous: Bool
    private let canvasWidth: CGFloat
    let size: CGSize
    let settings: ReaderSettings

    init(_ source: String, size: CGSize, settings: ReaderSettings, rounded: Bool = false, continuous: Bool = false) {
        self.continuous = continuous
        let prose = DisplayProse(source,style:settings)
        let string = prose.string
        self.fullScreen = rounded && !continuous
        self.canvasWidth = max(20,size.width)
        self.text = string as NSString
        self.size = CGSize(width: max(20,size.width-2*settings.margin),height: (continuous || rounded) ? max(24,size.height) : max(24,size.height-2*settings.margin))
        self.settings = settings
        let fontSize = CGFloat(settings.fontSize)
        let regular = settings.font.postScriptName.map { CTFontCreateWithName($0 as CFString,fontSize,nil) }
            ?? CTFontCreateUIFontForLanguage(.system,fontSize,nil)
            ?? CTFontCreateWithName("Helvetica" as CFString,fontSize,nil)
        let font = settings.bold ? (CTFontCreateCopyWithSymbolicTraits(regular, fontSize, nil, .boldTrait, .boldTrait) ?? regular) : regular
        let fg = settings.theme.foreground
        var alignment: CTTextAlignment = settings.alignment == .justified ? .justified : .left
        var line: CGFloat = settings.lineSpacing, para: CGFloat = settings.paragraphSpacing
        let cornerWidth = rounded && !continuous ? size.width * 0.41 : 0
        let usable = size.width - max(cornerWidth,settings.margin*2)
        var indent = min(settings.firstLine.count * fontSize,max(0,usable - 2*fontSize))
        let style = withUnsafePointer(to: &indent) { ind in
            withUnsafePointer(to: &alignment) { a in
                withUnsafePointer(to: &line) { l in
                    withUnsafePointer(to: &para) { p in
                        let specs = [CTParagraphStyleSetting(spec:.firstLineHeadIndent,valueSize:MemoryLayout<CGFloat>.size,value:ind),
                                     CTParagraphStyleSetting(spec: .alignment,valueSize: MemoryLayout<CTTextAlignment>.size,value: a),
                                     CTParagraphStyleSetting(spec: .lineSpacingAdjustment,valueSize: MemoryLayout<CGFloat>.size,value: l),
                                     CTParagraphStyleSetting(spec: .paragraphSpacing,valueSize: MemoryLayout<CGFloat>.size,value: p)]
                        return CTParagraphStyleCreate(specs, specs.count)
                    }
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
        if rounded && !continuous {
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
        if pages.isEmpty { pages.append(NSRange(location:0,length:0)) }
        self.ranges = pages
        self.sourceStarts = pages.map { prose.sourceOffset($0.location) }
    }

    func pageIndex(offset: Int) -> Int {
        var lo = 0, hi = ranges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sourceStarts[mid] <= offset { lo = mid + 1 } else { hi = mid }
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
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location:range.location,length:range.length),path,nil)
        var height = size.height
        if continuous, let lines = CTFrameGetLines(frame) as? [CTLine], let last = lines.last {
            // Stop at the natural baseline, not the bottom of a watch screen.
            var origin = CGPoint.zero
            CTFrameGetLineOrigins(frame,CFRange(location:lines.count-1,length:1),&origin)
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(last,nil,&descent,nil)
            let end = NSMaxRange(range)
            let paragraph = end == text.length || (end > 0 && text.character(at:end-1) == 10)
            height = max(1,size.height-origin.y + descent + settings.lineSpacing +
                         (paragraph ? settings.paragraphSpacing : 0))
        }
        let w = max(1,Int(ceil(canvasWidth*scale))), h = max(1,Int(ceil(height*scale)))
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:space,bitmapInfo:CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x:0,y:0,width:w,height:h))
        ctx.translateBy(x:((CGFloat(w)-size.width*scale)/2).rounded(),y:0)
        ctx.scaleBy(x:scale,y:scale)
        ctx.textMatrix = .identity
        if continuous { ctx.translateBy(x:0,y:CGFloat(h)/scale-size.height) }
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
            // The contour may have narrowed the penultimate line before the
            // vertical fill pass. Align it with the body if it clears the corner.
            var x = origins[i].x
            if i != first && i != last && settings.firstLine == .flush && settings.alignment == .left {
                let inset = min(baseline + ink[i].minY-origins[i].y,
                                size.height-(baseline + ink[i].maxY-origins[i].y))
                let radius = canvasWidth * 0.205
                let depth = max(0,radius-max(0,inset))
                let safe = max(0,radius-sqrt(max(0,radius*radius-depth*depth))-settings.margin)
                x = min(x,safe)
            }
            ctx.textPosition = CGPoint(x:(x*scale).rounded()/scale,y:baseline)
            CTLineDraw(lines[i],ctx)
            ctx.restoreGState()
        }
    }
}
