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

    var body: some View {
        NavigationStack {
            List {
                if let previous = library.books.first(where: { $0.id.uuidString == lastBook }) {
                    Section("继续阅读") {
                        NavigationLink { BookReaderLoader(summary:previous,link:link) } label: { Label(previous.title,systemImage:"bookmark.fill").lineLimit(2) }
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
                        NavigationLink {
                            BookReaderLoader(summary:book,link:link).onAppear { lastBook = book.id.uuidString }
                        } label: {
                            VStack(alignment:.leading,spacing:2) {
                                Text(book.title).lineLimit(2)
                                Text(book.format.rawValue.uppercased()).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button(role:.destructive) { library.remove(book) } label: { Label("删除",systemImage:"trash") } }
                    }
                }
            }.navigationTitle("腕阅")
            .onChange(of:link.receivedRevision) { _,_ in library.reload() }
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
    @State private var book:Book?
    @State private var error:String?
    var body:some View {
        Group {
            if let book { ReaderView(book:book,link:link) }
            else if let error { Text(error).font(.caption) }
            else { ProgressView("打开书籍") }
        }.task(id:summary.id) {
            do {
                let loaded = try await Task.detached(priority:.userInitiated) { try BookFiles.read(BookFiles.url(summary.id)) }.value
                book=loaded
            } catch { self.error=error.localizedDescription }
        }
    }
}

struct ReaderView: View {
    let book: Book
    @ObservedObject var link: WatchLink
    @State private var pos: ReadingPosition
    @State private var pager: TextPager?
    @State private var visual: CGImage?
    @State private var visualID = ""
    @State private var detail: MediaPayload?
    @State private var menu = false
    @State private var crown = 0.0
    @FocusState private var crownFocused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    init(book:Book, link:WatchLink) {
        self.book = book; self.link = link
        _pos = State(initialValue:Positions.load(book))
    }

    private var settings: ReaderSettings { link.settings }
    private var background: Color {
        let c = settings.theme.background; return Color(red:c.0,green:c.1,blue:c.2)
    }
    private var foreground: Color {
        let c = settings.theme.foreground; return Color(red:c.0,green:c.1,blue:c.2)
    }
    private var currentBlock: BookBlock? {
        guard book.format != .pdf, book.chapters.indices.contains(pos.chapter),book.chapters[pos.chapter].blocks.indices.contains(pos.block) else { return nil }
        return book.chapters[pos.chapter].blocks[pos.block]
    }
    private var currentPage: Int { pager?.pageIndex(offset:pos.offsetUTF16) ?? 0 }
    private var isImagePage: Bool { book.format == .pdf || currentBlock?.kind == .image }
    private var progressText: String {
        if book.format == .pdf { return "\(pos.pdfPage+1)/\(book.pdfPageCount)" }
        let progress = Int((Double(pos.chapter)+Double(pos.block)/Double(max(1,book.chapters[pos.chapter].blocks.count)))/Double(book.chapters.count)*100)
        return "\(progress)% · \(currentPage+1)/\(pager?.ranges.count ?? 1)"
    }
    private var canNext: Bool {
        if book.format == .pdf { return pos.pdfPage+1 < book.pdfPageCount }
        return (pager.map { currentPage+1 < $0.ranges.count } ?? false) ||
               pos.block+1 < book.chapters[pos.chapter].blocks.count || pos.chapter+1 < book.chapters.count
    }
    private var canPrevious: Bool {
        if book.format == .pdf { return pos.pdfPage>0 }
        return currentPage>0 || pos.block>0 || pos.chapter>0
    }
    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { proxy in
                ZStack {
                    background
                    if isImagePage {
                        if let visual {
                            Button { detail = MediaPayload(image:visual,label:book.format == .pdf ? "PDF 第 \(pos.pdfPage+1) 页" : "小说插图") } label: {
                                Image(decorative:visual,scale:1,orientation:.up)
                                    .resizable().aspectRatio(contentMode:.fit)
                                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                            }.buttonStyle(.plain).accessibilityLabel("全屏查看并放大")
                        } else {
                            Text("正在读取图片…").font(.caption2).foregroundStyle(foreground)
                        }
                    } else if let pager, let rendered = pager.render(currentPage) {
                        Image(decorative:rendered,scale:2,orientation:.up)
                            .resizable().interpolation(.high)
                            .frame(width:pager.size.width,height:pager.size.height)
                            .accessibilityLabel(pager.pageText(currentPage))
                    } else { Text("正在排版…").foregroundStyle(foreground).font(.caption2) }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:20).onEnded { value in
                    if abs(value.translation.width)>abs(value.translation.height) {
                        if value.translation.width < -20 { move(1,in:proxy.size) }
                        else if value.translation.width > 20 { move(-1,in:proxy.size) }
                    }
                })
                .onAppear { refresh(proxy.size); crownFocused = true }
                .onChange(of:proxy.size) { _,new in refresh(new) }
                .onChange(of:settings) { _,_ in refresh(proxy.size) }
                .onChange(of:pos) { _,_ in refresh(proxy.size); save() }
                .onChange(of:crown) { old,new in
                    guard settings.crownPageTurn else { return }
                    if new>old { move(1,in:proxy.size) } else if new<old { move(-1,in:proxy.size) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .readerNextPage)) { _ in move(1,in:proxy.size) }
                .onReceive(NotificationCenter.default.publisher(for: .readerPreviousPage)) { _ in move(-1,in:proxy.size) }
            }
            HStack(spacing:9) {
                Button { NotificationCenter.default.post(name:.readerPreviousPage,object:nil) } label: {
                    Image(systemName:"chevron.left").font(.system(size:14,weight:.medium))
                }.buttonStyle(.plain).disabled(!canPrevious).accessibilityLabel("上一页")
                Spacer(minLength:1)
                Button { menu = true } label: {
                    HStack(spacing:3) {
                        if settings.showProgress { Text(progressText).font(.system(size:10)).monospacedDigit() }
                        Image(systemName:"list.bullet").font(.system(size:12))
                    }
                }.buttonStyle(.plain).accessibilityLabel("目录及阅读位置")
                Spacer(minLength:1)
                Button { NotificationCenter.default.post(name:.readerNextPage,object:nil) } label: {
                    Image(systemName:"chevron.right").font(.system(size:14,weight:.medium))
                }.buttonStyle(.plain).disabled(!canNext)
                    .handGestureShortcut(.primaryAction,isEnabled:settings.doubleTap && canNext)
                    .accessibilityLabel("下一页")
            }.foregroundStyle(foreground).padding(.horizontal,9).padding(.vertical,3)
        }
        .background(background)
        .navigationBarBackButtonHidden(true)
        .focusable(true).focused($crownFocused)
        .digitalCrownRotation($crown,from:-100000,through:100000,by:1,sensitivity:.low,isContinuous:true,isHapticFeedbackEnabled:true)
        .sheet(item:$detail,onDismiss:{ crownFocused=true }) { ImageZoomView(payload:$0) }
        .sheet(isPresented:$menu,onDismiss:{ crownFocused=true }) {
            DirectoryView(book:book,position:pos,onSelect:{ p in pos=p; menu=false },onExit:{ menu=false; dismiss() })
        }
        .onChange(of:phase) { _,new in if new != .active { save() } }
        .onDisappear { save() }
    }

    private func save() { Positions.save(pos,bookID:book.id); UserDefaults.standard.set(book.id.uuidString,forKey:"reader.lastBook") }

    private func refresh(_ size:CGSize) {
        if book.format == .pdf {
            let id = "pdf-\(pos.pdfPage)"
            if id != visualID {
                visualID = id
                visual = book.pdf.flatMap { Media.pdf($0,pageIndex:pos.pdfPage) }
            }
            pager = nil
        } else if let block = currentBlock {
            if block.kind == .image {
                let id = block.assetID ?? ""
                if id != visualID { visualID = id; visual = book.assets[id].flatMap { Media.decode($0) } }
                pager = nil
            } else {
                visual = nil; visualID = ""
                let expected = CGSize(width:max(20,size.width-2*settings.margin),height:max(24,size.height-2*settings.margin))
                if pager == nil || pager.map { $0.text as String } != block.text || pager?.settings != settings || pager?.size != expected {
                    pager = TextPager(block.text,size:size,settings:settings)
                }
            }
        }
    }

    private func move(_ direction:Int,in size:CGSize) {
        if direction>0 && !canNext || direction<0 && !canPrevious { return }
        var next = pos
        if book.format == .pdf { next.pdfPage += direction; pos=next; return }
        if let pager {
            let target = currentPage+direction
            if pager.ranges.indices.contains(target) {
                next.offsetUTF16 = pager.ranges[target].location; pos=next; return
            }
        }
        if direction>0 {
            if next.block+1 < book.chapters[next.chapter].blocks.count { next.block += 1 }
            else if next.chapter+1 < book.chapters.count { next.chapter += 1; next.block = 0 }
            else { return }
            next.offsetUTF16 = 0
        } else {
            if next.block>0 { next.block -= 1 }
            else if next.chapter>0 { next.chapter -= 1; next.block = book.chapters[next.chapter].blocks.count-1 }
            else { return }
            let block = book.chapters[next.chapter].blocks[next.block]
            if block.kind == .text {
                let previous = TextPager(block.text,size:size,settings:settings)
                next.offsetUTF16 = previous.ranges.last?.location ?? 0
            } else { next.offsetUTF16=0 }
        }
        pos=next
    }
}

private extension Notification.Name {
    static let readerNextPage = Notification.Name("wristreader.next")
    static let readerPreviousPage = Notification.Name("wristreader.previous")
}

struct DirectoryView: View {
    let book: Book
    let position: ReadingPosition
    let onSelect: (ReadingPosition)->Void
    let onExit: ()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var pdfPage = 1
    var body: some View {
        List {
            Button("返回阅读") { dismiss() }
            Button(role:.cancel) { onExit() } label: { Label("返回书架",systemImage:"books.vertical") }
            if book.format == .pdf {
                Section("跳转 PDF 页面") {
                    Stepper("第 \(pdfPage) 页",value:$pdfPage,in:1...max(1,book.pdfPageCount))
                    Button("跳转") { var p=position;p.pdfPage=pdfPage-1;onSelect(p) }
                }
            } else {
                Section("目录") {
                    ForEach(book.chapters.indices,id:\.self) { i in
                        Button {
                            var p=position;p.chapter=i;p.block=0;p.offsetUTF16=0;onSelect(p)
                        } label: {
                            HStack { Text(book.chapters[i].title.isEmpty ? "第 \(i+1) 章/段" : book.chapters[i].title).lineLimit(2); Spacer(); if i==position.chapter { Image(systemName:"checkmark") } }
                        }
                    }
                }
            }
        }.onAppear { pdfPage = position.pdfPage+1 }
    }
}
