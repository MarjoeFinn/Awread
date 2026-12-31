import Foundation
import Combine
import CoreGraphics
import WatchConnectivity

final class WatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var state = "正在连接"
    @Published private(set) var transferring = 0
    @Published var error: String?
    @Published private(set) var shelf = ShelfIndex.load()
    @Published private(set) var receivedRevision = 0
    @Published private(set) var settings = ReaderSettings.load() {
        didSet {
            if oldValue.wallpaper?.id != settings.wallpaper?.id {
                wallpaperImage = settings.wallpaper.flatMap { PageRaster.image($0.jpeg) }
            }
        }
    }
    private(set) var wallpaperImage: CGImage?

    private let session: WCSession? = WCSession.isSupported() ? .default : nil

    override init() {
        super.init()
        wallpaperImage = settings.wallpaper.flatMap { PageRaster.image($0.jpeg) }
        #if os(watchOS)
        let key = "reader.crownDistanceOverride"
        let legacy = UserDefaults.standard.double(forKey:key)
        if CrownTravel.accepts(legacy) {
            var migrated = settings
            migrated.crownTravel = legacy
            migrated.markEdits(from:settings)
            migrated.save()
            settings = migrated
            UserDefaults.standard.removeObject(forKey:key)
        }
        #endif
        #if os(iOS)
        do {
            var recovered = shelf
            try ImportJournal.recover(into:&recovered)
            shelf = recovered
        } catch { self.error = "恢复上次导入目录失败，稍后将重试。"+error.localizedDescription }
        #endif
        // Retry interrupted cleanup after an offline restart.
        if !shelf.deleted.isEmpty {
            let ids = shelf.deleted
            DispatchQueue.global(qos:.utility).async {
                guard let dir = try? BookFiles.folder(), let files = try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) else { return }
                let present = Set(files.compactMap { UUID(uuidString:$0.deletingPathExtension().lastPathComponent) })
                let pending = present.intersection(ids)
                if !pending.isEmpty { self.purge(pending) }
            }
        }
        session?.delegate = self
        session?.activate()
        if session == nil { state = "设备不支持 WatchConnectivity" }
    }

    @discardableResult
    func updateShelf(_ value: ShelfIndex, publish: Bool = true) -> Bool {
        guard shelf != value else { return true }
        do {
            try value.persist()
            let removed = value.deleted.subtracting(shelf.deleted)
            shelf = value
            #if os(watchOS)
            if !removed.isEmpty { purge(removed) }
            #else
            if !publish && !removed.isEmpty { purge(removed) }
            #endif
            if publish { sendShelf() }
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    private func purge(_ ids: Set<UUID>) {
        DispatchQueue.global(qos:.utility).async {
            let failed = BookFiles.deleteBatch(ids)
            DispatchQueue.main.async {
                if !failed.isEmpty { self.error = "有 \(failed.count) 本待清理，将在下次启动时重试。" }
                self.receivedRevision += 1
            }
        }
    }
    #if os(iOS)
    func cancelSending(_ ids: Set<UUID>) {
        guard let session, session.activationState == .activated else { return }
        for transfer in session.outstandingFileTransfers {
            if let key = transfer.file.metadata?["bookID"] as? String,
               let id = UUID(uuidString:key), ids.contains(id) { transfer.cancel() }
        }
        updateState(session)
    }
    #endif

    // Use immutable snapshots, independently of books and the 40 KB wallpaper.
    func sendShelf() {
        guard !shelf.folders.isEmpty || !shelf.locations.isEmpty || !shelf.deleted.isEmpty,
              let session, session.activationState == .activated else { return }
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { return }
        #endif
        do {
            let dir = URL.applicationSupportDirectory.appendingPathComponent("ShelfOutbox",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent(UUID().uuidString+".json")
            try JSONEncoder().encode(shelf.forTransfer).write(to:url,options:.atomic)
            session.transferFile(url,metadata:["shelfIndex":1])
        } catch { self.error = error.localizedDescription }
    }

    func send(_ book: BookSummary, refresh: Bool = true) throws {
        guard !shelf.deleted.contains(book.id) else { throw ReaderError.badBook }
        guard let session, session.activationState == .activated else { throw ReaderError.notActivated }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { throw ReaderError.unpaired }
        #endif
        let source = try BookFiles.url(book.id)
        // The file remains durable in Application Support throughout the queued transfer.
        session.transferFile(source, metadata: ["version": 1, "bookID": book.id.uuidString])
        if refresh { updateState(session) }
    }

    func refreshTransfers() {
        if let session { updateState(session) }
    }

    func updateSettings(_ value: ReaderSettings) {
        var cleaned = value.clamped
        cleaned.markEdits(from:settings)
        #if os(iOS)
        if cleaned.wallpaper == nil && settings.wallpaper != nil { WallpaperDraft.remove() }
        #endif
        cleaned.save()
        settings = cleaned
        publishSettings()
    }

    private func publishSettings() {
        guard let session, session.activationState == .activated else { return }
        do {
            var payload = settings
            #if os(watchOS)
            // The phone owns the image. Don't echo it on watch-side calibration.
            payload.wallpaper = nil
            #endif
            try session.updateApplicationContext(["settings": JSONEncoder().encode(payload)])
        } catch { self.error = error.localizedDescription }
    }

    private func readSettings(_ context: [String: Any], onActivation: Bool = false) {
        let data = context["settings"] as? Data
        let incoming = data.flatMap { try? JSONDecoder().decode(ReaderSettings.self,from:$0) }
        DispatchQueue.main.async {
            if let remote = incoming {
                #if os(watchOS)
                var merged = remote.clamped
                merged.mergeNewerControls(from:self.settings)
                #else
                var merged = self.settings
                merged.mergeNewerControls(from:remote)
                #endif
                if merged != self.settings {
                    merged.save()
                    self.settings = merged
                }
            }
            // Send once at activation. Receiving a context must not echo it.
            if onActivation { self.publishSettings() }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String : Any]) {
        readSettings(applicationContext)
    }

    private func updateState(_ session: WCSession) {
        let count = session.outstandingFileTransfers.count
        let text: String
        if session.activationState != .activated { text = "正在连接" }
        else {
            #if os(iOS)
            if !session.isPaired { text = "未配对 Apple Watch" }
            else if !session.isWatchAppInstalled { text = "请先安装手表端 App" }
            else { text = "手表已配对" }
            #else
            text = "同步已就绪"
            #endif
        }
        DispatchQueue.main.async { self.state = text; self.transferring = count }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        updateState(session)
        if let error { DispatchQueue.main.async { self.error = error.localizedDescription } }
        if activationState == .activated {
            readSettings(session.receivedApplicationContext,onActivation:true)
            DispatchQueue.main.async { self.sendShelf() }
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) { updateState(session) }
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) {
        updateState(session)
        DispatchQueue.main.async { self.sendShelf(); self.publishSettings() }
    }
    #endif

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        updateState(session)
        if fileTransfer.file.metadata?["shelfIndex"] != nil,
           fileTransfer.file.fileURL.deletingLastPathComponent().lastPathComponent == "ShelfOutbox" {
            try? FileManager.default.removeItem(at:fileTransfer.file.fileURL)
        }
        if let error { DispatchQueue.main.async { self.error = error.localizedDescription } }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            if file.metadata?["shelfIndex"] != nil {
                let incoming = try JSONDecoder().decode(ShelfIndex.self,from:Data(contentsOf:file.fileURL))
                DispatchQueue.main.async {
                    var merged = self.shelf
                    merged.merge(incoming)
                    self.updateShelf(merged,publish:false)
                }
                return
            }
            let book = try BookFiles.read(file.fileURL)
            let id = book.id
            if let key = file.metadata?["bookID"] as? String, UUID(uuidString:key) != id { throw ReaderError.badBook }
            _ = try BookFiles.save(book)
            DispatchQueue.main.async {
                #if os(watchOS)
                // A file queued before a deletion can arrive after the index.
                if self.shelf.deleted.contains(id) { self.purge([id]); return }
                #endif
                self.receivedRevision += 1
            }
        } catch {
            DispatchQueue.main.async { self.error = error.localizedDescription }
        }
    }
}
