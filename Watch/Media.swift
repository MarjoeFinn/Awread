import SwiftUI
import CoreGraphics

struct ImageZoomView: View {
    let image: CGImage
    let label: String
    @Environment(\.dismiss) private var dismiss
    @State private var zoom = 1.0
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let fit = min(viewport.width/CGFloat(image.width), viewport.height/CGFloat(image.height))
            let base = CGSize(width:CGFloat(image.width)*fit,height:CGFloat(image.height)*fit)
            let offset = clamped(CGSize(width:pan.width+drag.width,height:pan.height+drag.height),
                                 base:base,viewport:viewport)
            ZStack(alignment:.topLeading) {
                Image(decorative:image,scale:1,orientation:.up).resizable()
                    .frame(width:base.width,height:base.height)
                    .scaleEffect(zoom).offset(offset)
                    .frame(width:viewport.width,height:viewport.height).clipped()
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:5)
                        .updating($drag) { v,state,_ in state = v.translation }
                        .onEnded { v in
                            pan = clamped(CGSize(width:pan.width+v.translation.width,
                                                 height:pan.height+v.translation.height),base:base,viewport:viewport)
                        })
                    .onTapGesture { zoom = zoom < 1.05 ? 2 : 1; pan = .zero }
                    .accessibilityLabel(Text(label))
                Button { focused = false; dismiss() } label: {
                    Image(systemName:"xmark").font(.caption).frame(width:30,height:30)
                        .background(.black.opacity(0.65),in:Circle()).foregroundStyle(.white)
                }.buttonStyle(.plain).padding(.leading,14).padding(.top,5).accessibilityLabel("关闭放大")
            }
            .onChange(of:zoom) { _,z in
                pan = z <= 1.01 ? .zero : clamped(pan,base:base,viewport:viewport)
            }
        }
        .background(Color.black).ignoresSafeArea(.container)
        .focusable(true).focused($focused)
        .digitalCrownRotation($zoom,from:1,through:6,by:0.1,sensitivity:.low,isContinuous:false,isHapticFeedbackEnabled:false)
        .readerInputWithoutIndicators()
        .onAppear { focused = true }
        .onDisappear { focused = false }
    }

    private func clamped(_ offset: CGSize,base: CGSize,viewport: CGSize) -> CGSize {
        let x = max(0,(base.width*zoom-viewport.width)/2)
        let y = max(0,(base.height*zoom-viewport.height)/2)
        return CGSize(width:min(x,max(-x,offset.width)),height:min(y,max(-y,offset.height)))
    }
}

/// Only two cached page images are drawn. The reader's wallpaper stays fixed.
struct PageMotion: View, Animatable {
    let current: ReaderPage
    let other: ReaderPage
    let mode: TouchMode
    let direction: Int
    let fromBottom: Bool
    let scale: CGFloat
    let paper: Color
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context,size in
            let t = min(1,max(0,progress))
            let w = size.width, h = size.height
            let sign: CGFloat = direction > 0 ? 1 : -1
            switch mode {
            case .slide, .scroll:
                let dx: CGFloat = mode == .slide ? sign*w : 0
                let dy: CGFloat = mode == .scroll ? sign*h*current.scrollStride(direction) : 0
                draw(current,context,size,x:-t*dx,y:-t*dy)
                draw(other,context,size,x:(1-t)*dx,y:(1-t)*dy)
            case .cover, .curl:
                let front = direction > 0 ? current : other
                let back = direction > 0 ? other : current
                let p = direction > 0 ? t : 1-t
                if mode == .cover {
                    let edge = w*(1-p)
                    draw(front,context,size,x:edge-w,y:0)
                    var lower = context
                    lower.clip(to:Path(CGRect(x:edge,y:0,width:w-edge,height:h)))
                    draw(back,lower,size)
                    shade(lower,x:edge,width:10,height:h,strength:0.3)
                } else {
                    curl(front:front,back:back,in:context,size:size,p:p)
                }
            case .instant: draw(current,context,size)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ page: ReaderPage, _ context: GraphicsContext, _ size: CGSize,
                      x: CGFloat = 0, y: CGFloat = 0) {
        guard let image = page.image else { return }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let ratio = page.original == nil ? 1/scale : min(size.width/w,size.height/h)
        let rect = CGRect(x:x+(size.width-w*ratio)/2,y:y+(size.height-h*ratio)/2,width:w*ratio,height:h*ratio)
        context.draw(Image(decorative:image,scale:1,orientation:.up),in:rect)
    }

    private func shade(_ c: GraphicsContext, x: CGFloat, width: CGFloat, height: CGFloat, strength: Double) {
        let rect = CGRect(x:x,y:0,width:width,height:height)
        c.fill(Path(rect),with:.linearGradient(Gradient(colors:[.black.opacity(strength),.clear]),
              startPoint:CGPoint(x:x,y:0),endPoint:CGPoint(x:x+width,y:0)))
    }

    private func curl(front: ReaderPage, back: ReaderPage, in c: GraphicsContext, size: CGSize, p: CGFloat) {
        let w = size.width, h = size.height
        let fold = PageFold(width:w,progress:p,fromBottom:fromBottom)
        let a = fold.middle - fold.tilt, b = fold.middle + fold.tilt
        let band = fold.band
        func strip(_ leftTop: CGFloat, _ leftBottom: CGFloat, _ rightTop: CGFloat, _ rightBottom: CGFloat) -> Path {
            Path { path in
                path.move(to:CGPoint(x:leftTop,y:0))
                path.addLine(to:CGPoint(x:rightTop,y:0))
                path.addLine(to:CGPoint(x:rightBottom,y:h))
                path.addLine(to:CGPoint(x:leftBottom,y:h))
                path.closeSubpath()
            }
        }
        var underneath = c
        underneath.clip(to:strip(a,b,w,w))
        draw(back,underneath,size)
        var upper = c
        upper.clip(to:strip(0,0,a,b))
        draw(front,upper,size)
        guard band > 0.1 else { return }
        let sheet = strip(a-band,b-band,a,b)
        var reverse = c
        reverse.clip(to:sheet)
        reverse.fill(sheet,with:.color(paper))
        let shear = (b-a)/max(1,h)
        // Reflect a strip of the outgoing page across the moving crease.
        reverse.concatenate(CGAffineTransform(a:-1,b:0,c:2*shear,d:1,tx:2*a,ty:0))
        reverse.opacity = 0.19
        draw(front,reverse,size)
        var light = c
        light.concatenate(CGAffineTransform(a:1,b:0,c:shear,d:1,tx:a,ty:0))
        let roll = Path(CGRect(x:-band,y:0,width:band,height:h))
        light.fill(roll,with:.linearGradient(Gradient(colors:[.black.opacity(0.30),.white.opacity(0.33),
            .white.opacity(0.12),.black.opacity(0.19)]),startPoint:CGPoint(x:-band,y:0),endPoint:.zero))
        shade(light,x:0,width:min(14,band),height:h,strength:0.38)
    }
}
