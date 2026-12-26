import Foundation
import Combine

/// Resolved frames, including their links, are exchanged without a layout pass.
@MainActor
final class ReadingSession: ObservableObject {
    @Published private(set) var page: ReaderPage?
    private var position: ReadingPosition
    private let book: Book
    private let queue = DispatchQueue(label:"reader.raster",qos:.userInitiated)
    private var engine: PageEngine?
    private var epoch = 0
    private var cache = [ReadingPosition:ReaderPage]()
    private var order = [ReadingPosition]()
    private var active: ReadingPosition?
    private var demand: ReadingPosition?
    private var turns = [Int]()
    private var pendingSave: Task<Void,Never>?
    private var stopped = false
    private var saved: ReadingPosition?

    init(book: Book) {
        self.book = book
        position = Positions.load(book)
    }

    func layout(size: CGSize, style: ReaderSettings, scale: CGFloat, original: Bool) {
        guard size.width > 32, size.height > 40 else { return }
        stopped = false
        epoch += 1
        active = nil
        cache.removeAll()
        order.removeAll()
        turns.removeAll()
        engine = PageEngine(book:book,settings:style,size:size,scale:scale,originalPDF:original)
        demand = position
        pump()
    }

    func turn(_ direction: Int) {
        guard !stopped, page != nil else { return }
        // Preserve input arriving while a cold page is being prepared.
        if turns.count < 12 { turns.append(direction) }
        pump()
    }

    // Do not queue a stream of repeat events behind a slow PDF render.
    var readyForCrown: Bool {
        !stopped && page != nil && demand == nil && turns.isEmpty
    }

    func jump(_ p: ReadingPosition) {
        turns.removeAll()
        demand = p
        pump()
    }

    private func present(_ result: ReaderPage) {
        position = result.position
        page = result
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
            self?.flush()
        }
    }

    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard saved != position else { return }
        Positions.save(position,bookID:book.id)
        saved = position
    }

    func stop() {
        flush()
        stopped = true
        epoch += 1
        engine = nil
        active = nil
        cache.removeAll()
        order.removeAll()
        turns.removeAll()
    }

    private func pump() {
        guard !stopped else { return }
        while true {
            if let target = demand {
                guard let hit = cache[target] else { schedule(target); return }
                demand = nil
                present(hit)
            }
            guard let current = page, !turns.isEmpty else { break }
            demand = turns.removeFirst() > 0 ? current.next : current.previous
        }
        guard active == nil, let current = page else { return }
        // One speculative job at a time. A user request always wins the next slot.
        let afterNext = current.next.flatMap { cache[$0]?.next }
        for item in [current.next, current.previous, afterNext] {
            if let key = item, cache[key] == nil { schedule(key); return }
        }
    }

    private func schedule(_ key: ReadingPosition) {
        guard active == nil, let worker = engine else { return }
        active = key
        let token = epoch
        queue.async { [weak self] in
            let result = autoreleasepool { worker.page(at:key) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.epoch == token, !self.stopped else { return }
                self.active = nil
                self.cache[key] = result
                self.order.append(key)
                if self.order.count > 6 { self.cache.removeValue(forKey:self.order.removeFirst()) }
                self.pump()
            }
        }
    }
}

/// One physical rotation may deliver many values, including momentum and bounce.
struct CrownPageGate {
    private var anchor = 0.0
    private var lastTurn: TimeInterval?
    private var blocked = false

    mutating func reset(at value: Double) {
        anchor = value
        lastTurn = nil
        blocked = false
    }

    mutating func update(to value: Double, enabled: Bool, speed: CrownSpeed = .single,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard value.isFinite, now.isFinite else { return nil }
        guard enabled else {
            anchor = value
            blocked = true
            return nil
        }
        guard !blocked else { return nil }
        if let lastTurn {
            guard let interval = speed.repeatInterval else { return nil }
            // Discard excess motion during the cooldown. Never replay it after release.
            if now - lastTurn < interval {
                anchor = value
                return nil
            }
        }
        let delta = value - anchor
        guard abs(delta) >= 1 else { return nil }
        lastTurn = now
        anchor = value
        return delta > 0 ? 1 : -1
    }
}
