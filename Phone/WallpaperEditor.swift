import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import UIKit

/// Offsets are fractions of the excess image on each axis. Both the editor
/// and JPEG export use this mapping, irrespective of the preview's size.
struct WallpaperCrop: Codable, Equatable {
    var zoom: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0

    func rect(source: CGSize, canvas: CGSize) -> CGRect {
        let fit = max(canvas.width/source.width,canvas.height/source.height)
        let factor = fit * min(6,max(1,zoom))
        let w = source.width * factor, h = source.height * factor
        return CGRect(x:(canvas.width-w)*(1-min(1,max(-1,x)))/2,
                      y:(canvas.height-h)*(1-min(1,max(-1,y)))/2,width:w,height:h)
    }

    func adjusted(source: CGSize, canvas: CGSize, drag: CGSize, scale: CGFloat) -> Self {
        let old = rect(source:source,canvas:canvas)
        var next = self
        next.zoom = max(1,min(6,zoom*scale))
        let box = next.rect(source:source,canvas:canvas)
        let ratio = next.zoom/zoom
        func offset(_ value: CGFloat, _ excess: CGFloat) -> CGFloat {
            excess > 0.01 ? min(1,max(-1,value*2/excess)) : 0
        }
        next.x = offset((old.midX-canvas.width/2)*ratio + drag.width,box.width-canvas.width)
        next.y = offset((old.midY-canvas.height/2)*ratio + drag.height,box.height-canvas.height)
        return next
    }
}

enum WallpaperError: LocalizedError {
    case invalid, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalid: return "无法读取这张图片，请换一张照片。"
        case .tooLarge: return "图片太大，请选择小于 80 MB 的图片。"
        }
    }
}

struct WallpaperDraft: Codable {
    let id: UUID
    let source: Data
    let crop: WallpaperCrop

    private static var url: URL {
        URL.applicationSupportDirectory.appendingPathComponent("WallpaperDraft.plist")
    }
    static func load(for wallpaper: ReadingWallpaper) -> Self? {
        guard let data = try? Data(contentsOf:url),
              let value = try? PropertyListDecoder().decode(Self.self,from:data),
              value.id == wallpaper.id else { return nil }
        return value
    }
    func save() throws {
        let url = Self.url
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try PropertyListEncoder().encode(self).write(to:url,options:[.atomic,.completeFileProtection])
    }
    static func remove() { try? FileManager.default.removeItem(at:url) }

    // Downsample and honor EXIF rotation before cropping. Only the resulting
    // small, freshly rendered JPEG is included in the settings sent to watch.
    static func prepare(_ data: Data) throws -> Data {
        guard data.count <= 80*1024*1024 else { throw WallpaperError.tooLarge }
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceShouldCacheImmediately:true,
                kCGImageSourceThumbnailMaxPixelSize:2048] as CFDictionary),
              let result = UIImage(cgImage:cg).jpegData(compressionQuality:0.94)
        else { throw WallpaperError.invalid }
        return result
    }

    func export(transparency: Double) throws -> ReadingWallpaper {
        guard let image = UIImage(data:source) else { throw WallpaperError.invalid }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        for width in [420,336,252,168] {
            let size = CGSize(width:CGFloat(width),height:(CGFloat(width)*223/187).rounded())
            let photo = UIGraphicsImageRenderer(size:size,format:format).image { _ in
                image.draw(in:crop.rect(source:image.size,canvas:size))
            }
            for quality in [0.91,0.78,0.62,0.45,0.3] {
                if let data = photo.jpegData(compressionQuality:CGFloat(quality)),
                   data.count <= ReadingWallpaper.byteLimit {
                    return ReadingWallpaper(id:id,jpeg:data,transparency:min(1,max(0,transparency)))
                }
            }
        }
        throw WallpaperError.invalid
    }
}

struct WallpaperEditor: View {
    @ObservedObject var link: WatchLink
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var filePicker = false
    @State private var source: Data?
    @State private var image: UIImage?
    @State private var crop = WallpaperCrop()
    @State private var transparency = 0.65
    @State private var showText = true
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmRemove = false
    @State private var restored = false
    @GestureState private var gestureCrop: WallpaperCrop? = nil

    private var paper: Color {
        let c = link.settings.theme.background
        return Color(.sRGB,red:c.0,green:c.1,blue:c.2)
    }
    private var ink: Color {
        let c = link.settings.theme.foreground
        return Color(.sRGB,red:c.0,green:c.1,blue:c.2)
    }

    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                preview
                    .aspectRatio(187.0/223.0,contentMode:.fit)
                    .frame(maxWidth:265)
                    .clipShape(RoundedRectangle(cornerRadius:51,style:.continuous))
                    .overlay { if busy { ProgressView().padding().background(.regularMaterial,in:Circle()) } }
                HStack(spacing:12) {
                    PhotosPicker(selection:$selection,matching:.images) {
                        Label("相册",systemImage:"photo.on.rectangle").frame(maxWidth:.infinity)
                    }
                    Button { filePicker = true } label: {
                        Label("文件",systemImage:"folder").frame(maxWidth:.infinity)
                    }
                }.buttonStyle(.bordered).controlSize(.large)
                if image != nil {
                    Text("拖动取景，双指缩放。圆角框内为手表预览。")
                        .font(.footnote).foregroundStyle(.secondary)
                    VStack(spacing:12) {
                        HStack {
                            Text("裁剪缩放")
                            Spacer()
                            Button("重置裁剪") { crop = WallpaperCrop() }
                                .disabled(crop == WallpaperCrop())
                        }
                        Slider(value:$crop.zoom,in:1...6).accessibilityLabel("裁剪缩放")
                        HStack {
                            Text("图片透明度")
                            Spacer()
                            Text("\(Int((transparency*100).rounded()))%").monospacedDigit()
                        }
                        Slider(value:$transparency,in:0...1,step:0.01).accessibilityLabel("图片透明度")
                        Toggle("预览正文",isOn:$showText)
                    }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:18))
                    Button(action:save) {
                        Text("保存并同步到手表").frame(maxWidth:.infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                    Text("仅同步裁剪后的图片。PDF 以白色为底，放大原图时保留原色。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if link.settings.wallpaper != nil {
                    Button("移除背景图片",role:.destructive) { confirmRemove = true }
                }
            }.padding().disabled(busy)
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("阅读背景").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存",action:save).disabled(busy || image == nil)
            }
        }
        .onAppear(perform:restore)
        .onChange(of:selection) { _,item in
            guard let item else { return }
            load {
                guard let data = try await item.loadTransferable(type:Data.self) else { throw WallpaperError.invalid }
                return data
            }
        }
        .fileImporter(isPresented:$filePicker,allowedContentTypes:[.image]) { result in
            load {
                let url = try result.get()
                return try await Task.detached(priority:.userInitiated) {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    if let count = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, count > 80*1024*1024 {
                        throw WallpaperError.tooLarge
                    }
                    return try Data(contentsOf:url)
                }.value
            }
        }
        .alert("背景图片",isPresented:Binding(get:{problem != nil},set:{ if !$0 { problem = nil } })) {
            Button("好") { problem = nil }
        } message: { Text(problem ?? "") }
        .confirmationDialog("移除手表和手机的阅读背景？",isPresented:$confirmRemove,titleVisibility:.visible) {
            Button("移除背景图片",role:.destructive) {
                var settings = link.settings
                settings.wallpaper = nil
                link.updateSettings(settings)
                dismiss()
            }
        }
    }

    private var preview: some View {
        GeometryReader { proxy in
            let canvas = proxy.size
            ZStack {
                paper
                if let image {
                    let rect = (gestureCrop ?? crop).rect(source:image.size,canvas:canvas)
                    Image(uiImage:image).resizable().frame(width:rect.width,height:rect.height)
                        .position(x:rect.midX,y:rect.midY)
                        .opacity(1-transparency)
                    if showText {
                        Text("清晨，山间的雾慢慢散去。\n\n一束光落在书页上，窗外传来几声鸟鸣。")
                            .font(.system(size:min(32,link.settings.fontSize*canvas.width/187),
                                          weight:link.settings.bold ? .bold : .regular))
                            .lineSpacing(5).foregroundStyle(ink)
                            .padding(.horizontal,16).allowsHitTesting(false)
                    }
                    Color.clear.contentShape(Rectangle())
                        .gesture(cropGesture(image.size,canvas))
                } else {
                    VStack(spacing:12) {
                        Image(systemName:"photo.badge.plus").font(.largeTitle)
                        Text("选择一张背景图片").font(.callout)
                    }.foregroundStyle(ink)
                }
            }.frame(width:canvas.width,height:canvas.height).clipped()
        }
    }

    private func cropGesture(_ source: CGSize, _ canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance:2).simultaneously(with:MagnifyGesture())
            .updating($gestureCrop) { value,state,_ in
                state = crop.adjusted(source:source,canvas:canvas,drag:value.first?.translation ?? .zero,
                                      scale:value.second?.magnification ?? 1)
            }
            .onEnded { value in
                crop = crop.adjusted(source:source,canvas:canvas,drag:value.first?.translation ?? .zero,
                                     scale:value.second?.magnification ?? 1)
            }
    }

    private func restore() {
        guard !restored else { return }
        restored = true
        guard let current = link.settings.wallpaper else { return }
        let draft = WallpaperDraft.load(for:current)
        let bytes = draft?.source ?? current.jpeg
        source = bytes
        image = UIImage(data:bytes)
        crop = draft?.crop ?? WallpaperCrop()
        transparency = current.transparency
    }

    private func load(_ getData: @escaping () async throws -> Data) {
        busy = true
        Task { @MainActor in
            defer { busy = false; selection = nil }
            do {
                let data = try await getData()
                let bytes = try await Task.detached(priority:.userInitiated) { try WallpaperDraft.prepare(data) }.value
                source = bytes
                image = UIImage(data:bytes)
                crop = WallpaperCrop()
            } catch { problem = error.localizedDescription }
        }
    }

    private func save() {
        guard let source, !busy else { return }
        let draft = WallpaperDraft(id:UUID(),source:source,crop:crop)
        let level = transparency
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let output = try await Task.detached(priority:.userInitiated) {
                    let value = try draft.export(transparency:level)
                    try draft.save()
                    return value
                }.value
                var settings = link.settings
                settings.wallpaper = output
                link.updateSettings(settings)
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
