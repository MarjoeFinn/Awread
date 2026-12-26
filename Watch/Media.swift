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
