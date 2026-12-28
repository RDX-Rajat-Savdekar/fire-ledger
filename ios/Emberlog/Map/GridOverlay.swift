import EmberlogCore
import MapKit
import Synchronization

/// All squares of the county as one map layer. 10,995 separate shapes would each cost MapKit bookkeeping;
/// one layer paints them itself, and changing the hour only repaints.
nonisolated final class GridOverlay: NSObject, MKOverlay {
    struct Look: Sendable {
        var bands: [Int?]           // one per square; nil is missing
        var colors: [CGColor]       // one per band
        var words: [String]         // written inside a square when zoomed in far enough
        var dark: Bool
    }
    let quads: [[MKMapPoint]]
    let boxes: [MKMapRect]
    let boundingMapRect: MKMapRect
    let look: Mutex<Look>           // set on the main thread, read by MapKit's drawing threads
    var coordinate: CLLocationCoordinate2D { MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate }

    init(_ weather: WeatherGrid, look: Look) {
        quads = weather.squares.map { $0.corners.map { MKMapPoint(CLLocationCoordinate2D($0)) } }
        boxes = quads.map { q in
            let x = q.map(\.x), y = q.map(\.y)
            return MKMapRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
        }
        boundingMapRect = boxes.reduce(.null) { $0.union($1) }
        self.look = Mutex(look)
    }
}

nonisolated final class GridRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let began = ContinuousClock.now
        let grid = overlay as! GridOverlay
        let look = grid.look.withLock { $0 }
        var paths: [Int: CGMutablePath] = [:]  // one path per class is much faster than one fill per square
        let missing = -1
        var visible: [Int] = []
        for i in grid.boxes.indices where grid.boxes[i].intersects(mapRect) {
            visible.append(i)
            let band = look.bands[i] ?? missing
            let path = paths[band] ?? CGMutablePath()
            path.addLines(between: grid.quads[i].map(point(for:)))
            path.closeSubpath()
            paths[band] = path
        }
        context.setShouldAntialias(false)  // soft edges would leave thin lines between neighbours
        context.setAlpha(look.dark ? 0.62 : 0.68)
        for (band, path) in paths where band != missing {
            context.addPath(path)
            context.setFillColor(look.colors[band])
            context.fillPath()
        }
        context.setAlpha(1)
        context.setShouldAntialias(true)
        if let path = paths[missing] { hatch(path, spacing: 7 / zoomScale, color: UIColor.gray.cgColor, in: context) }
        if let side = visible.first.map({ grid.boxes[$0].width * zoomScale }), side > 64 {  // points on screen
            write(visible, grid, look, size: 12 / zoomScale, in: context)
        }
        MapProbe.drew(since: began, squares: visible.count)
    }

    private func write(_ squares: [Int], _ grid: GridOverlay, _ look: GridOverlay.Look, size: CGFloat, in context: CGContext) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: .semibold),
                                                    .foregroundColor: look.dark ? UIColor.white : .black,
                                                    .strokeColor: look.dark ? UIColor.black : .white, .strokeWidth: -3]
        for i in squares {
            let text = look.words[i] as NSString, extent = text.size(withAttributes: style)
            let middle = point(for: MKMapPoint(x: grid.boxes[i].midX, y: grid.boxes[i].midY))
            text.draw(at: CGPoint(x: middle.x - extent.width / 2, y: middle.y - extent.height / 2), withAttributes: style)
        }
    }
}

/// Diagonal lines inside a shape: for missing data and for "at least half agree", so neither depends on colour.
nonisolated func hatch(_ path: CGPath, spacing: CGFloat, color: CGColor, in context: CGContext) {
    context.saveGState()
    context.addPath(path)
    context.clip(using: .evenOdd)
    let box = context.boundingBoxOfClipPath
    context.setStrokeColor(color)
    context.setLineWidth(spacing / 5)
    var x = ((box.minX - box.height) / spacing).rounded(.down) * spacing  // whole steps, so tiles line up
    let shift = (box.minY / spacing).rounded(.down) * spacing - box.minY
    while x < box.maxX {
        context.move(to: CGPoint(x: x + shift, y: box.minY + shift))
        context.addLine(to: CGPoint(x: x + shift + box.height + spacing, y: box.minY + shift + box.height + spacing))
        x += spacing
    }
    context.strokePath()
    context.restoreGState()
}

nonisolated extension CLLocationCoordinate2D {
    init(_ c: Coordinate) { self.init(latitude: c.lat, longitude: c.lon) }
}

/// Measures drawing when the app is started with `-measureMap YES`; otherwise it does nothing.
nonisolated enum MapProbe {
    static let on = UserDefaults.standard.bool(forKey: "measureMap")
    private static let tiles = Mutex<[(seconds: Double, squares: Int)]>([])

    static func drew(since began: ContinuousClock.Instant, squares: Int) {
        guard on else { return }
        let took = (ContinuousClock.now - began) / .seconds(1)
        tiles.withLock { $0.append((took, squares)) }
    }
    static func takeTiles() -> [(seconds: Double, squares: Int)] { tiles.withLock { t in defer { t = [] }; return t } }
}
