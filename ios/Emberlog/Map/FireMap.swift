import EmberlogCore
import MapKit
import SwiftUI

nonisolated struct MapShape: Equatable {
    enum Look: Equatable {
        case fire(open: Bool)      // a merged fire's outline
        case reached(Double)       // simulated, nearly all runs agree; 0 is the first hour, 1 the last
        case half                  // simulated, at least half of the runs agree
        case mapped                // the real outline
        case seen                  // squares where satellites saw new fire
        case warning               // the zone of an official warning
        case picked                // the tapped square
    }
    var id: String
    var areas: [[[Coordinate]]]
    var look: Look
}

nonisolated struct MapPin: Equatable {
    enum Kind: Equatable { case fire, start, home, report(FieldReport.State) }
    var id: String
    var title: String
    var place: Coordinate
    var kind: Kind
}

/// Classes to paint on the squares in place of weather. `id` must change whenever anything else in it does.
nonisolated struct Paint {
    var id: String
    var bands: [Int?]
    var day: [UInt32], night: [UInt32]
    var names: [String]   // written inside a square when zoomed in

    /// Black or white, whichever can be read on that colour.
    static func ink(on hex: UInt32) -> UIColor {
        let light = 0.299 * Double(hex >> 16 & 255) + 0.587 * Double(hex >> 8 & 255) + 0.114 * Double(hex & 255)
        return light > 140 ? .black : .white
    }
}

/// Where to look. The map moves when `turn` changes, not on every redraw, so it never fights the person's fingers.
nonisolated struct MapView: Equatable {
    var south: Double, west: Double, north: Double, east: Double
    var turn = 0
    static let county = MapView(south: 33.68, west: -118.95, north: 34.84, east: -117.64)

    init(south: Double, west: Double, north: Double, east: Double) {
        (self.south, self.west, self.north, self.east) = (south, west, north, east)
    }
    /// Around some places, never closer than about two kilometres.
    init?(around places: [Coordinate]) {
        guard let first = places.first else { return nil }
        self.init(south: first.lat, west: first.lon, north: first.lat, east: first.lon)
        for p in places { south = min(south, p.lat); north = max(north, p.lat); west = min(west, p.lon); east = max(east, p.lon) }
        let grow = max(0.012, (north - south) * 0.08)
        south -= grow; north += grow; west -= grow; east += grow
    }
}

/// One MapKit map for all map screens. SwiftUI's own `Map` cannot take a layer that paints itself.
struct FireMap: UIViewRepresentable {
    var weather: WeatherGrid?
    var paint: Paint?
    var scale = Scale.of("ffwi")
    var hour = 0
    var shapes: [MapShape] = []
    var pins: [MapPin] = []
    var view = MapView.county
    var insets = UIEdgeInsets(top: 120, left: 12, bottom: 200, right: 12)  // room for cards, time bar and tabs
    var onTap: (Coordinate) -> Void = { _ in }
    var onPin: (String) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        let quiet = MKStandardMapConfiguration(emphasisStyle: .muted)
        quiet.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = quiet
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "pin")
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        if MapProbe.on { context.coordinator.watchFrames() }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator, dark = colorScheme == .dark
        c.parent = self
        if c.dark != dark { c.dark = dark; c.forgetDrawings(map) }
        c.showGrid(map)
        c.showShapes(map)
        c.showPins(map)
        if map.layoutMargins != insets { map.layoutMargins = insets }  // also keeps Apple's credit line visible
        if c.view != view, map.bounds.width > 0 || c.view == nil {
            let animated = c.view != nil && !UIAccessibility.isReduceMotionEnabled
            c.view = view
            let a = MKMapPoint(CLLocationCoordinate2D(latitude: view.north, longitude: view.west))
            let b = MKMapPoint(CLLocationCoordinate2D(latitude: view.south, longitude: view.east))
            let rect = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            // On the first pass the map has no size yet, so wait until it is on screen.
            DispatchQueue.main.async { map.setVisibleMapRect(rect, edgePadding: .zero, animated: animated) }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: FireMap!
        var view: MapView?
        var dark = false
        private var grid: GridOverlay?
        private var gridSource: [Int] = []
        private var gridKey = ""
        private var shapes: [String: (MapShape, MKMultiPolygon)] = [:]
        private var pins: [String: (MapPin, Pin)] = [:]

        func forgetDrawings(_ map: MKMapView) {
            map.removeOverlays(map.overlays)
            (grid, gridKey, shapes) = (nil, "", [:])
        }

        func showGrid(_ map: MKMapView) {
            guard let weather = parent.weather else {
                if let grid { map.removeOverlay(grid); self.grid = nil }
                return
            }
            let key = parent.paint?.id ?? "\(parent.scale.layer) \(parent.hour) \(weather.grid.times.first ?? .distantPast)"
            if grid != nil, key == gridKey { return }
            gridKey = key
            let look = parent.paint.map(painted) ?? forecast(weather)
            if let grid, gridSource == weather.grid.cellIds {
                grid.look.withLock { $0 = look }
                map.renderer(for: grid)?.setNeedsDisplay()
            } else {
                if let grid { map.removeOverlay(grid) }
                let made = GridOverlay(weather, look: look)
                (grid, gridSource) = (made, weather.grid.cellIds)
                map.insertOverlay(made, at: 0, level: .aboveRoads)  // below place names
            }
        }

        private func forecast(_ weather: WeatherGrid) -> GridOverlay.Look {
            let scale = parent.scale, bands = weather.bands(scale, hour: parent.hour)
            let words = weather.squares.indices.map { i in weather.value(scale, square: i, hour: parent.hour).map { "\(Int($0.rounded()))" } ?? "no data" }
            return GridOverlay.Look(bands: bands, colors: (0..<5).map { Ramp.ui(scale.severity($0), dark: dark).cgColor },
                                        inks: (0..<5).map { (scale.severity($0) >= 3) == dark ? .black : .white }, words: words, dark: dark)
        }

        private func painted(_ paint: Paint) -> GridOverlay.Look {
            let hexes = dark ? paint.night : paint.day
            return GridOverlay.Look(bands: paint.bands, colors: hexes.map { UIColor(hex: $0).cgColor }, inks: hexes.map(Paint.ink),
                                    words: paint.bands.map { $0.map { paint.names[$0] } ?? "no data" }, dark: dark)
        }

        func showShapes(_ map: MKMapView) {
            let wanted = Dictionary(uniqueKeysWithValues: parent.shapes.map { ($0.id, $0) })
            for (id, (shape, overlay)) in shapes where wanted[id] != shape { map.removeOverlay(overlay); shapes[id] = nil }
            for shape in parent.shapes where shapes[shape.id] == nil {
                let polygons = shape.areas.compactMap { rings -> MKPolygon? in
                    guard let outside = rings.first else { return nil }
                    let holes = rings.dropFirst().map { r in MKPolygon(coordinates: r.map(CLLocationCoordinate2D.init), count: r.count) }
                    return MKPolygon(coordinates: outside.map(CLLocationCoordinate2D.init), count: outside.count, interiorPolygons: holes)
                }
                let overlay = MKMultiPolygon(polygons)
                overlay.title = shape.id
                shapes[shape.id] = (shape, overlay)
                map.addOverlay(overlay, level: .aboveRoads)
            }
        }

        func showPins(_ map: MKMapView) {
            let wanted = Dictionary(uniqueKeysWithValues: parent.pins.map { ($0.id, $0) })
            for (id, (pin, shown)) in pins where wanted[id] != pin { map.removeAnnotation(shown); pins[id] = nil }
            for pin in parent.pins where pins[pin.id] == nil {
                let made = Pin(pin)
                pins[pin.id] = (pin, made)
                map.addAnnotation(made)
            }
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is GridOverlay { return GridRenderer(overlay: overlay) }
            guard let many = overlay as? MKMultiPolygon, let shape = shapes[many.title ?? ""]?.0 else { return MKOverlayRenderer(overlay: overlay) }
            return ShapeRenderer(many, look: shape.look, dark: dark)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = (annotation as? Pin)?.pin else { return nil }
            let v = map.dequeueReusableAnnotationView(withIdentifier: "pin", for: annotation) as! MKMarkerAnnotationView
            v.titleVisibility = .adaptive
            switch pin.kind {
            case .fire: (v.glyphImage, v.markerTintColor) = (UIImage(systemName: "flame.fill"), UIColor(hex: 0xA83A34))
            case .home: (v.glyphImage, v.markerTintColor) = (UIImage(systemName: "house.fill"), UIColor(hex: 0x1F5FA8))
            case .start: (v.glyphImage, v.markerTintColor) = (UIImage(systemName: "star.fill"), .darkGray)
            case .report(let state):
                v.glyphImage = UIImage(systemName: state.icon)
                v.markerTintColor = UIColor(named: "AccentColor")
                v.glyphTintColor = .systemBackground
            }
            v.displayPriority = pin.kind == .fire ? .defaultHigh : .required
            return v
        }

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            guard let pin = (annotation as? Pin)?.pin else { return }
            map.deselectAnnotation(annotation, animated: false)
            parent.onPin(pin.id)
        }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let map = tap.view as? MKMapView else { return }
            let place = map.convert(tap.location(in: map), toCoordinateFrom: map)
            parent.onTap(Coordinate(lon: place.longitude, lat: place.latitude))
        }

        /// MapKit has tap handlers of its own; without this they win and ours never fires.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var v = touch.view
            while let now = v { if now is MKAnnotationView { return false }; v = now.superview }
            return true
        }

        // MARK: measuring

        private var last: CFTimeInterval = 0
        private var frames: [Double] = []
        func watchFrames() { CADisplayLink(target: self, selector: #selector(frame)).add(to: .main, forMode: .common) }

        @objc private func frame(_ link: CADisplayLink) {
            defer { last = link.timestamp }
            if last > 0 { frames.append(link.timestamp - last) }
            guard frames.count == 300 else { return }
            let usual = frames.sorted()[150], late = frames.filter { $0 > 1.5 * usual }.count
            let tiles = MapProbe.takeTiles(), slowest = tiles.map(\.seconds).max() ?? 0
            let mean = tiles.isEmpty ? 0 : tiles.map(\.seconds).reduce(0, +) / Double(tiles.count)
            NSLog("%@", String(format: "MAP frames=300 usual=%.1fms late=%d longest=%.1fms tiles=%d tile_mean=%.1fms tile_max=%.1fms hour=%d", usual * 1000, late,
                         frames.max()! * 1000, tiles.count, mean * 1000, slowest * 1000, parent.hour))
            frames = []
        }
    }
}

final class Pin: NSObject, MKAnnotation {
    let pin: MapPin
    nonisolated let coordinate: CLLocationCoordinate2D
    nonisolated let title: String?
    init(_ pin: MapPin) { (self.pin, coordinate, title) = (pin, CLLocationCoordinate2D(pin.place), pin.title) }
}

/// Each kind of outline has its own pattern, not only its own colour.
nonisolated final class ShapeRenderer: MKMultiPolygonRenderer {
    let look: MapShape.Look
    let ink: UIColor, paper: UIColor

    init(_ shape: MKMultiPolygon, look: MapShape.Look, dark: Bool) {
        self.look = look
        (ink, paper) = dark ? (.white, .black) : (.black, .white)
        super.init(overlay: shape)
        switch look {
        case .fire(let open):
            fillColor = UIColor(hex: 0xA83A34).withAlphaComponent(open ? 0.45 : 0.28)
            strokeColor = dark ? UIColor(hex: 0xF2A08F) : UIColor(hex: 0x7C1F1B)
            lineWidth = open ? 3 : 1.5
        case .reached(let part):
            fillColor = Ramp.arrival(part, dark: dark).withAlphaComponent(0.85)
            strokeColor = ink.withAlphaComponent(0.5)
            lineWidth = 0.5
        case .half:
            fillColor = UIColor.gray.withAlphaComponent(0.28)
        case .mapped:
            strokeColor = paper
            lineWidth = 4
            lineJoin = .round
        case .warning:
            fillColor = UIColor(hex: 0xE08A1E).withAlphaComponent(0.25)
        case .seen:
            strokeColor = ink
            lineWidth = 2
        case .picked:
            strokeColor = ink
            lineWidth = 3
        }
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        super.draw(mapRect, zoomScale: zoomScale, in: context)
        guard look == .half || look == .mapped || look == .warning, let path else { return }
        if look != .mapped { hatch(path, spacing: 8 / zoomScale, color: ink.withAlphaComponent(0.55).cgColor, in: context) }
        context.addPath(path)
        context.setStrokeColor(ink.cgColor)
        context.setLineJoin(.round)
        context.setLineWidth((look == .mapped ? 2 : 1.2) / zoomScale)
        if look == .mapped { context.setLineDash(phase: 0, lengths: [7 / zoomScale, 4 / zoomScale]) }
        context.strokePath()
    }
}
