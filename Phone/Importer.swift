import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import CoreFoundation
import CoreGraphics
import ImageIO
import ZIPFoundation

enum TXTEncoding: String, CaseIterable, Identifiable {
    case automatic = "自动识别", utf8 = "UTF-8", utf16LE = "UTF-16 LE", utf16BE = "UTF-16 BE"
    case gb18030 = "GB18030 / GBK / GB2312", big5 = "Big5", shiftJIS = "Shift-JIS", eucJP = "EUC-JP", eucKR = "EUC-KR"
    case windows1252 = "Windows-1252", latin1 = "ISO-8859-1"
    var id: String { rawValue }
    private func cf(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }
    var encoding: String.Encoding? {
        switch self {
        case .automatic: return nil
        case .utf8: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .gb18030: return cf(.GB_18030_2000)
        case .big5: return cf(.big5)
        case .shiftJIS: return .shiftJIS
        case .eucJP: return .japaneseEUC
        case .eucKR: return cf(.EUC_KR)
        case .windows1252: return .windowsCP1252
        case .latin1: return .isoLatin1
        }
    }
    func decode(_ data: Data) -> String? {
        if let encoding { return String(data: data, encoding: encoding) }
        if data.starts(with: [0xFF,0xFE]) || data.starts(with: [0xFE,0xFF]) { return String(data: data, encoding: .utf16) }
        if let utf8 = String(data: data, encoding: .utf8), !utf8.contains("\0") { return utf8 }
        let sample = Array(data.prefix(2048))
        if sample.count >= 4 {
            let odds = sample.enumerated().filter { $0.offset % 2 == 1 && $0.element == 0 }.count
            let evens = sample.enumerated().filter { $0.offset % 2 == 0 && $0.element == 0 }.count
            if odds > sample.count/5 { return String(data: data, encoding: .utf16LittleEndian) }
            if evens > sample.count/5 { return String(data: data, encoding: .utf16BigEndian) }
        }
        // For legacy CJK encodings, exact detection is ambiguous: GB18030 is the Chinese default;
        // users may choose the original encoding explicitly when importing.
        for choice in [TXTEncoding.gb18030,.big5,.shiftJIS,.eucJP,.eucKR,.windows1252,.latin1] {
            if let e = choice.encoding, let text = String(data: data, encoding: e) { return text }
        }
        return nil
    }
}

enum BookImporter {
    static func load(_ url: URL, txtEncoding: TXTEncoding = .automatic, cover: ((Data) -> Void)? = nil) throws -> Book {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard fileSize <= BookFiles.maxInputBytes else { throw ReaderError.tooLarge }
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "txt": return try fromTXT(Data(contentsOf: url), title: name, encoding: txtEncoding)
        case "epub": return try fromEPUB(url, fallbackTitle: name, cover:cover)
        case "pdf":
            let data = try Data(contentsOf: url)
            guard let provider = CGDataProvider(data: data as CFData),
                  let doc = CGPDFDocument(provider), !doc.isEncrypted || doc.isUnlocked, doc.numberOfPages > 0 else { throw ReaderError.damagedPDF }
            return try Book(title: name, format: .pdf, pdf: data, pdfPageCount: doc.numberOfPages).validated()
        default: throw ReaderError.unsupported
        }
    }

    static func fromTXT(_ data: Data, title: String, encoding: TXTEncoding = .automatic) throws -> Book {
        guard let raw = encoding.decode(data) else { throw ReaderError.badEncoding }
        let clean = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        guard !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReaderError.empty }
        // Recognize commonplace Chinese and English chapter headings; chunk oversized blocks.
        let regex = try NSRegularExpression(pattern: #"^\s*(第[〇零一二三四五六七八九十百千万两0-9]+[章节卷回部篇]\s*.{0,60}|Chapter\s+[0-9IVXLCDM]+\b.{0,60})\s*$"#, options: [.caseInsensitive])
        var chapters: [BookChapter] = [], titleLine = "", body = ""
        func flush() {
            guard !body.isEmpty else { return }
            let blocks = split(body, maxCharacters: 16000).map(BookBlock.prose)
            chapters.append(.init(title: titleLine, blocks: blocks))
            body = ""
        }
        for line in clean.components(separatedBy: "\n") {
            if regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                flush(); titleLine = line.trimmingCharacters(in: .whitespaces); body = line + "\n"
            } else { body += line + "\n" }
        }
        flush()
        return try Book(title: title, chapters: chapters).validated()
    }

    static func fromEPUB(_ url: URL, fallbackTitle: String, cover: ((Data) -> Void)? = nil) throws -> Book {
        let archive = try Archive(url: url, accessMode: .read)
        var total = 0
        func read(_ path: String, max: Int = 12*1024*1024) throws -> Data {
            guard let entry = archive[path], entry.type == .file else { throw ReaderError.damagedEPUB }
            guard entry.uncompressedSize <= UInt64(max), Int(entry.uncompressedSize) <= BookFiles.maxInputBytes - total else { throw ReaderError.tooLarge }
            var data = Data()
            let crc = try archive.extract(entry) { chunk in
                guard chunk.count <= max - data.count else { throw ReaderError.tooLarge }; data.append(chunk)
            }
            guard crc == entry.checksum else { throw ReaderError.damagedEPUB }
            total += data.count
            return data
        }
        let container = ContainerParser()
        try parse(try read("META-INF/container.xml", max: 1024*1024), delegate: container)
        guard let packagePath = container.path else { throw ReaderError.damagedEPUB }
        let package = PackageParser()
        try parse(try read(packagePath), delegate: package)
        let root = (packagePath as NSString).deletingLastPathComponent
        var chapters: [BookChapter] = []
        var assets: [String: Data] = [:]
        for id in package.spine.prefix(20000) {
            guard let item = package.items[id], item.media.contains("html"),
                  let path = safePath(root: root, href: item.href) else { continue }
            let chapter = XHTMLText()
            try parse(sanitizeEntities(try read(path)), delegate: chapter)
            chapter.flush()
            let chapterRoot = (path as NSString).deletingLastPathComponent
            var blocks: [BookBlock] = []
            for part in chapter.parts {
                if case .text(let text) = part {
                    blocks += split(text, maxCharacters: 16000).filter { !$0.isEmpty }.map(BookBlock.prose)
                } else if case .image(let href, let alt) = part {
                    if let asset = safePath(root: chapterRoot, href: href), archive[asset] != nil {
                        if assets[asset] == nil {
                            let image = try read(asset)
                            // Only embedded raster images are decoded; never fetch remote resources.
                            if let src = CGImageSourceCreateWithData(image as CFData, nil), CGImageSourceGetCount(src) > 0 {
                                assets[asset] = image
                            }
                        }
                        if assets[asset] != nil { blocks.append(.image(asset, alt: alt)) }
                        else { blocks.append(.prose("[不支持的插图格式：" + alt + "]")) }
                    } else { blocks.append(.prose("[图片未内嵌：" + alt + "]")) }
                }
            }
            if !blocks.isEmpty { chapters.append(.init(title: chapter.heading.trimmingCharacters(in: .whitespacesAndNewlines), blocks: blocks)) }
        }
        if let cover, let id = package.coverID, let entry = package.items[id],
           let path = safePath(root:root,href:entry.href),
           let data = assets[path] ?? (try? read(path)) {
            cover(data)
        }
        let title = package.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chapters.isEmpty else { throw ReaderError.empty }
        return try Book(title: title.isEmpty ? fallbackTitle : title, author: package.author.trimmingCharacters(in: .whitespacesAndNewlines), format: .epub, chapters: chapters, assets: assets).validated()
    }

    static func split(_ text: String, maxCharacters: Int) -> [String] {
        var parts: [String] = []; var start = text.startIndex
        while start < text.endIndex {
            let end = text.index(start, offsetBy: maxCharacters, limitedBy: text.endIndex) ?? text.endIndex
            parts.append(String(text[start..<end])); start = end
        }
        return parts
    }

    static func safePath(root: String, href: String) -> String? {
        let raw = href.components(separatedBy: "#").first ?? ""
        guard let decoded = raw.removingPercentEncoding, !decoded.hasPrefix("/"), !decoded.contains(":"), !decoded.contains("\\"), !decoded.isEmpty else { return nil }
        var path = root.split(separator: "/").map(String.init)
        for component in decoded.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { guard !path.isEmpty else { return nil }; path.removeLast() }
            else { path.append(String(component)) }
        }
        return path.joined(separator: "/")
    }

    private static func parse(_ data: Data, delegate: XMLParserDelegate) throws {
        let parser = XMLParser(data: data)
        parser.delegate = delegate; parser.shouldProcessNamespaces = true; parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw ReaderError.damagedEPUB }
    }
    private static func sanitizeEntities(_ data: Data) -> Data {
        guard var xml = String(data: data, encoding: .utf8) else { return data }
        for (name, code) in ["nbsp":160,"mdash":8212,"ndash":8211,"hellip":8230,"ldquo":8220,"rdquo":8221,"lsquo":8216,"rsquo":8217,"copy":169,"reg":174,"middot":183,"ensp":8194,"emsp":8195,"bull":8226] {
            xml = xml.replacingOccurrences(of: "&" + name + ";", with: "&#" + String(code) + ";")
        }
        return Data(xml.utf8)
    }
}

private final class ContainerParser: NSObject, XMLParserDelegate {
    var path: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String:String]) {
        if elementName.lowercased() == "rootfile", path == nil { path = attributeDict["full-path"] }
    }
}

private final class PackageParser: NSObject, XMLParserDelegate {
    var title = "", author = ""
    var items: [String:(href: String, media: String)] = [:]
    var spine: [String] = []
    var coverID: String?
    private var capture: String?; private var buffer = ""
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String:String]) {
        switch name.lowercased() {
        case "meta":
            if a["name"]?.lowercased() == "cover", coverID == nil { coverID = a["content"] }
        case "item":
            if let id = a["id"], let href = a["href"] {
                items[id] = (href, a["media-type"] ?? "")
                if a["properties"]?.split(whereSeparator:{ $0.isWhitespace }).contains("cover-image") == true { coverID = id }
            }
        case "itemref": if let id = a["idref"], a["linear"] != "no" { spine.append(id) }
        case "title", "creator": if capture == nil { capture = name.lowercased(); buffer = "" }
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if capture != nil { buffer += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard capture == name.lowercased() else { return }
        if capture == "title" && title.isEmpty { title = buffer }
        if capture == "creator" && author.isEmpty { author = buffer }
        capture = nil
    }
}

private final class XHTMLText: NSObject, XMLParserDelegate {
    enum Part { case text(String), image(String, String) }
    var parts: [Part] = []; var output = "", heading = ""
    private var inBody = false, ignoreDepth = 0, headingDepth = 0
    private let omitted: Set<String> = ["script","style","nav"]
    private let blocks: Set<String> = ["p","div","section","article","li","blockquote","br","h1","h2","h3","h4","h5","h6","tr","pre","hr"]
    func flush() {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { parts.append(.text(trimmed)) }
        output = ""
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String:String]) {
        let n = name.lowercased()
        if n == "body" { inBody = true }
        if ignoreDepth > 0 || omitted.contains(n) { ignoreDepth += 1; return }
        guard inBody else { return }
        if ["h1","h2","h3"].contains(n), heading.isEmpty { headingDepth = 1 }
        if blocks.contains(n) && !output.hasSuffix("\n") && !output.isEmpty { output += "\n" }
        if n == "img" || n == "image" {
            if let src = attributes["src"] ?? attributes["href"] ?? attributes["xlink:href"] {
                flush(); parts.append(.image(src,attributes["alt"] ?? ""))
            }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inBody && ignoreDepth == 0 else { return }
        let cleaned = string.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
        if !(cleaned == " " && (output.isEmpty || output.hasSuffix("\n") || output.hasSuffix(" "))) { output += cleaned }
        if headingDepth > 0 { heading += cleaned }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let n = name.lowercased()
        if ignoreDepth > 0 { ignoreDepth -= 1; return }
        if blocks.contains(n) && !output.hasSuffix("\n") { output += "\n" }
        if ["h1","h2","h3"].contains(n) { headingDepth = 0 }
        if n == "body" { inBody = false }
    }
}

import libarchive

enum BatchError: LocalizedError {
    case archive, password, budget, oversized, storage, stopped
    var errorDescription: String? {
        switch self {
        case .archive: return "压缩包损坏或格式不支持"
        case .password: return "不支持加密压缩包"
        case .budget: return "超出导入限制（20 万项、64 级目录、3 层内嵌包或累计提取 240 GiB）"
        case .oversized: return "单个压缩包上限为 60 GiB"
        case .storage: return "手机可用空间不足，已停止导入并保留已完成的书。"
        case .stopped: return "已停止导入"
        }
    }
}

/// Append the placement before writing its book. On a cold launch, only complete
/// book/meta pairs without an existing placement can be recovered.
final class ImportJournal {
    private struct Record: Codable {
        let book: BookSummary
        let path: [String]
    }
    private let output: FileHandle
    let file: URL
    let scratch: URL
    static var directory: URL { URL.applicationSupportDirectory.appendingPathComponent("ShelfImports",isDirectory:true) }

    init(destination: UUID?, directory: URL = ImportJournal.directory) throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let name = (destination?.uuidString ?? "root") + "_" + UUID().uuidString + ".pending"
        file = directory.appendingPathComponent(name)
        scratch = Self.scratchFolder(for:file)
        try Data().write(to:file)
        try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true)
        output = try FileHandle(forWritingTo:file)
    }

    func append(_ book:BookSummary,path:[String]) throws {
        var line = try JSONEncoder().encode(Record(book:book,path:path))
        line.append(10)
        try output.write(contentsOf:line)
    }

    static func scratchFolder(for journal:URL) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WristReader-" + journal.lastPathComponent,isDirectory:true)
    }

    func finish() {
        try? output.close()
        try? FileManager.default.removeItem(at:scratch)
        try? FileManager.default.removeItem(at:file)
    }

    static func replay(_ file: URL, into index: inout ShelfIndex) throws -> Int {
        let root = file.lastPathComponent.split(separator:"_").first.flatMap { UUID(uuidString:String($0)) }
        let records = try Data(contentsOf:file,options:.mappedIfSafe)
        let dir = try BookFiles.folder()
        var saved = [(BookSummary,[String])]()
        let fm = FileManager.default
        for line in records.split(separator:10) {
            guard let row = try? JSONDecoder().decode(Record.self,from:line) else { continue }
            let id = row.book.id
            guard !index.deleted.contains(id), index.locations[id] == nil else { continue }
            let url = dir.appendingPathComponent(id.uuidString+".json")
            guard fm.fileExists(atPath:url.path) else { continue }
            guard fm.fileExists(atPath:dir.appendingPathComponent(id.uuidString+".meta").path) else {
                try? fm.removeItem(at:url)
                continue
            }
            saved.append((row.book,row.path))
        }
        if !saved.isEmpty { index.importTree([],books:saved,under:root) }
        return saved.count
    }

    static func recover(into index: inout ShelfIndex) throws {
        guard FileManager.default.fileExists(atPath:directory.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            where file.pathExtension == "pending" {
            try? FileManager.default.removeItem(at:scratchFolder(for:file))
            var next = index
            if try replay(file,into:&next) > 0 {
                try next.persist()
                index = next
            }
            try FileManager.default.removeItem(at:file)
        }
    }
}

/// Paths are metadata only. No archive-controlled name is ever used for a write.
struct BookBatch {
    static let formats: Set<String> = ["txt","epub","pdf"]
    static let archives: Set<String> = ["zip","rar","7z","tar","tgz","gz","bz2","xz"]
    var directories = Set<[String]>()
    var imported = [(BookSummary,[String])]()
    private(set) var failures = [String]()
    private(set) var failureCount = 0
    private(set) var stopped = false
    private(set) var expanded: Int64 = 0
    private(set) var savedBytes: Int64 = 0
    static let archiveLimit: Int64 = 60 * 1024 * 1024 * 1024
    static let expandedLimit = archiveLimit * 4
    static let entryLimit = 200_000
    var needsManualTransfer: Bool { imported.count > 200 || savedBytes > 512*1024*1024 }
    private var entries = 0
    private let encoding: TXTEncoding
    private var journal: ImportJournal?
    private var report: ((Int,Int,Int64) -> Void)?
    private var lastReport = 0.0
    private var spaceLeft: Int64 = 0
    private var checkedAt: Int64 = -1
    private let freeBytes: () throws -> Int64

    init(encoding: TXTEncoding, freeBytes: @escaping () throws -> Int64 = BookBatch.availableBytes) {
        self.encoding = encoding
        self.freeBytes = freeBytes
    }

    static func validateArchiveLength(_ length: Int?) throws {
        guard let length, length >= 0 else { throw BatchError.archive }
        guard Int64(length) <= archiveLimit else { throw BatchError.oversized }
    }

    static func availableBytes() throws -> Int64 {
        let fm = FileManager.default
        let stats = try fm.attributesOfFileSystem(forPath:fm.temporaryDirectory.path)
        guard let n = stats[.systemFreeSize] as? NSNumber else { throw BatchError.storage }
        return n.int64Value
    }

    private mutating func checkSpace(_ amount: Int64) throws {
        let written = expanded + savedBytes
        if checkedAt < 0 || written - checkedAt >= 64*1024*1024 || amount > spaceLeft - (written - checkedAt) {
            spaceLeft = try freeBytes() - 256*1024*1024
            checkedAt = written
            guard amount <= spaceLeft else { throw BatchError.storage }
        }
    }

    private mutating func tick() throws {
        if Task.isCancelled { throw BatchError.stopped }
        guard let report else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastReport >= 0.35 {
            lastReport = now
            report(entries,imported.count,expanded)
        }
    }
    private mutating func nextEntry() throws {
        entries += 1
        guard entries <= Self.entryLimit else { throw BatchError.budget }
        try tick()
    }
    private mutating func charge(_ count:Int) throws {
        try tick()
        guard count >= 0, Int64(count) <= Self.expandedLimit - expanded else { throw BatchError.budget }
        try checkSpace(Int64(count))
        expanded += Int64(count)
    }
    private mutating func record(_ message:String) {
        failureCount += 1
        if failures.count < 6 { failures.append(String(message.prefix(300))) }
    }
    private mutating func handleFailure(_ error:Error, file:String) throws {
        switch error {
        case BatchError.budget, BatchError.stopped, BatchError.storage: throw error
        case CocoaError.fileWriteOutOfSpace: throw BatchError.storage
        default: record(file+"："+error.localizedDescription)
        }
    }

    static func components(_ name: String) -> [String]? {
        let path = name.replacingOccurrences(of:"\\",with:"/")
        guard path.utf8.count <= 4096, !path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let parts = path.split(separator:"/").filter { $0 != "." }.map(String.init)
        guard !parts.isEmpty, parts.count <= 64,
              !parts.contains(where:{ $0.hasPrefix(".") || $0 == "__MACOSX" || $0.contains(":") }) else { return nil }
        return parts
    }

    mutating func load(_ urls: [URL], journal: ImportJournal? = nil, progress: ((Int,Int,Int64) -> Void)? = nil) {
        report = progress
        self.journal = journal
        defer { report = nil; self.journal = nil }
        for url in urls {
            if Task.isCancelled { stopped = true; break }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let before = imported.count, errors = failureCount
                try visit(url,path:[])
                if before == imported.count && errors == failureCount {
                    record(url.lastPathComponent+"：未找到 TXT、EPUB 或 PDF")
                }
            } catch {
                do { try handleFailure(error,file:url.lastPathComponent) }
                catch {
                    stopped = true
                    if case BatchError.stopped = error { break }
                    failures.insert(error.localizedDescription,at:0)
                    failureCount += 1
                    break
                }
            }
        }
    }

    private mutating func visit(_ url: URL, path: [String]) throws {
        try nextEntry()
        guard path.count < 64 else { throw BatchError.budget }
        let info = try url.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard info.isSymbolicLink != true else { return }
        let ext = url.pathExtension.lowercased()
        if info.isDirectory == true {
            let child = path+[url.lastPathComponent]
            directories.insert(child)
            let files = try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)
            for file in files.sorted(by:{ $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) where file.lastPathComponent != "__MACOSX" {
                do { try visit(file,path:child) }
                catch { try handleFailure(error,file:file.lastPathComponent) }
            }
        } else if info.isRegularFile == true {
            if Self.formats.contains(ext) { try save(url,path:path,title:nil) }
            else if Self.archives.contains(ext) {
                try expand(url,path:path+[url.deletingPathExtension().lastPathComponent],depth:0)
            }
        }
    }

    private mutating func save(_ url: URL, path: [String], title: String?) throws {
        try tick()
        try checkSpace(Int64(BookFiles.maxBookBytes))
        let (summary,bytes) = try autoreleasepool { () throws -> (BookSummary,Int64) in
            var artwork: Data?
            var book = try BookImporter.load(url,txtEncoding:encoding) { artwork = $0 }
            if let title, book.format != .epub || book.title == url.deletingPathExtension().lastPathComponent {
                book.title = title
                if book.format == .txt && book.chapters.count == 1 && book.chapters[0].title == url.deletingPathExtension().lastPathComponent {
                    book.chapters[0].title = title
                }
            }
            if Task.isCancelled { throw BatchError.stopped }
            try journal?.append(book.summary,path:path)
            let stored = try BookFiles.save(book)
            if let artwork { ShelfCovers.store(artwork,for:book.id) }
            let size = (try? stored.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? BookFiles.maxBookBytes
            return (book.summary,Int64(size))
        }
        savedBytes += bytes
        imported.append((summary,path))
    }

    private mutating func expand(_ url: URL, path: [String], depth: Int) throws {
        guard depth <= 3, path.count <= 64 else { throw BatchError.budget }
        try Self.validateArchiveLength(url.resourceValues(forKeys:[.fileSizeKey]).fileSize)
        try tick()
        if url.pathExtension.lowercased() == "zip" {
            try expandZip(url,path:path,depth:depth)
            return
        }
        guard let handle = archive_read_new() else { throw BatchError.archive }
        defer { archive_read_free(handle) }
        archive_read_support_format_rar(handle)
        archive_read_support_format_rar5(handle)
        archive_read_support_format_7zip(handle)
        archive_read_support_format_tar(handle)
        archive_read_support_filter_gzip(handle)
        archive_read_support_filter_xz(handle)
        archive_read_support_filter_bzip2(handle)
        guard url.path.withCString({ archive_read_open_filename(handle,$0,65536) }) == ARCHIVE_OK else { throw BatchError.archive }
        directories.insert(path)
        var buffer = [UInt8](repeating:0,count:256*1024)
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(handle,&entry)
            if status == ARCHIVE_EOF { break }
            try nextEntry()
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let item = entry else { throw BatchError.archive }
            guard archive_entry_is_encrypted(item) == 0 else { throw BatchError.password }
            var name: String?
            if let raw = archive_entry_pathname_utf8(item) ?? archive_entry_pathname(item) {
                let bytes = Data(bytes:raw,count:strlen(raw))
                name = String(data:bytes,encoding:.utf8) ?? TXTEncoding.gb18030.decode(bytes)
            }
            if name == nil, let wide = archive_entry_pathname_w(item) {
                var units = [UInt32]()
                while units.count < 65536 && wide[units.count] != 0 {
                    units.append(UInt32(truncatingIfNeeded:wide[units.count]))
                }
                name = String(decoding:units,as:UTF32.self)
            }
            guard let name else { record("无法读取压缩包内文件名"); continue }
            guard let parts = Self.components(name), let leaf = parts.last else { continue }
            let kind = UInt32(archive_entry_filetype(item))
            guard path.count + parts.count <= 65 else { throw BatchError.budget }
            if kind == 0o040000 { directories.insert(path+parts); continue }
            guard kind == 0o100000, archive_entry_hardlink(item) == nil, archive_entry_symlink(item) == nil else { continue }
            let ext = (leaf as NSString).pathExtension.lowercased()
            let nested = Self.archives.contains(ext)
            guard nested || Self.formats.contains(ext) else { continue }
            let cap = nested ? Self.archiveLimit : Int64(BookFiles.maxInputBytes)
            let declared = archive_entry_size(item)
            if declared > cap { record(leaf+(nested ? "：超过 60 GiB" : "：单本超过 80 MiB")); continue }
            guard declared <= Self.expandedLimit - expanded else { throw BatchError.budget }
            try checkSpace(max(0,declared))
            let temp = (journal?.scratch ?? FileManager.default.temporaryDirectory).appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            defer { try? FileManager.default.removeItem(at:temp) }
            try Data().write(to:temp)
            let file = try FileHandle(forWritingTo:temp)
            defer { try? file.close() }
            var size: Int64 = 0
            while true {
                let count = buffer.withUnsafeMutableBytes { archive_read_data(handle,$0.baseAddress,$0.count) }
                if count == 0 { break }
                guard count > 0 else { throw BatchError.archive }
                guard Int64(count) <= cap - size else { throw BatchError.budget }
                try charge(count)
                size += Int64(count)
                try autoreleasepool { try file.write(contentsOf:Data(buffer.prefix(count))) }
            }
            let parent = path + Array(parts.dropLast())
            let title = (leaf as NSString).deletingPathExtension
            do {
                if nested { try expand(temp,path:parent+[title],depth:depth+1) }
                else { try save(temp,path:parent,title:title) }
            } catch { try handleFailure(error,file:leaf) }
        }
    }

    /// Read the original central-directory bytes rather than relying on the
    /// C locale to convert UTF-8 paths. Older Chinese ZIPs often omit bit 11.
    private mutating func expandZip(_ url: URL, path: [String], depth: Int) throws {
        let archive = try Archive(url:url,accessMode:.read)
        directories.insert(path)
        for entry in archive {
            try nextEntry()
            var name = entry.path(using:.utf8)
            if name.isEmpty, let gb = TXTEncoding.gb18030.encoding { name = entry.path(using:gb) }
            if name.isEmpty { name = entry.path }
            guard let parts = Self.components(name), let leaf = parts.last else { continue }
            guard path.count + parts.count <= 65 else { throw BatchError.budget }
            if entry.type == .directory { directories.insert(path+parts); continue }
            guard entry.type == .file else { continue }
            let ext = (leaf as NSString).pathExtension.lowercased()
            let nested = Self.archives.contains(ext)
            guard nested || Self.formats.contains(ext) else { continue }
            let cap = nested ? Self.archiveLimit : Int64(BookFiles.maxInputBytes)
            guard entry.uncompressedSize <= UInt64(cap) else {
                record(leaf+(nested ? "：超过 60 GiB" : "：单本超过 80 MiB"))
                continue
            }
            guard entry.uncompressedSize <= UInt64(Self.expandedLimit - expanded) else { throw BatchError.budget }
            try checkSpace(Int64(entry.uncompressedSize))
            let temp = (journal?.scratch ?? FileManager.default.temporaryDirectory).appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            defer { try? FileManager.default.removeItem(at:temp) }
            do {
                try Data().write(to:temp)
                let file = try FileHandle(forWritingTo:temp)
                do {
                    defer { try? file.close() }
                    var left = Int64(entry.uncompressedSize)
                    let crc = try archive.extract(entry,bufferSize:256*1024) { chunk in
                        guard Int64(chunk.count) <= left else { throw BatchError.archive }
                        try charge(chunk.count)
                        left -= Int64(chunk.count)
                        try autoreleasepool { try file.write(contentsOf:chunk) }
                    }
                    guard left == 0, crc == entry.checksum else { throw BatchError.archive }
                }
                let parent = path + Array(parts.dropLast())
                let title = (leaf as NSString).deletingPathExtension
                if nested { try expand(temp,path:parent+[title],depth:depth+1) }
                else { try save(temp,path:parent,title:title) }
            } catch { try handleFailure(error,file:leaf) }
        }
    }
}
