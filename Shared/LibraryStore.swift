import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [BookSummary] = []
    @Published var error: String?

    init() { reload() }

    func reload() {
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: BookFiles.folder(), includingPropertiesForKeys: nil)
            books = urls.filter { $0.pathExtension == "meta" }.compactMap { url -> BookSummary? in
                guard let data = try? Data(contentsOf:url), let summary = try? JSONDecoder().decode(BookSummary.self,from:data), let bookURL = try? BookFiles.url(summary.id), FileManager.default.fileExists(atPath:bookURL.path) else { return nil }; return summary
            }
                .sorted { $0.importedAt > $1.importedAt }
        } catch { self.error = error.localizedDescription }
    }

    func add(_ book: Book) throws -> URL {
        let url = try BookFiles.save(book)
        reload()
        return url
    }

    func remove(_ book: BookSummary) {
        do {
            try BookFiles.delete(book.id)
            reload()
        } catch { self.error = error.localizedDescription }
    }
}

struct ShelfIndex: Codable, Equatable {
    struct Folder: Codable, Identifiable, Equatable {
        let id: UUID
        var parent: UUID?
        var name: String
        var stamp: Double
        var removed = false
    }
    struct Placement: Codable, Equatable {
        var folder: UUID?
        var stamp: Double
    }
    private(set) var folders = [UUID:Folder]()
    private(set) var locations = [UUID:Placement]()

    func live(_ key: UUID?) -> UUID? {
        guard let id = key, let node = folders[id], !node.removed else { return nil }
        return id
    }
    func name(_ key: UUID?) -> String {
        live(key).flatMap { folders[$0]?.name } ?? "书架"
    }
    func parent(_ key: UUID?) -> UUID? {
        guard let id = key else { return nil }
        return live(folders[id]?.parent)
    }
    func children(_ id: UUID?) -> [Folder] {
        folders.values.filter { !$0.removed && parent($0.id) == live(id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func folder(of book: UUID) -> UUID? { live(locations[book]?.folder) }

    static func cleaned(_ input: String) -> String {
        input.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
    func match(_ title: String, under parent: UUID?) -> UUID? {
        folders.values.first { !$0.removed && self.parent($0.id) == live(parent) &&
            $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }?.id
    }
    @discardableResult mutating func ensure(_ names:[String], under parent:UUID?) -> UUID? {
        var current = live(parent)
        for name in names {
            let title = Self.cleaned(name)
            guard !title.isEmpty else { continue }
            if let folder = match(title,under:current) { current = folder; continue }
            let id = UUID()
            folders[id] = Folder(id:id,parent:current,name:title,stamp:Date().timeIntervalSince1970)
            current = id
        }
        return current
    }
    mutating func rename(_ id: UUID, to input: String) -> Bool {
        let title = Self.cleaned(input)
        guard var node = folders[id], !node.removed, !title.isEmpty else { return false }
        if let existing = match(title,under:node.parent), existing != id { return false }
        node.name = title
        node.stamp = Date().timeIntervalSince1970
        folders[id] = node
        return true
    }
    mutating func place(_ book: UUID, in folder: UUID?, at stamp: Double = Date().timeIntervalSince1970) {
        locations[book] = Placement(folder:live(folder),stamp:stamp)
    }
    mutating func dissolve(_ id: UUID) {
        guard var node = folders[id], !node.removed else { return }
        let stamp = Date().timeIntervalSince1970
        for (key,child) in folders where child.parent == id && !child.removed {
            var moved = child
            moved.parent = node.parent
            moved.stamp = stamp
            folders[key] = moved
        }
        for (key,placement) in locations where placement.folder == id {
            place(key,in:node.parent,at:stamp)
        }
        node.removed = true
        node.stamp = stamp
        folders[id] = node
    }
    mutating func merge(_ other: Self) {
        for (id,entry) in other.folders where entry.stamp > (folders[id]?.stamp ?? -1) {
            folders[id] = entry
        }
        for (id,entry) in other.locations where entry.stamp > (locations[id]?.stamp ?? -1) {
            locations[id] = entry
        }
    }
    static var url: URL { URL.applicationSupportDirectory.appendingPathComponent("ShelfIndex.json") }
    static func load() -> Self {
        guard let data = try? Data(contentsOf:url),
              let value = try? JSONDecoder().decode(Self.self,from:data) else { return Self() }
        return value
    }
    func persist() throws {
        try FileManager.default.createDirectory(at:Self.url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(self).write(to:Self.url,options:.atomic)
    }
}

import SwiftUI

/// Shared navigation and editing, including on watches without the phone nearby.
struct ShelfBrowser: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    @Binding var current: UUID?
    var open: ((BookSummary) -> Void)?
    var send: ((BookSummary) -> Void)?
    @State private var editor: Edit?
    @State private var removing: ShelfIndex.Folder?
    private enum Edit: Identifiable {
        case create, rename(ShelfIndex.Folder), move(BookSummary)
        var id: String {
            switch self {
            case .create: return "new"
            case .rename(let item): return item.id.uuidString
            case .move(let book): return book.id.uuidString
            }
        }
    }
    private var folder: UUID? { link.shelf.live(current) }
    private var books: [BookSummary] { library.books.filter { link.shelf.folder(of:$0.id) == folder } }

    var body: some View {
        Section {
            if let id = folder {
                Button { current = link.shelf.parent(id) } label: {
                    Label("上一级 · "+link.shelf.name(link.shelf.parent(id)),systemImage:"chevron.backward")
                        .lineLimit(1)
                }
            }
            Button { editor = .create } label: { Label("新建文件夹",systemImage:"folder.badge.plus") }
            ForEach(link.shelf.children(folder)) { child in
                Button { current = child.id } label: {
                    HStack {
                        Image(systemName:"folder.fill").foregroundStyle(.orange)
                        Text(child.name).lineLimit(2)
                        Spacer()
                        Image(systemName:"chevron.forward").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .swipeActions(allowsFullSwipe:false) {
                    Button(role:.destructive) { removing = child } label: { Label("移除分类",systemImage:"trash") }
                    Button { editor = .rename(child) } label: { Label("改名",systemImage:"pencil") }.tint(.blue)
                }
            }
        } header: { Text(folder == nil ? "书架" : link.shelf.name(folder)) }
        Section {
            ForEach(books) { book in
                bookRow(book)
                    .swipeActions(allowsFullSwipe:false) {
                        Button(role:.destructive) { library.remove(book) } label: { Label("本机删除",systemImage:"trash") }
                        Button { editor = .move(book) } label: { Label("移动",systemImage:"folder") }.tint(.orange)
                    }
            }
            if books.isEmpty && link.shelf.children(folder).isEmpty {
                Text("这里还没有书籍").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("本层书籍 · \(books.count)") } footer: { Text("左滑书籍可移动，左滑文件夹可改名或移除。").font(.caption2) }
        .sheet(item:$editor) { task in
            switch task {
            case .create: FolderNameForm(link:link,parent:folder,editing:nil)
            case .rename(let node): FolderNameForm(link:link,parent:node.parent,editing:node)
            case .move(let book): MoveBookForm(link:link,book:book,cursor:folder)
            }
        }
        .confirmationDialog("移除分类？书籍和子文件夹将移到上一级。",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing=nil}}),titleVisibility:.visible,presenting:removing) { node in
            Button("移除分类，保留书籍",role:.destructive) {
                var copy = link.shelf
                copy.dissolve(node.id)
                link.updateShelf(copy)
            }
        }
    }

    @ViewBuilder private func bookRow(_ book: BookSummary) -> some View {
        #if os(watchOS)
        Button { open?(book) } label: {
            VStack(alignment:.leading,spacing:2) {
                Text(book.title).lineLimit(2)
                Text(book.format.rawValue.uppercased()).font(.caption2).foregroundStyle(.secondary)
            }
        }
        #else
        VStack(alignment:.leading,spacing:7) {
            Text(book.title).font(.headline)
            Text([book.author,book.format.rawValue.uppercased(),book.format == .pdf ? "\(book.pdfPageCount) 页" : "\(book.chapterCount) 章/段"].filter { !$0.isEmpty }.joined(separator:" · "))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { send?(book) } label: { Label("发送到手表",systemImage:"applewatch.radiowaves.left.and.right") }
                Button { editor = .move(book) } label: { Label("移动",systemImage:"folder") }
            }.buttonStyle(.bordered).controlSize(.small)
        }
        #endif
    }
}

private struct FolderNameForm: View {
    @ObservedObject var link: WatchLink
    let parent: UUID?
    let editing: ShelfIndex.Folder?
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    private var title: String { ShelfIndex.cleaned(name) }
    private var duplicate: Bool {
        if let id = link.shelf.match(title,under:parent) { return id != editing?.id }
        return false
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("文件夹名称",text:$name)
                if duplicate { Text("已有同名文件夹").foregroundStyle(.orange) }
                Button("保存") {
                    var copy = link.shelf
                    if let node = editing { guard copy.rename(node.id,to:title) else { return } }
                    else { copy.ensure([title],under:parent) }
                    link.updateShelf(copy)
                    dismiss()
                }.disabled(title.isEmpty || duplicate)
                Button("取消",role:.cancel) { dismiss() }
            }
            .navigationTitle(editing == nil ? "新建文件夹" : "重命名")
            .onAppear { name = editing?.name ?? "" }
        }
    }
}

private struct MoveBookForm: View {
    @ObservedObject var link: WatchLink
    let book: BookSummary
    @State var cursor: UUID?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Text("目标 · "+link.shelf.name(cursor)).font(.footnote)
                Button("移到这里") {
                    var copy = link.shelf
                    copy.place(book.id,in:cursor)
                    link.updateShelf(copy)
                    dismiss()
                }
                if let id = cursor {
                    Button { cursor = link.shelf.parent(id) } label: { Label("上一级",systemImage:"chevron.backward") }
                }
                ForEach(link.shelf.children(cursor)) { node in
                    Button { cursor = node.id } label: { Label(node.name,systemImage:"folder") }
                }
                Button("取消",role:.cancel) { dismiss() }
            }.navigationTitle("移动书籍")
        }
    }
}
