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

    private var watchIDs = Set<UUID>()
    #if os(iOS)
    private var watchFolders = Set<UUID>()
    private func saveInventory() {
        let defaults = UserDefaults.standard
        defaults.set(watchIDs.map(\.uuidString),forKey:"shelf.watchIDs")
        defaults.set(watchFolders.map(\.uuidString),forKey:"shelf.watchFolders")
    }
    private func acceptInventory(_ received: ShelfIndex) {
        guard let ids = received.installedOnWatch else { return }
        watchIDs = ids
        if let session, session.activationState == .activated {
            for transfer in session.outstandingFileTransfers {
                if let raw = transfer.file.metadata?["bookID"] as? String, let id = UUID(uuidString:raw) {
                    watchIDs.insert(id)
                }
            }
        }
        watchFolders = Set(received.folders.values.filter { !$0.removed }.map(\.id))
        saveInventory()
        // Backfill paths for B14 books and propagate any offline edits.
        sendShelf()
    }
    #else
    func removedFromWatch(_ id: UUID) {
        watchIDs.remove(id)
        sendShelf()
    }
    #endif

    override init() {
        super.init()
        wallpaperImage = settings.wallpaper.flatMap { PageRaster.image($0.jpeg) }
        #if os(watchOS)
        if let dir = try? BookFiles.folder(), let urls = try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) {
            for url in urls where url.pathExtension == "meta" {
                let base = url.deletingPathExtension()
                if let id = UUID(uuidString:base.lastPathComponent), !shelf.deleted.contains(id),
                   FileManager.default.fileExists(atPath:base.appendingPathExtension("json").path) {
                    watchIDs.insert(id)
                }
            }
        }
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
            watchIDs = Set((UserDefaults.standard.stringArray(forKey:"shelf.watchIDs") ?? []).compactMap { UUID(uuidString:$0) })
            watchFolders = Set((UserDefaults.standard.stringArray(forKey:"shelf.watchFolders") ?? []).compactMap { UUID(uuidString:$0) })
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
            watchIDs.subtract(removed)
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
        guard let session, session.activationState == .activated else { return }
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { return }
        let outbound = shelf.watchSlice(watchIDs,keeping:watchFolders,includeDeletes:true)
        guard !outbound.folders.isEmpty || !outbound.locations.isEmpty || !outbound.deleted.isEmpty else { return }
        #else
        // An empty inventory is meaningful when the last book is deleted locally.
        let outbound = shelf.localWatchShelf(watchIDs,publishing:true)
        #endif
        do {
            let dir = URL.applicationSupportDirectory.appendingPathComponent("ShelfOutbox",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent(UUID().uuidString+".json")
            try JSONEncoder().encode(outbound).write(to:url,options:.atomic)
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
        var metadata: [String:Any] = ["version":1,"bookID":book.id.uuidString]
        #if os(iOS)
        let path = try JSONEncoder().encode(shelf.watchSlice([book.id]))
        if path.count <= 24*1024 { metadata["bookShelf"] = path }
        watchIDs.insert(book.id)
        #endif
        session.transferFile(source,metadata:metadata)
        if refresh { refreshTransfers() }
    }

    func refreshTransfers() {
        if let session { updateState(session) }
        #if os(iOS)
        saveInventory()
        // Also handles old companions and unusually long paths, once per batch.
        sendShelf()
        #endif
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
                    #if os(iOS)
                    self.acceptInventory(incoming)
                    #endif
                }
                return
            }
            let book = try BookFiles.read(file.fileURL)
            let id = book.id
            if let key = file.metadata?["bookID"] as? String, UUID(uuidString:key) != id { throw ReaderError.badBook }
            let path = (file.metadata?["bookShelf"] as? Data).flatMap { try? JSONDecoder().decode(ShelfIndex.self,from:$0) }
            _ = try BookFiles.save(book)
            DispatchQueue.main.async {
                #if os(watchOS)
                // A file queued before a deletion can arrive after the index.
                if self.shelf.deleted.contains(id) { self.purge([id]); return }
                self.watchIDs.insert(id)
                if let path {
                    var merged = self.shelf
                    merged.merge(path.watchSlice([id]))
                    self.updateShelf(merged,publish:false)
                }
                #endif
                self.receivedRevision += 1
            }
        } catch {
            DispatchQueue.main.async { self.error = error.localizedDescription }
        }
    }
}
