import CoreLocation
import MapLibre
import UIKit

/// Static user-location puck and accuracy ring that avoids MapLibre's default
/// repeating halo/dot CAAnimations so idle maps do not drive WindowServer compositing.
final class StaticUserLocationAnnotationView: MLNUserLocationAnnotationView {
  private enum Layout {
    static let dotDiameter: CGFloat = 22
    static let innerDotDiameter: CGFloat = 16.5
    static let shadowOpacity: Float = 0.25
    static let shadowRadius: CGFloat = 3
    static let shadowOffset = CGSize(width: 0, height: 1)
    static let accuracyRingOpacity: Float = 0.12
    static let approximateRingOpacity: Float = 0.25
    static let approximateBorderWidth: CGFloat = 2
    static let approximateZoomedOutBorderWidth: CGFloat = 1
    static let approximateZoomThreshold: Double = 7
    static let maxAccuracyRingDiameter: CGFloat = 4096
    static let pitchPerspectiveM34: CGFloat = -1.0 / 500.0
  }

  private let accuracyRingLayer = CALayer()
  private let dotBorderLayer = CALayer()
  private let dotLayer = CALayer()

  private var isApproximateMode = false
  private var lastHorizontalAccuracy: CLLocationAccuracy = -1
  private var lastZoom: Double = -1
  private var lastPitch: CGFloat = -1
  private var hasAppliedInitialStyle = false

  override init(frame: CGRect) {
    super.init(frame: CGRect(
      origin: frame.origin,
      size: CGSize(width: Layout.dotDiameter, height: Layout.dotDiameter)
    ))
    setUpLayers()
  }

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    frame = CGRect(x: 0, y: 0, width: Layout.dotDiameter, height: Layout.dotDiameter)
    setUpLayers()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Disable native user-location selection; returning a model sublayer while detached lets
  /// MapLibre hit-test `(0, 0)` and select an invalid `MLNUserLocation` coordinate.
  override var hitTestLayer: CALayer? {
    nil
  }

  override func tintColorDidChange() {
    super.tintColorDidChange()
    applyColors()
  }

  override func update() {
    if bounds.size == .zero {
      let oldCenter = center
      frame = CGRect(x: 0, y: 0, width: Layout.dotDiameter, height: Layout.dotDiameter)
      center = oldCenter
      layoutDotLayers()
    }

    if !hasAppliedInitialStyle {
      hasAppliedInitialStyle = true
      applyColors()
    }

    guard let mapView,
          let userLocation,
          CLLocationCoordinate2DIsValid(userLocation.coordinate) else {
      return
    }

    let approximate = mapView.locationManager.accuracyAuthorization?() == .reducedAccuracy
    let horizontalAccuracy = userLocation.location?.horizontalAccuracy ?? -1
    let zoom = mapView.zoomLevel
    let pitch = mapView.camera.pitch

    let modeChanged = approximate != isApproximateMode
    let geometryChanged = modeChanged || horizontalAccuracy != lastHorizontalAccuracy || zoom != lastZoom
    let pitchChanged = modeChanged || pitch != lastPitch

    guard geometryChanged || pitchChanged else { return }

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    if modeChanged {
      isApproximateMode = approximate
      dotBorderLayer.isHidden = approximate
      dotLayer.isHidden = approximate
      applyColors()
    }

    if geometryChanged {
      updateAccuracyRing(
        in: mapView,
        coordinate: userLocation.coordinate,
        horizontalAccuracy: horizontalAccuracy,
        zoom: zoom,
        approximate: approximate
      )
      lastHorizontalAccuracy = horizontalAccuracy
      lastZoom = zoom
    }

    if pitchChanged {
      updatePitch(pitch)
      lastPitch = pitch
    }

    CATransaction.commit()
  }

  private func setUpLayers() {
    accuracyRingLayer.allowsGroupOpacity = false
    accuracyRingLayer.isHidden = true
    layer.addSublayer(accuracyRingLayer)

    dotBorderLayer.backgroundColor = UIColor.white.cgColor
    dotBorderLayer.shadowColor = UIColor.black.cgColor
    dotBorderLayer.shadowOpacity = Layout.shadowOpacity
    dotBorderLayer.shadowRadius = Layout.shadowRadius
    dotBorderLayer.shadowOffset = Layout.shadowOffset
    layer.addSublayer(dotBorderLayer)

    dotLayer.allowsGroupOpacity = false
    layer.addSublayer(dotLayer)

    layoutDotLayers()
    applyColors()
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
      self.applyColors()
    }
  }

  private func layoutDotLayers() {
    let mid = CGPoint(x: bounds.midX, y: bounds.midY)

    accuracyRingLayer.position = mid

    dotBorderLayer.bounds = CGRect(x: 0, y: 0, width: Layout.dotDiameter, height: Layout.dotDiameter)
    dotBorderLayer.position = mid
    dotBorderLayer.cornerRadius = Layout.dotDiameter / 2
    dotBorderLayer.shadowPath = UIBezierPath(ovalIn: dotBorderLayer.bounds).cgPath

    dotLayer.bounds = CGRect(x: 0, y: 0, width: Layout.innerDotDiameter, height: Layout.innerDotDiameter)
    dotLayer.position = mid
    dotLayer.cornerRadius = Layout.innerDotDiameter / 2
  }

  private func applyColors() {
    let baseColor: UIColor = mapView?.tintColor ?? tintColor
    let accent = baseColor.resolvedColor(with: traitCollection).cgColor
    dotLayer.backgroundColor = accent
    accuracyRingLayer.backgroundColor = accent
    if isApproximateMode {
      accuracyRingLayer.opacity = Layout.approximateRingOpacity
      accuracyRingLayer.borderColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
    } else {
      accuracyRingLayer.opacity = Layout.accuracyRingOpacity
      accuracyRingLayer.borderColor = nil
      accuracyRingLayer.borderWidth = 0
    }
  }

  private func updateAccuracyRing(
    in mapView: MLNMapView,
    coordinate: CLLocationCoordinate2D,
    horizontalAccuracy: CLLocationAccuracy,
    zoom: Double,
    approximate: Bool
  ) {
    guard horizontalAccuracy > 0 else {
      accuracyRingLayer.isHidden = true
      return
    }

    let currentMetersPerPoint = mapView.metersPerPoint(atLatitude: coordinate.latitude)
    let effectiveZoom = approximate ? max(zoom, Layout.approximateZoomThreshold) : zoom
    let metersPerPoint = currentMetersPerPoint * pow(2.0, zoom - effectiveZoom)
    guard metersPerPoint > 0, metersPerPoint.isFinite else {
      accuracyRingLayer.isHidden = true
      return
    }

    let rawDiameter = (horizontalAccuracy / metersPerPoint) * 2
    guard rawDiameter.isFinite else {
      accuracyRingLayer.isHidden = true
      return
    }

    let diameter = min(round(rawDiameter), Layout.maxAccuracyRingDiameter)
    if approximate {
      accuracyRingLayer.isHidden = false
      accuracyRingLayer.borderWidth = zoom < Layout.approximateZoomThreshold
        ? Layout.approximateZoomedOutBorderWidth
        : Layout.approximateBorderWidth
    } else if diameter > Layout.dotDiameter {
      accuracyRingLayer.isHidden = false
      accuracyRingLayer.borderWidth = 0
    } else {
      accuracyRingLayer.isHidden = true
      return
    }

    accuracyRingLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
    accuracyRingLayer.cornerRadius = diameter / 2
  }

  private func updatePitch(_ pitch: CGFloat) {
    var transform = CATransform3DIdentity
    transform.m34 = Layout.pitchPerspectiveM34
    transform = CATransform3DRotate(transform, pitch * .pi / 180, 1, 0, 0)
    accuracyRingLayer.transform = transform
  }
}
