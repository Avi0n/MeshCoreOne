import CoreLocation
import MapLibre
import UIKit

extension MC1MapView.Coordinator {
  struct GridPalette: Equatable {
    let isDarkBasemap: Bool
    let isHighContrast: Bool

    var casingColor: UIColor {
      isDarkBasemap ? GridPaint.darkCasingColor : GridPaint.lightCasingColor
    }

    var casingOpacity: Double {
      isDarkBasemap ? GridPaint.darkCasingOpacity : GridPaint.lightCasingOpacity
    }

    var strokeColor: UIColor {
      isDarkBasemap ? GridPaint.darkStrokeColor : GridPaint.lightStrokeColor
    }

    var strokeOpacity: Double {
      switch (isDarkBasemap, isHighContrast) {
      case (true, true): GridPaint.darkStrokeHighContrastOpacity
      case (true, false): GridPaint.darkStrokeOpacity
      case (false, true): GridPaint.lightStrokeHighContrastOpacity
      case (false, false): GridPaint.lightStrokeOpacity
      }
    }

    var labelColor: UIColor {
      switch (isDarkBasemap, isHighContrast) {
      case (true, true): GridPaint.darkLabelHighContrastColor
      case (true, false): GridPaint.darkLabelColor
      case (false, _): GridPaint.lightLabelColor
      }
    }

    var haloColor: UIColor {
      isDarkBasemap ? GridPaint.darkHaloColor : GridPaint.lightHaloColor
    }
  }

  private enum GridFeature {
    static let kind = "kind"
    static let line = "line"
    static let label = "label"
    static let text = "text"
  }

  private enum GridProjection {
    static let maxMercatorLatitude = 85.051129
    static let metersPerLatitudeDegree = 111_320.0
    static let minCosineLatitude = 0.01
    static let fullSpanDegrees = 360.0
    static let fullSpanEpsilon = 1e-6
    static let subdivisionStepDegrees = 90.0
    static let semicircleDegrees = 180.0
  }

  private enum GridPaint {
    static let casingWidth = 3.0
    static let strokeWidth = 1.0
    static let labelFontSize = 12.0
    static let haloWidth = 1.5
    static let haloBlur = 0.0

    static let lightCasingColor = UIColor.white
    static let lightCasingOpacity = 0.8
    static let lightStrokeColor = UIColor.black
    static let lightStrokeOpacity = 0.55
    static let lightStrokeHighContrastOpacity = 0.8
    static let lightLabelColor = UIColor.black
    static let lightHaloColor = UIColor.white

    static let darkCasingColor = UIColor(white: 0.06, alpha: 1.0)
    static let darkCasingOpacity = 0.75
    static let darkStrokeColor = UIColor.white
    static let darkStrokeOpacity = 0.4
    static let darkStrokeHighContrastOpacity = 0.7
    static let darkLabelColor = UIColor(white: 0.92, alpha: 0.92)
    static let darkLabelHighContrastColor = UIColor.white
    static let darkHaloColor = UIColor(white: 0.06, alpha: 0.9)
  }

  func syncGrid(in mapView: MLNMapView) {
    guard !isDismantled, isStyleLoaded, let style = mapView.style else { return }

    guard currentShowsGrid else {
      if style.source(withIdentifier: MapSourceID.grid) != nil, lastAppliedShowsGrid != false {
        wakeFrameRate()
        setGridVisible(false, style: style)
      }
      lastAppliedShowsGrid = false
      return
    }

    let bounds = mapView.visibleCoordinateBounds
    let south = bounds.sw.latitude
    let north = bounds.ne.latitude
    let west = bounds.sw.longitude
    let east = bounds.ne.longitude
    let scale = pointScale(for: mapView)

    if let source = style.source(withIdentifier: MapSourceID.grid) as? MLNShapeSource {
      if lastAppliedShowsGrid != true {
        wakeFrameRate()
        setGridVisible(true, style: style)
        lastAppliedShowsGrid = true
      }
      if lastAppliedGridPalette != currentGridPalette {
        wakeFrameRate()
        applyGridPaint(style: style, palette: currentGridPalette)
      }
      if case let .replace(next) = MaidenheadGridBuilder.update(
        previous: gridPad,
        south: south,
        north: north,
        west: west,
        east: east,
        pointsPerLongitudeDegree: scale.perLongitudeDegree,
        pointsPerLatitudeDegree: scale.perLatitudeDegree
      ) {
        wakeFrameRate()
        source.shape = shape(for: next)
        gridPad = next
      }
      return
    }

    guard let anchor = style.layer(withIdentifier: MapLayerID.overlayBaseAnchor),
          let grid = MaidenheadGridBuilder.build(
            south: south,
            north: north,
            west: west,
            east: east,
            pointsPerLongitudeDegree: scale.perLongitudeDegree,
            pointsPerLatitudeDegree: scale.perLatitudeDegree
          ) else { return }

    wakeFrameRate()
    let source = MLNShapeSource(identifier: MapSourceID.grid, shape: shape(for: grid), options: nil)
    style.addSource(source)
    let palette = currentGridPalette
    let layers = makeGridLayers(source: source, palette: palette)
    style.insertLayer(layers.casing, below: anchor)
    style.insertLayer(layers.stroke, below: anchor)
    style.insertLayer(layers.labels, below: anchor)
    gridPad = grid
    lastAppliedShowsGrid = true
    lastAppliedGridPalette = palette
  }

  func applyGridPaint(style: MLNStyle, palette: GridPalette) {
    guard let casing = style.layer(withIdentifier: MapLayerID.gridCasing) as? MLNLineStyleLayer,
          let stroke = style.layer(withIdentifier: MapLayerID.gridStroke) as? MLNLineStyleLayer,
          let labels = style.layer(withIdentifier: MapLayerID.gridLabels) as? MLNSymbolStyleLayer else { return }

    configurePaint(casing: casing, stroke: stroke, labels: labels, palette: palette)
    lastAppliedGridPalette = palette
  }

  private func pointScale(for mapView: MLNMapView) -> (perLongitudeDegree: Double, perLatitudeDegree: Double) {
    guard mapView.bounds.width > 0, mapView.bounds.height > 0 else { return (0, 0) }
    let centerLat = mapView.centerCoordinate.latitude
    let metersPerPoint = mapView.metersPerPoint(atLatitude: centerLat)
    guard metersPerPoint.isFinite, metersPerPoint > 0 else { return (0, 0) }
    let cosLat = max(cos(centerLat * .pi / GridProjection.semicircleDegrees), GridProjection.minCosineLatitude)
    let perLat = GridProjection.metersPerLatitudeDegree / metersPerPoint
    let perLon = (GridProjection.metersPerLatitudeDegree * cosLat) / metersPerPoint
    return (perLon, perLat)
  }

  private func setGridVisible(_ visible: Bool, style: MLNStyle) {
    for identifier in [MapLayerID.gridCasing, MapLayerID.gridStroke, MapLayerID.gridLabels] {
      style.layer(withIdentifier: identifier)?.isVisible = visible
    }
  }

  private func makeGridLayers(
    source: MLNShapeSource,
    palette: GridPalette
  ) -> (casing: MLNLineStyleLayer, stroke: MLNLineStyleLayer, labels: MLNSymbolStyleLayer) {
    let round = NSExpression(forConstantValue: "round")
    let linePredicate = NSPredicate(format: "%K == %@", GridFeature.kind, GridFeature.line)

    let casing = MLNLineStyleLayer(identifier: MapLayerID.gridCasing, source: source)
    casing.predicate = linePredicate
    casing.lineWidth = NSExpression(forConstantValue: GridPaint.casingWidth)
    casing.lineCap = round
    casing.lineJoin = round

    let stroke = MLNLineStyleLayer(identifier: MapLayerID.gridStroke, source: source)
    stroke.predicate = linePredicate
    stroke.lineWidth = NSExpression(forConstantValue: GridPaint.strokeWidth)
    stroke.lineCap = round
    stroke.lineJoin = round

    let labels = MLNSymbolStyleLayer(identifier: MapLayerID.gridLabels, source: source)
    labels.predicate = NSPredicate(format: "%K == %@", GridFeature.kind, GridFeature.label)
    labels.text = NSExpression(forKeyPath: GridFeature.text)
    labels.textFontNames = Self.mapFontNames
    labels.textFontSize = NSExpression(forConstantValue: GridPaint.labelFontSize)
    labels.textHaloWidth = NSExpression(forConstantValue: GridPaint.haloWidth)
    labels.textHaloBlur = NSExpression(forConstantValue: GridPaint.haloBlur)
    // Striding already separates neighboring grid labels; overlap flags keep basemap symbols from dropping them.
    labels.textAllowsOverlap = NSExpression(forConstantValue: true)
    labels.textIgnoresPlacement = NSExpression(forConstantValue: true)

    configurePaint(casing: casing, stroke: stroke, labels: labels, palette: palette)
    return (casing, stroke, labels)
  }

  private func configurePaint(
    casing: MLNLineStyleLayer,
    stroke: MLNLineStyleLayer,
    labels: MLNSymbolStyleLayer,
    palette: GridPalette
  ) {
    casing.lineColor = NSExpression(forConstantValue: palette.casingColor)
    casing.lineOpacity = NSExpression(forConstantValue: palette.casingOpacity)
    stroke.lineColor = NSExpression(forConstantValue: palette.strokeColor)
    stroke.lineOpacity = NSExpression(forConstantValue: palette.strokeOpacity)
    labels.textColor = NSExpression(forConstantValue: palette.labelColor)
    labels.textHaloColor = NSExpression(forConstantValue: palette.haloColor)
  }

  private func shape(for grid: MaidenheadGrid) -> MLNShape {
    var shapes: [MLNShape] = []
    shapes.reserveCapacity(grid.lines.count + grid.labels.count)
    for line in grid.lines {
      var coords = coordinates(for: line)
      let feature = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
      let attributes: [String: Any] = [GridFeature.kind: GridFeature.line]
      feature.attributes = attributes
      shapes.append(feature)
    }
    let limit = GridProjection.maxMercatorLatitude
    for label in grid.labels where (-limit...limit).contains(label.latitude) {
      let feature = MLNPointFeature()
      feature.coordinate = CLLocationCoordinate2D(latitude: label.latitude, longitude: label.longitude)
      let attributes: [String: Any] = [GridFeature.kind: GridFeature.label, GridFeature.text: label.text]
      feature.attributes = attributes
      shapes.append(feature)
    }
    return MLNShapeCollectionFeature(shapes: shapes)
  }

  func coordinates(for line: MaidenheadGrid.Line) -> [CLLocationCoordinate2D] {
    let limit = GridProjection.maxMercatorLatitude
    let startLat = min(limit, max(-limit, line.startLatitude))
    let endLat = min(limit, max(-limit, line.endLatitude))
    let start = CLLocationCoordinate2D(latitude: startLat, longitude: line.startLongitude)
    let end = CLLocationCoordinate2D(latitude: endLat, longitude: line.endLongitude)
    let span = line.endLongitude - line.startLongitude
    guard abs(span) >= GridProjection.fullSpanDegrees - GridProjection.fullSpanEpsilon else { return [start, end] }

    var coords = [start]
    var longitude = line.startLongitude
    let step = span > 0 ? GridProjection.subdivisionStepDegrees : -GridProjection.subdivisionStepDegrees
    while abs(line.endLongitude - longitude) > GridProjection.subdivisionStepDegrees {
      longitude += step
      coords.append(CLLocationCoordinate2D(latitude: startLat, longitude: longitude))
    }
    coords.append(end)
    return coords
  }
}
