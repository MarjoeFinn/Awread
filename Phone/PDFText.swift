import Foundation
import PDFKit
import Vision

/// Build an optional, separate text edition locally. The source stays available.
enum PDFText {
    static func reflow(_ summary: BookSummary, progress: @escaping (Int,Int) -> Void) throws -> Book {
        let source = try BookFiles.read(BookFiles.url(summary.id))
        guard let data = source.pdf, let doc = PDFDocument(data:data),
              doc.pageCount == source.pdfPageCount else { throw ReaderError.damagedPDF }
        var chapters = [BookChapter]()
        var bytes = 0
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            progress(i+1,doc.pageCount)
            let body: String = try autoreleasepool {
                guard let page = doc.page(at:i) else { throw ReaderError.damagedPDF }
                let native = (page.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                // On a scan a single text watermark must not replace the actual page.
                if native.count >= 80 && !native.contains("\u{fffd}") { return native }
                guard let ref = page.pageRef, let raster = PageRaster.pdf(ref,maxPixels:1800)
                else { throw ReaderError.damagedPDF }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"]
                request.usesLanguageCorrection = true
                let handler = VNImageRequestHandler(cgImage:raster,options:[:])
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let recognized = joined(lines)
                return recognized.isEmpty ? native : recognized
            }
            bytes += body.utf8.count
            guard bytes < BookFiles.maxInputBytes else { throw ReaderError.tooLarge }
            let blocks = body.isEmpty ? [BookBlock.prose("此页未识别到文字，请查阅原 PDF。")]
                : BookImporter.split(body,maxCharacters:16000).map(BookBlock.prose)
            chapters.append(BookChapter(title:"原书第 \(i+1) 页",blocks:blocks))
        }
        return try Book(title:source.title + " · 文字版",author:source.author,format:.txt,chapters:chapters).validated()
    }

    static func joined(_ lines:[String]) -> String {
        var result = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if let last = result.last, let first = line.first {
                if "。！？…」』”.!?".contains(last) { result += "\n" }
                else if last.isASCII && first.isASCII { result += " " }
            }
            result += line
        }
        return result
    }
}
