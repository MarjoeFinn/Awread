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
        session?.delegate = self
        session?.activate()
        if session == nil { state = "设备不支持 WatchConnectivity" }
    }

    func updateShelf(_ value: ShelfIndex, publish: Bool = true) {
        guard shelf != value else { return }
        do {
            try value.persist()
            shelf = value
            if publish { sendShelf() }
        } catch { self.error = error.localizedDescription }
    }

    // Use immutable snapshots, independently of books and the 40 KB wallpaper.
    func sendShelf() {
        guard !shelf.folders.isEmpty || !shelf.locations.isEmpty,
              let session, session.activationState == .activated else { return }
        #if os(iOS)
        guard session.isPaired && session.isWatchAppInstalled else { return }
        #endif
        do {
            let dir = URL.applicationSupportDirectory.appendingPathComponent("ShelfOutbox",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url = dir.appendingPathComponent(UUID().uuidString+".json")
            try JSONEncoder().encode(shelf).write(to:url,options:.atomic)
            session.transferFile(url,metadata:["shelfIndex":1])
        } catch { self.error = error.localizedDescription }
    }

    func send(_ book: BookSummary) throws {
        guard let session, session.activationState == .activated else { throw ReaderError.notActivated }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { throw ReaderError.unpaired }
        #endif
        let source = try BookFiles.url(book.id)
        // The file remains durable in Application Support throughout the queued transfer.
        session.transferFile(source, metadata: ["version": 1, "bookID": book.id.uuidString])
        updateState(session)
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
            try BookFiles.receive(file.fileURL)
            DispatchQueue.main.async { self.receivedRevision += 1 }
        } catch {
            DispatchQueue.main.async { self.error = error.localizedDescription }
        }
    }
}
