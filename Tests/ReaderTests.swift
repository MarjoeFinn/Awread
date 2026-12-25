import XCTest
import Foundation
import ZIPFoundation
@testable import WristReader

final class ReaderTests: XCTestCase {
    func testTXTUTF8AndChapterSplit() throws {
        let input = "序章\n这是序言。\n第一章 开始\n第一段。\n第二章 结束\n结束了。"
        let book = try BookImporter.fromTXT(Data(input.utf8), title:"测试")
        XCTAssertEqual(book.format,.txt)
        XCTAssertEqual(book.chapters.count,3)
        XCTAssertTrue(book.chapters[1].plainText.contains("第一段"))
        XCTAssertEqual(book.chapters[2].title,"第二章 结束")
    }
    func testTXTManualEncodings() throws {
        let text = "你好，世界。古書閱讀。"
        for codec in [TXTEncoding.utf8, .utf16LE, .utf16BE, .gb18030, .big5] {
            let bytes = try XCTUnwrap(text.data(using:try XCTUnwrap(codec.encoding)))
            let book = try BookImporter.fromTXT(bytes,title:"编码测试",encoding:codec)
            XCTAssertTrue(book.chapters[0].plainText.contains(text),codec.rawValue)
        }
    }
    func testTXTUTF16BOM() throws {
        let expected = "腕上阅读"
        let data = try XCTUnwrap(expected.data(using:.utf16))
        XCTAssertTrue(try BookImporter.fromTXT(data,title:"编码").chapters[0].plainText.contains(expected))
    }
    func testSafePaths() {
        XCTAssertEqual(BookImporter.safePath(root:"OPS/Text",href:"../Images/cover%20art.png#img"),"OPS/Images/cover art.png")
        XCTAssertNil(BookImporter.safePath(root:"OPS",href:"../../escape.png"))
        XCTAssertNil(BookImporter.safePath(root:"OPS",href:"https://example.com/image.png"))
        XCTAssertNil(BookImporter.safePath(root:"OPS",href:"/private.png"))
    }
    func testUnicodeSplitRoundTrip() {
        let source = String(repeating:"e\u{301}👩🏽‍💻字",count:10)
        let chunks = BookImporter.split(source,maxCharacters:7)
        XCTAssertEqual(chunks.joined(),source)
        XCTAssertTrue(chunks.allSatisfy{$0.count<=7})
    }
    func testEPUBSpineAndInlineImage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appendingPathComponent("sample.epub")
        let archive = try Archive(url:url,accessMode:.create)
        let container = "<?xml version=\"1.0\"?><container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OPS/package.opf\"/></rootfiles></container>"
        let opf = "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><metadata><dc:title>图文小说</dc:title><dc:creator>测试者</dc:creator></metadata><manifest><item id=\"a\" href=\"Text/a.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"i\" href=\"Images/x.png\" media-type=\"image/png\"/></manifest><spine><itemref idref=\"a\"/></spine></package>"
        let xhtml = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>春日</h1><p>前文&amp;文字</p><img src=\"../Images/x.png\" alt=\"插画\"/><p>后文&nbsp;继续。</p></body></html>"
        let png = try XCTUnwrap(Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP8z4AATAxEcQAz0QEHOoQ+uAAAAABJRU5ErkJggg=="))
        for (path,data) in [("META-INF/container.xml",Data(container.utf8)),("OPS/package.opf",Data(opf.utf8)),("OPS/Text/a.xhtml",Data(xhtml.utf8)),("OPS/Images/x.png",png)] {
            try archive.addEntry(with:path,type:.file,uncompressedSize:Int64(data.count),compressionMethod:.deflate) { position,size in
                data.subdata(in:Int(position)..<Int(position)+size)
            }
        }
        let book = try BookImporter.fromEPUB(url,fallbackTitle:"fallback")
        XCTAssertEqual(book.title,"图文小说")
        XCTAssertEqual(book.author,"测试者")
        XCTAssertEqual(book.chapters.count,1)
        XCTAssertEqual(book.chapters[0].blocks.map(\.kind),[.text,.image,.text])
        XCTAssertEqual(book.assets["OPS/Images/x.png"],png)
        XCTAssertTrue(book.chapters[0].plainText.contains("后文"))
    }
    func testPaginationPreservesEveryCharacter() {
        let source = String(repeating:"第一章　测试👩🏽‍💻，\nABC español e\u{301}。\n",count:100)
        var style = ReaderSettings()
        style.fontSize=17
        let p = TextPager(source,size:CGSize(width:155,height:165),settings:style)
        XCTAssertGreaterThan(p.ranges.count,1)
        XCTAssertEqual(p.ranges.indices.map{p.pageText($0)}.joined(),source)
        XCTAssertNotNil(p.render(0))
        style.fontSize=24
        let larger = TextPager(source,size:CGSize(width:155,height:165),settings:style)
        XCTAssertGreaterThanOrEqual(larger.ranges.count,p.ranges.count)
    }
    func testBookRoundTrip() throws {
        let book = Book(title:"测试",format:.epub,chapters:[.init(title:"",blocks:[.prose("正文"),.image("a")])],assets:["a":Data([1,2,3])])
        let copy = try JSONDecoder().decode(Book.self,from:JSONEncoder().encode(book)).validated()
        XCTAssertEqual(book,copy)
    }
}
