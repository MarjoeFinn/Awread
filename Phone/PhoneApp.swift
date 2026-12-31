import SwiftUI
import UniformTypeIdentifiers

@main
struct WristReaderPhoneApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var link = WatchLink()
    var body: some Scene {
        WindowGroup { PhoneHome(library: library, link: link) }
    }
}

struct PhoneHome: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    @State private var importing = false
    @State private var busy = false
    @State private var folderPicker = false
    @State private var current: UUID?
    @State private var encoding = TXTEncoding.automatic
    @State private var status: String?
    @State private var error: String?
    private var config: Binding<ReaderSettings> {
        Binding(get:{ link.settings },set:{ link.updateSettings($0) })
    }

    private var bookTypes: [UTType] {
        if folderPicker { return [.folder] }
        return [.plainText,.pdf,.archive,.zip] + ["epub","txt","rar","7z","tar","gz","tgz","bz2","xz"].compactMap { UTType(filenameExtension:$0) }
    }

    var body: some View {
        TabView {
            NavigationStack {
                List {
                    Section {
                        HStack {
                            Image(systemName: "applewatch")
                            Text(link.state)
                            Spacer()
                            if link.transferring > 0 { Text("\(link.transferring) 项待同步").foregroundStyle(.secondary) }
                        }
                        Picker("TXT 导入编码", selection: $encoding) {
                            ForEach(TXTEncoding.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Button {
                            folderPicker = false
                            importing = true
                        } label: {
                            Label(busy ? "正在处理文件" : "导入书籍或压缩包", systemImage: "folder.badge.plus")
                        }.disabled(busy)
                        Button {
                            folderPicker = true
                            importing = true
                        } label: { Label("导入整个文件夹",systemImage:"folder.badge.plus") }.disabled(busy)
                        Text("导入位置 · "+link.shelf.name(current)).font(.footnote)
                        if busy { ProgressView() }
                        if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    } header: { Text("文件传输") } footer: {
                        Text("支持 TXT、EPUB、PDF 及 ZIP、RAR、7z、TAR 多级目录。导入后自动发送到手表。")
                    }

                    ShelfBrowser(library:library,link:link,current:$current,open:nil,send:sync)
                }
                .navigationTitle("腕阅 · 管理")
                .fileImporter(isPresented: $importing, allowedContentTypes: bookTypes, allowsMultipleSelection: true, onCompletion: importFiles)
            }
            .tabItem { Label("书架", systemImage: "books.vertical") }

            NavigationStack {
                Form {
                    Section("阅读排版") {
                        Picker("字体", selection: config.font) {
                            ForEach(ReaderFont.allCases) { Text($0.rawValue).tag($0) }
                        }
                        control("字号", value: config.fontSize, range: 11...28, step: 1)
                        control("行距", value: config.lineSpacing, range: 0...12, step: 1)
                        control("段距", value: config.paragraphSpacing, range: 0...18, step: 1)
                        control("字距", value: config.characterSpacing, range: 0...3, step: 0.5)
                        control("页边距", value: config.margin, range: 0...16, step: 1)
                        Toggle("粗体", isOn: config.bold)
                        Picker("对齐", selection: config.alignment) { ForEach(ReaderAlignment.allCases) { Text($0.rawValue).tag($0) } }
                        Picker("主题", selection: config.theme) { ForEach(ReaderTheme.allCases) { Text($0.rawValue).tag($0) } }
                    }
                    Section("TXT 与 EPUB") {
                        Picker("首行缩进",selection:config.firstLine) {
                            ForEach(FirstLine.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Picker("段落整理",selection:config.paragraphFlow) {
                            ForEach(ParagraphFlow.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Picker("繁简转换",selection:config.hanScript) {
                            ForEach(HanScript.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Text("合并中文断行会连接前后都是汉字的相邻行。空行、段首缩进和句末标点仍会分段。排版和繁简转换不修改原书。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("阅读背景") {
                        NavigationLink {
                            WallpaperEditor(link:link)
                        } label: {
                            HStack {
                                Label("自定义背景图片",systemImage:"photo")
                                Spacer()
                                if let wallpaper = link.settings.wallpaper, let image = link.wallpaperImage {
                                    Text("透明度 \(Int((wallpaper.transparency*100).rounded()))%")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Image(decorative:image,scale:1,orientation:.up)
                                        .resizable().scaledToFill().frame(width:30,height:36)
                                        .clipShape(RoundedRectangle(cornerRadius:7))
                                }
                            }
                        }
                    }
                    Section("PDF 圆角保护") {
                        control("上方留边（点）",value:config.pdfTop,range:PDFWindow.limits,step:1)
                        control("下方留边（点）",value:config.pdfBottom,range:PDFWindow.limits,step:1)
                        Text("上下可分开调节，设为 0 可贴边显示。自动裁边模式会按可用高度重新分屏。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("全局翻页设置") {
                        Picker("触屏翻页",selection:config.touchMode) {
                            ForEach(TouchMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Text("纵向滚动时可上下拖动，也可转动表冠连续滚动。其他模式左右滑动，表冠逐屏翻页。捏合仍按屏翻页。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Picker("捏合翻页",selection:config.pinchMode) {
                            ForEach(PinchMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        if link.settings.pinchMode == .once {
                            Text("在 Apple Watch 的设置 → 无障碍 → 辅助触控 → 手势里，将互点一下设为轻点。启用辅助触控后让焦点停在「下一屏」。这会改变系统手势，恢复互点两下时请关闭辅助触控。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Toggle("表冠翻页", isOn: config.crownPageTurn)
                        if link.settings.crownPageTurn {
                            CrownEntry(travel:config.crownTravel)
                            Text("纵向滚动时，转过一半行程就移动半屏。行程越短，滚动越快。所有书共用，可在手表全局设置中校准。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Toggle("显示顶部进度", isOn: config.showProgress)
                        Button("立即同步设置") { link.updateSettings(link.settings); link.sendShelf() }
                        Button("恢复默认") { link.updateSettings(ReaderSettings()) }
                    }
                    Section {
                        Text("点手表屏幕上方三分之一打开菜单，从左边缘右滑回书架。PDF 默认裁边并按屏宽分段。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("阅读设置")
            }
            .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .onChange(of: link.error) { _, value in if let value { error = value; link.error = nil } }
        .onChange(of: library.error) { _, value in if let value { error = value; library.error = nil } }
        .alert("提示", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func control(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(label); Spacer(); Text(String(format: step == 1 ? "%.0f" : "%.1f", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: value, in: range, step: step)
        }
    }

    private func sync(_ book: BookSummary) {
        do { try link.send(book); status = "已加入同步队列：\(book.title)" }
        catch { self.error = error.localizedDescription }
    }
    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e): error = e.localizedDescription
        case .success(let urls):
            let selected = encoding, destination = current
            busy = true
            status = "正在整理目录并导入书籍…"
            Task { @MainActor in
                defer { busy = false }
                let batch = await Task.detached(priority:.userInitiated) {
                    var batch = BookBatch(encoding:selected)
                    batch.load(urls)
                    return batch
                }.value
                var index = link.shelf
                var mapped = [[String]:UUID]()
                for path in batch.directories.sorted(by:{ $0.count < $1.count }) {
                    mapped[path] = index.ensure(path,under:destination)
                }
                for (book,path) in batch.imported {
                    if !path.isEmpty && mapped[path] == nil { mapped[path] = index.ensure(path,under:destination) }
                    if let target = mapped[path] ?? destination { index.place(book.id,in:target) }
                }
                link.updateShelf(index)
                library.reload()
                var queued = 0
                for (book,_) in batch.imported {
                    do { try link.send(book); queued += 1 } catch { continue }
                }
                status = "已导入 \(batch.imported.count) 本，\(queued) 本已加入手表传输队列。"
                if queued < batch.imported.count { status = (status ?? "")+"其余可在书架重新发送。" }
                if !batch.failures.isEmpty {
                    error = batch.failures.prefix(6).joined(separator:"\n")
                }
            }
        }
    }
}

private struct CrownEntry: View {
    @Binding var travel: Double
    @State private var edit = ""
    @State private var editing = false

    private var input: Double? {
        guard let value = Double(edit.replacingOccurrences(of:",",with:".")),
              CrownTravel.accepts(value) else { return nil }
        return value
    }

    var body: some View {
        Button {
            edit = String(format:"%.2f",travel)
            editing = true
        } label: {
            HStack {
                Text("每屏表冠行程")
                Spacer()
                Text(String(format:"%.2f",travel)).monospacedDigit()
                Image(systemName:"pencil")
            }
        }
        .alert("每屏表冠行程",isPresented:$editing) {
            TextField("输入数值",text:$edit).keyboardType(.decimalPad)
            Button("取消",role:.cancel) {}
            Button("保存") { if let value = input { travel = value } }.disabled(input == nil)
        } message: {
            Text("最小 0.25，支持小数。数值越大，每屏要转得越远。")
        }
    }
}
