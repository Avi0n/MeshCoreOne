import MapLibre
import MC1Services
import UIKit

// MARK: - Layer and source identifiers

enum MapLayerID {
  static let clusterCircles = "cluster-circles"
  static let clusterLabels = "cluster-labels"
  static let unclusteredIcons = "unclustered-icons"
  static let nameLabels = "name-labels"
  static let badgeText = "badge-text"
  static let fixedIcons = "fixed-icons"
  static let fixedNameLabels = "fixed-name-labels"
  static let fixedBadgeText = "fixed-badge-text"
  static let lineLOS = "line-los"
  static let lineLOSCasing = "line-los-casing"
  static let lineTraceUntraced = "line-trace-untraced"
  static let lineTraceWeak = "line-trace-weak"
  static let lineTraceMedium = "line-trace-medium"
  static let lineTraceGood = "line-trace-good"
  static let lineTraceUntracedCasing = "line-trace-untraced-casing"
  static let lineTraceWeakCasing = "line-trace-weak-casing"
  static let lineTraceMediumCasing = "line-trace-medium-casing"
  static let lineTraceGoodCasing = "line-trace-good-casing"
  static let lineMessagePath = "line-message-path"
  static let lineMessagePathCasing = "line-message-path-casing"
  static let lineLocationTrail = "line-location-trail"
  static let lineLocationTrailCasing = "line-location-trail-casing"
  static let lineLiveTrailSolid = "line-live-trail-solid"
  static let lineLiveTrailDashed = "line-live-trail-dashed"
  static let satelliteLayer = "satellite-layer"
  static let topoLayer = "topo-layer"
  static let gridCasing = "grid-casing"
  static let gridStroke = "grid-stroke"
  static let gridLabels = "grid-labels"
  /// Bottom layer of the app overlay stack; basemap overlays insert below this anchor.
  static let overlayBaseAnchor = lineLOSCasing

  static let allLineLayers: Set<String> = [
    lineLOS,
    lineTraceUntraced,
    lineTraceWeak,
    lineTraceMedium,
    lineTraceGood,
    lineMessagePath,
    lineLocationTrail,
    lineLiveTrailSolid,
    lineLiveTrailDashed,
  ]
}

enum MapSourceID {
  static let points = "points"
  static let fixedPoints = "fixed-points"
  static let lines = "lines"
  static let grid = "grid"
  static let satelliteTiles = "satellite-tiles"
  static let topoTiles = "topo-tiles"
}

enum MapPointClustering {
  static func partition(
    _ points: [MapPoint],
    clusteringEnabled: Bool
  ) -> (clusterable: [MapPoint], fixed: [MapPoint]) {
    var clusterable: [MapPoint] = []
    var fixed: [MapPoint] = []
    for point in points {
      if point.isClusterable, clusteringEnabled {
        clusterable.append(point)
      } else {
        fixed.append(point)
      }
    }
    return (clusterable, fixed)
  }
}

extension MC1MapView.Coordinator {
  /// Font stack available on the OpenFreeMap glyph server.
  /// MapLibre's default ("Open Sans Regular") returns 404, causing silent symbol dropout.
  /// Safety: immutable after initialization, only read from @MainActor coordinator methods.
  nonisolated(unsafe) static let mapFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])

  // MARK: - Update point source data

  /// Point sources and layers use deferred creation: they are created here
  /// on first data arrival, not during style load. This avoids a MapLibre
  /// bug where sources initialized without features ignore later `.shape`
  /// updates.
  func updatePointSource(mapView: MLNMapView) {
    guard let style = mapView.style else { return }

    let partitioned = MapPointClustering.partition(
      currentPoints,
      clusteringEnabled: currentClusteringEnabled
    )
    let clusterablePoints = partitioned.clusterable
    let fixedPoints = partitioned.fixed

    // Clustered (contact) source — rebuild only when the clusterable subset changed,
    // so toggling a fixed pin (the chat-dropped pin) does not re-cluster all contacts.
    if clusterablePoints != lastAppliedClusterablePoints {
      registerSprites(for: clusterablePoints, style: style)
      if let source = clusterSource {
        source.shape = MLNShapeCollectionFeature(
          shapes: clusterablePoints.map { pointFeature(for: $0) }
        )
      } else if !clusterablePoints.isEmpty {
        let features = clusterablePoints.map { pointFeature(for: $0) }
        let source = MLNShapeSource(
          identifier: MapSourceID.points,
          features: features,
          options: [
            .clustered: true,
            .clusterRadius: 44,
            .maximumZoomLevelForClustering: 14,
          ]
        )
        style.addSource(source)
        clusterSource = source
        addClusteredPointLayers(source: source, style: style)
      }
      lastAppliedClusterablePoints = clusterablePoints
    }

    // Fixed source — rebuild only when the fixed subset changed.
    if fixedPoints != lastAppliedFixedPoints {
      registerSprites(for: fixedPoints, style: style)
      if let source = fixedSource {
        source.shape = MLNShapeCollectionFeature(
          shapes: fixedPoints.map { pointFeature(for: $0) }
        )
      } else if !fixedPoints.isEmpty {
        let features = fixedPoints.map { pointFeature(for: $0) }
        let source = MLNShapeSource(identifier: MapSourceID.fixedPoints, features: features, options: nil)
        style.addSource(source)
        fixedSource = source
        addFixedPointLayers(source: source, style: style)
      }
      lastAppliedFixedPoints = fixedPoints
    }
  }

  func updateLabelVisibility(mapView: MLNMapView, showLabels: Bool) {
    for layerId in [MapLayerID.nameLabels, MapLayerID.fixedNameLabels] {
      guard let layer = mapView.style?.layer(withIdentifier: layerId) as? MLNSymbolStyleLayer else { continue }
      layer.isVisible = showLabels
    }
  }

  // MARK: - Clustered point layers

  private func addClusteredPointLayers(source: MLNShapeSource, style: MLNStyle) {
    // Cluster circles
    let circleLayer = MLNCircleStyleLayer(identifier: MapLayerID.clusterCircles, source: source)
    circleLayer.predicate = NSPredicate(format: "cluster == YES")
    let radiusStops: [NSNumber: NSNumber] = [0: 18, 50: 24, 100: 30, 200: 38]
    circleLayer.circleRadius = NSExpression(
      forMLNStepping: NSExpression(forKeyPath: "point_count"),
      from: NSExpression(forConstantValue: 18),
      stops: NSExpression(forConstantValue: radiusStops)
    )
    circleLayer.circleColor = NSExpression(forConstantValue: UIColor.systemBlue)
    circleLayer.circleOpacity = NSExpression(forConstantValue: 0.85)
    circleLayer.circleStrokeColor = NSExpression(forConstantValue: UIColor.white.withAlphaComponent(0.8))
    circleLayer.circleStrokeWidth = NSExpression(forConstantValue: 2)
    style.addLayer(circleLayer)

    // Cluster count labels
    let clusterLabelLayer = MLNSymbolStyleLayer(identifier: MapLayerID.clusterLabels, source: source)
    clusterLabelLayer.predicate = NSPredicate(format: "cluster == YES")
    clusterLabelLayer.text = NSExpression(format: "CAST(point_count, 'NSString')")
    clusterLabelLayer.textColor = NSExpression(forConstantValue: UIColor.white)
    clusterLabelLayer.textFontSize = NSExpression(forConstantValue: 13)
    clusterLabelLayer.textFontNames = Self.mapFontNames
    clusterLabelLayer.textAllowsOverlap = NSExpression(forConstantValue: true)
    clusterLabelLayer.textIgnoresPlacement = NSExpression(forConstantValue: true)
    style.addLayer(clusterLabelLayer)

    // Unclustered pin icons
    let iconLayer = MLNSymbolStyleLayer(identifier: MapLayerID.unclusteredIcons, source: source)
    iconLayer.predicate = NSPredicate(format: "cluster != YES")
    iconLayer.iconImageName = NSExpression(forKeyPath: "spriteName")
    iconLayer.iconAnchor = NSExpression(forConstantValue: "bottom")
    iconLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
    iconLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
    iconLayer.text = nil
    style.addLayer(iconLayer)

    // Name labels (above pins) with pill background
    let nameLabelLayer = MLNSymbolStyleLayer(identifier: MapLayerID.nameLabels, source: source)
    nameLabelLayer.predicate = NSPredicate(format: "cluster != YES AND labelSpriteName != nil")
    configureNameLabelLayer(nameLabelLayer)
    style.addLayer(nameLabelLayer)

    // Stats badge text (trace path midpoints) with pill background
    let badgeLayer = MLNSymbolStyleLayer(identifier: MapLayerID.badgeText, source: source)
    badgeLayer.predicate = NSPredicate(format: "cluster != YES AND badgeText != nil")
    configureBadgeLayer(badgeLayer)
    style.addLayer(badgeLayer)
  }

  // MARK: - Fixed point layers

  private func addFixedPointLayers(source: MLNShapeSource, style: MLNStyle) {
    let fixedIconLayer = MLNSymbolStyleLayer(identifier: MapLayerID.fixedIcons, source: source)
    fixedIconLayer.iconImageName = NSExpression(forKeyPath: "spriteName")
    fixedIconLayer.iconAnchor = NSExpression(forKeyPath: "anchorType")
    fixedIconLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
    fixedIconLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
    fixedIconLayer.text = nil
    style.addLayer(fixedIconLayer)

    let fixedNameLayer = MLNSymbolStyleLayer(identifier: MapLayerID.fixedNameLabels, source: source)
    fixedNameLayer.predicate = NSPredicate(format: "labelSpriteName != nil")
    configureNameLabelLayer(fixedNameLayer)
    style.addLayer(fixedNameLayer)

    let fixedBadgeLayer = MLNSymbolStyleLayer(identifier: MapLayerID.fixedBadgeText, source: source)
    fixedBadgeLayer.predicate = NSPredicate(format: "badgeText != nil")
    configureBadgeLayer(fixedBadgeLayer)
    style.addLayer(fixedBadgeLayer)
  }

  // MARK: - Line layers

  func setupLineLayers(style: MLNStyle) {
    guard style.source(withIdentifier: MapSourceID.lines) == nil else { return }
    let source = MLNShapeSource(identifier: MapSourceID.lines, features: [], options: nil)
    style.addSource(source)

    let losCasing = MLNLineStyleLayer(identifier: MapLayerID.lineLOSCasing, source: source)
    losCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.los.rawValue)
    losCasing.lineColor = NSExpression(forConstantValue: UIColor.white)
    losCasing.lineOpacity = NSExpression(forConstantValue: 0.8)
    losCasing.lineWidth = NSExpression(forConstantValue: 6)
    losCasing.lineDashPattern = NSExpression(forConstantValue: [0.7, 1.3])
    losCasing.lineJoin = NSExpression(forConstantValue: "round")
    losCasing.lineCap = NSExpression(forConstantValue: "round")
    style.addLayer(losCasing)

    let losLayer = MLNLineStyleLayer(identifier: MapLayerID.lineLOS, source: source)
    losLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.los.rawValue)
    losLayer.lineColor = NSExpression(forConstantValue: UIColor.systemBlue)
    losLayer.lineWidth = NSExpression(forConstantValue: 3)
    losLayer.lineDashPattern = NSExpression(forConstantValue: [1.4, 2.6])
    losLayer.lineJoin = NSExpression(forConstantValue: "round")
    losLayer.lineCap = NSExpression(forConstantValue: "round")
    losLayer.lineOpacity = NSExpression(forKeyPath: "segmentOpacity")
    style.addLayer(losLayer)

    let white = NSExpression(forConstantValue: UIColor.white)
    let casingOpacity = NSExpression(forConstantValue: 0.8)
    let roundJoin = NSExpression(forConstantValue: "round")
    let roundCap = NSExpression(forConstantValue: "round")

    let untracedCasing = MLNLineStyleLayer(identifier: MapLayerID.lineTraceUntracedCasing, source: source)
    untracedCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceUntraced.rawValue)
    untracedCasing.lineColor = white
    untracedCasing.lineOpacity = casingOpacity
    untracedCasing.lineWidth = NSExpression(forConstantValue: 5)
    untracedCasing.lineDashPattern = NSExpression(forConstantValue: [0.7, 1.3])
    untracedCasing.lineJoin = roundJoin
    untracedCasing.lineCap = roundCap
    style.addLayer(untracedCasing)

    let untracedLayer = MLNLineStyleLayer(identifier: MapLayerID.lineTraceUntraced, source: source)
    untracedLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceUntraced.rawValue)
    untracedLayer.lineColor = NSExpression(forConstantValue: UIColor.systemGray)
    untracedLayer.lineWidth = NSExpression(forConstantValue: 2)
    untracedLayer.lineDashPattern = NSExpression(forConstantValue: [1.75, 3.25])
    untracedLayer.lineJoin = roundJoin
    untracedLayer.lineCap = roundCap
    style.addLayer(untracedLayer)

    let weakCasing = MLNLineStyleLayer(identifier: MapLayerID.lineTraceWeakCasing, source: source)
    weakCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceWeak.rawValue)
    weakCasing.lineColor = white
    weakCasing.lineOpacity = casingOpacity
    weakCasing.lineWidth = NSExpression(forConstantValue: 6)
    weakCasing.lineDashPattern = NSExpression(forConstantValue: [0.7, 1.3])
    weakCasing.lineJoin = roundJoin
    weakCasing.lineCap = roundCap
    style.addLayer(weakCasing)

    let weakLayer = MLNLineStyleLayer(identifier: MapLayerID.lineTraceWeak, source: source)
    weakLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceWeak.rawValue)
    weakLayer.lineColor = NSExpression(forConstantValue: SNRQuality.poor.uiColor)
    weakLayer.lineWidth = NSExpression(forConstantValue: 3)
    weakLayer.lineDashPattern = NSExpression(forConstantValue: [1.4, 2.6])
    weakLayer.lineJoin = roundJoin
    weakLayer.lineCap = roundCap
    style.addLayer(weakLayer)

    let mediumCasing = MLNLineStyleLayer(identifier: MapLayerID.lineTraceMediumCasing, source: source)
    mediumCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceMedium.rawValue)
    mediumCasing.lineColor = white
    mediumCasing.lineOpacity = casingOpacity
    mediumCasing.lineWidth = NSExpression(forConstantValue: 6)
    mediumCasing.lineDashPattern = NSExpression(forConstantValue: [0.7, 1.3])
    mediumCasing.lineJoin = roundJoin
    mediumCasing.lineCap = roundCap
    style.addLayer(mediumCasing)

    let mediumLayer = MLNLineStyleLayer(identifier: MapLayerID.lineTraceMedium, source: source)
    mediumLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceMedium.rawValue)
    mediumLayer.lineColor = NSExpression(forConstantValue: SNRQuality.fair.uiColor)
    mediumLayer.lineWidth = NSExpression(forConstantValue: 3)
    mediumLayer.lineDashPattern = NSExpression(forConstantValue: [1.4, 2.6])
    mediumLayer.lineJoin = roundJoin
    mediumLayer.lineCap = roundCap
    style.addLayer(mediumLayer)

    // Good: width 4, solid → casing width 7
    let goodCasing = MLNLineStyleLayer(identifier: MapLayerID.lineTraceGoodCasing, source: source)
    goodCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceGood.rawValue)
    goodCasing.lineColor = white
    goodCasing.lineOpacity = casingOpacity
    goodCasing.lineWidth = NSExpression(forConstantValue: 7)
    goodCasing.lineJoin = roundJoin
    goodCasing.lineCap = roundCap
    style.addLayer(goodCasing)

    let goodLayer = MLNLineStyleLayer(identifier: MapLayerID.lineTraceGood, source: source)
    goodLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.traceGood.rawValue)
    goodLayer.lineColor = NSExpression(forConstantValue: SNRQuality.good.uiColor)
    goodLayer.lineWidth = NSExpression(forConstantValue: 4)
    style.addLayer(goodLayer)

    // Message path: solid blue with a white casing (no dashes) — a direct
    // node-to-node route, visually distinct from the dashed LOS line.
    let messagePathCasing = MLNLineStyleLayer(identifier: MapLayerID.lineMessagePathCasing, source: source)
    messagePathCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.messagePath.rawValue)
    messagePathCasing.lineColor = white
    messagePathCasing.lineOpacity = casingOpacity
    messagePathCasing.lineWidth = NSExpression(forConstantValue: 6)
    messagePathCasing.lineJoin = roundJoin
    messagePathCasing.lineCap = roundCap
    style.addLayer(messagePathCasing)

    let messagePathLayer = MLNLineStyleLayer(identifier: MapLayerID.lineMessagePath, source: source)
    messagePathLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.messagePath.rawValue)
    messagePathLayer.lineColor = NSExpression(forConstantValue: UIColor.systemBlue)
    messagePathLayer.lineWidth = NSExpression(forConstantValue: 3)
    messagePathLayer.lineJoin = roundJoin
    messagePathLayer.lineCap = roundCap
    style.addLayer(messagePathLayer)

    // Location trail: a faint dashed connector threading location reports in time
    // order, neutral and de-emphasized, since it is not a proven route. A long
    // silence is left unbridged by the builder, so no segment spans a real gap.
    let locationTrailCasing = MLNLineStyleLayer(identifier: MapLayerID.lineLocationTrailCasing, source: source)
    locationTrailCasing.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.locationTrail.rawValue)
    locationTrailCasing.lineColor = white
    locationTrailCasing.lineOpacity = casingOpacity
    locationTrailCasing.lineWidth = NSExpression(forConstantValue: 5)
    locationTrailCasing.lineDashPattern = NSExpression(forConstantValue: [0.8, 1.4])
    locationTrailCasing.lineJoin = roundJoin
    locationTrailCasing.lineCap = roundCap
    style.addLayer(locationTrailCasing)

    let locationTrailLayer = MLNLineStyleLayer(identifier: MapLayerID.lineLocationTrail, source: source)
    locationTrailLayer.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.locationTrail.rawValue)
    locationTrailLayer.lineColor = NSExpression(forConstantValue: UIColor.systemGray)
    locationTrailLayer.lineWidth = NSExpression(forConstantValue: 2.5)
    locationTrailLayer.lineDashPattern = NSExpression(forConstantValue: [1.6, 2.8])
    locationTrailLayer.lineJoin = roundJoin
    locationTrailLayer.lineCap = roundCap
    style.addLayer(locationTrailLayer)

    let liveTrailColor = NSExpression(mglJSONObject: ["to-color", ["get", "lineColor"], Self.defaultLineColorHex])
    let liveTrailOpacity = NSExpression(forKeyPath: "segmentOpacity")
    let liveTrailWidth = NSExpression(forConstantValue: 2)

    let liveTrailSolid = MLNLineStyleLayer(identifier: MapLayerID.lineLiveTrailSolid, source: source)
    liveTrailSolid.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.liveTrailSolid.rawValue)
    liveTrailSolid.lineColor = liveTrailColor
    liveTrailSolid.lineOpacity = liveTrailOpacity
    liveTrailSolid.lineWidth = liveTrailWidth
    liveTrailSolid.lineJoin = roundJoin
    liveTrailSolid.lineCap = roundCap
    style.addLayer(liveTrailSolid)

    let liveTrailDashed = MLNLineStyleLayer(identifier: MapLayerID.lineLiveTrailDashed, source: source)
    liveTrailDashed.predicate = NSPredicate(format: "lineStyle == %@", MapLine.LineStyle.liveTrailDashed.rawValue)
    liveTrailDashed.lineColor = liveTrailColor
    liveTrailDashed.lineOpacity = liveTrailOpacity
    liveTrailDashed.lineWidth = liveTrailWidth
    liveTrailDashed.lineDashPattern = NSExpression(forConstantValue: [1.5, 2.5])
    liveTrailDashed.lineJoin = roundJoin
    liveTrailDashed.lineCap = roundCap
    style.addLayer(liveTrailDashed)
  }

  private static let defaultLineColorHex = "#8E8E93"

  private static func mapLibreRGBString(for color: UIColor) -> String {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
      return defaultLineColorHex
    }
    let r = min(255, max(0, Int((red * 255).rounded())))
    let g = min(255, max(0, Int((green * 255).rounded())))
    let b = min(255, max(0, Int((blue * 255).rounded())))
    return "rgb(\(r), \(g), \(b))"
  }

  func updateLineSource(mapView: MLNMapView) {
    guard let source = mapView.style?.source(withIdentifier: MapSourceID.lines) as? MLNShapeSource else { return }

    let features = currentLines.map { line -> MLNPolylineFeature in
      var coords = line.coordinates
      let feature = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
      var attributes: [String: Any] = [
        "lineId": line.id,
        "lineStyle": line.style.rawValue,
        "segmentOpacity": line.opacity,
      ]
      if let color = line.color {
        attributes["lineColor"] = Self.mapLibreRGBString(for: color)
      }
      feature.attributes = attributes
      return feature
    }
    source.shape = MLNShapeCollectionFeature(shapes: features)
  }

  // MARK: - Raster tile sources

  func setupRasterSources(style: MLNStyle, mapView: MLNMapView) {
    guard style.source(withIdentifier: MapSourceID.satelliteTiles) == nil else {
      updateRasterLayerVisibility(mapView: mapView)
      return
    }
    let satSource = MLNRasterTileSource(
      identifier: MapSourceID.satelliteTiles,
      tileURLTemplates: [MapTileURLs.esriWorldImagery],
      options: [
        .tileSize: 256,
        .maximumZoomLevel: 19,
        .attributionHTMLString: "<a href=\"https://www.esri.com\">Esri</a>",
      ]
    )
    style.addSource(satSource)
    let satLayer = MLNRasterStyleLayer(identifier: MapLayerID.satelliteLayer, source: satSource)
    satLayer.isVisible = false
    style.addLayer(satLayer)

    let topoSource = MLNRasterTileSource(
      identifier: MapSourceID.topoTiles,
      tileURLTemplates: [MapTileURLs.openTopoMapA, MapTileURLs.openTopoMapB, MapTileURLs.openTopoMapC],
      options: [
        .tileSize: 256,
        .maximumZoomLevel: 17,
        .attributionHTMLString: "<a href=\"https://opentopomap.org\">OpenTopoMap</a>",
      ]
    )
    style.addSource(topoSource)
    let topoLayer = MLNRasterStyleLayer(identifier: MapLayerID.topoLayer, source: topoSource)
    topoLayer.isVisible = false
    style.addLayer(topoLayer)

    updateRasterLayerVisibility(mapView: mapView)
  }

  func updateRasterLayerVisibility(mapView: MLNMapView) {
    guard let style = mapView.style else { return }
    style.layer(withIdentifier: MapLayerID.satelliteLayer)?.isVisible = currentMapStyle == .satellite
    style.layer(withIdentifier: MapLayerID.topoLayer)?.isVisible = currentMapStyle == .topo
  }

  // MARK: - Shared layer configuration

  func configureNameLabelLayer(_ layer: MLNSymbolStyleLayer) {
    layer.iconImageName = NSExpression(forKeyPath: "labelSpriteName")
    layer.iconAnchor = NSExpression(forConstantValue: "bottom")
    layer.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -46)))
    layer.symbolSortKey = NSExpression(forKeyPath: "hopIndex")
    layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
    layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
    layer.isVisible = currentShowLabels
  }

  private func configureBadgeLayer(_ layer: MLNSymbolStyleLayer) {
    layer.text = NSExpression(forKeyPath: "badgeText")
    layer.textFontSize = NSExpression(forConstantValue: 11)
    layer.textFontNames = Self.mapFontNames
    layer.textColor = NSExpression(forConstantValue: UIColor.black)
    layer.textAllowsOverlap = NSExpression(forConstantValue: true)
    layer.textIgnoresPlacement = NSExpression(forConstantValue: true)
    layer.iconImageName = NSExpression(forConstantValue: "pill-bg")
    layer.iconTextFit = NSExpression(forConstantValue: NSValue(mlnIconTextFit: .both))
    layer.iconTextFitPadding = NSExpression(forConstantValue: NSValue(uiEdgeInsets: UIEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)))
  }

  // MARK: - Private helpers

  /// Register pin and name-label sprites before replacing the source so the
  /// first layout already has images and `didFailToLoadImage` does not fire.
  private func registerSprites(for points: [MapPoint], style: MLNStyle) {
    for point in points {
      _ = PinSpriteRenderer.renderOnDemand(name: spriteName(for: point), into: style)
      if let label = point.label {
        _ = PinSpriteRenderer.renderOnDemand(
          name: PinSpriteRenderer.labelSpritePrefix + label,
          into: style
        )
      }
    }
  }

  private func pointFeature(for point: MapPoint) -> MLNPointFeature {
    let feature = MLNPointFeature()
    feature.coordinate = point.coordinate
    feature.identifier = point.id.uuidString
    var attributes: [String: Any] = [
      "pointId": point.id.uuidString,
      "spriteName": spriteName(for: point),
      "anchorType": iconAnchor(for: point),
    ]
    if let label = point.label {
      attributes["labelSpriteName"] = "\(PinSpriteRenderer.labelSpritePrefix)\(label)"
    }
    if let hopIndex = point.hopIndex { attributes["hopIndex"] = hopIndex }
    if let badgeText = point.badgeText { attributes["badgeText"] = badgeText }
    feature.attributes = attributes
    return feature
  }

  private func iconAnchor(for point: MapPoint) -> String {
    point.pinStyle.isCenterAnchored ? "center" : "bottom"
  }

  private func spriteName(for point: MapPoint) -> String {
    switch point.pinStyle {
    case .contactChat: "pin-chat"
    case .contactRepeater: "pin-repeater"
    case .contactRoom: "pin-room"
    case .contactSensor: "pin-sensor"
    case .repeater: "pin-repeater"
    case .repeaterRingBlue: "pin-repeater-ring-blue"
    case .repeaterRingGreen: "pin-repeater-ring-green"
    case .repeaterRingWhite:
      if let hop = point.hopIndex {
        "pin-repeater-ring-white-hop-\(min(hop, PinSpriteRenderer.maxHopBadge))"
      } else {
        "pin-repeater-ring-white"
      }
    case .repeaterHop:
      if let hop = point.hopIndex {
        "pin-repeater-hop-\(min(hop, PinSpriteRenderer.maxHopBadge))"
      } else {
        "pin-repeater"
      }
    case .pointA: "pin-point-a"
    case .pointB: "pin-point-b"
    case .crosshair: "pin-crosshair"
    case .obstruction: "pin-obstruction"
    case .droppedPin: "pin-dropped"
    case .locationFix: PinSpriteRenderer.locationDotSpriteName(bucket: point.hopIndex ?? 0)
    case .locationFixLatest: "pin-location-latest"
    case .repeaterDot: PinSpriteRenderer.repeaterDotSpriteName
    case .repeaterDotSelected: PinSpriteRenderer.selectedRepeaterDotSpriteName
    case .radioDot: PinSpriteRenderer.radioDotSpriteName
    case .badge: "pin-badge"
    }
  }
}
