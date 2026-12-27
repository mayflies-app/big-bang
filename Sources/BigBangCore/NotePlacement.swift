import CoreGraphics

/// AppKit coordinates. Only the opening or growing note may move.
public struct NotePlacement {
    private let visible: CGRect
    private let occupied: [CGRect]
    private let headerHeight: CGFloat
    private let gap: CGFloat = 12

    /// Pass visible note frames in back-to-front order.
    public init(visible: CGRect, occupied: [CGRect], headerHeight: CGFloat) {
        self.visible = visible
        self.occupied = occupied.filter { visible.intersects($0) }
        self.headerHeight = headerHeight
    }

    public func initial(size: CGSize, pointer: CGPoint, parent: CGRect? = nil) -> CGRect {
        if let parent {
            for x in [parent.maxX + gap, parent.minX - size.width - gap] {
                let side = bounded(x: x, top: parent.maxY, size: size)
                if side.minX == x && isFree(side) { return side }
            }
        }
        let anchor = bounded(x: parent?.minX ?? pointer.x + 18, top: parent?.maxY ?? pointer.y, size: size)
        return isFree(anchor) ? anchor : nearest(to: anchor)
    }

    public func resized(_ current: CGRect, height: CGFloat, limit: CGFloat, automatic: Bool) -> CGRect {
        var frame = current
        frame.size.height = height
        frame.origin.y = max(visible.minY, min(current.maxY, visible.maxY) - height)
        guard automatic, height > current.height, !isFree(frame) else { return frame }
        // Slide up over free space before considering a different column.
        // A user-placed note keeps its own top edge, even over another note.
        let below = occupied.filter {
            $0.minX < frame.maxX && $0.maxX > frame.minX && $0.maxY <= current.minY
        }
        if let edge = below.map(\.maxY).max() {
            var lifted = frame
            lifted.origin.y = edge + gap
            if visible.contains(lifted) && isFree(lifted) { return lifted }
        }
        // Pick a column that can accommodate the rest of the stream. Searching
        // for just the next line causes repeated jumps as each small gap fills.
        guard isFree(current) else { return frame }
        let projected = bounded(x: frame.minX, top: frame.maxY,
                                size: CGSize(width: frame.width, height: limit))
        let space = nearest(to: projected)
        frame.origin.x = space.minX
        frame.origin.y = max(space.minY, min(frame.minY, space.maxY - height))
        return frame
    }

    private func bounded(x: CGFloat, top: CGFloat, size: CGSize) -> CGRect {
        CGRect(x: max(visible.minX, min(x, visible.maxX - size.width)),
               y: max(visible.minY, min(top, visible.maxY) - size.height),
               width: size.width, height: size.height)
    }

    private func isFree(_ frame: CGRect) -> Bool {
        !occupied.contains { frame.intersects($0) }
    }

    /// With at most seven peers, the edges of the usable screen and each peer
    /// give a small, bounded search. Aligning to an edge also works on narrow displays.
    private func nearest(to anchor: CGRect) -> CGRect {
        let grip = min(34, headerHeight) // Width of one title bar action.
        var xs: Set<CGFloat> = [visible.minX, visible.maxX - anchor.width, anchor.minX]
        var tops: Set<CGFloat> = [visible.maxY, visible.minY + anchor.height, anchor.maxY]
        for peer in occupied {
            xs.formUnion([peer.minX, peer.minX - anchor.width - gap, peer.maxX + gap,
                          peer.minX - anchor.width, peer.maxX, peer.minX - grip, peer.minX + grip])
            tops.formUnion([peer.maxY, peer.minY - gap, peer.maxY + anchor.height + gap,
                            peer.minY, peer.maxY + anchor.height, peer.maxY - headerHeight])
        }
        let columns = xs.filter { $0 >= visible.minX && $0 + anchor.width <= visible.maxX }.sorted()
        let rows = tops.filter { $0 <= visible.maxY && $0 - anchor.height >= visible.minY }.sorted()
        let handles = exposedHandles(width: grip)
        var best = anchor
        var score = cost(best, from: anchor, handles: handles)
        for x in columns {
            for top in rows {
                let candidate = CGRect(x: x, y: top - anchor.height, width: anchor.width, height: anchor.height)
                let next = cost(candidate, from: anchor, handles: handles)
                if next < score {
                    best = candidate
                    score = next
                }
            }
        }
        return best
    }

    /// Edges of exposed title segments suffice to check whether another
    /// rectangle would cover the last reachable part of a title.
    private func exposedHandles(width grip: CGFloat) -> [[CGRect]] {
        occupied.indices.compactMap { index -> [CGRect]? in
            let title = occupied[index].divided(atDistance: headerHeight, from: .maxYEdge).slice
                .insetBy(dx: 0, dy: headerHeight / 4)
            let front = occupied[(index + 1)...].filter { title.intersects($0) }
            let edges = [title.minX, title.maxX - grip] + front.flatMap { [$0.maxX, $0.minX - grip] }
            let available = edges.map { CGRect(x: $0, y: title.minY, width: grip, height: title.height) }
                .filter { part in title.contains(part) && !front.contains { part.intersects($0) } }
            return available.isEmpty ? nil : available
        }
    }

    /// A new note comes to the front. Leave a grip on the notes behind it.
    private func cost(_ frame: CGRect, from anchor: CGRect, handles: [[CGRect]]) -> (Int, CGFloat, CGFloat, Int, CGFloat) {
        var worstTitle: CGFloat = 0, area: CGFloat = 0
        var touching = 0
        let padded = frame.insetBy(dx: -gap, dy: -gap)
        for peer in occupied where padded.intersects(peer) {
            touching += 1
            let overlap = frame.intersection(peer)
            guard !overlap.isEmpty else { continue }
            let title = peer.divided(atDistance: headerHeight, from: .maxYEdge).slice
            let covered = frame.intersection(title)
            if !covered.isEmpty { worstTitle = max(worstTitle, covered.width * covered.height) }
            area += overlap.width * overlap.height
        }
        let x = frame.minX - anchor.minX, y = frame.maxY - anchor.maxY
        let distance = x * x + y * y
        guard area > 0 else { return (0, 0, 0, touching, distance) }
        let blocked = handles.reduce(into: 0) { count, parts in
            if parts.allSatisfy({ frame.intersects($0) }) { count += 1 }
        }
        return (blocked, worstTitle, area + distance, touching, distance)
    }
}
