import Foundation
import CoreGraphics

struct ReaderPage {
    let position: ReadingPosition
    let previous: ReadingPosition?
    let next: ReadingPosition?
    let image: CGImage?
    let original: CGImage?
    let label: String
    let progress: String
    var flowHeight: CGFloat = 0
    var previousStride: CGFloat = 1
    var nextStride: CGFloat = 1

    func scrollStride(_ direction: Int) -> CGFloat {
        direction > 0 ? nextStride : previousStride
    }

    static func stride(in slices: [CGRect], at index: Int, step: Int) -> CGFloat {
        guard slices.indices.contains(index), slices.indices.contains(index+step) else { return 1 }
        let current = slices[index], other = slices[index+step]
        guard current.height == other.height, current.height > 0 else { return 1 }
        return max(0.001,min(1,abs(other.minY-current.minY)/current.height))
    }
}

/// A single serial renderer owns every Core Text and PDF object for one layout.
final class PageEngine {
    private let book: Book
    private let settings: ReaderSettings
    private let size: CGSize
    private let originalPDF: Bool
    private let rounded: Bool
    private let continuous: Bool
    private let scale: CGFloat
    private var document: CGPDFDocument?
    private var papers = [(Int, Paper)]()
    private var pagers = [(Int, Int, TextPager)]()

    init(book: Book, settings: ReaderSettings, size: CGSize, scale: CGFloat, originalPDF: Bool, rounded: Bool = false, continuous: Bool = false) {
        self.continuous = continuous
        self.book = book
        self.settings = settings.clamped
        self.size = size
        self.scale = scale
        self.originalPDF = originalPDF
        self.rounded = rounded
    }

    private func paper(_ index: Int) -> Paper? {
        if let cached = papers.first(where: { $0.0 == index }) { return cached.1 }
        if document == nil, let data = book.pdf,
           let provider = CGDataProvider(data: data as CFData) { document = CGPDFDocument(provider) }
        guard let page = document?.page(at: index+1),
              let image = PageRaster.pdf(page, maxPixels: 960) else { return nil }
        let result = Paper(image, viewport: size, original: originalPDF, fullHeight: rounded,continuous:continuous)
        papers.append((index, result))
        if papers.count > 3 { papers.removeFirst() }
        return result
    }

    private func pdfPage(_ requested: ReadingPosition) -> ReaderPage {
        let i = min(max(0, requested.pdfPage), book.pdfPageCount-1)
        let item = paper(i)
        let count = item?.slices.count ?? 1
        let n = min(max(0,requested.pdfSlice ?? 0),count-1)
        let previous: ReadingPosition? = n > 0 ? ReadingPosition(pdfPage:i,pdfSlice:n-1)
            : (i > 0 ? ReadingPosition(pdfPage:i-1,pdfSlice:Int.max) : nil)
        let next: ReadingPosition? = n+1 < count ? ReadingPosition(pdfPage:i,pdfSlice:n+1)
            : (i+1 < book.pdfPageCount ? ReadingPosition(pdfPage:i+1,pdfSlice:0) : nil)
        let progress = "\(i+1)/\(book.pdfPageCount)" + (count > 1 ? " · \(n+1)/\(count)" : "")
        let image = item.flatMap { $0.full.cropping(to:$0.slices[n]) } ?? item?.full
        var page = ReaderPage(position:ReadingPosition(pdfPage:i,pdfSlice:n), previous:previous, next:next,
                          image:image, original:item?.full, label:"PDF 第 \(i+1) 页", progress:progress)
        if continuous, let image {
            page.flowHeight = min(size.height,CGFloat(image.height)*size.width/CGFloat(image.width))
        }
        if let item {
            page.nextStride = ReaderPage.stride(in:item.slices,at:n,step:1)
            page.previousStride = ReaderPage.stride(in:item.slices,at:n,step:-1)
        }
        return page
    }

    private func neighbor(_ p: ReadingPosition, step: Int) -> ReadingPosition? {
        var chapter = p.chapter, block = p.block + step
        if !book.chapters[chapter].blocks.indices.contains(block) {
            chapter += step
            guard book.chapters.indices.contains(chapter) else { return nil }
            block = step > 0 ? 0 : book.chapters[chapter].blocks.count - 1
        }
        return ReadingPosition(chapter:chapter,block:block,offsetUTF16:step > 0 ? 0 : Int.max)
    }

    func page(at position: ReadingPosition) -> ReaderPage {
        if book.format == .pdf { return pdfPage(position) }
        var p = position
        let chapter = book.chapters[p.chapter]
        let block = chapter.blocks[p.block]
        var previous = neighbor(p, step:-1), next = neighbor(p, step:1)
        let label: String, image: CGImage?
        var index = 0, count = 1
        if block.kind == .image {
            p.offsetUTF16 = 0
            image = block.assetID.flatMap { book.assets[$0] }.flatMap { PageRaster.image($0) }
            label = block.text.isEmpty ? "小说插图" : block.text
        } else {
            let pager: TextPager
            if let found = pagers.first(where:{ $0.0 == p.chapter && $0.1 == p.block }) {
                pager = found.2
            } else {
                pager = TextPager(block.text,size:size,settings:settings,rounded:rounded,continuous:continuous)
                pagers.append((p.chapter,p.block,pager))
                if pagers.count > 3 { pagers.removeFirst() }
            }
            index = pager.pageIndex(offset:p.offsetUTF16)
            count = pager.ranges.count
            p.offsetUTF16 = pager.sourceStarts[index]
            if index > 0 { previous = p; previous?.offsetUTF16 = pager.sourceStarts[index-1] }
            if index+1 < count { next = p; next?.offsetUTF16 = pager.sourceStarts[index+1] }
            label = pager.pageText(index)
            image = pager.render(index,scale:scale)
        }
        let fraction = (Double(p.block) + Double(index+1)/Double(count)) / Double(chapter.blocks.count)
        let percent = Int(100 * (Double(p.chapter) + fraction) / Double(book.chapters.count))
        var result = ReaderPage(position:p,previous:previous,next:next,image:image,
                          original:block.kind == .image ? image : nil,label:label,
                          progress:"\(percent)% · \(index+1)/\(count)")
        if continuous, let image, block.kind == .text {
            result.flowHeight = CGFloat(image.height)/scale
        }
        return result
    }
}
