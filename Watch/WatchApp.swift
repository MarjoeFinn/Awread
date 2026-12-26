import SwiftUI

@main
struct WristReaderWatchApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var link = WatchLink()
    var body: some Scene {
        WindowGroup { WatchHome(library: library,link: link) }
    }
}

struct WatchHome: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    @AppStorage("reader.lastBook") private var lastBook = ""
    @State private var error: String?

    @State private var selected: BookSummary?

    var body: some View {
        Group {
            if let selected {
                BookReaderLoader(summary:selected,link:link,exit:{ self.selected = nil })
                    .id(selected.id)
            } else {
                shelf
            }
        }
        .onChange(of:link.receivedRevision) { _,_ in library.reload() }
    }

    private func open(_ book: BookSummary) {
        lastBook = book.id.uuidString
        selected = book
    }

    private var shelf: some View {
        NavigationStack {
            List {
                if let previous = library.books.first(where: { $0.id.uuidString == lastBook }) {
                    Section("继续阅读") {
                        Button { open(previous) } label: { Label(previous.title,systemImage:"bookmark.fill").lineLimit(2) }
                    }
                }
                Section("腕上书架") {
                    if library.books.isEmpty {
                        VStack(spacing:6) {
                            Image(systemName:"books.vertical").font(.title2)
                            Text("从 iPhone 导入书籍").font(.footnote)
                            Text(link.state).font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity).padding(.vertical,12)
                    }
                    ForEach(library.books) { book in
                        Button { open(book) } label: {
                            VStack(alignment:.leading,spacing:2) {
                                Text(book.title).lineLimit(2)
                                Text(book.format.rawValue.uppercased()).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button(role:.destructive) { library.remove(book) } label: { Label("删除",systemImage:"trash") } }
                    }
                }
            }.navigationTitle("腕阅")
            .onChange(of:link.error) { _,value in if let value { error = value; link.error = nil } }
            .onChange(of:library.error) { _,value in if let value { error = value; library.error = nil } }
            .alert("提示",isPresented:Binding(get:{error != nil},set:{if !$0 {error=nil}})) {
                Button("好") {error=nil}
            } message:{Text(error ?? "")}
        }
    }
}

struct BookReaderLoader: View {
    let summary: BookSummary
    @ObservedObject var link:WatchLink
    let exit: () -> Void
    @State private var book:Book?
    @State private var error:String?
    var body:some View {
        Group {
            if let book { ReaderView(book:book,link:link,exit:exit) }
            else {
                VStack {
                    if let error { Text(error).font(.caption) }
                    else { ProgressView("打开书籍") }
                    Button("返回书架",action:exit)
                }
            }
        }.task(id:summary.id) {
            guard book == nil else { return }
            do {
                let loaded = try await Task.detached(priority:.userInitiated) { try BookFiles.read(BookFiles.url(summary.id)) }.value
                book=loaded
            } catch { self.error=error.localizedDescription }
        }
    }
}

private struct ReaderLayout: Equatable {
    let size: CGSize
    let style: ReaderSettings
    let scale: CGFloat
    let original: Bool
}

struct ReaderView: View {
    let book: Book
    @ObservedObject var link: WatchLink
    let exit: () -> Void
    @StateObject private var session: ReadingSession
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @State private var crown = 0.0
    @State private var crownGate = CrownPageGate()
    @AppStorage("reader.crownSpeedOverride") private var crownOverride = ""
    private var crownSpeed: CrownSpeed {
        CrownSpeed(rawValue:crownOverride) ?? link.settings.pageTurnSpeed
    }
    @State private var menu = false
    @State private var zoom = false
    @State private var leaving = false
    @State private var pendingJump: ReadingPosition?
    @State private var openZoom = false
    @AppStorage("reader.immersive") private var immersive = false
    @AppStorage("pdf.showOriginal") private var original = false

    init(book: Book, link: WatchLink, exit: @escaping () -> Void) {
        self.book = book
        self.link = link
        self.exit = exit
        _session = StateObject(wrappedValue: ReadingSession(book:book))
    }

    private var background: Color {
        let c = link.settings.theme.background
        return Color(red:c.0,green:c.1,blue:c.2)
    }
    private var ink: Color {
        let c = link.settings.theme.foreground
        return Color(red:c.0,green:c.1,blue:c.2)
    }

    private func back() {
        session.stop()
        exit()
    }

    private func turn(_ direction: Int) {
        guard !menu, !zoom, !leaving, phase == .active else { return }
        session.turn(direction)
    }

    private func content(_ size: CGSize) -> some View {
        let top: CGFloat = immersive ? 24 : max(27,ceil(size.height*0.115))
        let bottom: CGFloat = immersive ? 10 : max(12,ceil(size.height*0.065))
        let inset: CGFloat = book.format == .pdf ? 3 : (immersive ? 2 : 4)
        let area = CGSize(width:max(1,size.width-2*inset),height:max(1,size.height-top-bottom))
        let spec = ReaderLayout(size:area,style:link.settings.layoutStyle,scale:scale,original:book.format == .pdf && original)
        return ZStack(alignment:.top) {
            background
            pageImage(area)
                .frame(width:area.width,height:area.height)
                .padding(.top,top)
            controls
                .padding(.top,top)
                .highPriorityGesture(swipe)
            if !immersive { header }
        }
        .frame(width:size.width,height:size.height)
        .onChange(of:spec,initial:true) { _,value in
            session.layout(size:value.size,style:value.style,scale:value.scale,original:value.original)
        }
    }

    @ViewBuilder private func pageImage(_ area: CGSize) -> some View {
        if let frame = session.page {
            if let image = frame.image {
                if frame.original == nil {
                    // Keep Core Text at native pixel size, including the configured margins.
                    Image(decorative:image,scale:scale,orientation:.up)
                        .accessibilityLabel(Text(frame.label))
                } else {
                    Image(decorative:image,scale:scale,orientation:.up)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width:area.width,height:area.height)
                        .accessibilityLabel(Text(frame.label))
                }
            } else {
                Text("无法显示此页，点中央打开目录").font(.caption2).foregroundStyle(ink)
            }
        } else {
            ProgressView().tint(ink)
        }
    }

    private var doubleTapEnabled: Bool {
        link.settings.doubleTap && !menu && !zoom && !leaving && session.page?.next != nil
    }

    private var header: some View {
        HStack(spacing:0) {
            Button(action:back) {
                Image(systemName:"chevron.backward").font(.system(size:13,weight:.bold))
                    .frame(width:34,height:27).contentShape(Rectangle())
            }.accessibilityLabel("返回书架")
            Button { menu = true } label: {
                HStack(spacing:3) {
                    Image(systemName:"list.bullet").font(.system(size:10,weight:.medium))
                    if link.settings.showProgress, let frame = session.page {
                        Text(frame.progress).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    }
                }.font(.system(size:10)).frame(maxWidth:.infinity,minHeight:27)
                    .contentShape(Rectangle())
            }.accessibilityLabel("目录和阅读设置")
            // Keep the system gesture highlight off the text while the header is visible.
            Button { turn(1) } label: {
                Image(systemName:"chevron.forward").font(.system(size:11,weight:.semibold))
                    .frame(width:22,height:27).contentShape(Rectangle())
            }
            .handGestureShortcut(.primaryAction,isEnabled:doubleTapEnabled)
            .accessibilityLabel("下一屏")
        }
        .buttonStyle(.plain).foregroundStyle(ink)
        .padding(.leading,13).padding(.trailing,60)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance:18).onEnded { v in
            let dx = v.translation.width
            guard abs(dx) > abs(v.translation.height), abs(dx) >= 20 else { return }
            if dx > 32 && v.startLocation.x <= 16 { back() }
            else { turn(dx < 0 ? 1 : -1) }
        }
    }

    private func zone() -> some View {
        Color.clear.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
    }

    private var controls: some View {
        HStack(spacing:0) {
            Button { turn(-1) } label: { zone() }
                .accessibilityLabel("上一屏")
            Button { menu = true } label: { zone() }
                .accessibilityLabel("目录和阅读设置")
            Button { turn(1) } label: { zone() }
                .handGestureShortcut(.primaryAction,isEnabled:immersive && doubleTapEnabled)
                .accessibilityLabel("下一屏")
        }.buttonStyle(InstantPress())
    }

    // Consume the binding directly so a deferred onChange cannot fire after onIdle.
    private var crownInput: Binding<Double> {
        Binding(get: { crown }, set: { value in
            crown = value
            let enabled = link.settings.crownPageTurn && focused && phase == .active
                && !menu && !zoom && !leaving && session.page != nil
            if let direction = crownGate.update(to:value,enabled:enabled,speed:crownSpeed),
               session.readyForCrown {
                turn(direction)
            }
        })
    }

    private func closeMenu() {
        if leaving { back(); return }
        if let p = pendingJump { session.jump(p); pendingJump = nil }
        if openZoom { openZoom = false; zoom = true; return }
        crownGate.reset(at:crown)
        focused = true
    }

    var body: some View {
        GeometryReader { proxy in content(proxy.size) }
            .ignoresSafeArea(.container)
            .focusable(true).focused($focused)
            .digitalCrownRotation(crownInput, onIdle: { crownGate.reset(at:crown) })
            .onAppear { crownGate.reset(at:crown); focused = true }
            .onChange(of:crownSpeed) { _,_ in crownGate.reset(at:crown) }
            .onChange(of:focused) { _,_ in crownGate.reset(at:crown) }
            .sheet(isPresented:$menu,onDismiss:closeMenu) {
                ReaderMenu(book:book,frame:session.page,original:$original,immersive:$immersive,
                    crownOverride:$crownOverride,phoneSpeed:link.settings.pageTurnSpeed,
                    crownEnabled:link.settings.crownPageTurn,
                    select:{ pendingJump = $0; menu = false },
                    close:{ menu = false },
                    showImage:{ openZoom = true; menu = false },
                    shelf:{ leaving = true; menu = false })
            }
            .sheet(isPresented:$zoom,onDismiss:{ crownGate.reset(at:crown); focused = true }) {
                if let frame = session.page, let image = frame.original {
                    ImageZoomView(image:image,label:frame.label)
                }
            }
            .onChange(of:phase) { _,new in
                crownGate.reset(at:crown)
                if new != .active { session.flush() }
            }
            .onDisappear { session.flush() }
    }
}

private struct InstantPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct ReaderMenu: View {
    let book: Book
    let frame: ReaderPage?
    @Binding var original: Bool
    @Binding var immersive: Bool
    @Binding var crownOverride: String
    let phoneSpeed: CrownSpeed
    let crownEnabled: Bool
    @State private var choosingSpeed = false
    let select: (ReadingPosition) -> Void
    let close: () -> Void
    let showImage: () -> Void
    let shelf: () -> Void
    @State private var page = 1

    var body: some View {
        List {
            Button(action:shelf) { Label("返回书架",systemImage:"books.vertical") }
            if frame?.original != nil {
                Button(action:showImage) { Label("放大原图",systemImage:"plus.magnifyingglass") }
            }
            Button(action:close) { Text("继续阅读 " + (frame?.progress ?? "")) }
            if crownEnabled {
                Button { choosingSpeed.toggle() } label: {
                    VStack(alignment:.leading) {
                        Text("表冠翻页速度")
                        Text(CrownSpeed(rawValue:crownOverride)?.rawValue ?? "跟随手机 · " + phoneSpeed.rawValue)
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if choosingSpeed {
                    Button("跟随手机") { crownOverride = ""; choosingSpeed = false }
                    ForEach(CrownSpeed.allCases) { speed in
                        Button(speed.rawValue) { crownOverride = speed.rawValue; choosingSpeed = false }
                    }
                }
            }
            Toggle("沉浸阅读",isOn:$immersive)
            Text("隐藏工具栏后，点中央打开菜单，从左边缘向右滑回书架。")
                .font(.caption2).foregroundStyle(.secondary)
            if book.format == .pdf {
                Toggle("显示原始整页",isOn:$original)
                Text(original ? "保留原始边距和整页版式" : "自动裁边，按屏宽分段翻阅")
                    .font(.caption2).foregroundStyle(.secondary)
                Stepper("第 \(page) 页",value:$page,in:1...max(1,book.pdfPageCount))
                Button("跳转") { select(ReadingPosition(pdfPage:page-1)) }
            } else {
                Section("目录") {
                    ForEach(book.chapters.indices,id:\.self) { i in
                        Button { select(ReadingPosition(chapter:i)) } label: {
                            HStack {
                                Text(book.chapters[i].title.isEmpty ? "第 \(i+1) 章/段" : book.chapters[i].title)
                                    .lineLimit(2)
                                if i == frame?.position.chapter { Image(systemName:"checkmark") }
                            }
                        }
                    }
                }
            }
        }.onAppear { page = (frame?.position.pdfPage ?? 0)+1 }
    }
}
