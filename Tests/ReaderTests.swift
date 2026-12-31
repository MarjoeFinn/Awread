import XCTest
import UIKit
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

    func testOldBookmarkAndSliceRoundTrip() throws {
        let old = Data(#"{"chapter":0,"block":0,"offsetUTF16":0,"pdfPage":7}"#.utf8)
        var position = try JSONDecoder().decode(ReadingPosition.self,from:old)
        XCTAssertNil(position.pdfSlice)
        XCTAssertEqual(position.pdfPage,7)
        position.pdfSlice = 2
        let saved = try JSONEncoder().encode(position)
        XCTAssertEqual(try JSONDecoder().decode(ReadingPosition.self,from:saved),position)
    }

    func testStripCoverageWithoutBlankRow() throws {
        var gray = [UInt8](repeating:255,count:100*260)
        for y in 10..<250 {
            for x in 15..<85 { gray[y*100+x] = 12 }
        }
        let layout = PaperLayout(width:100,height:260,gray:gray,aspect:1)
        XCTAssertEqual(layout.content,CGRect(x:12,y:7,width:76,height:246))
        XCTAssertEqual(layout.strips.first?.minY,layout.content.minY)
        XCTAssertEqual(layout.strips.last?.maxY,layout.content.maxY)
        XCTAssertGreaterThan(layout.strips.count,2)
        for (a,b) in zip(layout.strips,layout.strips.dropFirst()) {
            XCTAssertLessThan(b.minY,a.maxY)
            XCTAssertGreaterThan(b.minY,a.minY)
            XCTAssertEqual(b.width,layout.content.width)
        }
        let blank = PaperLayout(width:100,height:260,gray:Array(repeating:255,count:26000),aspect:1)
        XCTAssertEqual(blank.strips,[CGRect(x:0,y:0,width:100,height:260)])
    }

    func testPDFPageAndStripTraversal() throws {
        let bounds = CGRect(x:0,y:0,width:180,height:400)
        let data = UIGraphicsPDFRenderer(bounds:bounds).pdfData { renderer in
            for _ in 0..<2 {
                renderer.beginPage()
                let ctx = renderer.cgContext
                ctx.setFillColor(CGColor(gray:0,alpha:1))
                for y in stride(from:20,through:340,by:20) {
                    ctx.fill(CGRect(x:20,y:y,width:135,height:8))
                }
            }
        }
        let book = Book(title:"扫描",format:.pdf,pdf:data,pdfPageCount:2)
        let size = CGSize(width:181,height:182)
        let engine = PageEngine(book:book,settings:ReaderSettings(),size:size,scale:2,originalPDF:false)
        var page = engine.page(at:ReadingPosition())
        XCTAssertNil(page.previous)
        XCTAssertNotNil(page.image)
        XCTAssertEqual(page.next?.pdfSlice,1)
        XCTAssertLessThan(try XCTUnwrap(page.image).width,try XCTUnwrap(page.original).width)
        var seen = Set<ReadingPosition>()
        while let next = page.next {
            guard seen.insert(page.position).inserted else { return XCTFail("Loop in slices") }
            let other = engine.page(at:next)
            let previous = try XCTUnwrap(other.previous)
            XCTAssertEqual(engine.page(at:previous).position,page.position)
            page = other
        }
        XCTAssertEqual(page.position.pdfPage,1)
        let full = PageEngine(book:book,settings:ReaderSettings(),size:size,scale:2,originalPDF:true)
        XCTAssertEqual(full.page(at:ReadingPosition()).next?.pdfPage,1)
    }

    func testTextTurnAcrossChaptersAndBack() throws {
        let source = String(repeating:"连续翻页👩🏽‍💻。",count:90)
        let book = Book(title:"跨章",format:.epub,chapters:[
            .init(title:"第一章",text:source),.init(title:"第二章",text:"结尾")])
        let engine = PageEngine(book:book,settings:ReaderSettings(),size:CGSize(width:175,height:180),scale:2,originalPDF:false)
        var page = engine.page(at:ReadingPosition())
        XCTAssertNil(page.previous)
        var reconstructed = page.label
        while let next = page.next {
            let other = engine.page(at:next)
            let back = try XCTUnwrap(other.previous)
            XCTAssertEqual(engine.page(at:back).position,page.position)
            page = other
            reconstructed += page.label
            if reconstructed.count > source.count + 2 { return XCTFail("Loop in text") }
        }
        XCTAssertEqual(reconstructed,source + "结尾")
        XCTAssertEqual(page.position.chapter,1)
    }

    func testLargeCrownTravelCalibrationAndPaging() throws {
        for travel in [255.0,256.0,257.0,1809.43,100000.0] {
            XCTAssertTrue(CrownTravel.accepts(travel))
            var style = ReaderSettings()
            style.crownTravel = travel
            let restored = try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(style)).clamped
            XCTAssertEqual(restored.crownTravel,travel)
            var gate = CrownPageGate()
            XCTAssertEqual(gate.update(to:travel-1,enabled:true,travel:travel),0)
            XCTAssertEqual(gate.update(to:travel,enabled:true,travel:travel),1)
            XCTAssertEqual(gate.update(to:0,enabled:true,travel:travel),-1)
        }
        XCTAssertFalse(CrownTravel.accepts(.infinity))
        XCTAssertFalse(CrownTravel.accepts(0))
    }

    func testSharedSettingsMergeWithoutStaleOverrides() throws {
        let base = ReaderSettings()
        var phone = base, watch = base
        phone.pdfTop = 32
        phone.fontSize = 22
        phone.markEdits(from:base,at:10)
        watch.crownTravel = 1809.43
        watch.pdfBottom = 16
        watch.markEdits(from:base,at:11)
        let incoming = try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(watch))
        phone.mergeNewerControls(from:incoming)
        XCTAssertEqual(phone.pdfTop,32)
        XCTAssertEqual(phone.pdfBottom,16)
        XCTAssertEqual(phone.crownTravel,1809.43)
        XCTAssertEqual(phone.fontSize,22)
        var reset = ReaderSettings()
        reset.markEdits(from:phone,at:12)
        reset.mergeNewerControls(from:watch)
        XCTAssertEqual(reset.crownTravel,CrownTravel.standard)
        XCTAssertEqual(reset.pdfBottom,PDFWindow.standard)
        watch.mergeNewerControls(from:reset)
        XCTAssertEqual(watch.crownTravel,CrownTravel.standard)
        XCTAssertEqual(watch.layoutStyle,base.layoutStyle)
    }

    func testPDFRangeAndCoverage() {
        let screen = CGSize(width:187,height:223)
        var settings = ReaderSettings()
        let safe = PDFWindow(screen:screen,immersive:true,pdf:true,settings:settings)
        XCTAssertEqual(safe.top,24)
        XCTAssertEqual(safe.bottom,24)
        settings.pdfTop = 8
        settings.pdfBottom = 40
        let custom = PDFWindow(screen:screen,immersive:true,pdf:true,settings:settings)
        XCTAssertEqual(custom.top,8)
        XCTAssertEqual(custom.bottom,40)
        XCTAssertEqual(custom.size.height,175)
        XCTAssertEqual(PDFWindow(screen:screen,immersive:true,pdf:false,settings:settings).size,screen)
        settings.pdfTop = 0
        settings.pdfBottom = 0
        XCTAssertEqual(PDFWindow(screen:screen,immersive:true,pdf:true,settings:settings).size,screen)
        for edge in [0.0,8,24,44] {
            settings.pdfTop = edge
            settings.pdfBottom = edge
            let view = PDFWindow(screen:screen,immersive:true,pdf:true,settings:settings)
            let aspect = view.size.height/view.size.width
            let strips = PaperLayout(width:200,height:700,gray:[UInt8](repeating:0,count:140000),
                                     aspect:aspect,fullHeight:true).strips
            XCTAssertEqual(strips.first?.minY,0)
            XCTAssertEqual(strips.last?.maxY,700)
            for rect in strips { XCTAssertLessThanOrEqual(rect.height,rect.width*aspect) }
            for (a,b) in zip(strips,strips.dropFirst()) {
                XCTAssertLessThan(b.minY,a.maxY)
                XCTAssertGreaterThan(b.maxY,a.maxY)
            }
        }
    }

    func testTouchModesAndInteractiveCancel() throws {
        let screen = CGSize(width:187,height:223)
        XCTAssertEqual(ReaderSettings().touchMode,.instant)
        XCTAssertEqual(TouchMode.scroll.movement(CGSize(width:0,height:-111.5),in:screen),0.5)
        XCTAssertNil(TouchMode.scroll.movement(CGSize(width:80,height:10),in:screen))
        XCTAssertFalse(TouchMode.scroll.commits(0.5,projected:2))
        XCTAssertTrue(TouchMode.scroll.commits(-1,projected:-1))
        for mode in [TouchMode.curl,.slide,.cover] {
            XCTAssertFalse(mode.commits(0.08,projected:0.1))
            XCTAssertTrue(mode.commits(0.4,projected:0.4))
            XCTAssertTrue(mode.commits(-0.15,projected:-0.8))
            XCTAssertFalse(mode.commits(-0.15,projected:0.8))
            XCTAssertNil(mode.movement(CGSize(width:1,height:50),in:screen))
        }
        for mode in TouchMode.allCases {
            var phone = ReaderSettings(), watch = ReaderSettings()
            phone.touchMode = mode
            phone.markEdits(from:watch,at:99)
            watch.mergeNewerControls(from:try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(phone)))
            XCTAssertEqual(watch.touchMode,mode)
            XCTAssertEqual(watch.layoutStyle,ReaderSettings().layoutStyle)
            XCTAssertEqual(watch.pinchMode,.twice)
        }
    }

    func testFoldAndPDFScrollGeometry() {
        for i in 0...100 {
            let t = CGFloat(i)/100
            let a = PageFold(width:187,progress:t,fromBottom:true)
            let b = PageFold(width:187,progress:t,fromBottom:false)
            XCTAssertEqual(a.tilt,-b.tilt,accuracy:0.001)
            XCTAssertGreaterThanOrEqual(a.middle-abs(a.tilt),-0.001)
            XCTAssertLessThanOrEqual(a.middle+abs(a.tilt),187.001)
            if i == 0 || i == 100 { XCTAssertEqual(a.band,0,accuracy:0.001) }
        }
        let strips = [CGRect(x:0,y:0,width:150,height:200),CGRect(x:0,y:165,width:150,height:200)]
        XCTAssertEqual(ReaderPage.stride(in:strips,at:0,step:1),0.825,accuracy:0.0001)
        XCTAssertEqual(ReaderPage.stride(in:strips,at:1,step:-1),0.825,accuracy:0.0001)
        XCTAssertEqual(ReaderPage.stride(in:strips,at:1,step:1),1)
    }

    func testZoomDismissalRearmsNativeScrolling() {
        var panel = ReaderPanel()
        for cycle in 1...40 {
            panel.present()
            XCTAssertTrue(panel.blocksInput)
            panel.showImage()
            XCTAssertTrue(panel.zooming)
            XCTAssertTrue(panel.isPresented)
            panel.isPresented = false
            XCTAssertTrue(panel.blocksInput)
            panel.didDismiss()
            XCTAssertFalse(panel.zooming)
            XCTAssertEqual(panel.revision,cycle)
            XCTAssertTrue(PageShortcut.enabled(preference:true,active:true,obstructed:panel.blocksInput,hasNext:true))
            var gate = HandScrollGate()
            XCTAssertTrue(gate.move(to:2,time:1))
            XCTAssertFalse(gate.move(to:35,time:1.05))
        }
    }

    func testLegacyPinchPreferenceAndSharedProseSettings() throws {
        var old = ReaderSettings()
        old.doubleTap = false
        let restored = try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(old))
        XCTAssertEqual(restored.pinchMode,.off)
        var watch = restored
        watch.pinchMode = .once
        watch.markEdits(from:restored,at:10)
        XCTAssertEqual(watch.layoutStyle,restored.layoutStyle)
        var phone = restored
        phone.hanScript = .simplified
        phone.paragraphFlow = .reflow
        phone.firstLine = .two
        phone.markEdits(from:restored,at:11)
        phone.mergeNewerControls(from:watch)
        watch.mergeNewerControls(from:phone)
        XCTAssertEqual(watch.pinchMode,.once)
        XCTAssertFalse(watch.doubleTap)
        XCTAssertEqual(phone,watch)
        XCTAssertEqual(try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(watch)),watch)
        XCTAssertEqual(ReaderSettings().pinchMode,.twice)
    }

    func testChineseParagraphModesAndOriginalPositions() {
        let original = "　　這句話似乎成了\n契機。\n\n\t　「聽說那位老師。」\n  A  B 👩🏽‍💻"
        var settings = ReaderSettings()
        let tidy = DisplayProse(original,style:settings)
        XCTAssertEqual(tidy.string,"這句話似乎成了\n契機。\n「聽說那位老師。」\nA  B 👩🏽‍💻")
        settings.paragraphFlow = .reflow
        settings.hanScript = .simplified
        let formatted = DisplayProse(original,style:settings)
        XCTAssertEqual(formatted.string,"这句话似乎成了契机。\n「听说那位老师。」\nA  B 👩🏽‍💻")
        let before = (original as NSString).range(of:"聽").location
        let after = (formatted.string as NSString).range(of:"听").location
        XCTAssertEqual(formatted.sourceOffset(after),before)
        XCTAssertEqual(HanScript.traditional.convert("读书时间"),"讀書時間")
        XCTAssertEqual(DisplayProse("第一段\n　第二段\n\n第三段\n「甲」\n英文 A\nB",style:settings).string,
                       "第一段\n第二段\n第三段\n「甲」\n英文 A\nB")
        settings.firstLine = .source
        settings.paragraphFlow = .source
        settings.hanScript = .source
        XCTAssertEqual(DisplayProse(original,style:settings).string,original)
    }

    func testReflowBookmarksAndRoundTrip() {
        let original = String(repeating:"　　還能節省時間。\n\n\t讀書與生活。👩🏽‍💻\n",count:60)
        let size = CGSize(width:187,height:223)
        for mode in FirstLine.allCases {
            var style = ReaderSettings()
            style.firstLine = mode
            style.hanScript = .simplified
            let pager = TextPager(original,size:size,settings:style,rounded:true)
            XCTAssertGreaterThan(pager.ranges.count,1)
            XCTAssertEqual(pager.ranges.indices.map { pager.pageText($0) }.joined(),DisplayProse(original,style:style).string)
            for i in pager.ranges.indices {
                XCTAssertEqual(pager.pageIndex(offset:pager.sourceStarts[i]),i)
                if i > 0 { XCTAssertGreaterThan(pager.sourceStarts[i],pager.sourceStarts[i-1]) }
            }
        }
    }

    func testHandTurnFiresAtStartOnly() {
        var gate = HandScrollGate()
        XCTAssertFalse(gate.move(to:0,time:0))
        XCTAssertFalse(gate.move(to:0.8,time:0.01))
        XCTAssertTrue(gate.move(to:1.1,time:0.02))
        for i in 2...223 {
            XCTAssertFalse(gate.move(to:CGFloat(i),time:0.02+Double(i)*0.002))
        }
        gate.settle(at:223)
        XCTAssertTrue(gate.move(to:225,time:0.47))
        XCTAssertFalse(gate.move(to:446,time:0.51))
        // Recover if the end of the previous animation was not delivered.
        XCTAssertTrue(gate.move(to:450,time:1.5))
        XCTAssertFalse(gate.move(to:.nan,time:2))
    }

    func testHandTurnRepeatedScrollingAndRewind() {
        var gate = HandScrollGate()
        var turns = 0
        var base: CGFloat = 0
        for screen in 1...120 {
            let t = Double(screen)
            for dy: CGFloat in [0,0.25,2,35,109,222,223] {
                if gate.move(to:base+dy,time:t+Double(dy)/1000) { turns += 1 }
            }
            base += 223
            gate.settle(at:base)
            if screen.isMultiple(of:33) {
                XCTAssertFalse(gate.move(to:0,time:t+0.4))
                base = 0
                gate.settle(at:0)
            }
        }
        XCTAssertEqual(turns,120)
    }

    func testWallpaperCropCoverageAndBounds() {
        let canvas = CGSize(width:187,height:223)
        for source in [CGSize(width:2048,height:400),CGSize(width:500,height:1900),canvas] {
            let initial = WallpaperCrop()
            let box = initial.rect(source:source,canvas:canvas)
            XCTAssertEqual(box.midX,canvas.width/2,accuracy:0.001)
            XCTAssertEqual(box.midY,canvas.height/2,accuracy:0.001)
            for x: CGFloat in [-10000,0,10000] {
                let crop = initial.adjusted(source:source,canvas:canvas,drag:CGSize(width:x,height:-x),scale:9)
                XCTAssertEqual(crop.zoom,6)
                let rect = crop.rect(source:source,canvas:canvas)
                XCTAssertLessThanOrEqual(rect.minX,0.001)
                XCTAssertLessThanOrEqual(rect.minY,0.001)
                XCTAssertGreaterThanOrEqual(rect.maxX,canvas.width-0.001)
                XCTAssertGreaterThanOrEqual(rect.maxY,canvas.height-0.001)
                XCTAssertEqual(rect.width/rect.height,source.width/source.height,accuracy:0.0001)
            }
        }
    }

    func testWallpaperJPEGSyncAndOpacity() throws {
        let image = UIGraphicsImageRenderer(size:CGSize(width:400,height:300)).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x:0,y:0,width:400,height:300))
            UIColor.red.setFill()
            ctx.fill(CGRect(x:0,y:0,width:200,height:300))
        }
        let data = try WallpaperDraft.prepare(try XCTUnwrap(image.pngData()))
        let draft = WallpaperDraft(id:UUID(),source:data,crop:WallpaperCrop(zoom:2,x:1,y:0))
        let photo = try draft.export(transparency:0.65)
        XCTAssertLessThanOrEqual(photo.jpeg.count,ReadingWallpaper.byteLimit)
        XCTAssertEqual(photo.opacity,0.35,accuracy:0.001)
        let cg = try XCTUnwrap(PageRaster.image(photo.jpeg))
        XCTAssertEqual(Double(cg.width)/Double(cg.height),187.0/223,accuracy:0.01)
        let context = try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(cg,in:CGRect(x:0,y:0,width:1,height:1))
        let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to:UInt8.self)
        withExtendedLifetime(context) { XCTAssertGreaterThan(pixel[0],pixel[2]) }
        var settings = ReaderSettings()
        settings.wallpaper = photo
        let payload = try JSONEncoder().encode(settings)
        XCTAssertLessThan(payload.count,60*1024)
        let restored = try JSONDecoder().decode(ReaderSettings.self,from:payload)
        XCTAssertEqual(restored.wallpaper,photo)
        XCTAssertEqual(restored.layoutStyle,ReaderSettings().layoutStyle)
        XCTAssertEqual(try draft.export(transparency:1).opacity,0)
        XCTAssertEqual(try draft.export(transparency:0).opacity,1)
        XCTAssertThrowsError(try WallpaperDraft.prepare(Data([0,1,2])))
    }

    func testShortcutRestoresAfterMenuAndWake() {
        let states = [(true,false,true),(true,true,false),(false,false,false),(true,false,true)]
        for (active,obstructed,expected) in states {
            XCTAssertEqual(PageShortcut.enabled(preference:true,active:active,obstructed:obstructed,hasNext:true),expected)
        }
        XCTAssertFalse(PageShortcut.enabled(preference:false,active:true,obstructed:false,hasNext:true))
        XCTAssertFalse(PageShortcut.enabled(preference:true,active:true,obstructed:false,hasNext:false))
    }

    @MainActor
    func testRapidTurnsResumeAndStop() async throws {
        let chapters = (0..<12).map { BookChapter(title:String($0),text:"正文 \($0)") }
        let book = Book(title:"连续翻页",chapters:chapters)
        defer { UserDefaults.standard.removeObject(forKey:"reading.position." + book.id.uuidString) }
        let session = ReadingSession(book:book)
        let size = CGSize(width:175,height:180)
        session.layout(size:size,style:ReaderSettings(),scale:2,original:false)
        for _ in 0..<500 {
            if session.page != nil { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTAssertEqual(session.page?.position.chapter,0)
        for _ in 0..<8 { session.turn(1) }
        for _ in 0..<500 {
            if session.page?.position.chapter == 8 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTAssertEqual(session.page?.position.chapter,8)
        session.stop()
        session.turn(1)
        XCTAssertEqual(Positions.load(book).chapter,8)
        XCTAssertEqual(session.page?.position.chapter,8)
    }

    func testCrownTravelIndependentOfSampling() {
        var gate = CrownPageGate()
        let samples = [0.25,0.5,1.5,3.8,4,5,8.1,13,15.8]
        let steps = samples.map { gate.update(to:$0,enabled:true,travel:4) }
        XCTAssertEqual(steps,[0,0,0,0,1,0,1,1,0])
        XCTAssertEqual(gate.update(to:16,enabled:true,travel:4),1)
        gate.reset(at:0)
        XCTAssertEqual(gate.update(to:16,enabled:true,travel:4),4)
        gate.reset(at:0)
        XCTAssertEqual(gate.update(to:16,enabled:true,travel:8),2)
    }

    func testCrownDirectionAndMenu() {
        var gate = CrownPageGate()
        XCTAssertEqual(gate.update(to:7,enabled:true,travel:8),0)
        XCTAssertEqual(gate.update(to:-1,enabled:true,travel:8),-1)
        XCTAssertEqual(gate.update(to:-18,enabled:true,travel:8),-2)
        XCTAssertEqual(gate.update(to:100,enabled:false,travel:8),0)
        XCTAssertEqual(gate.update(to:101,enabled:true,travel:8),0)
        gate.reset(at:101)
        XCTAssertEqual(gate.update(to:108,enabled:true,travel:8),0)
        XCTAssertEqual(gate.update(to:109,enabled:true,travel:8),1)
        XCTAssertEqual(gate.update(to:.nan,enabled:true,travel:8),0)
        XCTAssertEqual(gate.update(to:109,enabled:true,travel:8),0)
    }

    func testCrownTravelMigrationAndSync() throws {
        var settings = ReaderSettings()
        settings.fontSize = 21
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(settings)) as? [String:Any])
        json["crownSpeed"] = "快速"
        let old = try JSONDecoder().decode(ReaderSettings.self,from:JSONSerialization.data(withJSONObject:json))
        XCTAssertEqual(old.crownTravel,CrownTravel.standard)
        settings.crownTravel = 6.25
        let copy = try JSONDecoder().decode(ReaderSettings.self,from:JSONEncoder().encode(settings))
        XCTAssertEqual(copy.crownTravel,6.25)
        XCTAssertEqual(copy.fontSize,21)
        XCTAssertEqual(copy.layoutStyle,old.layoutStyle)
        XCTAssertEqual(CrownTravel.valid(.nan),CrownTravel.standard)
        XCTAssertGreaterThan(CrownTravel.valid(-1),0)
    }

    func testUpperThirdMenuAndPageZones() {
        for size in [CGSize(width:187,height:223),CGSize(width:205,height:251)] {
            let edge = size.height / 3
            for x in [CGFloat(0),size.width/2,size.width-1] {
                XCTAssertEqual(ReaderTapZone.hit(CGPoint(x:x,y:edge-0.1),in:size),.menu)
            }
            XCTAssertEqual(ReaderTapZone.hit(CGPoint(x:10,y:edge+1),in:size),.previous)
            XCTAssertEqual(ReaderTapZone.hit(CGPoint(x:size.width-1,y:edge+1),in:size),.next)
        }
    }

    func testFullScreenPagination() {
        let content = String(repeating:"手表全屏分行，下一页👩🏽‍💻。",count:90)
        let pager = TextPager(content,size:CGSize(width:187,height:223),settings:ReaderSettings(),rounded:true)
        XCTAssertEqual(pager.ranges.indices.map { pager.pageText($0) }.joined(),content)
        XCTAssertGreaterThan(pager.ranges.count,1)
        XCTAssertEqual(pager.size.height,223)
        XCTAssertEqual(pager.render(0)?.height,446)
    }

    func testEdgeToEdgePDFStrips() {
        let gray = [UInt8](repeating:0,count:200*340)
        let layout = PaperLayout(width:200,height:340,gray:gray,aspect:1.2,fullHeight:true)
        XCTAssertEqual(layout.strips.map { $0.height },[240,240])
        XCTAssertEqual(layout.strips.first?.minY,0)
        XCTAssertEqual(layout.strips.last?.maxY,340)
    }

    private func alphaMask(_ image: CGImage) throws -> [UInt8] {
        XCTAssertEqual(image.bitsPerPixel,32)
        XCTAssertEqual(image.alphaInfo,.premultipliedLast)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        var mask = [UInt8]()
        mask.reserveCapacity(image.width * image.height)
        withExtendedLifetime(data) {
            for y in 0..<image.height {
                let row = y * image.bytesPerRow
                for x in 0..<image.width { mask.append(pixels[row + x*4 + 3]) }
            }
        }
        return mask
    }

    func testFullScreenInkReachesTopAndBottom() throws {
        var settings = ReaderSettings()
        settings.margin = 12
        let pager = TextPager(String(repeating:"满屏阅读",count:180),size:CGSize(width:187,height:223),
                              settings:settings,rounded:true)
        let image = try XCTUnwrap(pager.render(0))
        let mask = try alphaMask(image)
        XCTAssertTrue(mask.prefix(image.width*4).contains { $0 > 30 })
        XCTAssertTrue(mask.suffix(image.width*4).contains { $0 > 30 })
    }

    func testTransparentMarginsAndUniformLineHeight() throws {
        for theme in [ReaderTheme.green, .parchment] {
            var style = ReaderSettings()
            style.margin = 10
            style.theme = theme
            let pager = TextPager(String(repeating:"田",count:450),size:CGSize(width:187,height:223),
                                  settings:style,rounded:true)
            for page in [0,1] {
                let image = try XCTUnwrap(pager.render(page,scale:2))
                let w = image.width, h = image.height
                XCTAssertEqual(w,374)
                XCTAssertEqual(h,446)
                let mask = try alphaMask(image)
                var heights = [Int]()
                var height = 0
                // The vertical strokes of 田 connect every row of a glyph.
                // Measure rasterized ink, independent of the color of either theme.
                for y in 0..<h {
                    let row = mask[(y*w)..<((y+1)*w)]
                    XCTAssertTrue(row.prefix(20).allSatisfy { $0 == 0 })
                    XCTAssertTrue(row.suffix(20).allSatisfy { $0 == 0 })
                    if row.contains(where:{ $0 > 32 }) { height += 1 }
                    else if height > 0 { heights.append(height); height = 0 }
                }
                if height > 0 { heights.append(height) }
                XCTAssertGreaterThanOrEqual(heights.count,4)
                let shortest = try XCTUnwrap(heights.min())
                let tallest = try XCTUnwrap(heights.max())
                XCTAssertGreaterThan(shortest,18)
                XCTAssertLessThanOrEqual(tallest-shortest,1,"\(theme) page \(page): \(heights)")
            }
        }
    }
}

extension ReaderTests {
    @MainActor
    func testFlowCrossesChaptersAndReverses() async throws {
        let chapters = (0..<40).map { BookChapter(title:String($0),text:"短文") }
        let book = Book(title:"连续滚动",chapters:chapters)
        let session = ReadingSession(book:book)
        defer {
            session.stop()
            UserDefaults.standard.removeObject(forKey:"reading.position." + book.id.uuidString)
        }
        session.layout(size:CGSize(width:175,height:180),style:ReaderSettings(),scale:2,original:false,rounded:true,continuous:true)
        for _ in 0..<500 {
            if session.visiblePages().count >= 4 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let rows = session.visiblePages()
        XCTAssertGreaterThanOrEqual(rows.count,4)
        let distance = rows.prefix(3).reduce(CGFloat(0)) { $0 + $1.height } + 7
        session.scroll(by:distance)
        for _ in 0..<500 {
            if session.page?.position.chapter == 3 && session.scrollY == 7 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTAssertEqual(session.page?.position.chapter,3)
        XCTAssertEqual(session.scrollY,7,accuracy:0.01)
        let frames = session.visiblePages()
        for (a,b) in zip(frames,frames.dropFirst()) {
            XCTAssertEqual(a.y+a.height,b.y,accuracy:0.01)
            XCTAssertEqual(a.page.position.chapter+1,b.page.position.chapter)
        }
        session.scroll(by:-distance)
        for _ in 0..<500 {
            if session.page?.position.chapter == 0 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        XCTAssertEqual(session.page?.position.chapter,0)
        XCTAssertEqual(session.scrollY,0,accuracy:0.01)
    }

    func testFolderSyncPreservesBooks() throws {
        var phone = ShelfIndex()
        let first = try XCTUnwrap(phone.ensure(["分类"],under:nil))
        let second = try XCTUnwrap(phone.ensure(["科幻"],under:first))
        let book = UUID(), another = UUID()
        phone.place(book,in:second)
        var watch = try JSONDecoder().decode(ShelfIndex.self,from:JSONEncoder().encode(phone))
        XCTAssertEqual(watch.folder(of:book),second)
        XCTAssertEqual(watch.parent(second),first)
        XCTAssertTrue(watch.rename(second,to:"小说"))
        phone.place(another,in:first)
        watch.merge(phone)
        phone.merge(watch)
        XCTAssertEqual(phone,watch)
        XCTAssertEqual(phone.name(second),"小说")
        phone.dissolve(first)
        watch.merge(phone)
        XCTAssertNil(watch.parent(second))
        XCTAssertNil(watch.folder(of:another))
        XCTAssertEqual(watch.folder(of:book),second)
        XCTAssertEqual(watch.locations.count,2)
    }

    func testNestedDirectoryZipAndRAR() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let folder = root.appendingPathComponent("书架/地质/矿物",isDirectory:true)
        var batch = BookBatch(encoding:.automatic)
        defer {
            for (summary,_) in batch.imported { try? BookFiles.delete(summary.id) }
            try? fm.removeItem(at:root)
        }
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("测试文本".utf8).write(to:folder.appendingPathComponent("story.txt"))
        let zipURL = root.appendingPathComponent("书单.zip")
        do {
            let archive = try Archive(url:zipURL,accessMode:.create)
            let data = Data("系列丛书".utf8)
            for path in ["小说/A/story.txt","小说/B/story.txt","__MACOSX/book.txt"] {
                try archive.addEntry(with:path,type:.file,uncompressedSize:Int64(data.count),compressionMethod:.deflate) { position,size in
                    data.subdata(in:Int(position)..<Int(position)+size)
                }
            }
        }
        let rarURL = root.appendingPathComponent("合集.rar")
        // RAR4 stored entry containing our short plain text fixture.
        let data = try XCTUnwrap(Data(base64Encoded:"UmFyIRoHAM+QcwAADQAAAAAAAABMwXQAgDYAGQAAABkAAAAD8MUtygAAAAAUMBYApIEAAE5vdmVscy9TcGFjZS9zdG9yeS50eHRjaGFwdGVyIG9uZQpIZWxsbyByZWFkZXIuxD17AEAHAA=="))
        try data.write(to:rarURL)
        batch.load([root.appendingPathComponent("书架"),zipURL,rarURL])
        XCTAssertTrue(batch.failures.isEmpty,batch.failures.joined(separator:","))
        XCTAssertEqual(batch.imported.count,4)
        XCTAssertEqual(Set(batch.imported.map { $0.1 }),Set([["书架","地质","矿物"],["书单","小说","A"],["书单","小说","B"],["合集","Novels","Space"]]))
        XCTAssertEqual(Set(batch.imported.map { $0.0.id }).count,4)
        let summary = try XCTUnwrap(batch.imported.last?.0)
        XCTAssertEqual(summary.title,"story")
        let book = try BookFiles.read(BookFiles.url(summary.id))
        XCTAssertTrue(book.chapters[0].plainText.contains("Hello reader."))
        XCTAssertNil(BookBatch.components("../bad.txt"))
        XCTAssertNil(BookBatch.components("/etc/bad.txt"))
        XCTAssertNil(BookBatch.components("A\\..\\bad.txt"))
    }
}

extension ReaderTests {
    func testCrownScrollUsesFractionalTravelAndReversesImmediately() {
        var gate = CrownPageGate()
        XCTAssertEqual(gate.scrollScreens(to:0.125,enabled:true,travel:8),1.0/64)
        XCTAssertEqual(gate.scrollScreens(to:4,enabled:true,travel:8),31.0/64)
        XCTAssertEqual(gate.scrollScreens(to:3.9375,enabled:true,travel:8),-1.0/128)
        XCTAssertEqual(gate.scrollScreens(to:3.9375,enabled:true,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:-12.0625,enabled:true,travel:8),-2)
    }

    func testCrownScrollPreservesSubpixelMotionAndCalibration() {
        for travel in [0.25,8.0,1809.43] {
            var gate = CrownPageGate()
            var sum: CGFloat = 0
            for tick in 1...4096 {
                let value = travel * Double(tick) / 4096
                sum += gate.scrollScreens(to:value,enabled:true,travel:travel)
            }
            XCTAssertEqual(sum,1,accuracy:0.00001)
            XCTAssertEqual(gate.scrollScreens(to:0,enabled:true,travel:travel),-1,accuracy:0.00001)
        }
    }

    func testCrownScrollDoesNotCarryPageRemainderOrMenuTravel() {
        var gate = CrownPageGate()
        XCTAssertEqual(gate.update(to:7,enabled:true,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:8,enabled:true,travel:8),0.125)
        XCTAssertEqual(gate.update(to:9,enabled:true,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:90,enabled:false,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:.nan,enabled:true,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:.infinity,enabled:true,travel:8),0)
        XCTAssertEqual(gate.scrollScreens(to:89,enabled:true,travel:8),-0.125)
        gate.reset(at:89)
        XCTAssertEqual(gate.update(to:81,enabled:true,travel:8),-1)
    }

    @MainActor
    func testCrownScrollFromTouchAcrossWarmChaptersAndBack() async throws {
        let chapters = (0..<48).map { BookChapter(title:String($0),text:"短文") }
        let book = Book(title:"表冠双向滚动",chapters:chapters)
        let session = ReadingSession(book:book)
        defer {
            session.stop()
            UserDefaults.standard.removeObject(forKey:"reading.position." + book.id.uuidString)
        }
        session.layout(size:CGSize(width:175,height:180),style:ReaderSettings(),scale:2,
                       original:false,rounded:true,continuous:true)
        for _ in 0..<500 {
            let height = session.visiblePages().reduce(CGFloat(0)) { $0 + $1.height }
            if height >= 180 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        // Take over a partially scrolled page. Forward rendering may still be in flight.
        session.scroll(by:3)
        session.scrollByCrown(screens:0.5)
        for _ in 0..<500 {
            let start = session.page?.position.chapter ?? 0
            let h = session.visiblePages().first?.height ?? 0
            if abs(CGFloat(start)*h + session.scrollY - 93) < 0.01 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let first = try XCTUnwrap(session.visiblePages().first)
        XCTAssertGreaterThan(first.page.position.chapter,0)
        XCTAssertEqual(CGFloat(first.page.position.chapter)*first.height + session.scrollY,93,accuracy:0.01)
        session.endCrownScroll()
        session.scrollByCrown(screens:-0.5)
        XCTAssertEqual(session.page?.position.chapter,0)
        XCTAssertEqual(session.scrollY,3,accuracy:0.01)
        session.scrollByCrown(screens:-1)
        XCTAssertEqual(session.scrollY,0)
        session.scrollByCrown(screens:1.0/180)
        XCTAssertEqual(session.scrollY,1,accuracy:0.01)
    }
}

extension ReaderTests {
    @MainActor
    func testCrownReversalDropsPendingMotionBeforeNextRender() async throws {
        let chapters = (0..<60).map { BookChapter(title:String($0),text:"短文") }
        let book = Book(title:"切片等待",chapters:chapters)
        let session = ReadingSession(book:book)
        defer {
            session.stop()
            UserDefaults.standard.removeObject(forKey:"reading.position." + book.id.uuidString)
        }
        session.layout(size:CGSize(width:175,height:180),style:ReaderSettings(),scale:2,
                       original:false,continuous:true)
        for _ in 0..<500 {
            if session.visiblePages().reduce(CGFloat(0),{ $0 + $1.height }) >= 180 { break }
            try await Task.sleep(nanoseconds:10_000_000)
        }
        let height = try XCTUnwrap(session.visiblePages().first).height
        // All chapters are identical. Request more than the 2.6-screen prefetch
        // window, then reverse before the main actor can receive another bitmap.
        session.scrollByCrown(screens:4)
        let before = try XCTUnwrap(session.page).position.chapter
        let position = CGFloat(before)*height + session.scrollY
        XCTAssertLessThan(position,720)
        session.scrollByCrown(screens:-0.025)
        let after = try XCTUnwrap(session.page).position.chapter
        XCTAssertEqual(CGFloat(after)*height + session.scrollY,max(0,position-4.5),accuracy:0.01)
        session.scrollByCrown(screens:4)
        session.endCrownScroll()
        let parked = session.page?.position
        let y = session.scrollY
        try await Task.sleep(nanoseconds:120_000_000)
        XCTAssertEqual(session.page?.position,parked)
        XCTAssertEqual(session.scrollY,y,accuracy:0.01)
    }
}

extension ReaderTests {
    func testArchivePathsSurviveImportIndexAndWatchMerge() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = root.appendingPathComponent("合集/作者/系列")
        var batch = BookBatch(encoding:.automatic)
        defer {
            _ = BookFiles.deleteBatch(Set(batch.imported.map { $0.0.id }))
            try? fm.removeItem(at:root)
        }
        try fm.createDirectory(at:library.appendingPathComponent("空目录"),withIntermediateDirectories:true)
        let text = Data("正文".utf8)
        try text.write(to:library.appendingPathComponent("原文.txt"))
        func writeZip(_ url: URL, _ content: [(String,Data)]) throws {
            let archive = try Archive(url:url,accessMode:.create)
            for (path,data) in content {
                try archive.addEntry(with:path,type:.file,uncompressedSize:Int64(data.count),compressionMethod:.deflate) { pos,size in
                    data.subdata(in:Int(pos)..<Int(pos)+size)
                }
            }
        }
        let inner = root.appendingPathComponent("内.zip")
        try writeZip(inner,[("甲/第1卷/同名.txt",text),("乙/第1卷/同名.txt",text)])
        try writeZip(library.appendingPathComponent("外.zip"),[("上册/内.zip",try Data(contentsOf:inner)),("下册\\丛书\\地质.txt",text)])
        batch.load([root.appendingPathComponent("合集")])
        XCTAssertTrue(batch.failures.isEmpty,batch.failures.joined())
        XCTAssertEqual(batch.imported.count,4)
        var phone = ShelfIndex()
        let target = try XCTUnwrap(phone.ensure(["已选"],under:nil))
        phone.importTree(batch.directories,books:batch.imported,under:target)
        var watch = ShelfIndex()
        watch.merge(try JSONDecoder().decode(ShelfIndex.self,from:JSONEncoder().encode(phone)))
        let paths = Set(batch.imported.map { watch.lineage(watch.folder(of:$0.0.id)).map(\.name).joined(separator:"/") })
        let base = "已选/合集/作者/系列"
        XCTAssertEqual(paths,[base,base+"/外/上册/内/甲/第1卷",base+"/外/上册/内/乙/第1卷",base+"/外/下册/丛书"])
        XCTAssertTrue(watch.folders.values.contains { $0.name == "空目录" })
        XCTAssertEqual(watch.folders.values.filter { $0.name == "第1卷" }.count,2)
    }

    func testBatchScopeSearchAndLargeShelf() throws {
        let all = (0..<1200).map { Book(title:"卷\($0)",author:$0 % 2 == 0 ? "林" : "陈").summary }
        var index = ShelfIndex()
        let top = try XCTUnwrap(index.ensure(["合集"],under:nil))
        let branch = try XCTUnwrap(index.ensure(["上部"],under:top))
        for (n,item) in all.enumerated() { index.place(item.id,in:n < 600 ? branch : (n < 800 ? top : nil)) }
        let direct = ShelfResults(all:all,index:index,current:top,query:"",includeChildren:false,order:.added)
        XCTAssertEqual(direct.ids.count,200)
        XCTAssertEqual(direct.counts[branch],600)
        let recursive = ShelfResults(all:all,index:index,current:top,query:"",includeChildren:true,order:.title)
        XCTAssertEqual(recursive.ids.count,800)
        XCTAssertEqual(recursive.books[2].title,"卷2")
        let filtered = ShelfResults(all:all,index:index,current:top,query:"林 上部 TXT",includeChildren:false,order:.author)
        XCTAssertEqual(filtered.ids.count,300)
        let moved = try XCTUnwrap(index.ensure(["新分类"],under:nil))
        for id in filtered.ids { index.place(id,in:moved) }
        XCTAssertEqual(index.folder(of:all[0].id),moved)
        XCTAssertEqual(index.folder(of:all[1].id),branch)
        XCTAssertNil(index.folder(of:all[999].id))
    }

    func testDeleteBothSurvivesLateSnapshotsAndLegacyDecoding() throws {
        let a = UUID(), b = UUID(), reimport = UUID()
        var phone = ShelfIndex()
        let folder = try XCTUnwrap(phone.ensure(["文学"],under:nil))
        phone.place(a,in:folder)
        phone.place(b,in:folder)
        let legacy = try JSONEncoder().encode(phone)
        XCTAssertFalse(String(decoding:legacy,as:UTF8.self).contains("deletedIDs"))
        var watch = try JSONDecoder().decode(ShelfIndex.self,from:legacy)
        let old = watch
        phone.eraseEverywhere([a])
        watch.merge(try JSONDecoder().decode(ShelfIndex.self,from:JSONEncoder().encode(phone)))
        watch.merge(old)
        watch.place(a,in:folder,at:Date().timeIntervalSince1970+300)
        watch.place(reimport,in:folder)
        XCTAssertEqual(watch.deleted,[a])
        XCTAssertNil(watch.locations[a])
        XCTAssertEqual(watch.folder(of:b),folder)
        XCTAssertEqual(watch.folder(of:reimport),folder)
        phone.merge(watch)
        XCTAssertEqual(phone.deleted,[a])
        XCTAssertNil(phone.locations[a])
        XCTAssertEqual(phone.folder(of:reimport),folder)
    }

    func testPhoneOnlyBatchDeletesOnlySelectedFiles() throws {
        let a = try BookImporter.fromTXT(Data("甲".utf8),title:"同名")
        let b = try BookImporter.fromTXT(Data("乙".utf8),title:"同名")
        let c = try BookImporter.fromTXT(Data("丙".utf8),title:"保留")
        defer { _ = BookFiles.deleteBatch([a.id,b.id,c.id]) }
        var watch = ShelfIndex()
        let parent = watch.ensure(["原分类"],under:nil)
        for book in [a,b,c] {
            _ = try BookFiles.save(book)
            try Data([1]).write(to:BookFiles.coverURL(book.id))
            watch.place(book.id,in:parent)
        }
        let before = watch
        XCTAssertTrue(BookFiles.deleteBatch([a.id,b.id]).isEmpty)
        XCTAssertTrue(BookFiles.deleteBatch([a.id,b.id]).isEmpty)
        for id in [a.id,b.id] {
            for url in try [BookFiles.url(id),BookFiles.metaURL(id),BookFiles.coverURL(id)] {
                XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
            }
        }
        XCTAssertEqual(try BookFiles.read(BookFiles.url(c.id)).title,"保留")
        XCTAssertTrue(FileManager.default.fileExists(atPath:try BookFiles.coverURL(c.id).path))
        XCTAssertEqual(before,watch)
        XCTAssertTrue(watch.deleted.isEmpty)
    }

    func testPhoneCoversFromEPUBMetadataAndPDFFirstPage() throws {
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size:CGSize(width:100,height:150)).image { ctx in
            ctx.cgContext.setFillColor(UIColor.blue.cgColor)
            ctx.cgContext.fill(CGRect(x:0,y:0,width:100,height:150))
        }.pngData())
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        for version in [2,3] {
            let path = root.appendingPathComponent("test\(version).epub")
            let meta = version == 2 ? "<meta name=\"cover\" content=\"art\"/>" : ""
            let properties = version == 3 ? " properties=\"cover-image\"" : ""
            let opf = "<package><metadata>\(meta)</metadata><manifest><item id=\"art\" href=\"pic.png\" media-type=\"image/png\"\(properties)/><item id=\"a\" href=\"a.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"a\"/></spine></package>"
            do {
                let archive = try Archive(url:path,accessMode:.create)
                let files = ["META-INF/container.xml":Data("<container><rootfiles><rootfile full-path=\"OPS/book.opf\"/></rootfiles></container>".utf8),
                             "OPS/book.opf":Data(opf.utf8),"OPS/pic.png":png,"OPS/a.xhtml":Data("<html><body><p>正文</p></body></html>".utf8)]
                for (name,data) in files {
                    try archive.addEntry(with:name,type:.file,uncompressedSize:Int64(data.count)) { pos,size in
                        data.subdata(in:Int(pos)..<Int(pos)+size)
                    }
                }
            }
            var batch = BookBatch(encoding:.automatic)
            batch.load([path])
            let id = try XCTUnwrap(batch.imported.first?.0.id)
            defer { try? BookFiles.delete(id) }
            let bytes = try Data(contentsOf:BookFiles.coverURL(id))
            XCTAssertNotNil(ShelfCovers.thumbnail(bytes))
            XCTAssertTrue(try BookFiles.read(BookFiles.url(id)).assets.isEmpty)
        }
        let pdf = UIGraphicsPDFRenderer(bounds:CGRect(x:0,y:0,width:80,height:120)).pdfData { ctx in ctx.beginPage() }
        let image = try XCTUnwrap(ShelfCovers.artwork(Book(title:"PDF",format:.pdf,pdf:pdf,pdfPageCount:1)))
        XCTAssertEqual(image.height,360)
        XCTAssertNil(ShelfCovers.artwork(Book(title:"TXT")))
    }
}

extension ReaderTests {
    func testMixedBranchRemovalIncludesEmptyFoldersAndWatchOnlyCopies() throws {
        var phone = ShelfIndex()
        let first = try XCTUnwrap(phone.ensure(["甲"],under:nil))
        let leaf = try XCTUnwrap(phone.ensure(["同名","下册"],under:first))
        let empty = try XCTUnwrap(phone.ensure(["空分类"],under:nil))
        let sibling = try XCTUnwrap(phone.ensure(["乙","同名","下册"],under:nil))
        let local = UUID(), watchOnly = UUID(), single = UUID(), keep = UUID()
        phone.place(local,in:leaf)
        phone.place(watchOnly,in:first)
        phone.place(keep,in:sibling)
        var watch = phone
        let before = phone
        let plan = try XCTUnwrap(phone.branch([first,empty],localBooks:[local,single,keep]))
        XCTAssertEqual(plan.nodes.count,4)
        XCTAssertEqual(plan.onPhone,[local])
        XCTAssertEqual(plan.books,[local,watchOnly])
        XCTAssertNil(phone.branch([],localBooks:[]))
        phone.removeBranch(plan,everywhere:true)
        phone.eraseEverywhere([single])
        XCTAssertTrue(watch.rename(first,to:"离线改名"))
        let stale = watch
        watch.merge(phone.forTransfer)
        watch.merge(before)
        phone.merge(stale)
        for copy in [watch,phone] {
            XCTAssertEqual(copy.deleted,[local,watchOnly,single])
            XCTAssertEqual(copy.children(nil).map(\.name),["乙"])
            XCTAssertTrue(plan.nodes.allSatisfy { copy.live($0) == nil })
            XCTAssertEqual(copy.folder(of:keep),sibling)
            XCTAssertNil(copy.branch([first],localBooks:[]))
        }
    }

    func testLocalFolderRemovalStaysPrivateAfterRestartAndReimport() throws {
        var phone = ShelfIndex()
        let root = try XCTUnwrap(phone.ensure(["合集"],under:nil))
        let child = try XCTUnwrap(phone.ensure(["分卷"],under:root))
        let id = UUID()
        phone.place(id,in:child)
        var watch = phone
        let plan = try XCTUnwrap(phone.branch([root],localBooks:[id]))
        phone.removeBranch(plan,everywhere:false)
        phone = try JSONDecoder().decode(ShelfIndex.self,from:JSONEncoder().encode(phone))
        XCTAssertEqual(phone.forTransfer,watch)
        watch.merge(phone.forTransfer)
        watch.ensure(["后建"],under:child)
        phone.merge(watch)
        XCTAssertTrue(phone.children(nil).isEmpty)
        XCTAssertTrue(phone.deleted.isEmpty)
        XCTAssertEqual(watch.folder(of:id),child)
        XCTAssertEqual(watch.lineage(child).map(\.name),["合集","分卷"])
        let newID = Book(title:"重新导入").summary
        phone.importTree([],books:[(newID,["合集","分卷"])],under:nil)
        XCTAssertNotEqual(phone.folder(of:newID.id),child)
        XCTAssertEqual(phone.lineage(phone.folder(of:newID.id)).map(\.name),["合集","分卷"])
        XCTAssertEqual(phone.children(nil).count,1)
    }

    func testArchiveSpaceGuardAndBoundedErrors() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("测试.zip")
        do {
            let archive = try Archive(url:file,accessMode:.create)
            try archive.addEntry(with:"a.txt",type:.file,uncompressedSize:Int64(2)) { _,_ in Data("ok".utf8) }
        }
        var batch = BookBatch(encoding:.automatic,freeBytes:{ 128 * 1024 * 1024 })
        batch.load([file])
        XCTAssertTrue(batch.stopped)
        XCTAssertTrue(batch.failures.first?.contains("空间不足") == true)
        XCTAssertTrue(batch.imported.isEmpty)
        XCTAssertEqual(batch.expanded,0)
        var bad = BookBatch(encoding:.automatic)
        bad.load((0..<25).map { root.appendingPathComponent("\($0).txt") })
        XCTAssertEqual(bad.failureCount,25)
        XCTAssertEqual(bad.failures.count,6)
        XCTAssertFalse(bad.stopped)
    }
}

extension ReaderTests {
    func testInterruptedImportJournalRestoresOnlyCommittedBooks() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var shelf = ShelfIndex()
        let root = try XCTUnwrap(shelf.ensure(["当前分类"],under:nil))
        let journal = try ImportJournal(destination:root,directory:temp)
        let book = try BookImporter.fromTXT(Data("正文".utf8),title:"手记")
        defer {
            journal.finish()
            try? BookFiles.delete(book.id)
            try? FileManager.default.removeItem(at:temp)
        }
        try journal.append(book.summary,path:["作者","分册"])
        _ = try BookFiles.save(book)
        try journal.append(Book(title:"写入未完成").summary,path:["未完成目录"])
        XCTAssertEqual(try ImportJournal.replay(journal.file,into:&shelf),1)
        XCTAssertEqual(shelf.lineage(shelf.folder(of:book.id)).map(\.name),["当前分类","作者","分册"])
        XCTAssertEqual(try ImportJournal.replay(journal.file,into:&shelf),0)
        XCTAssertNil(shelf.match("未完成目录",under:root))
    }
}

extension ReaderTests {
    func testArchiveLengthUsesSixtyGiBBoundary() throws {
        let limit = 60 * 1_073_741_824
        XCTAssertNoThrow(try BookBatch.validateArchiveLength(limit))
        XCTAssertNoThrow(try BookBatch.validateArchiveLength(60_000_000_000))
        XCTAssertThrowsError(try BookBatch.validateArchiveLength(limit+1))
        XCTAssertThrowsError(try BookBatch.validateArchiveLength(-1))
        XCTAssertGreaterThan(BookBatch.expandedLimit,Int64(limit))
        XCTAssertGreaterThan(BookBatch.entryLimit,65535)
        XCTAssertEqual(BookFiles.maxInputBytes,80*1024*1024)
    }
}

extension ReaderTests {
    func testWatchSliceKeepsOnlyInstalledBranchesFromHugePhoneIndex() throws {
        var phone = ShelfIndex()
        let a = Book(title:"同名").summary, b = Book(title:"同名").summary
        let leaves = Set((0..<5000).map { ["全集","系列\($0)","空目录"] })
        phone.importTree(leaves,books:[(a,["全集","系列1","上册"]),(b,["全集","系列2","上册"])],under:nil)
        XCTAssertTrue(phone.watchSlice([]).folders.isEmpty)
        let slice = phone.watchSlice([a.id])
        XCTAssertEqual(slice.folders.count,3)
        XCTAssertEqual(slice.locations.count,1)
        XCTAssertNil(slice.folder(of:b.id))
        XCTAssertLessThan(try JSONEncoder().encode(slice).count,2048)
        // A B14 snapshot may arrive first. Visibility always follows on-device files.
        var watch = phone.forTransfer
        XCTAssertTrue(watch.localWatchShelf([]).children(nil).isEmpty)
        let visible = watch.localWatchShelf([a.id])
        XCTAssertEqual(visible.lineage(visible.folder(of:a.id)).map(\.name),["全集","系列1","上册"])
        let root = try XCTUnwrap(visible.children(nil).first)
        XCTAssertEqual(visible.watchCounts()[root.id],1)
        XCTAssertEqual(watch.localWatchShelf([a.id,b.id]).watchCounts()[root.id],2)
        let manual = try XCTUnwrap(watch.ensure(["待读"],under:nil))
        watch.retainOnWatch(manual)
        let restart = try JSONDecoder().decode(ShelfIndex.self,from:JSONEncoder().encode(watch))
        XCTAssertEqual(restart.localWatchShelf([]).children(nil).map(\.name),["待读"])
        let sent = restart.localWatchShelf([a.id],publishing:true)
        XCTAssertEqual(sent.installedOnWatch,[a.id])
        XCTAssertEqual(sent.folders.count,4)
        XCTAssertGreaterThan(phone.folders.count,10000)
    }

    func testWatchSliceMoveDeletionAndStaleFiles() throws {
        var phone = ShelfIndex()
        let a = UUID(), b = UUID()
        let folder = try XCTUnwrap(phone.ensure(["小说","长篇"],under:nil))
        phone.place(a,in:folder,at:100)
        phone.place(b,in:folder,at:100)
        let filePath = phone.watchSlice([a])
        var watch = ShelfIndex()
        watch.merge(filePath)
        let second = phone.ensure(["读完"],under:nil)
        phone.place(a,in:second,at:200)
        watch.merge(phone.watchSlice([a],includeDeletes:true))
        watch.merge(filePath)
        XCTAssertEqual(watch.folder(of:a),second)
        XCTAssertEqual(watch.localWatchShelf([a]).children(nil).map(\.name),["读完"])
        XCTAssertNil(watch.locations[b])
        phone.eraseEverywhere([a])
        watch.merge(phone.watchSlice([],includeDeletes:true))
        watch.merge(filePath)
        XCTAssertTrue(watch.deleted.contains(a))
        XCTAssertNil(watch.locations[a])
        XCTAssertTrue(watch.localWatchShelf([a]).folders.isEmpty)
    }

    func testWatchHistoryMigrationDeduplicationAndLocalRemoval() throws {
        let books = (0..<16).map { Book(title:"卷\($0)").summary }
        var list = WatchHistory("",legacy:books[0].id.uuidString)
        XCTAssertEqual(list.resolve(books),[books[0]])
        for book in books { list.record(book.id) }
        XCTAssertEqual(list.ids.count,12)
        list.record(books[6].id)
        let restart = WatchHistory(list.encoded)
        XCTAssertEqual(restart.resolve(books).prefix(2).map(\.id),[books[6].id,books[15].id])
        XCTAssertEqual(Set(restart.ids).count,12)
        list.remove(books[6].id)
        XCTAssertEqual(list.resolve(books).first,books[15])
        list.keep([books[10].id,books[12].id])
        XCTAssertEqual(list.resolve(books),[books[12],books[10]])
        XCTAssertTrue(WatchHistory("invalid").ids.isEmpty)
    }
}
