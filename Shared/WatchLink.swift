import Foundation
import Combine
import WatchConnectivity

final class WatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var state = "正在连接"
    @Published private(set) var transferring = 0
    @Published var error: String?
    @Published private(set) var receivedRevision = 0
    @Published private(set) var settings = ReaderSettings.load()

    private let session: WCSession? = WCSession.isSupported() ? .default : nil

    override init() {
        super.init()
        session?.delegate = self
        session?.activate()
        if session == nil { state = "设备不支持 WatchConnectivity" }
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
        let cleaned = value.clamped
        cleaned.save()
        settings = cleaned
        #if os(iOS)
        if let session, session.activationState == .activated {
            do {
                try session.updateApplicationContext(["settings": JSONEncoder().encode(cleaned)])
            } catch { self.error = error.localizedDescription }
        }
        #endif
    }

    private func readSettings(_ context: [String: Any]) {
        #if os(watchOS)
        guard let data = context["settings"] as? Data,
              let incoming = try? JSONDecoder().decode(ReaderSettings.self, from: data) else { return }
        let cleaned = incoming.clamped
        cleaned.save()
        DispatchQueue.main.async { self.settings = cleaned }
        #endif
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
            #if os(iOS)
            DispatchQueue.main.async { self.updateSettings(self.settings) }
            #else
            readSettings(session.receivedApplicationContext)
            #endif
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) { updateState(session) }
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) { updateState(session) }
    #endif

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        updateState(session)
        if let error { DispatchQueue.main.async { self.error = error.localizedDescription } }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            try BookFiles.receive(file.fileURL)
            DispatchQueue.main.async { self.receivedRevision += 1 }
        } catch {
            DispatchQueue.main.async { self.error = error.localizedDescription }
        }
    }
}
