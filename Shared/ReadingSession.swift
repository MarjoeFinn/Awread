import Foundation
import Combine

/// Resolved frames, including their links, are exchanged without a layout pass.
@MainActor
final class ReadingSession: ObservableObject {
    @Published private(set) var page: ReaderPage?
    @Published private(set) var scrollY: CGFloat = 0
    private var pendingScroll: CGFloat = 0
    private var crownOwnsScroll = false
    private var viewport: CGFloat = 0
    private var continuous = false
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

    func layout(size: CGSize, style: ReaderSettings, scale: CGFloat, original: Bool, rounded: Bool = false, continuous: Bool = false) {
        guard size.width > 32, size.height > 40 else { return }
        self.continuous = continuous
        crownOwnsScroll = false
        viewport = size.height
        pendingScroll = 0
        scrollY = 0
        stopped = false
        epoch += 1
        active = nil
        cache.removeAll()
        order.removeAll()
        turns.removeAll()
        engine = PageEngine(book:book,settings:style,size:size,scale:scale,originalPDF:original,rounded:rounded,continuous:continuous)
        demand = position
        pump()
    }

    func height(_ frame: ReaderPage) -> CGFloat { frame.flowHeight > 0 ? frame.flowHeight : viewport }

    func visiblePages() -> [(page:ReaderPage,y:CGFloat,height:CGFloat)] {
        var output: [(ReaderPage,CGFloat,CGFloat)] = []
        var y = -scrollY
        var candidate = page
        while let item = candidate, y < viewport, output.count < 32 {
            let h = height(item)
            output.append((item,y,h))
            y += h
            candidate = item.next.flatMap { cache[$0] }
        }
        return output
    }

    func scroll(by dy: CGFloat, fromCrown: Bool = false) {
        guard continuous, !stopped, dy.isFinite, dy != 0, page != nil else { return }
        // A cold tile may still be rendering. Never make a new gesture pay
        // off a previous gesture's unrendered distance before it can move.
        if fromCrown != crownOwnsScroll || (fromCrown && dy.sign != pendingScroll.sign) {
            pendingScroll = 0
        }
        crownOwnsScroll = fromCrown
        pendingScroll = min(viewport*4,max(-viewport*4,pendingScroll+dy))
        pump()
    }

    func scrollByCrown(screens: CGFloat) {
        guard demand == nil, turns.isEmpty else { return }
        scroll(by:screens * viewport,fromCrown:true)
    }

    func endCrownScroll() {
        guard crownOwnsScroll else { return }
        pendingScroll = 0
        crownOwnsScroll = false
    }

    private func consumeScroll() {
        while pendingScroll != 0, let current = page {
            let h = height(current)
            if pendingScroll > 0 {
                // Never expose a blank screen while waiting for the next slice.
                // Stop with the final line above the bottom curve, keeping the
                // preceding short chapters visible instead of snapping to the last.
                var tail = current
                var available = h - scrollY
                let required = min(h-scrollY,pendingScroll) + viewport - (crownOwnsScroll ? 0 : 12)
                while available < required {
                    guard let key = tail.next else {
                        pendingScroll = min(pendingScroll,max(0,available-viewport+12))
                        break
                    }
                    guard let next = cache[key] else {
                        // Use the already rendered portion now, even when the
                        // entire sample would push past the warm cache.
                        if crownOwnsScroll {
                            let safe = min(pendingScroll,max(0,available-viewport))
                            if safe > 0 {
                                // available < required, so safe is strictly
                                // inside the current tile.
                                scrollY += safe
                                pendingScroll -= safe
                            }
                        }
                        if active == nil { schedule(key) }
                        return
                    }
                    available += height(next)
                    tail = next
                }
                if pendingScroll <= 0 { return }
            }
            let y = scrollY + pendingScroll
            if y >= h {
                guard let key = current.next else { pendingScroll = 0; scrollY = max(0,h-viewport+12); return }
                guard let next = cache[key] else { if active == nil { schedule(key) }; return }
                pendingScroll = y-h
                scrollY = 0
                present(next)
                // Cross-chapter links can use an end-of-block sentinel instead
                // of the resolved offset. Keep the bitmap under the return link.
                if let back = next.previous { remember(current,at:back) }
            } else if y < 0 {
                guard let key = current.previous else { pendingScroll = 0; scrollY = 0; return }
                guard let previous = cache[key] else {
                    if crownOwnsScroll && scrollY > 0 {
                        pendingScroll = y
                        scrollY = 0
                    }
                    if active == nil { schedule(key) }
                    return
                }
                pendingScroll = y
                scrollY = height(previous)
                present(previous)
                if let forward = previous.next { remember(current,at:forward) }
            } else {
                pendingScroll = 0
                scrollY = current.next == nil ? min(y,max(0,h-viewport+12)) : y
            }
        }
    }

    func preview(_ direction: Int) -> ReaderPage? {
        guard !stopped, demand == nil, let current = page,
              let target = direction > 0 ? current.next : current.previous else { return nil }
        return cache[target]
    }

    func turn(_ direction: Int) {
        guard !stopped, page != nil else { return }
        pendingScroll = 0
        scrollY = 0
        // Preserve input arriving while a cold page is being prepared.
        if turns.count < 12 { turns.append(direction) }
        pump()
    }

    func turnByCrown(_ count: Int) {
        guard !stopped, page != nil, count != 0 else { return }
        pendingScroll = 0
        scrollY = 0
        // Coalesce one event. Do not animate through intermediate cached frames.
        let available = max(0,12 - turns.count)
        turns += Array(repeating:count > 0 ? 1 : -1,count:min(available,abs(count)))
        pump()
    }

    func jump(_ p: ReadingPosition) {
        turns.removeAll()
        scrollY = 0
        pendingScroll = 0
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
        if continuous {
            consumeScroll()
            guard active == nil, let current = page else { return }
            var item = current
            var y = height(item)-scrollY
            for _ in 0..<(book.format == .pdf ? 5 : 28) {
                // Once the visible area is ready, warm the reverse edge
                // before spending another render on forward lookahead.
                if y >= viewport, let back = current.previous, cache[back] == nil {
                    schedule(back)
                    return
                }
                if y >= viewport*2.6 { break }
                guard let key = item.next else { break }
                guard let next = cache[key] else { schedule(key); return }
                y += height(next)
                item = next
            }
            if let key = current.previous, cache[key] == nil { schedule(key) }
            return
        }
        guard active == nil, let current = page else { return }
        // One speculative job at a time. A user request always wins the next slot.
        let afterNext = current.next.flatMap { cache[$0]?.next }
        for item in [current.next, current.previous, afterNext] {
            if let key = item, cache[key] == nil { schedule(key); return }
        }
    }

    private func remember(_ result: ReaderPage, at key: ReadingPosition) {
        guard cache[key] == nil else { return }
        cache[key] = result
        order.append(key)
        let limit = continuous ? (book.format == .pdf ? 7 : 32) : 6
        if order.count > limit {
            var keep = Set<ReadingPosition>()
            if let current = page, continuous {
                if let prev = current.previous { keep.insert(prev) }
                var node: ReaderPage? = current
                for _ in 0..<(limit-2) {
                    guard let key = node?.next else { break }
                    keep.insert(key)
                    node = cache[key]
                }
            }
            if let i = order.firstIndex(where:{ !keep.contains($0) }) {
                cache.removeValue(forKey:order.remove(at:i))
            }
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
                if self.continuous { self.objectWillChange.send() }
                self.remember(result,at:key)
                self.pump()
            }
        }
    }
}

/// Consume a signed displacement, retaining the fractional travel across updates.
/// No clock, tap simulation or delay is involved. Reverse motion starts fresh.
struct CrownPageGate {
    private var last = 0.0
    private var remainder = 0.0

    mutating func reset(at value: Double) {
        last = value.isFinite ? value : 0
        remainder = 0
    }

    /// Signed, unrounded screen fractions. Only the final drawing position
    /// is pixel-aligned, so many subpixel ticks still move the text.
    mutating func scrollScreens(to value: Double, enabled: Bool, travel: Double) -> CGFloat {
        guard value.isFinite else { return 0 }
        let delta = value - last
        reset(at:value)
        guard enabled, delta.isFinite else { return 0 }
        let screens = delta / CrownTravel.valid(travel)
        return screens.isFinite ? CGFloat(screens) : 0
    }

    mutating func update(to value: Double, enabled: Bool, travel: Double) -> Int {
        guard value.isFinite else { return 0 }
        guard enabled else { reset(at:value); return 0 }
        let delta = value - last
        last = value
        guard delta.isFinite, delta != 0 else { return 0 }
        if delta.sign != remainder.sign { remainder = 0 }
        let threshold = CrownTravel.valid(travel)
        remainder += delta
        let steps = min(12.0,abs(remainder)/threshold)
        guard steps >= 1 else { return 0 }
        let count = Int(steps) * (remainder > 0 ? 1 : -1)
        remainder = remainder.truncatingRemainder(dividingBy:threshold)
        return count
    }
}

enum ReaderTapZone: Equatable {
    case menu, previous, next
    static func hit(_ point: CGPoint, in size: CGSize) -> Self {
        if point.y < size.height / 3 { return .menu }
        return point.x < size.width / 2 ? .previous : .next
    }
}

enum PageShortcut {
    static func enabled(preference: Bool, active: Bool, obstructed: Bool, hasNext: Bool) -> Bool {
        preference && active && !obstructed && hasNext
    }
}

/// React to the leading edge, never to each frame of the scroll animation.
/// A quiet interval also re-arms input if watchOS omitted the idle callback.
struct HandScrollGate {
    private var anchor: CGFloat = 0
    private var last: CGFloat = 0
    private var lastMotion: TimeInterval?
    private var fired = false

    mutating func settle(at y: CGFloat) {
        guard y.isFinite else { return }
        anchor = max(0,y)
        last = anchor
        lastMotion = nil
        fired = false
    }

    mutating func move(to y: CGFloat, time: TimeInterval) -> Bool {
        guard y.isFinite, time.isFinite else { return false }
        if y <= 0 { settle(at:0); return false }
        if let previous = lastMotion, time - previous > 0.24 {
            settle(at:last)
        }
        lastMotion = time
        last = y
        guard !fired, y - anchor > 1 else { return false }
        fired = true
        return true
    }
}

/// A menu and its image viewer share one presentation. Native dismissal can
/// clear isPresented before the sheet has released gesture ownership.
struct ReaderPanel {
    var isPresented = false
    private(set) var zooming = false
    private(set) var blocksInput = false
    private(set) var revision = 0

    mutating func present() {
        guard !blocksInput else { return }
        blocksInput = true
        isPresented = true
    }

    mutating func showImage() {
        guard isPresented else { return }
        zooming = true
    }

    mutating func didDismiss() {
        isPresented = false
        zooming = false
        blocksInput = false
        revision += 1
    }
}

enum TouchMode: String, CaseIterable, Identifiable, Codable {
    case instant = "无动画", scroll = "纵向滚动", curl = "仿真卷页", cover = "覆盖", slide = "左右滑动"
    var id: Self { self }
    var duration: Double {
        switch self {
        case .instant: return 0
        case .curl: return 0.29
        case .cover, .slide: return 0.19
        case .scroll: return 0.22
        }
    }

    func movement(_ delta: CGSize, in area: CGSize) -> CGFloat? {
        if self == .scroll {
            guard abs(delta.height) > abs(delta.width) else { return nil }
            return -delta.height / max(1,area.height)
        }
        guard abs(delta.width) > abs(delta.height) else { return nil }
        return -delta.width / max(1,area.width)
    }

    func commits(_ distance: CGFloat, projected: CGFloat) -> Bool {
        if self == .instant { return abs(distance) > 0.10 }
        if self == .scroll { return abs(distance) >= 1 }
        return abs(distance) >= 0.30 || (abs(distance) >= 0.07 && projected * (distance < 0 ? -1 : 1) >= 0.42)
    }
}

struct PageFold {
    let middle: CGFloat
    let tilt: CGFloat
    let band: CGFloat

    init(width: CGFloat, progress: CGFloat, fromBottom: Bool) {
        let t = min(1,max(0,progress))
        let bend = CGFloat(sin(Double.pi * Double(t)))
        middle = width * (1-t)
        tilt = (fromBottom ? -1 : 1) * width * 0.12 * bend
        band = min(36,width*0.2) * bend
    }
}
