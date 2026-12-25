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
