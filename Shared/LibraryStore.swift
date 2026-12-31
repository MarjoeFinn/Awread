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

    func insertSummaries(_ added:[BookSummary]) {
        guard !added.isEmpty else { return }
        books.insert(contentsOf:added.sorted { $0.importedAt > $1.importedAt },at:0)
    }

    func forget(_ ids: Set<UUID>) {
        books.removeAll { ids.contains($0.id) }
    }

    @discardableResult func remove(_ book: BookSummary) -> Bool {
        do {
            try BookFiles.delete(book.id)
            forget([book.id])
            return true
        } catch { self.error = error.localizedDescription; return false }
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

    // Optional for B11/B12 indexes. A new import always has a fresh UUID.
    private var deletedIDs: Set<UUID>?
    var deleted: Set<UUID> { deletedIDs ?? [] }
    mutating func eraseEverywhere(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        deletedIDs = deleted.union(ids)
        for id in ids { locations.removeValue(forKey:id) }
    }

    // Keep these IDs on the phone only. The watch retains the original paths.
    private var localFolders: Set<UUID>?
    var forTransfer: Self {
        var copy = self
        copy.localFolders = nil
        copy.watchCreated = nil
        copy.installedOnWatch = nil
        return copy
    }
    // Only explicit watch creations may be browsed without an installed book.
    // These local flags never participate in merging the paired index.
    private var watchCreated: Set<UUID>?
    private(set) var installedOnWatch: Set<UUID>?
    mutating func retainOnWatch(_ id: UUID?) {
        guard let id = live(id) else { return }
        if watchCreated == nil { watchCreated = [] }
        watchCreated?.insert(id)
    }

    // Build from installed IDs, not from every folder in a potentially huge archive.
    // Each shared ancestor is visited at most once. Local phone hiding is not a
    // paired deletion: a watch-only copy still needs its original path.
    func watchSlice(_ ids:Set<UUID>, keeping foldersToKeep:Set<UUID> = [],
                    includeDeletes:Bool = false, announce:Bool = false) -> Self {
        var result = Self()
        func addPath(_ key:UUID?) {
            var cursor = key
            while let id = cursor, result.folders[id] == nil, let node = folders[id], !node.removed {
                result.folders[id] = node
                cursor = node.parent
            }
        }
        for id in ids where !deleted.contains(id) {
            if let placement = locations[id] {
                result.locations[id] = placement
                addPath(placement.folder)
            }
        }
        for id in foldersToKeep { addPath(id) }
        if includeDeletes {
            result.deletedIDs = deletedIDs
            for (id,node) in folders where node.removed { result.folders[id] = node }
        }
        if announce { result.installedOnWatch = ids.subtracting(deleted) }
        return result
    }

    func localWatchShelf(_ ids:Set<UUID>, publishing:Bool = false) -> Self {
        watchSlice(ids,keeping:watchCreated ?? [],includeDeletes:publishing,announce:publishing)
    }

    func watchCounts() -> [UUID:Int] {
        var counts = [UUID:Int]()
        var direct = [UUID:Int]()
        for location in locations.values {
            if let id = location.folder { direct[id,default:0] += 1 }
        }
        for (id,count) in direct {
            for parent in lineage(id) { counts[parent.id,default:0] += count }
        }
        return counts
    }

    struct Branch: Equatable {
        let roots: [UUID:Folder]
        let nodes: Set<UUID>
        let books: Set<UUID>
        let onPhone: Set<UUID>
    }

    // Traverse once, including empty descendants and placements for watch-only books.
    func branch(_ ids: Set<UUID>, localBooks: Set<UUID>) -> Branch? {
        guard !ids.isEmpty, ids.allSatisfy({ live($0) != nil }) else { return nil }
        let roots = folders.filter { ids.contains($0.key) }
        var children = [UUID:[UUID]]()
        for node in folders.values where !node.removed {
            if let parent = node.parent { children[parent,default:[]].append(node.id) }
        }
        var nodes = Set<UUID>()
        var pending = Array(ids)
        while let next = pending.popLast() {
            guard nodes.insert(next).inserted else { continue }
            pending.append(contentsOf:children[next] ?? [])
        }
        var books = Set<UUID>()
        for (key,location) in locations {
            if let parent = location.folder, nodes.contains(parent) { books.insert(key) }
        }
        return Branch(roots:roots,nodes:nodes,books:books,onPhone:books.intersection(localBooks))
    }

    mutating func removeBranch(_ branch: Branch, everywhere: Bool) {
        if !everywhere {
            localFolders = (localFolders ?? []).union(branch.nodes)
            return
        }
        eraseEverywhere(branch.books)
        let now = Date().timeIntervalSince1970
        for id in branch.nodes {
            guard var node = folders[id] else { continue }
            node.removed = true
            node.stamp = max(now,node.stamp.nextUp)
            folders[id] = node
        }
        localFolders?.subtract(branch.nodes)
    }

    func live(_ key: UUID?) -> UUID? {
        guard let id = key, let node = folders[id], !node.removed, localFolders?.contains(id) != true else { return nil }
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
        folders.values.filter { live($0.id) != nil && parent($0.id) == live(id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func folder(of book: UUID) -> UUID? { live(locations[book]?.folder) }

    static func cleaned(_ input: String) -> String {
        input.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
    func match(_ title: String, under parent: UUID?) -> UUID? {
        folders.values.first { live($0.id) != nil && self.parent($0.id) == live(parent) &&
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
    func lineage(_ key: UUID?) -> [Folder] {
        var path: [Folder] = []
        var seen = Set<UUID>()
        var cursor = live(key)
        while let id = cursor, seen.insert(id).inserted, let node = folders[id] {
            path.append(node)
            cursor = live(node.parent)
        }
        return path.reversed()
    }

    // Resolve every parent once, including implicit ZIP directories and empty folders.
    // Identical leaf names on different branches must never share a placement.
    mutating func importTree(_ directories: Set<[String]>, books: [(BookSummary,[String])], under root: UUID?) {
        struct Key: Hashable { let parent: UUID?; let name: String }
        var lookup = [Key:UUID]()
        for node in folders.values where live(node.id) != nil {
            lookup[Key(parent:parent(node.id),name:node.name)] = node.id
        }
        let start = live(root)
        var resolved = [[String]:UUID]()
        let stamp = Date().timeIntervalSince1970
        for path in directories.union(books.map { $0.1 }) where !path.isEmpty {
            var cursor = start
            for part in path {
                let name = Self.cleaned(part)
                guard !name.isEmpty else { continue }
                let key = Key(parent:cursor,name:name)
                if let id = lookup[key] { cursor = id; continue }
                let id = UUID()
                folders[id] = Folder(id:id,parent:cursor,name:name,stamp:stamp)
                lookup[key] = id
                cursor = id
            }
            resolved[path] = cursor
        }
        for (book,path) in books {
            if let target = resolved[path] ?? start { place(book.id,in:target,at:stamp) }
        }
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
        guard !deleted.contains(book) else { return }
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
        for (id,entry) in other.folders {
            // A removed UUID is never reused. A late offline rename cannot revive it.
            if let existing = folders[id] {
                if existing.removed != entry.removed {
                    if existing.removed { continue }
                } else if existing.stamp >= entry.stamp { continue }
            }
            folders[id] = entry
        }
        if var hidden = localFolders, !hidden.isEmpty {
            // A newly synced subfolder must not leak out to the phone root.
            var byParent = [UUID:[UUID]]()
            for node in folders.values where !node.removed {
                if let parent = node.parent { byParent[parent,default:[]].append(node.id) }
            }
            var stack = Array(hidden)
            while let id = stack.popLast() {
                for child in byParent[id] ?? [] where hidden.insert(child).inserted { stack.append(child) }
            }
            localFolders = hidden
        }
        eraseEverywhere(other.deleted.subtracting(deleted))
        for (id,entry) in other.locations where !deleted.contains(id) && entry.stamp > (locations[id]?.stamp ?? -1) {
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

struct WatchHistory {
    static let limit = 12
    private(set) var ids: [UUID] = []
    init(_ stored: String, legacy: String = "") {
        for token in (stored.isEmpty ? legacy : stored).split(separator:",") {
            guard let id = UUID(uuidString:String(token)), !ids.contains(id) else { continue }
            ids.append(id)
            if ids.count == Self.limit { break }
        }
    }
    var encoded: String { ids.map(\.uuidString).joined(separator:",") }
    mutating func record(_ id:UUID) {
        remove(id)
        ids.insert(id,at:0)
        if ids.count > Self.limit { ids.removeLast() }
    }
    mutating func remove(_ id:UUID) { ids.removeAll { $0 == id } }
    mutating func keep(_ local:Set<UUID>) { ids.removeAll { !local.contains($0) } }
    func resolve(_ books:[BookSummary]) -> [BookSummary] {
        let wanted = Set(ids)
        var matches = [UUID:BookSummary]()
        for book in books where wanted.contains(book.id) { matches[book.id] = book }
        return ids.compactMap { matches[$0] }
    }
}

import SwiftUI

#if os(watchOS)
/// Offline book navigation on the watch.
struct ShelfBrowser: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var link: WatchLink
    let current: UUID?
    let showAll: Bool
    @State private var query = ""
    var open: ((BookSummary) -> Void)?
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

    private func matchingBooks(_ index:ShelfIndex) -> [BookSummary] {
        let words = query.split(whereSeparator:{ $0.isWhitespace }).map(String.init)
        return library.books.filter { book in
            if !showAll { return index.folder(of:book.id) == folder }
            if words.isEmpty { return true }
            let path = index.lineage(index.folder(of:book.id)).map(\.name).joined(separator:" ")
            return words.allSatisfy { word in
                [book.title,book.author,path].contains { $0.localizedStandardContains(word) }
            }
        }
    }

    private func folderRow(_ child:ShelfIndex.Folder, count:Int) -> some View {
        NavigationLink(value:WatchRoute.folders(child.id)) {
            HStack {
                Image(systemName:"folder.fill").foregroundStyle(.orange)
                Text(child.name).lineLimit(2)
                Spacer()
                Text("\(count)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .swipeActions(allowsFullSwipe:false) {
            Button(role:.destructive) { removing = child } label: { Label("移除分类",systemImage:"trash") }
            Button { editor = .rename(child) } label: { Label("改名",systemImage:"pencil") }.tint(.blue)
        }
    }

    private func bookList(_ books:[BookSummary]) -> some View {
        ForEach(books) { book in
            bookRow(book)
                .swipeActions(allowsFullSwipe:false) {
                    Button(role:.destructive) {
                        if library.remove(book) { link.removedFromWatch(book.id) }
                    } label: { Label("本机删除",systemImage:"trash") }
                    Button { editor = .move(book) } label: { Label("移动",systemImage:"folder") }.tint(.orange)
                }
        }
    }

    var body: some View {
        let ids = Set(library.books.map(\.id))
        let index = link.shelf.localWatchShelf(ids)
        let books = matchingBooks(index)
        let children = showAll ? [] : index.children(folder)
        let counts = showAll ? [:] : index.watchCounts()
        return List {
            if showAll {
                TextField("搜索书名、作者或分类",text:$query)
            }
            if !books.isEmpty {
                Section("书籍 · \(books.count)") { bookList(books) }
            }
            if !children.isEmpty {
                Section("分类") {
                    ForEach(children) { child in folderRow(child,count:counts[child.id] ?? 0) }
                }
            }
            if books.isEmpty && children.isEmpty {
                Text(query.isEmpty ? "这里还没有书籍" : "没有匹配的书").font(.footnote).foregroundStyle(.secondary)
            }
            if !showAll {
                Button { editor = .create } label: { Label("新建文件夹",systemImage:"folder.badge.plus") }
            }
        }
        .navigationTitle(showAll ? "全部书籍" : (folder == nil ? "分类" : link.shelf.name(folder)))
        .sheet(item:$editor) { task in
            switch task {
            case .create: FolderNameForm(link:link,parent:folder,editing:nil)
            case .rename(let node): FolderNameForm(link:link,parent:node.parent,editing:node)
            case .move(let book): MoveBookForm(link:link,book:book,visible:index,cursor:index.folder(of:book.id))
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
        Button { open?(book) } label: {
            VStack(alignment:.leading,spacing:2) {
                Text(book.title).lineLimit(2)
                let id = link.shelf.folder(of:book.id)
                Text(book.format.rawValue.uppercased() + (showAll && id != nil ? " · "+link.shelf.name(id) : ""))
                    .font(.caption2).lineLimit(1).foregroundStyle(.secondary)
            }
        }
    }
}

#endif

struct FolderNameForm: View {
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
                    else {
                        let created = copy.ensure([title],under:parent)
                        #if os(watchOS)
                        copy.retainOnWatch(created)
                        #else
                        _ = created
                        #endif
                    }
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

#if os(watchOS)
private struct MoveBookForm: View {
    @ObservedObject var link: WatchLink
    let book: BookSummary
    let visible: ShelfIndex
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
                ForEach(visible.children(cursor)) { node in
                    Button { cursor = node.id } label: { Label(node.name,systemImage:"folder") }
                }
                Button("取消",role:.cancel) { dismiss() }
            }.navigationTitle("移动书籍")
        }
    }
}

#endif
