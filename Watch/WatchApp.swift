import SwiftUI
import AVKit

@main
struct WristReaderWatchApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var link = WatchLink()
    var body: some Scene {
        WindowGroup {
            WatchHome(library:library,link:link)
                .scrollIndicators(.never,axes:[.horizontal,.vertical])
        }
    }
}

enum WatchRoute: Hashable {
    case folders(UUID?), all, recent, settings
}

struct WatchHome: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    @AppStorage("reader.lastBook") private var lastBook = ""
    @AppStorage("reader.history") private var savedHistory = ""
    @State private var error: String?
    @State private var selected: BookSummary?
    @State private var path: [WatchRoute] = []

    private var history: WatchHistory { WatchHistory(savedHistory,legacy:lastBook) }
    private var recent: [BookSummary] { history.resolve(library.books) }

    var body: some View {
        Group {
            if let selected {
                BookReaderLoader(summary:selected,link:link,loaded:remember,exit:{ self.selected = nil })
                    .id(selected.id)
            } else {
                shelf
            }
        }
        .onChange(of:link.shelf.deleted,initial:true) { _,deleted in
            if !deleted.isEmpty { library.forget(deleted) }
            if let item = selected, deleted.contains(item.id) { selected = nil }
        }
        .onChange(of:library.books,initial:true) { _,books in
            var list = history
            list.keep(Set(books.map(\.id)))
            save(list)
        }
        .task(id:link.receivedRevision) {
            guard link.receivedRevision > 0 else { return }
            do { try await Task.sleep(nanoseconds:200_000_000) } catch { return }
            library.reload()
            library.forget(link.shelf.deleted)
        }
    }

    private func save(_ list:WatchHistory) {
        if savedHistory != list.encoded { savedHistory = list.encoded }
        let latest = list.ids.first?.uuidString ?? ""
        if lastBook != latest { lastBook = latest }
    }

    private func remember(_ id:UUID) {
        guard selected?.id == id, !link.shelf.deleted.contains(id) else { return }
        var list = history
        list.record(id)
        save(list)
    }

    private func open(_ book:BookSummary) { selected = book }

    private func recentRow(_ book:BookSummary) -> some View {
        Button { open(book) } label: {
            HStack(spacing:7) {
                Image(systemName:book.id.uuidString == lastBook ? "bookmark.fill" : "book.closed.fill")
                    .foregroundStyle(.orange)
                VStack(alignment:.leading,spacing:2) {
                    Text(book.title).font(.headline).lineLimit(2)
                    let folder = link.shelf.folder(of:book.id)
                    Text(book.format.rawValue.uppercased() + (folder == nil ? "" : " · "+link.shelf.name(folder)))
                        .font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions(allowsFullSwipe:false) {
            Button {
                var list = history
                list.remove(book.id)
                save(list)
            } label: { Label("移出最近",systemImage:"clock.badge.xmark") }.tint(.gray)
        }
    }

    @ViewBuilder private var homeRows: some View {
        let items = recent
        if !items.isEmpty {
            Section("最近阅读") {
                ForEach(items.prefix(3)) { book in recentRow(book) }
                if items.count > 3 {
                    NavigationLink(value:WatchRoute.recent) {
                        Label("全部最近阅读",systemImage:"clock")
                    }
                }
            }
        }
        Section {
            NavigationLink(value:WatchRoute.all) {
                HStack {
                    Label("全部书籍",systemImage:"books.vertical.fill")
                    Spacer()
                    Text("\(library.books.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            NavigationLink(value:WatchRoute.folders(nil)) {
                Label("按分类浏览",systemImage:"folder.fill")
            }
        } footer: {
            if library.books.isEmpty { Text("在手机书架选择书籍发送，收到后即可阅读。") }
        }
        NavigationLink(value:WatchRoute.settings) {
            Label("全局设置",systemImage:"slider.horizontal.3")
        }
    }

    @ViewBuilder private func destination(_ route: WatchRoute) -> some View {
        switch route {
        case .settings:
            List { WatchControls(link:link,showPDF:true,global:true) }.navigationTitle("全局设置")
        case .recent:
            List {
                ForEach(recent) { book in recentRow(book) }
                if recent.isEmpty { Text("暂无阅读记录") }
            }.navigationTitle("最近阅读")
        case .folders(let id):
            ShelfBrowser(library:library,link:link,current:id,showAll:false,open:open)
        case .all:
            ShelfBrowser(library:library,link:link,current:nil,showAll:true,open:open)
        }
    }

    private var shelf: some View {
        NavigationStack(path:$path) {
            List { homeRows }
                .navigationTitle("腕阅")
                .navigationDestination(for:WatchRoute.self) { route in destination(route) }
        }
        .onChange(of:link.error) { _,value in if let value { error = value; link.error = nil } }
        .onChange(of:library.error) { _,value in if let value { error = value; library.error = nil } }
        .alert("提示",isPresented:Binding(get:{error != nil},set:{if !$0 { error=nil }})) {
            Button("好") { error=nil }
        } message: { Text(error ?? "") }
    }
}

struct BookReaderLoader: View {
    let summary: BookSummary
    @ObservedObject var link:WatchLink
    let loaded: (UUID) -> Void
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
                guard !Task.isCancelled else { return }
                book=loaded
                self.loaded(summary.id)
            } catch { self.error=error.localizedDescription }
        }
    }
}

extension View {
    /// Use at each input owner, including separately presented sheets. A hidden
    /// indicator can be re-enabled by system controls. Never takes precedence.
    func readerInputWithoutIndicators() -> some View {
        self.digitalCrownAccessory(.hidden)
            .focusEffectDisabled()
            .scrollIndicators(.never,axes:[.horizontal,.vertical])
    }
}

private struct ReaderLayout: Equatable {
    let size: CGSize
    let style: ReaderSettings
    let scale: CGFloat
    let original: Bool
    let immersive: Bool
    let continuous: Bool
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
    private var crownTravel: Double { link.settings.crownTravel }
    @State private var panel = ReaderPanel()
    @State private var preview: ReaderPage?
    @State private var fraction: CGFloat = 0
    @State private var motionDirection = 1
    @State private var dragBase: CGFloat?
    @State private var coast: Task<Void,Never>?
    @State private var lastTranslation: CGFloat = 0
    @GestureState private var dragging = false
    @State private var lowerCorner = true
    @State private var animating = false
    @State private var launchTap = false
    @State private var motionToken = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var touchMode: TouchMode {
        let choice = link.settings.touchMode
        return reduceMotion && choice != .scroll ? .instant : choice
    }
    @State private var leaving = false
    @State private var pendingJump: ReadingPosition?
    @AppStorage("reader.fullScreen") private var immersive = true
    @AppStorage("pdf.showOriginal") private var original = false

    init(book: Book, link: WatchLink, exit: @escaping () -> Void) {
        self.book = book
        self.link = link
        self.exit = exit
        _session = StateObject(wrappedValue: ReadingSession(book:book))
    }

    private var background: Color {
        let c = link.settings.theme.background
        return Color(.sRGB,red:c.0,green:c.1,blue:c.2)
    }
    private var ink: Color {
        let c = link.settings.theme.foreground
        return Color(.sRGB,red:c.0,green:c.1,blue:c.2)
    }

    private func back() {
        session.stop()
        exit()
    }

    private func turn(_ direction: Int) {
        guard !panel.blocksInput, !leaving, phase == .active else { return }
        resetTouch()
        session.turn(direction)
    }

    private func content(_ size: CGSize) -> some View {
        let window = PDFWindow(screen:size,immersive:immersive,pdf:book.format == .pdf,settings:link.settings)
        let area = window.size
        let spec = ReaderLayout(size:area,style:link.settings.layoutStyle,scale:scale,original:book.format == .pdf && original,immersive:immersive,continuous:touchMode == .scroll)
        return ZStack(alignment:.top) {
            (book.format == .pdf && (immersive || usePaperImage) ? Color.white : background).ignoresSafeArea()
            if let wallpaper = link.settings.wallpaper, let image = link.wallpaperImage {
                Image(decorative:image,scale:1,orientation:.up)
                    .resizable().scaledToFill()
                    .frame(width:size.width,height:size.height).clipped()
                    .opacity(wallpaper.opacity)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            pageSurface(area)
                .frame(width:area.width,height:area.height)
                .blendMode(usePaperImage ? .multiply : .normal)
                .accessibilityHidden(singlePinchEnabled)
                .padding(.top,window.top)
                .padding(.bottom,window.bottom)
                .clipped()
            if doubleTapEnabled {
                HandPageScroll(size:size) { turn(1) }
                    .id(panel.revision)
            }
            Color.clear.contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { event in
                    switch ReaderTapZone.hit(event.location,in:size) {
                    case .menu: showMenu()
                    case .previous: tapTurn(-1,viewport:area.height)
                    case .next: tapTurn(1,viewport:area.height)
                    }
                })
                .highPriorityGesture(swipe(area))
                .accessibilityElement()
                .modifier(ReadingAction(single:singlePinchEnabled) { turn(1) })
                .accessibilityAction(named:Text("目录和阅读设置")) { showMenu() }
                .accessibilityAction(named:Text("下一屏")) { turn(1) }
                .accessibilityAction(named:Text("上一屏")) { turn(-1) }
            if !immersive { header }
            if immersive && !panel.blocksInput {
                FullScreenClockPreference()
            }
        }
        .frame(width:size.width,height:size.height)
        .onChange(of:touchMode) { _,_ in resetTouch(); resetCrown() }
        .onChange(of:spec,initial:true) { _,value in
            resetTouch()
            session.layout(size:value.size,style:value.style,scale:value.scale,original:value.original,rounded:value.immersive,continuous:value.continuous)
        }
    }

    @ViewBuilder private func pageSurface(_ area: CGSize) -> some View {
        if touchMode == .scroll, let current = session.page {
            let pages = session.visiblePages()
            Canvas { context,size in
                for tile in pages {
                    guard let bitmap = tile.page.image else { continue }
                    let width = CGFloat(bitmap.width), height = CGFloat(bitmap.height)
                    let ratio = tile.page.original == nil ? 1/scale : min(size.width/width,tile.height/height)
                    let y = (tile.y*scale).rounded()/scale
                    let rect = CGRect(x:(size.width-width*ratio)/2,y:y+(tile.height-height*ratio)/2,
                                      width:width*ratio,height:height*ratio)
                    context.draw(Image(decorative:bitmap,scale:1,orientation:.up),in:rect)
                }
            }.frame(width:area.width,height:area.height).clipped().accessibilityLabel(Text(current.label))
                .transaction { $0.disablesAnimations = true; $0.animation = nil }
        } else if let current = session.page, let other = preview {
            PageMotion(current:current,other:other,mode:touchMode,direction:motionDirection,
                       fromBottom:lowerCorner,scale:scale,paper:book.format == .pdf ? .white : background,
                       progress:fraction)
                .frame(width:area.width,height:area.height)
                .accessibilityLabel(Text(current.label))
                .onAppear {
                    if launchTap {
                        launchTap = false
                        finishMotion(commit:true)
                    }
                }
        } else {
            pageImage(area)
                .transaction { $0.disablesAnimations = true; $0.animation = nil }
        }
    }

    @ViewBuilder private func pageImage(_ area: CGSize) -> some View {
        if let frame = session.page {
            if let image = frame.image {
                if frame.original == nil {
                    // Keep Core Text at native pixel size, including the configured margins.
                    Image(decorative:image,scale:scale,orientation:.up)
                        .interpolation(.none).fixedSize()
                        .accessibilityLabel(Text(frame.label))
                } else {
                    Image(decorative:image,scale:scale,orientation:.up)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width:area.width,height:area.height)
                        .accessibilityLabel(Text(frame.label))
                }
            } else {
                Text("无法显示此页，点上方打开目录").font(.caption2).foregroundStyle(ink)
            }
        } else {
            ProgressView().tint(ink)
        }
    }

    private var usePaperImage: Bool {
        book.format == .pdf && link.wallpaperImage != nil && (link.settings.wallpaper?.opacity ?? 0) > 0
    }

    private var singlePinchEnabled: Bool {
        PageShortcut.enabled(preference:link.settings.pinchMode == .once,active:phase == .active,
                             obstructed:panel.blocksInput || leaving,hasNext:session.page?.next != nil)
    }

    private var doubleTapEnabled: Bool {
        PageShortcut.enabled(preference:link.settings.pinchMode == .twice,active:phase == .active,
                             obstructed:panel.blocksInput || leaving,hasNext:session.page?.next != nil)
    }

    private var header: some View {
        HStack(spacing:0) {
            Button(action:back) {
                Image(systemName:"chevron.backward").font(.system(size:13,weight:.bold))
                    .frame(width:34,height:27).contentShape(Rectangle())
            }.accessibilityLabel("返回书架")
            Button { showMenu() } label: {
                HStack(spacing:3) {
                    Image(systemName:"list.bullet").font(.system(size:10,weight:.medium))
                    if link.settings.showProgress, let frame = session.page {
                        Text(frame.progress).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    }
                }.font(.system(size:10)).frame(maxWidth:.infinity,minHeight:27)
                    .contentShape(Rectangle())
            }.accessibilityLabel("目录和阅读设置")
            Button { turn(1) } label: {
                Image(systemName:"chevron.forward").font(.system(size:11,weight:.semibold))
                    .frame(width:22,height:27).contentShape(Rectangle())
            }
            .accessibilityLabel("下一屏")
        }
        .buttonStyle(.plain).foregroundStyle(ink)
        .padding(.leading,13).padding(.trailing,60)
    }

    private func resetTouch() {
        session.endCrownScroll()
        coast?.cancel()
        coast = nil
        lastTranslation = 0
        motionToken &+= 1
        animating = false
        launchTap = false
        preview = nil
        fraction = 0
        dragBase = nil
    }

    private func loadPreview(_ direction: Int) -> Bool {
        guard let page = session.preview(direction), page.image != nil, session.page?.image != nil else {
            preview = nil
            fraction = 0
            return false
        }
        if direction != motionDirection { fraction = 0 }
        motionDirection = direction
        preview = page
        return true
    }

    private func tapTurn(_ direction: Int, viewport: CGFloat) {
        guard !panel.blocksInput, !leaving, phase == .active else { return }
        if animating { finishImmediately() }
        if touchMode == .scroll {
            glide(CGFloat(direction)*max(20,viewport-12))
            return
        }
        if touchMode == .instant || reduceMotion { turn(direction); return }
        if preview != nil && direction != motionDirection {
            finishMotion(commit:false)
            return
        }
        let mounted = preview != nil
        guard loadPreview(direction) else { turn(direction); return }
        lowerCorner = true
        if mounted { finishMotion(commit:true) }
        else { launchTap = true }
    }

    private func finishImmediately() {
        let step = motionDirection
        let commit = fraction == 1
        resetTouch()
        if commit { session.turn(step) }
    }

    private func finishMotion(commit: Bool) {
        let token = motionToken
        let direction = motionDirection
        let end: CGFloat = commit ? 1 : 0
        let duration = max(0.08,touchMode.duration * Double(abs(end-fraction)))
        animating = true
        withAnimation(.easeOut(duration:duration),completionCriteria:.removed) {
            fraction = end
        } completion: {
            guard motionToken == token else { return }
            resetTouch()
            if commit && !panel.blocksInput && phase == .active { session.turn(direction) }
        }
    }

    private func glide(_ distance: CGFloat) {
        coast?.cancel()
        if reduceMotion { session.scroll(by:distance); return }
        coast = Task { @MainActor in
            var remaining = distance
            for _ in 0..<25 {
                guard !Task.isCancelled, !panel.blocksInput, phase == .active, abs(remaining) > 0.4 else { break }
                let step = remaining * 0.19
                session.scroll(by:step)
                remaining -= step
                do { try await Task.sleep(nanoseconds:16_666_667) } catch { return }
            }
        }
    }

    private func swipe(_ area: CGSize) -> some Gesture {
        DragGesture(minimumDistance:9)
            .updating($dragging) { _,active,_ in active = true }
            .onChanged { value in
                guard !panel.blocksInput, phase == .active, !leaving, touchMode != .instant else { return }
                let delta = value.translation
                if value.startLocation.x <= 16 && delta.width > abs(delta.height) { return }
                if touchMode == .scroll {
                    guard abs(delta.height) > abs(delta.width) || lastTranslation != 0 else { return }
                    coast?.cancel()
                    session.scroll(by:lastTranslation-delta.height)
                    lastTranslation = delta.height
                    return
                }
                guard let move = touchMode.movement(delta,in:area) else { return }
                if animating { finishImmediately() }
                if dragBase == nil {
                    lowerCorner = value.startLocation.y >= area.height/2
                    dragBase = fraction * CGFloat(motionDirection)
                }
                let offset = (dragBase ?? 0) + move
                let direction = offset < 0 ? -1 : 1
                guard loadPreview(direction) else { return }
                fraction = min(1,abs(offset))
            }
            .onEnded { value in
                let delta = value.translation
                if value.startLocation.x <= 16 && delta.width > abs(delta.height) && delta.width > 32 {
                    resetTouch()
                    back()
                    return
                }
                guard !animating, !panel.blocksInput, phase == .active, !leaving else { return }
                if touchMode == .scroll {
                    defer { lastTranslation = 0 }
                    guard abs(delta.height) > abs(delta.width) || lastTranslation != 0 else { return }
                    session.scroll(by:lastTranslation-delta.height)
                    let projected = (delta.height-value.predictedEndTranslation.height)*0.60
                    if !reduceMotion && abs(projected) > 2 {
                        glide(max(-2.5*area.height,min(2.5*area.height,projected)))
                    }
                    return
                }
                let base = dragBase ?? 0
                dragBase = nil
                guard let move = touchMode.movement(delta,in:area) else {
                    if preview != nil && touchMode != .scroll { finishMotion(commit:false) }
                    return
                }
                let offset = base + move
                let predicted = touchMode.movement(value.predictedEndTranslation,in:area) ?? move
                let direction = offset < 0 ? -1 : 1
                let commit = touchMode.commits(offset,projected:base+predicted)
                if touchMode == .instant {
                    if commit { turn(direction) }
                    return
                }
                guard loadPreview(direction) else {
                    if commit { turn(direction) }
                    return
                }
                fraction = min(1,abs(offset))
                finishMotion(commit:commit)
            }
    }

    private func resetCrown() {
        crownGate.reset(at:crown)
        session.endCrownScroll()
    }

    private var crownInput: Binding<Double> {
        Binding(get: { crown }, set: { value in
            guard value.isFinite else { return }
            crown = value
            let enabled = link.settings.crownPageTurn && focused && phase == .active
                && !panel.blocksInput && !leaving && session.page != nil
            if touchMode == .scroll {
                let screens = crownGate.scrollScreens(to:value,enabled:enabled && !dragging,travel:crownTravel)
                guard screens != 0 else { return }
                // Interrupt touch inertia without resetting the page or its offset.
                if let task = coast { task.cancel(); coast = nil }
                session.scrollByCrown(screens:screens)
                return
            }
            let steps = crownGate.update(to:value,enabled:enabled,travel:crownTravel)
            if steps != 0 { resetTouch(); session.turnByCrown(steps) }
        })
    }

    private func showMenu() {
        resetTouch()
        focused = false
        panel.present()
    }

    private func closeMenu() {
        panel.didDismiss()
        if leaving { back(); return }
        if let p = pendingJump { session.jump(p); pendingJump = nil }
        crownGate.reset(at:crown)
    }

    var body: some View {
        GeometryReader { proxy in content(proxy.size) }
            .ignoresSafeArea(.container)
            .focusable(!panel.blocksInput).focused($focused)
            .digitalCrownRotation(crownInput,onIdle:{ session.endCrownScroll() })
            // The Crown draws its own indicator on the focused view, independently
            // of any ScrollView underneath. Apply this *after* binding rotation.
            .readerInputWithoutIndicators()
            .onAppear { crownGate.reset(at:crown); focused = true }
            .onChange(of:crownTravel) { _,_ in resetCrown() }
            .onChange(of:link.settings.crownPageTurn) { _,_ in resetCrown() }
            .onChange(of:focused) { _,_ in resetCrown() }
            .sheet(isPresented:$panel.isPresented,onDismiss:closeMenu) {
                if panel.zooming, let frame = session.page, let image = frame.original {
                    ImageZoomView(image:image,label:frame.label)
                } else {
                    NavigationStack {
                        ReaderMenu(book:book,frame:session.page,original:$original,immersive:$immersive,
                            link:link,
                            select:{ pendingJump = $0; panel.isPresented = false },
                            close:{ panel.isPresented = false },
                            showImage:{ panel.showImage() },
                            shelf:{ leaving = true; panel.isPresented = false })
                    }
                }
            }
            .task(id:panel.revision) {
                await Task.yield()
                if !Task.isCancelled && phase == .active && !panel.blocksInput && !leaving {
                    focused = true
                }
            }
            .onChange(of:phase) { _,new in
                crownGate.reset(at:crown)
                if new != .active { resetTouch(); session.flush() }
                else if !panel.blocksInput && !leaving { focused = true }
            }
            .onDisappear { resetTouch(); session.flush() }
    }
}

/// AssistiveTouch maps the user's configured pinch to the focused element's
/// default action. Normal double taps continue to use native scrolling.
private struct ReadingAction: ViewModifier {
    let single: Bool
    let advance: () -> Void
    @AccessibilityFocusState private var selected: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if single {
            content
                .accessibilityLabel("下一屏")
                .accessibilityAddTraits(.isButton)
                .accessibilitySortPriority(10)
                .accessibilityAction(.default) { advance() }
                .accessibilityFocused($selected)
                .task {
                    await Task.yield()
                    if !Task.isCancelled { selected = true }
                }
        } else {
            content.accessibilityLabel("翻页和菜单")
        }
    }
}

// watchOS treats the presence of a video surface as a request to suppress
// the clock. There is no player, media stream, audio session or interaction.
struct FullScreenClockPreference: View {
    var body: some View {
        VideoPlayer(player:nil)
            .focusable(false).disabled(true).allowsHitTesting(false)
            .accessibilityHidden(true).opacity(0)
    }
}

// The native hand gesture scrolls this transparent view. The page itself
// stays fixed. Keep the same receiver across turns, including cache misses.
private struct HandPageScroll: View {
    let size: CGSize
    let advance: () -> Void
    @State private var gate = HandScrollGate()
    @State private var needsRewind = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical,showsIndicators:false) {
                Color.clear.frame(width:size.width,height:size.height * 64).id("start")
            }
            .frame(width:size.width,height:size.height)
            .tint(.clear)
            .scrollInputBehavior(.enabled,for:.handGestureShortcut)
            .focusable(false)
            .onScrollGeometryChange(for:CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _,y in
                if gate.move(to:y,time:ProcessInfo.processInfo.systemUptime) {
                    var instant = Transaction(animation:nil)
                    instant.disablesAnimations = true
                    withTransaction(instant) { advance() }
                }
                if y > 32 * size.height { needsRewind = true }
            }
            .onScrollPhaseChange { _,phase,context in
                guard phase == .idle else { return }
                let g = context.geometry
                gate.settle(at:g.contentOffset.y + g.contentInsets.top)
                if needsRewind { rewind(proxy) }
            }
            .task(id:needsRewind) {
                // Recovery for a missing idle event. No delay in the page turn path.
                guard needsRewind else { return }
                do { try await Task.sleep(nanoseconds:900_000_000) } catch { return }
                if needsRewind { rewind(proxy) }
            }
            .readerInputWithoutIndicators()
        }
    }

    private func rewind(_ proxy: ScrollViewProxy) {
        var instant = Transaction(animation:nil)
        instant.disablesAnimations = true
        withTransaction(instant) {
            needsRewind = false
            proxy.scrollTo("start",anchor:.top)
        }
    }
}

/// Native watchOS steppers reserve most of the width for +/- and enlarge
/// the label. Keep the complete value between two independent touch targets.
private struct WatchAdjustment: View {
    let name: String
    let unit: String
    @Binding var value: Int
    let limits: ClosedRange<Int>

    var body: some View {
        HStack(spacing:1) {
            change(-1)
            Text("\(name) \(value) \(unit)")
                .font(.system(size:14,weight:.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.68).allowsTightening(true)
                .frame(maxWidth:.infinity)
            change(1)
        }
        .frame(height:42)
        .listRowInsets(EdgeInsets(top:2,leading:3,bottom:2,trailing:3))
    }

    private func change(_ delta: Int) -> some View {
        let canChange = delta < 0 ? value > limits.lowerBound : value < limits.upperBound
        return Button {
            let next = value + delta
            if limits.contains(next) { value = next }
        } label: {
            Image(systemName:delta < 0 ? "minus" : "plus")
                .font(.system(size:15,weight:.semibold))
                .frame(width:31,height:31)
                .background(Color.white.opacity(0.13),in:Circle())
                .frame(width:38,height:42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(!canChange)
        .accessibilityLabel(Text((delta < 0 ? "减少" : "增加") + name))
        .accessibilityValue(Text("\(value) \(unit)"))
    }
}

private struct WatchControls: View {
    @ObservedObject var link: WatchLink
    let showPDF: Bool
    var global = false
    @State private var calibrating = false
    private var settings: Binding<ReaderSettings> {
        Binding(get:{ link.settings },set:{ link.updateSettings($0) })
    }

    private func inset(_ key: WritableKeyPath<ReaderSettings,Double>) -> Binding<Int> {
        Binding(get:{ Int(link.settings[keyPath:key]) },set:{ value in
            var next = link.settings
            next[keyPath:key] = Double(value)
            link.updateSettings(next)
        })
    }

    var body: some View {
        Section("翻页方式") {
            Picker("触屏",selection:settings.touchMode) {
                ForEach(TouchMode.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.navigationLink)
            Picker("手势",selection:settings.pinchMode) {
                ForEach(PinchMode.allCases) { mode in
                    Text(mode == .once ? "互点一下" : mode.rawValue).tag(mode)
                }
            }.pickerStyle(.navigationLink)
            if link.settings.pinchMode == .once {
                Text("辅助触控中将互点一下设为轻点，并选中「下一屏」。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        if !showPDF || global {
            Section("文字排版") {
                Picker("段首",selection:settings.firstLine) {
                    ForEach(FirstLine.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.navigationLink)
                Picker("换行",selection:settings.paragraphFlow) {
                    ForEach(ParagraphFlow.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.navigationLink)
                Picker("繁简",selection:settings.hanScript) {
                    ForEach(HanScript.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.navigationLink)
            }
        }
        if showPDF {
            Section("PDF 圆角保护") {
                WatchAdjustment(name:"上方",unit:"点",value:inset(\.pdfTop),limits:PDFWindow.steps)
                WatchAdjustment(name:"下方",unit:"点",value:inset(\.pdfBottom),limits:PDFWindow.steps)
                Button("上下贴边") { setEdges(0) }
                Button("恢复圆角保护") { setEdges(PDFWindow.standard) }
            }
        }
        if link.settings.crownPageTurn {
            Section("全局表冠行程") {
                if link.settings.touchMode == .scroll {
                    Text("转动表冠上下滚动，停转即停。缩短行程可加快滚动。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Button { calibrating = true } label: {
                    VStack(alignment:.leading) {
                        Text("转动校准")
                        Text(String(format:"每屏 %.2f",link.settings.crownTravel))
                            .font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.secondary)
                    }
                }
                .sheet(isPresented:$calibrating) { CrownCalibration(result:settings.crownTravel) }
                Button("缩短行程 −20%") { settings.crownTravel.wrappedValue = link.settings.crownTravel*0.8 }
                Button("加长行程 +25%") { settings.crownTravel.wrappedValue = link.settings.crownTravel*1.25 }
                Button("恢复默认行程") { settings.crownTravel.wrappedValue = CrownTravel.standard }
            }
        } else {
            Text("表冠翻页已在手机设置中关闭。").font(.footnote)
        }
    }

    private func setEdges(_ value: Double) {
        var next = link.settings
        next.pdfTop = value
        next.pdfBottom = value
        link.updateSettings(next)
    }
}

private struct CrownCalibration: View {
    @Binding var result: Double
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var position = 0.0
    @State private var origin = 0.0
    private var measured: Double { abs(position-origin) }

    var body: some View {
        VStack(spacing:5) {
            Text("转动表冠测量行程")
                .font(.system(size:13)).lineLimit(1).minimumScaleFactor(0.8)
            Text(String(format:"%.2f",measured)).font(.system(size:21,weight:.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Button("使用这段行程") { result = CrownTravel.valid(measured); dismiss() }
                .disabled(!CrownTravel.accepts(measured))
            HStack {
                Button("重测") { origin = position; focused = true }
                Button("取消") { dismiss() }
            }
        }
        .focusable(true).focused($focused)
        .digitalCrownRotation($position)
        .readerInputWithoutIndicators()
        .onAppear { focused = true }
    }
}

private struct ReaderMenu: View {
    let book: Book
    let frame: ReaderPage?
    @Binding var original: Bool
    @Binding var immersive: Bool
    @ObservedObject var link: WatchLink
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
            Toggle("全屏阅读",isOn:$immersive)
            Text("点屏幕上方三分之一打开菜单，从左边缘向右滑回书架。")
                .font(.caption2).foregroundStyle(.secondary)
            WatchControls(link:link,showPDF:book.format == .pdf)
            if book.format == .pdf {
                Toggle("显示原始整页",isOn:$original)
                Text(original ? "保留原始边距和整页版式" : "自动裁边，按屏宽分段翻阅")
                    .font(.caption2).foregroundStyle(.secondary)
                WatchAdjustment(name:"第",unit:"页",value:$page,limits:1...max(1,book.pdfPageCount))
                Button("跳转") { select(ReadingPosition(pdfPage:page-1)) }
            } else {
                Section("目录") {
                    ForEach(book.chapters.indices,id:\.self) { i in
                        Button { select(ReadingPosition(chapter:i)) } label: {
                            HStack {
                                Text(book.chapters[i].title.isEmpty ? "第 \(i+1) 章/段" : link.settings.hanScript.convert(book.chapters[i].title))
                                    .lineLimit(2)
                                if i == frame?.position.chapter { Image(systemName:"checkmark") }
                            }
                        }
                    }
                }
            }
        }
        .scrollIndicators(.never,axes:[.horizontal,.vertical])
        .digitalCrownAccessory(.hidden)
        .onAppear { page = (frame?.position.pdfPage ?? 0)+1 }
    }
}
