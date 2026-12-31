import SwiftUI
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Imported artwork is a small phone-only sidecar. Older books are read on
/// demand, one at a time, and TXT never needs to load its text for display.
actor ShelfCovers {
    static let shared = ShelfCovers()
    private let cache = NSCache<NSUUID,UIImage>()
    init() { cache.totalCostLimit = 16*1024*1024 }

    nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:360,
            kCGImageSourceShouldCacheImmediately:true
        ] as CFDictionary)
    }
    nonisolated static func store(_ data: Data, for id: UUID) {
        if let image = thumbnail(data), let url = try? BookFiles.coverURL(id) {
            try? UIImage(cgImage:image).jpegData(compressionQuality:0.83)?.write(to:url,options:.atomic)
        }
    }
    nonisolated static func artwork(_ book: Book) -> CGImage? {
        if let pdf = book.pdf, let provider = CGDataProvider(data:pdf as CFData),
           let doc = CGPDFDocument(provider), let page = doc.page(at:1) {
            return PageRaster.pdf(page,maxPixels:360)
        }
        for chapter in book.chapters {
            for block in chapter.blocks {
                if let key = block.assetID, let data = book.assets[key], let image = thumbnail(data) { return image }
            }
        }
        return nil
    }
    func image(_ item: BookSummary) -> UIImage? {
        guard !Task.isCancelled, item.format != .txt else { return nil }
        if let image = cache.object(forKey:item.id as NSUUID) { return image }
        return autoreleasepool { () -> UIImage? in
            guard let url = try? BookFiles.coverURL(item.id) else { return nil }
            let image: UIImage
            if let bytes = try? Data(contentsOf:url) {
                guard !bytes.isEmpty, let cg = Self.thumbnail(bytes) else { return nil }
                image = UIImage(cgImage:cg)
            } else {
                guard !Task.isCancelled, let book = try? BookFiles.read(BookFiles.url(item.id)) else { return nil }
                guard let cg = Self.artwork(book) else {
                    if !Task.isCancelled { try? Data().write(to:url,options:.atomic) }
                    return nil
                }
                image = UIImage(cgImage:cg)
                if !Task.isCancelled { try? image.jpegData(compressionQuality:0.83)?.write(to:url,options:.atomic) }
            }
            cache.setObject(image,forKey:item.id as NSUUID,cost:Int(image.size.width*image.size.height*4))
            return image
        }
    }
    func remove(_ ids:Set<UUID>) -> Set<UUID> {
        for id in ids { cache.removeObject(forKey:id as NSUUID) }
        return BookFiles.deleteBatch(ids)
    }
}

private struct CoverTile: View {
    let book: BookSummary
    var small = false
    @State private var image: UIImage?
    private var color: Color {
        let tones: [Color] = [Color(red:0.10,green:0.34,blue:0.34),.indigo,
            Color(red:0.54,green:0.25,blue:0.15),Color(red:0.25,green:0.32,blue:0.46),.purple]
        return tones[Int(book.id.uuid.0) % tones.count]
    }
    var body: some View {
        Rectangle().fill(color.gradient).aspectRatio(0.7,contentMode:.fit)
            .overlay {
                if let image {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:.infinity).background(.white)
                } else if small {
                    Image(systemName:"book.closed").foregroundStyle(.white)
                } else {
                    VStack(alignment:.leading,spacing:8) {
                        Text(book.format.rawValue.uppercased()).font(.caption2.bold()).tracking(1)
                        Rectangle().frame(height:1).opacity(0.55)
                        Text(book.title).font(.system(.headline,design:.serif)).lineLimit(4).minimumScaleFactor(0.7)
                        Spacer(minLength:0)
                        if !book.author.isEmpty { Text(book.author).font(.caption2).lineLimit(1) }
                    }.foregroundStyle(.white).padding(12)
                }
            }
            .overlay(alignment:.leading) { Rectangle().fill(.black.opacity(0.08)).frame(width:small ? 3 : 6) }
            .clipShape(RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).stroke(.primary.opacity(0.1)))
            .shadow(color:.black.opacity(0.12),radius:3,y:2)
            .accessibilityHidden(true)
            .task(id:book.id) {
                image = nil
                if book.format == .txt { return }
                let result = await ShelfCovers.shared.image(book)
                if !Task.isCancelled { image = result }
            }
    }
}

enum ShelfOrder: String, CaseIterable, Identifiable {
    case added = "最近导入", title = "按书名", author = "按作者"
    var id: String { rawValue }
}

/// One result set drives both layouts and the select-all action.
struct ShelfResults {
    let books: [BookSummary]
    let paths: [UUID:String]
    let counts: [UUID:Int]
    let recursive: Bool
    let ids: Set<UUID>

    init(all:[BookSummary], index:ShelfIndex, current:UUID?, query:String, includeChildren:Bool, order:ShelfOrder) {
        let words = query.split(whereSeparator:{ $0.isWhitespace }).map(String.init)
        let deep = includeChildren || !words.isEmpty
        recursive = deep
        let root = index.live(current)
        var paths = [UUID:String](), counts = [UUID:Int]()
        var branches = [UUID:[ShelfIndex.Folder]]()
        var found = [BookSummary]()
        for book in all where !index.deleted.contains(book.id) {
            let id = index.folder(of:book.id)
            var path = ""
            if let id {
                if branches[id] == nil {
                    let nodes = index.lineage(id)
                    branches[id] = nodes
                    paths[id] = nodes.map(\.name).joined(separator:" / ")
                }
                let nodes = branches[id] ?? []
                for node in nodes { counts[node.id,default:0] += 1 }
                if let root, !nodes.contains(where:{ $0.id == root }) { continue }
                path = paths[id] ?? ""
            } else if root != nil { continue }
            if !deep && id != root { continue }
            if !words.isEmpty {
                let fields = [book.title,book.author,book.format.rawValue,path]
                guard words.allSatisfy({ word in fields.contains { $0.localizedStandardContains(word) } }) else { continue }
            }
            found.append(book)
        }
        if order != .added {
            found.sort { a,b in
                if order == .author && a.author != b.author {
                    return a.author.localizedStandardCompare(b.author) == .orderedAscending
                }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
        self.paths = paths
        self.counts = counts
        books = found
        ids = Set(found.map(\.id))
    }
}

// Swift collections keep their backing storage until the data actually changes.
// Avoid traversing and sorting thousands of books on every checkmark or WC update.
private final class ShelfResultCache {
    private struct Input: Equatable {
        let all: [BookSummary]
        let index: ShelfIndex
        let current: UUID?
        let query: String
        let includeChildren: Bool
        let order: ShelfOrder
    }
    private var last: Input?
    private var result: ShelfResults?
    func resolve(all:[BookSummary], index:ShelfIndex, current:UUID?, query:String, includeChildren:Bool, order:ShelfOrder) -> ShelfResults {
        let input = Input(all:all,index:index,current:current,query:query,includeChildren:includeChildren,order:order)
        if last == input, let result { return result }
        let value = ShelfResults(all:all,index:index,current:current,query:query,includeChildren:includeChildren,order:order)
        last = input
        result = value
        return value
    }
}

private enum ShelfSheet: Identifiable {
    case create, rename(ShelfIndex.Folder), move(Set<UUID>), delete(Set<UUID>, ShelfIndex.Branch? = nil)
    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let item): return item.id.uuidString
        case .move: return "move"
        case .delete: return "delete"
        }
    }
}

struct PhoneShelf: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    @AppStorage("shelf.grid") private var grid = false
    @AppStorage("shelf.automaticTransfer") private var autoSend = true
    @AppStorage("shelf.order") private var order = ShelfOrder.added
    @State private var query = ""
    @State private var resultCache = ShelfResultCache()
    @State private var current: UUID?
    @State private var subtree = false
    @State private var selecting = false
    @State private var selected = Set<UUID>()
    @State private var booksOnly = false
    @State private var selectedFolders = Set<UUID>()
    @State private var sheet: ShelfSheet?
    @State private var removing: ShelfIndex.Folder?
    @State private var importing = false
    @State private var folderPicker = false
    @State private var encoding = TXTEncoding.automatic
    @State private var busy = false
    @State private var importJob: Task<BookBatch,Never>?
    @State private var importID: UUID?
    @State private var status: String?
    @State private var error: String?
    private var folder: UUID? { link.shelf.live(current) }
    private var bookTypes: [UTType] {
        if folderPicker { return [.folder] }
        return [.plainText,.pdf,.archive,.zip] + ["epub","txt","rar","7z","tar","gz","tgz","bz2","xz"].compactMap { UTType(filenameExtension:$0) }
    }

    var body: some View {
        NavigationStack {
            shelfPage
                .fileImporter(isPresented:$importing,allowedContentTypes:bookTypes,allowsMultipleSelection:true,onCompletion:importFiles)
                .sheet(item:$sheet) { item in sheetBody(item) }
                .alert("书架",isPresented:showingError) {
                    Button("好") { error = nil }
                } message: { Text(error ?? "") }
        }
    }

    private var showingError: Binding<Bool> {
        Binding(get:{ error != nil },set:{ if !$0 { error = nil } })
    }

    private var shelfPage: some View {
        let result = resultCache.resolve(all:library.books,index:link.shelf,current:folder,query:query,includeChildren:selecting ? booksOnly : subtree,order:order)
        let title = selecting ? selectionTitle(result) : link.shelf.name(folder)
        return VStack(spacing:0) {
            pathBar
            searchBar
            if busy || status != nil { notice }
            content(result)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { controls(result) }
        .safeAreaInset(edge:.bottom) { if selecting { actionBar(result) } }
        .onChange(of:query) { _,_ in clearChecks() }
        .onChange(of:folder) { _,_ in clearChecks() }
        .onChange(of:link.shelf) { _,_ in selectedFolders.formIntersection(visibleFolders) }
        .onChange(of:result.ids) { _,ids in selected.formIntersection(ids) }
    }

    @ViewBuilder private func sheetBody(_ item: ShelfSheet) -> some View {
        switch item {
        case .create:
            FolderNameForm(link:link,parent:folder,editing:nil)
        case .rename(let node):
            FolderNameForm(link:link,parent:node.parent,editing:node)
        case .move(let ids):
            ArrangeBooks(link:link,ids:ids,cursor:folder) {
                finishSelection()
                status = "已移动 \(ids.count) 本"
            }
        case .delete(let ids, let branch):
            DeleteBooksPanel(count:ids.count,branch:branch) { both in
                sheet = nil
                remove(ids,everywhere:both,branch:branch)
            }
        }
    }

    private var pathBar: some View {
        HStack(spacing:10) {
            if let folder {
                Button { enter(link.shelf.parent(folder)) } label: {
                    Image(systemName:"chevron.backward").frame(width:28,height:32)
                }.accessibilityLabel("上一级")
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:7) {
                        Button("书架") { enter(nil) }
                        ForEach(link.shelf.lineage(folder)) { item in
                            Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                            Button(item.name) { enter(item.id) }.id(item.id)
                        }
                    }.font(.subheadline).lineLimit(1)
                }
                .onChange(of:folder,initial:true) { _,id in if let id { proxy.scrollTo(id,anchor:.trailing) } }
            }
            Button { grid.toggle() } label: {
                Image(systemName:grid ? "list.bullet" : "square.grid.2x2").frame(width:36,height:36)
            }.accessibilityLabel(grid ? "切换到列表" : "切换到封面")
        }.padding(.horizontal,16).padding(.vertical,4).background(.bar)
    }

    private var searchBar: some View {
        HStack {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索书名、作者、目录或格式",text:$query)
                .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }
                    .foregroundStyle(.secondary).accessibilityLabel("清除搜索")
            }
        }.padding(10).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12))
            .padding(.horizontal,16).padding(.top,6)
    }

    private var notice: some View {
        HStack {
            if busy { ProgressView().controlSize(.small) }
            Text(status ?? "正在处理…").font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
            if let job = importJob {
                Button("停止",role:.destructive) {
                    importID = nil
                    job.cancel()
                    status = "正在停止，保留已导入的书…"
                }.disabled(importID == nil)
            } else if !busy {
                Button { status = nil } label: { Image(systemName:"xmark.circle.fill") }.accessibilityLabel("关闭提示")
            }
        }.foregroundStyle(.secondary).padding(.horizontal).padding(.vertical,8)
    }

    @ToolbarContentBuilder private func controls(_ result: ShelfResults) -> some ToolbarContent {
        ToolbarItem(placement:.topBarLeading) {
            if selecting {
                let folders = visibleFolders
                let all = selected == result.ids && selectedFolders == folders
                Button(all ? "取消全选" : "全选") {
                    selected = all ? [] : result.ids
                    selectedFolders = all ? [] : folders
                }.disabled(busy || (result.ids.isEmpty && folders.isEmpty))
            } else {
                Menu {
                    Picker("显示方式",selection:$grid) {
                        Label("列表",systemImage:"list.bullet").tag(false)
                        Label("封面",systemImage:"square.grid.2x2").tag(true)
                    }
                    Picker("排序",selection:$order) {
                        ForEach(ShelfOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("包含子目录",isOn:$subtree)
                    Toggle("导入后自动发送到手表",isOn:$autoSend)
                    Picker("TXT 编码",selection:$encoding) {
                        ForEach(TXTEncoding.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: { Image(systemName:"slider.horizontal.3") }.accessibilityLabel("书架选项")
            }
        }
        ToolbarItemGroup(placement:.topBarTrailing) {
            if !selecting {
                Menu {
                    Button { folderPicker = false; importing = true } label: { Label("导入书籍或压缩包",systemImage:"doc.badge.plus") }
                    Button { folderPicker = true; importing = true } label: { Label("导入整个文件夹",systemImage:"folder.badge.plus") }
                    Button { sheet = .create } label: { Label("新建文件夹",systemImage:"folder") }
                    Toggle("导入后自动发送到手表",isOn:$autoSend)
                    Text("导入到 · "+link.shelf.name(folder))
                    Text("单个压缩包最大 60 GiB")
                } label: { Image(systemName:"plus") }.disabled(busy).accessibilityLabel("导入与新建")
            }
            Button(selecting ? "完成" : "选择") {
                if selecting { finishSelection() } else { selecting = true }
            }.disabled(busy || (!selecting && result.ids.isEmpty && link.shelf.children(folder).isEmpty))
        }
    }

    private func selectionTitle(_ result:ShelfResults) -> String {
        guard !selectedFolders.isEmpty else { return "已选 \(selected.count) 本" }
        let count = selectedFolders.reduce(selected.count) { $0 + (result.counts[$1] ?? 0) }
        return "\(selectedFolders.count) 个分类 · 共 \(count) 本"
    }

    private var visibleFolders: Set<UUID> {
        query.allSatisfy({ $0.isWhitespace }) && !booksOnly ? Set(link.shelf.children(folder).map(\.id)) : []
    }

    private func actionBar(_ result: ShelfResults) -> some View {
        let ids = selected.intersection(result.ids)
        return HStack {
            if selectedFolders.isEmpty {
                Button { transmit(result.books.filter { ids.contains($0.id) }) } label: { Label("发送",systemImage:"applewatch") }
                Spacer()
                Button { sheet = .move(ids) } label: { Label("移动",systemImage:"folder") }
            } else {
                Text("包含所选分类下的全部书籍和子目录").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role:.destructive) {
                if selectedFolders.isEmpty { sheet = .delete(ids) }
                else if let branch = deletionPlan(selectedFolders) {
                    sheet = .delete(ids.union(branch.onPhone),branch)
                }
            } label: { Label("删除",systemImage:"trash") }
        }.disabled((ids.isEmpty && selectedFolders.isEmpty) || busy).padding().background(.regularMaterial)
    }

    private func deletionPlan(_ roots:Set<UUID>) -> ShelfIndex.Branch? {
        link.shelf.branch(roots,localBooks:Set(library.books.map(\.id)))
    }

    private func content(_ result: ShelfResults) -> some View {
        let children = link.shelf.children(folder)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    HStack {
                        Image(systemName:"applewatch")
                        Text(link.state)
                        Spacer()
                        if link.transferring > 0 { Text("\(link.transferring) 项待同步") }
                    }.font(.caption).foregroundStyle(.secondary).padding(.vertical,12).id("top")
                    if selecting && !children.isEmpty && query.isEmpty {
                        Picker("选择范围",selection:$booksOnly) {
                            Text("分类和本层书籍").tag(false)
                            Text("仅书籍（含子目录）").tag(true)
                        }.pickerStyle(.segmented).padding(.bottom,8)
                        .onChange(of:booksOnly) { _,_ in clearChecks() }
                    }
                    if !result.recursive {
                        ForEach(children) { node in folderRow(node,result:result) }
                    }
                    HStack {
                        Text(query.isEmpty ? (result.recursive ? "含子目录" : "本层书籍") : "搜索结果 · 含子目录")
                            .font(.headline)
                        Text("\(result.books.count)").foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if !children.isEmpty && query.isEmpty && !selecting {
                            Button(subtree ? "仅看本层" : "含子目录") {
                                selected.removeAll()
                                subtree.toggle()
                            }.font(.subheadline)
                        }
                    }.padding(.vertical,14)
                    if result.books.isEmpty {
                        if result.recursive || children.isEmpty {
                            ContentUnavailableView(query.isEmpty ? "这里还没有书" : "没有匹配的书",
                                systemImage:query.isEmpty ? "books.vertical" : "magnifyingglass",
                                description:Text(!query.isEmpty ? "请尝试其他关键词。" : (children.isEmpty ? "点右上角加号导入文件夹或压缩包。" : "点「含子目录」管理下级文件夹的书。")))
                        }
                    } else if grid {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:100,maximum:156),spacing:16)],alignment:.leading,spacing:18) {
                            ForEach(result.books) { book in
                                card(book,path:displayPath(book,result))
                            }
                        }
                    } else {
                        ForEach(result.books) { book in
                            row(book,path:displayPath(book,result))
                            Divider()
                        }
                    }
                }.padding(.horizontal,16).padding(.bottom,22)
            }
            .scrollDismissesKeyboard(.immediately)
            .onChange(of:folder) { _,_ in proxy.scrollTo("top",anchor:.top) }
            .onChange(of:query) { _,_ in proxy.scrollTo("top",anchor:.top) }
            .onChange(of:subtree) { _,_ in proxy.scrollTo("top",anchor:.top) }
            .confirmationDialog("移除分类后，书籍和子文件夹会移到上一级。",isPresented:Binding(get:{removing != nil},set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { node in
                Button("移除分类，保留书籍",role:.destructive) {
                    var copy = link.shelf
                    copy.dissolve(node.id)
                    link.updateShelf(copy)
                }
            }
        }
    }

    private func displayPath(_ item: BookSummary,_ result: ShelfResults) -> String? {
        guard result.recursive else { return nil }
        guard let id = link.shelf.folder(of:item.id) else { return "书架" }
        return result.paths[id]
    }

    private func folderRow(_ node:ShelfIndex.Folder,result:ShelfResults) -> some View {
        let count = result.counts[node.id] ?? 0
        return HStack {
            Button {
                if selecting {
                    if !selectedFolders.insert(node.id).inserted { selectedFolders.remove(node.id) }
                } else { enter(node.id) }
            } label: {
                HStack(spacing:12) {
                    if selecting { checkmark(selectedFolders.contains(node.id)) }
                    Image(systemName:"folder.fill").font(.title2).foregroundStyle(.orange)
                    Text(node.name).lineLimit(2)
                    Spacer()
                    Text("\(count) 本").font(.subheadline).foregroundStyle(.secondary)
                    if !selecting { Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !selecting {
                Menu {
                    Button { selecting = true; selectedFolders = [node.id] } label: {
                        Label("选择整个分类",systemImage:"checkmark.circle")
                    }
                    Button { sheet = .rename(node) } label: { Label("重命名",systemImage:"pencil") }
                    Button(role:.destructive) { removing = node } label: { Label("移除分类，保留书籍",systemImage:"folder.badge.minus") }
                    Button(role:.destructive) {
                        if let branch = deletionPlan([node.id]) { sheet = .delete(branch.onPhone,branch) }
                    } label: { Label("删除整个分类",systemImage:"trash") }
                } label: { Image(systemName:"ellipsis").frame(width:36,height:44) }
                .disabled(busy).accessibilityLabel(node.name+"的管理选项")
            }
        }.padding(.vertical,3)
    }

    private func mark(_ book: BookSummary) -> some View { checkmark(selected.contains(book.id)) }
    private func checkmark(_ checked:Bool) -> some View {
        Image(systemName:checked ? "checkmark.circle.fill" : "circle")
            .font(.title2).foregroundStyle(checked ? Color.accentColor : Color.secondary)
            .background(Circle().fill(.background)).accessibilityLabel(checked ? "已选" : "未选")
    }

    @ViewBuilder private func bookActions(_ book:BookSummary) -> some View {
        Button { transmit([book]) } label: { Label("发送到手表",systemImage:"applewatch") }
        Button { sheet = .move([book.id]) } label: { Label("移动",systemImage:"folder") }
        Button { enter(link.shelf.folder(of:book.id)) } label: { Label("打开所在目录",systemImage:"folder.fill") }
        Button(role:.destructive) { sheet = .delete([book.id]) } label: { Label("删除",systemImage:"trash") }
    }
    private func info(_ book:BookSummary,path:String?) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(book.title).font(grid ? .subheadline.weight(.medium) : .headline).lineLimit(2)
            Text([book.author, book.format.rawValue.uppercased()].filter { !$0.isEmpty }.joined(separator:" · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let path {
                Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(2).truncationMode(.head)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    @ViewBuilder private func row(_ book: BookSummary,path:String?) -> some View {
        if selecting {
            Button { toggle(book.id) } label: {
                HStack(spacing:12) {
                    mark(book)
                    CoverTile(book:book,small:true).frame(width:40,height:58)
                    info(book,path:path)
                }.padding(.vertical,10).contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else {
            Menu { bookActions(book) } label: {
                HStack(spacing:12) {
                    CoverTile(book:book,small:true).frame(width:40,height:58)
                    info(book,path:path)
                    Image(systemName:"ellipsis").foregroundStyle(Color.accentColor).frame(width:36,height:44)
                }.foregroundStyle(.primary).padding(.vertical,10).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(busy)
        }
    }

    private func tile(_ book:BookSummary,path:String?) -> some View {
        VStack(alignment:.leading,spacing:8) {
            CoverTile(book:book).overlay(alignment:.topTrailing) {
                if selecting { mark(book).padding(6) }
            }
            info(book,path:path)
        }.contentShape(Rectangle())
    }
    @ViewBuilder private func card(_ book: BookSummary,path:String?) -> some View {
        if selecting {
            Button { toggle(book.id) } label: { tile(book,path:path) }.buttonStyle(.plain)
        } else {
            Menu { bookActions(book) } label: { tile(book,path:path).foregroundStyle(.primary) }
                .buttonStyle(.plain).disabled(busy)
        }
    }

    private func toggle(_ id:UUID) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
    private func clearChecks() { selected.removeAll(); selectedFolders.removeAll() }
    private func finishSelection() { clearChecks(); booksOnly = false; selecting = false }
    private func enter(_ id:UUID?) {
        finishSelection()
        current = id
        subtree = false
        query = ""
    }
    private func remove(_ ids:Set<UUID>,everywhere:Bool,branch:ShelfIndex.Branch?) {
        guard !busy, !ids.isEmpty || branch != nil else { return }
        var copy = link.shelf
        if let branch {
            guard deletionPlan(Set(branch.roots.keys)) == branch else {
                error = "分类内容已发生变化，请重新选择。"
                return
            }
            copy.removeBranch(branch,everywhere:everywhere)
        }
        if everywhere { copy.eraseEverywhere(ids.subtracting(branch?.books ?? [])) }
        guard link.updateShelf(copy,publish:everywhere) else { return }
        link.cancelSending(ids.union(branch?.books ?? []))
        finishSelection()
        busy = true
        status = "正在删除 \(ids.count) 本…"
        Task { @MainActor in
            let failed = await ShelfCovers.shared.remove(ids)
            library.forget(ids.subtracting(failed))
            let prefix = branch.map { "已删除 \($0.nodes.count) 个文件夹。" } ?? ""
            status = prefix+"手机已删除 \(ids.count-failed.count) 本。" + (everywhere ? "手表将在连接后同步删除。" : "手表已有副本保留。")
            if !failed.isEmpty { error = "\(failed.count) 本清理失败，请检查存储空间后重试。" }
            busy = false
        }
    }

    private func transmit(_ books:[BookSummary]) {
        guard !books.isEmpty, !busy else { return }
        finishSelection()
        busy = true
        Task { @MainActor in
            await enqueue(books,prefix:"")
            busy = false
        }
    }
    @MainActor private func enqueue(_ books:[BookSummary],prefix:String) async {
        var sent = 0
        for (i,book) in books.enumerated() {
            do { try link.send(book,refresh:false); sent += 1 }
            catch ReaderError.unpaired { break }
            catch ReaderError.notActivated { break }
            catch { continue }
            if i % 20 == 0 {
                status = prefix+"正在加入手表队列 \(sent)/\(books.count)"
                await Task.yield()
            }
        }
        link.refreshTransfers()
        status = prefix+"\(sent) 本已加入手表传输队列。" + (sent == books.count ? "" : "其余可选择后重新发送。")
    }

    private func importFiles(_ result:Result<[URL],Error>) {
        switch result {
        case .failure(let e): error = e.localizedDescription
        case .success(let urls):
            let destination = folder, selectedEncoding = encoding, shouldSend = autoSend
            busy = true
            status = "正在整理目录并导入书籍…"
            Task { @MainActor in
                defer { busy = false }
                let journal: ImportJournal
                do { journal = try ImportJournal(destination:destination) }
                catch {
                    self.error = error.localizedDescription
                    status = "无法创建导入记录，请检查手机空间。"
                    return
                }
                let token = UUID()
                importID = token
                let job = Task.detached(priority:.userInitiated) { () -> BookBatch in
                    var batch = BookBatch(encoding:selectedEncoding)
                    batch.load(urls,journal:journal) { entries,books,bytes in
                        let size = ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
                        Task { @MainActor in
                            guard importID == token else { return }
                            status = "已扫描 \(entries) 项 · 已导入 \(books) 本 · 已提取 \(size)"
                        }
                    }
                    return batch
                }
                importJob = job
                let batch = await job.value
                importID = nil
                importJob = nil
                status = "正在保存目录…"
                var index = link.shelf
                index.importTree(batch.directories,books:batch.imported,under:destination)
                // Import is phone-local. Book transfers carry their own path.
                guard link.updateShelf(index,publish:false) else {
                    status = "目录保存失败，已写入的 \(batch.imported.count) 本将在下次启动时尝试恢复。"
                    return
                }
                journal.finish()
                let added = batch.imported.map { $0.0 }
                library.insertSummaries(added)
                enter(destination)
                let note = (batch.stopped || job.isCancelled ? "已停止。" : "") + "已导入 \(added.count) 本。"
                if shouldSend && !added.isEmpty && !batch.stopped && !job.isCancelled {
                    if batch.needsManualTransfer {
                        status = note + "本批较大，已保存在手机。请分批选择书籍发送到手表。"
                    } else { await enqueue(added,prefix:note) }
                } else { status = note }
                if !batch.failures.isEmpty {
                    error = "共 \(batch.failureCount) 条提示\n" + batch.failures.prefix(6).joined(separator:"\n")
                }
            }
        }
    }
}

private struct ArrangeBooks: View {
    @ObservedObject var link: WatchLink
    let ids:Set<UUID>
    @State var cursor:UUID?
    var completed:() -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("移动 \(ids.count) 本到这里") {
                        var copy = link.shelf
                        for id in ids { copy.place(id,in:cursor) }
                        guard link.updateShelf(copy) else { return }
                        completed()
                        dismiss()
                    }
                } header: {
                    Text((["书架"]+link.shelf.lineage(cursor).map(\.name)).joined(separator:" / "))
                }
                Button { creating = true } label: { Label("新建文件夹",systemImage:"folder.badge.plus") }
                if let id = cursor {
                    Button { cursor = link.shelf.parent(id) } label: { Label("上一级",systemImage:"chevron.backward") }
                }
                ForEach(link.shelf.children(cursor)) { node in
                    Button { cursor = node.id } label: { Label(node.name,systemImage:"folder") }
                }
            }.navigationTitle("移动书籍")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
            .sheet(isPresented:$creating) { FolderNameForm(link:link,parent:cursor,editing:nil) }
        }
    }
}

private struct DeleteBooksPanel: View {
    let count: Int
    let branch: ShelfIndex.Branch?
    let confirm: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let branch {
                    Section {
                        Text(branch.roots.values.map(\.name).sorted().prefix(4).joined(separator:"、") + (branch.roots.count > 4 ? "…" : ""))
                        Text("包含子目录，共 \(branch.nodes.count) 个文件夹，手机上有 \(count) 本书。")
                        if branch.books.count > branch.onPhone.count {
                            Text("双端删除还会清除该分类下另 \(branch.books.count - branch.onPhone.count) 条已同步的书籍记录及对应手表副本。")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                Section {
                    Button(role:.destructive) { confirm(false) } label: {
                        Label("仅从手机删除",systemImage:"iphone")
                    }
                } footer: {
                    Text("保留手表中已有的副本，取消这些书尚未完成的发送。")
                }
                Section {
                    Button(role:.destructive) { confirm(true) } label: {
                        Label("从手机和手表删除",systemImage:"trash")
                    }
                } footer: {
                    Text("同时删除两端的书籍及阅读记录。手表离线时，重新连接后同步删除。")
                }
                Text(branch == nil ? "保留原始文件和分类。" : "删除所选分类及所有子目录。保留「文件」中的原始文件。").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(branch == nil ? "删除选中的 \(count) 本书？" : "删除分类及其内容？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents(branch == nil ? [.medium,.large] : [.large])
        .presentationDragIndicator(.visible)
    }
}
