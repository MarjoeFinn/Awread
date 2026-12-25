import SwiftUI
import CoreGraphics
import ImageIO

enum Media {
    static func decode(_ data: Data, maxPixels: Int = 2200) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:maxPixels] as CFDictionary)
    }
    static func pdf(_ data: Data, pageIndex: Int, maxPixels: Int = 2200) -> CGImage? {
        guard let provider = CGDataProvider(data:data as CFData), let doc = CGPDFDocument(provider),
              let page = doc.page(at:pageIndex+1) else { return nil }
        var box = page.getBoxRect(.cropBox)
        if abs(page.rotationAngle) % 180 == 90 { box.size = CGSize(width:box.height,height:box.width) }
        guard box.width.isFinite && box.height.isFinite && box.width > 0 && box.height > 0 else { return nil }
        let scale = min(CGFloat(maxPixels)/max(box.width,box.height), 4)
        let target = CGSize(width:max(1,ceil(box.width*scale)),height:max(1,ceil(box.height*scale)))
        guard let ctx = CGContext(data:nil,width:Int(target.width),height:Int(target.height),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(origin:.zero,size:target)
        ctx.setFillColor(CGColor(gray:1,alpha:1)); ctx.fill(rect)
        ctx.concatenate(page.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}

struct MediaPayload: Identifiable {
    let id = UUID()
    let image: CGImage
    var label: String
}

struct ImageZoomView: View {
    let payload: MediaPayload
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Button { dismiss() } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("关闭")
                Spacer()
                Text(String(format:"%.1f×",zoom)).font(.caption2).monospacedDigit()
                Spacer()
                Button { zoom = 1; pan = .zero } label: { Image(systemName:"arrow.counterclockwise") }.buttonStyle(.plain).accessibilityLabel("重置缩放")
            }.padding(.horizontal,4)
            GeometryReader { proxy in
                let fit = min(proxy.size.width/CGFloat(payload.image.width),proxy.size.height/CGFloat(payload.image.height))
                let fitSize = CGSize(width:CGFloat(payload.image.width)*fit,height:CGFloat(payload.image.height)*fit)
                let shift = clamped(CGSize(width:pan.width+drag.width,height:pan.height+drag.height), fit:fitSize, viewport:proxy.size)
                Image(decorative:payload.image,scale:1,orientation:.up).resizable().aspectRatio(contentMode:.fit)
                    .frame(width:fitSize.width,height:fitSize.height).scaleEffect(zoom)
                    .offset(shift).frame(width:proxy.size.width,height:proxy.size.height).clipped()
                    .contentShape(Rectangle())
                    .gesture(DragGesture().updating($drag) { value,state,_ in state = value.translation }
                        .onEnded { value in pan = clamped(CGSize(width:pan.width+value.translation.width,height:pan.height+value.translation.height),fit:fitSize,viewport:proxy.size) })
                    .accessibilityLabel(payload.label)
            }
            HStack {
                Button { zoom = max(1,zoom-0.5); if zoom == 1 { pan = .zero } } label: { Image(systemName:"minus.magnifyingglass") }.buttonStyle(.plain)
                Spacer()
                Text("表冠缩放 · 拖动查看").font(.system(size:9)).foregroundStyle(.secondary)
                Spacer()
                Button { zoom = min(6,zoom+0.5) } label: { Image(systemName:"plus.magnifyingglass") }.buttonStyle(.plain)
            }.padding(.horizontal,4)
        }
        .background(Color.black)
        .focusable(true).focused($focused)
        .digitalCrownRotation($zoom,from:1,through:6,by:0.1,sensitivity:.low,isContinuous:false,isHapticFeedbackEnabled:false)
        .onAppear { focused = true }
        .onChange(of:zoom) { _,z in if z <= 1.01 { pan = .zero } }
    }
    private func clamped(_ offset: CGSize,fit: CGSize,viewport: CGSize) -> CGSize {
        let x = max(0,(fit.width*zoom-viewport.width)/2), y = max(0,(fit.height*zoom-viewport.height)/2)
        return CGSize(width:min(x,max(-x,offset.width)),height:min(y,max(-y,offset.height)))
    }
}
