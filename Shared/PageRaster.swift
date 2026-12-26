import Foundation
import CoreGraphics
import ImageIO

/// Device-independent crop analysis. Input and output are in top-left image pixels.
struct PaperLayout {
    let content: CGRect
    let strips: [CGRect]

    init(width: Int, height: Int, gray: [UInt8], aspect: CGFloat, fullHeight: Bool = false) {
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        guard width > 0, height > 0, gray.count == width * height, aspect.isFinite, aspect > 0 else {
            content = full
            strips = [full]
            return
        }
        var rows = [Int](repeating: 0, count: height)
        var columns = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where gray[y*width+x] < 233 {
                rows[y] += 1
                columns[x] += 1
            }
        }
        guard let left = columns.firstIndex(where: { $0 >= 2 }),
              let right = columns.lastIndex(where: { $0 >= 2 }),
              let top = rows.firstIndex(where: { $0 >= 2 }),
              let bottom = rows.lastIndex(where: { $0 >= 2 }),
              right - left > width/6, bottom - top > 4 else {
            content = full
            strips = [full]
            return
        }
        let pad = max(3, width / 90)
        let x = max(0, left - pad), y = fullHeight ? top : max(0, top - pad)
        let w = min(width, right + pad + 1) - x, end = fullHeight ? bottom+1 : min(height, bottom + pad + 1)
        content = CGRect(x: x, y: y, width: w, height: end - y)
        let span = max(20, Int(CGFloat(w) * aspect))
        if fullHeight && end-y > span {
            // Use a full viewport for the last strip too. Overlap keeps text at each cut readable.
            let distance = end-y-span
            let stride = max(1,span-max(4,span/14))
            let intervals = (distance+stride-1)/stride
            strips = (0...intervals).map { index in
                CGRect(x:x,y:y+distance*index/intervals,width:w,height:span)
            }
            return
        }
        var slices = [CGRect]()
        var start = y
        while start < end {
            var stop = min(end, start + span)
            var overlap = 0
            if stop < end {
                // Prefer a gap between lines. Otherwise overlap scans and photographs.
                let limit = start + span * 2 / 3
                let threshold = max(1, w / 250)
                if let gap = stride(from: stop-2, through: limit, by: -1).first(where: {
                    rows[$0-1] <= threshold && rows[$0] <= threshold && rows[$0+1] <= threshold
                }) {
                    stop = gap+1
                    overlap = 2
                } else { overlap = max(3, span/10) }
            }
            slices.append(CGRect(x: x, y: start, width: w, height: stop-start))
            if stop == end { break }
            start = stop - overlap
        }
        strips = slices
    }
}

struct Paper {
    let full: CGImage
    let slices: [CGRect]

    init(_ image: CGImage, viewport: CGSize, original: Bool, fullHeight: Bool = false, continuous: Bool = false) {
        full = image
        let w = image.width, h = image.height
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        guard !original, viewport.width > 0, viewport.height > 0,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = context.data else { slices = [rect]; return }
        context.draw(image, in: rect)
        let gray = withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: w*h))
        }
        let layout = PaperLayout(width:w,height:h,gray:gray,aspect:viewport.height/viewport.width,fullHeight:fullHeight)
        if continuous {
            let rect = layout.content
            let step = max(1,Int(rect.width*viewport.height/viewport.width))
            slices = stride(from:Int(rect.minY),to:Int(rect.maxY),by:step).map { top in
                CGRect(x:rect.minX,y:CGFloat(top),width:rect.width,height:min(CGFloat(step),rect.maxY-CGFloat(top)))
            }
        } else { slices = layout.strips }
    }
}

enum PageRaster {
    static func pdf(_ page: CGPDFPage, maxPixels: Int) -> CGImage? {
        var box = page.getBoxRect(.cropBox)
        if abs(page.rotationAngle) % 180 == 90 { box.size = CGSize(width:box.height,height:box.width) }
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(maxPixels) / max(box.width,box.height)
        guard scale.isFinite else { return nil }
        let w = max(1,Int(ceil(box.width*scale))), h = max(1,Int(ceil(box.height*scale)))
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x:0,y:0,width:w,height:h)
        ctx.setFillColor(CGColor(gray:1,alpha:1))
        ctx.fill(rect)
        ctx.concatenate(page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:1080] as CFDictionary)
    }
}
