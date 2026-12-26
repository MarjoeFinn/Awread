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
    @State private var encoding = TXTEncoding.automatic
    @State private var status: String?
    @State private var error: String?
    @State private var config = ReaderSettings.load()

    private var bookTypes: [UTType] {
        [.plainText, .pdf, UTType(filenameExtension: "epub") ?? .data]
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
                            importing = true
                        } label: {
                            Label(busy ? "正在处理文件" : "导入 EPUB / TXT / PDF", systemImage: "folder.badge.plus")
                        }.disabled(busy)
                        if busy { ProgressView() }
                        if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    } header: { Text("文件传输") } footer: {
                        Text("文件通过 WatchConnectivity 保存到手表本地。同步完成后，手机无需在身边。")
                    }

                    Section("本地书架") {
                        if library.books.isEmpty { ContentUnavailableView("还没有书籍", systemImage: "books.vertical", description: Text("上方选择小说或 PDF 导入。")) }
                        ForEach(library.books) { book in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(book.title).font(.headline)
                                Text(info(book)).font(.caption).foregroundStyle(.secondary)
                                Button { sync(book) } label: { Label("发送到手表", systemImage: "applewatch.radiowaves.left.and.right") }
                                    .buttonStyle(.bordered)
                                if book.format == .pdf {
                                    Button { reflow(book) } label: {
                                        Label("生成手表文字版", systemImage:"text.viewfinder")
                                    }.buttonStyle(.bordered).disabled(busy)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) { library.remove(book) } label: { Label("从手机删除", systemImage: "trash") }.disabled(busy)
                            }
                        }
                    }
                }
                .navigationTitle("腕阅 · 管理")
                .fileImporter(isPresented: $importing, allowedContentTypes: bookTypes, allowsMultipleSelection: true, onCompletion: importFiles)
            }
            .tabItem { Label("书架", systemImage: "books.vertical") }

            NavigationStack {
                Form {
                    Section("阅读排版") {
                        Picker("字体", selection: $config.font) {
                            ForEach(ReaderFont.allCases) { Text($0.rawValue).tag($0) }
                        }
                        control("字号", value: $config.fontSize, range: 11...28, step: 1)
                        control("行距", value: $config.lineSpacing, range: 0...12, step: 1)
                        control("段距", value: $config.paragraphSpacing, range: 0...18, step: 1)
                        control("字距", value: $config.characterSpacing, range: 0...3, step: 0.5)
                        control("页边距", value: $config.margin, range: 0...16, step: 1)
                        Toggle("粗体", isOn: $config.bold)
                        Picker("对齐", selection: $config.alignment) { ForEach(ReaderAlignment.allCases) { Text($0.rawValue).tag($0) } }
                        Picker("主题", selection: $config.theme) { ForEach(ReaderTheme.allCases) { Text($0.rawValue).tag($0) } }
                    }
                    Section("手表操作") {
                        Toggle("双指互点 / 双捏合：下一页", isOn: $config.doubleTap)
                        Toggle("表冠翻页", isOn: $config.crownPageTurn)
                        if config.crownPageTurn {
                            Picker("表冠翻页速度", selection: $config.pageTurnSpeed) {
                                ForEach(CrownSpeed.allCases) { Text($0.rawValue).tag($0) }
                            }
                            Text("一次一屏需停转后再翻。连续转动时，慢速、中速、快速的最短间隔分别为 0.8、0.45、0.25 秒。手表菜单里选「跟随手机」即可同步。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Toggle("显示顶部进度", isOn: $config.showProgress)
                        Button("立即同步设置") { link.updateSettings(config) }
                        Button("恢复默认") { config = ReaderSettings() }
                    }
                    Section {
                        Text("点手表左上角回书架，点中央看目录。PDF 默认裁边并按屏宽分段。手机书架可生成独立文字版，扫描页使用本机识别，可能有错字或遗漏，原版会保留。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("阅读设置")
                .onChange(of: config) { _, value in link.updateSettings(value) }
            }
            .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .onChange(of: link.error) { _, value in if let value { error = value; link.error = nil } }
        .onChange(of: library.error) { _, value in if let value { error = value; library.error = nil } }
        .alert("提示", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func info(_ book: BookSummary) -> String {
        let author = book.author.isEmpty ? "" : book.author + " · "
        if book.format == .pdf { return author + "PDF · \(book.pdfPageCount) 页" }
        return author + book.format.rawValue.uppercased() + " · \(book.chapterCount) 章/段"
    }
    private func control(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading) {
            HStack { Text(label); Spacer(); Text(String(format: step == 1 ? "%.0f" : "%.1f", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: value, in: range, step: step)
        }
    }

    private func reflow(_ summary: BookSummary) {
        busy = true
        status = "正在生成文字版…"
        Task { @MainActor in
            defer { busy = false }
            do {
                let copy = try await Task.detached(priority:.userInitiated) {
                    try PDFText.reflow(summary) { index,total in
                        DispatchQueue.main.async { status = "本机识别 \(index)/\(total) 页" }
                    }
                }.value
                _ = try library.add(copy)
                status = "文字版已生成，原 PDF 已保留。"
                sync(copy.summary)
            } catch {
                status = "未能生成文字版，原 PDF 已保留。"
                self.error = error.localizedDescription
            }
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
            let selected = encoding
            busy = true
            Task { @MainActor in
                var failures: [String] = []; var successes = 0
                for url in urls {
                    do {
                        let book = try await Task.detached(priority: .userInitiated) {
                            try BookImporter.load(url, txtEncoding: selected)
                        }.value
                        _ = try library.add(book); successes += 1
                        do { try link.send(book.summary) }
                        catch { failures.append(book.title + "：已导入手机，等待手动同步") }
                    } catch { failures.append(url.lastPathComponent + "：" + error.localizedDescription) }
                }
                status = "已导入 \(successes) 本。"
                if !failures.isEmpty { error = failures.joined(separator: "\n") }
                busy = false
            }
        }
    }
}
