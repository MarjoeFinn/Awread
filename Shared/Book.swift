import Foundation

enum BookFormat: String, Codable { case txt, epub, pdf }

struct BookBlock: Codable, Hashable {
    enum Kind: String, Codable { case text, image }
    let kind: Kind
    var text: String = ""
    var assetID: String? = nil
    static func prose(_ text: String) -> Self { .init(kind: .text, text: text) }
    static func image(_ id: String, alt: String = "") -> Self { .init(kind: .image, text: alt, assetID: id) }
}

struct BookChapter: Codable, Hashable {
    var title: String
    var blocks: [BookBlock]
    init(title: String, text: String) { self.title = title; self.blocks = [.prose(text)] }
    init(title: String, blocks: [BookBlock]) { self.title = title; self.blocks = blocks }
    var plainText: String { blocks.filter { $0.kind == .text }.map(\.text).joined(separator: "\n") }
}

struct Book: Codable, Identifiable, Hashable {
    var version = 1
    var id = UUID()
    var title: String
    var author: String = ""
    var format: BookFormat = .txt
    var chapters: [BookChapter] = []
    var assets: [String: Data] = [:]
    var pdf: Data? = nil
    var pdfPageCount: Int = 0
    var importedAt = Date()

    func validated() throws -> Book {
        guard version == 1, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReaderError.badBook }
        if format == .pdf {
            guard let pdf, !pdf.isEmpty, pdfPageCount > 0, pdfPageCount <= 20000 else { throw ReaderError.badBook }
        } else {
            guard !chapters.isEmpty, chapters.count <= 20000,
                  chapters.contains(where: { !$0.blocks.isEmpty }) else { throw ReaderError.badBook }
            for chapter in chapters {
                guard !chapter.blocks.isEmpty else { throw ReaderError.badBook }
                for block in chapter.blocks where block.kind == .image {
                    guard let key = block.assetID, assets[key] != nil else { throw ReaderError.badBook }
                }
            }
        }
        return self
    }
}

struct BookSummary: Codable, Identifiable, Hashable {
    let id: UUID
    let title: String
    let author: String
    let format: BookFormat
    let chapterCount: Int
    let pdfPageCount: Int
    let importedAt: Date
}
extension Book {
    var summary: BookSummary {
        .init(id:id,title:title,author:author,format:format,chapterCount:chapters.count,pdfPageCount:pdfPageCount,importedAt:importedAt)
    }
}

struct ReadingPosition: Codable, Hashable {
    var chapter = 0
    var block = 0
    var offsetUTF16 = 0
    var pdfPage = 0
    var pdfSlice: Int? = nil  // Missing in v1 bookmarks.
}

enum ReaderError: LocalizedError {
    case badBook, unsupported, tooLarge, damagedEPUB, damagedPDF, empty, unpaired, notActivated, badEncoding
    var errorDescription: String? {
        switch self {
        case .badBook: return "书籍数据损坏或格式不受支持。"
        case .unsupported: return "请选择 TXT、EPUB 或 PDF 文件。"
        case .tooLarge: return "书籍超过本版本的安全导入限制。"
        case .damagedEPUB: return "EPUB 无法解析，可能损坏、加密或不含可读正文。"
        case .damagedPDF: return "PDF 无法读取、受到密码保护或没有页面。"
        case .empty: return "未找到可阅读的正文。"
        case .unpaired: return "未检测到配对的 Apple Watch，或手表 App 尚未安装。"
        case .notActivated: return "正在连接 Apple Watch，请稍后重试。"
        case .badEncoding: return "当前编码无法解码该 TXT，请尝试手动选择。"
        }
    }
}

enum BookFiles {
    static let maxBookBytes = 128 * 1024 * 1024
    static let maxInputBytes = 80 * 1024 * 1024

    static func folder() throws -> URL {
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = root.appendingPathComponent("WristReaderBooks", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func url(_ id: UUID) throws -> URL { try folder().appendingPathComponent(id.uuidString + ".json") }
    static func metaURL(_ id:UUID) throws -> URL { try folder().appendingPathComponent(id.uuidString + ".meta") }
    static func coverURL(_ id:UUID) throws -> URL { try folder().appendingPathComponent(id.uuidString + ".cover") }
    static func delete(_ id:UUID) throws {
        try delete(id,in:folder())
    }
    private static func delete(_ id:UUID, in dir:URL) throws {
        let fm = FileManager.default
        for ext in ["json","meta","cover"] {
            let path = dir.appendingPathComponent(id.uuidString+"."+ext)
            if fm.fileExists(atPath:path.path) { try fm.removeItem(at:path) }
        }
        Positions.remove(id)
    }
    static func deleteBatch(_ ids: Set<UUID>) -> Set<UUID> {
        guard let dir = try? folder() else { return ids }
        var failed = Set<UUID>()
        for id in ids {
            do { try delete(id,in:dir) } catch { failed.insert(id) }
        }
        return failed
    }
    static func save(_ book: Book) throws -> URL {
        _ = try book.validated()
        let data = try JSONEncoder().encode(book)
        guard data.count <= maxBookBytes else { throw ReaderError.tooLarge }
        let target = try url(book.id)
        let metadata = try metaURL(book.id)
        try data.write(to: target, options: .atomic)
        do { try JSONEncoder().encode(book.summary).write(to:metadata,options:.atomic) }
        catch {
            if !FileManager.default.fileExists(atPath:metadata.path) {
                try? FileManager.default.removeItem(at:target)
            }
            throw error
        }
        return target
    }
    static func read(_ url: URL) throws -> Book {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxBookBytes else { throw ReaderError.tooLarge }
        return try JSONDecoder().decode(Book.self, from: Data(contentsOf: url)).validated()
    }
    static func receive(_ temporary: URL) throws {
        let book = try read(temporary)
        _ = try save(book)
    }
}

enum Positions {
    private static func key(_ id: UUID) -> String { "reading.position." + id.uuidString }
    static func remove(_ id: UUID) { UserDefaults.standard.removeObject(forKey:key(id)) }
    static func load(_ book: Book) -> ReadingPosition {
        guard let data = UserDefaults.standard.data(forKey: key(book.id)),
              var p = try? JSONDecoder().decode(ReadingPosition.self, from: data) else { return ReadingPosition() }
        if book.format == .pdf {
            p.pdfPage = min(max(p.pdfPage, 0), book.pdfPageCount-1)
        } else {
            p.chapter = min(max(p.chapter, 0), book.chapters.count-1)
            p.block = min(max(p.block, 0), book.chapters[p.chapter].blocks.count-1)
            let text = book.chapters[p.chapter].blocks[p.block].text as NSString
            p.offsetUTF16 = min(max(p.offsetUTF16,0),max(0,text.length-1))
        }
        return p
    }
    static func save(_ position: ReadingPosition, bookID: UUID) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        UserDefaults.standard.set(data, forKey: key(bookID))
    }
}
