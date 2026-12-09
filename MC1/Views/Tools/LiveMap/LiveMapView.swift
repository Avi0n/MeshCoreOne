import CoreLocation
import SwiftUI

/// Live Map workspace: one view model, a full-bleed map, and the panel as a bottom
/// sheet, hidden in compact-height landscape, or docked beside the map before iOS 27.
struct LiveMapView: View {
  @Environment(\.appState) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.appTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @State private var viewModel = LiveMapViewModel()
  @State private var projector = LiveMapProjector()
  @State private var soundEngine = LiveMapSoundEngine()
  @State private var layoutMode: MapPanelLayoutPolicy.Mode = .mapWithSheet
  @State private var workspaceGeometry = WorkspaceGeometry.zero
  @State private var isSheetPresented = false
  @State private var isNavigatingBack = false
  @State private var collapsedSummary = LiveMapCollapsedSummary(extendsIntoBottomInset: Self.sheetFloats)
  /// The sheet's height at medium, measured when collapsed is not offered.
  @State private var mediumSheetHeight: CGFloat = 0
  @State private var sheetGeometry: SheetGeometry?
  /// How far the sheet reaches above the workspace bottom safe area at its smallest detent, once settled.
  @State private var sheetCoverage: CGFloat?

  /// Sheet geometry this long unchanged counts as settled, past its present animation or a drag.
  private static let sheetSettleDelay: Duration = .milliseconds(300)
  /// Space a fit leaves between its content and the sheet's top edge.
  private static let cameraSheetClearance: CGFloat = 20
  nonisolated static let legalOrnamentClearanceWidth: CGFloat = 112
  private static let legalOrnamentSheetGap: CGFloat = 12

  private var isWorkspaceActive: Bool {
    appState.navigation.isToolWorkspaceActive(.liveMap)
  }

  private var isConnected: Bool {
    appState.services?.rxLogService != nil
  }

  private var radioLocation: CLLocationCoordinate2D? {
    appState.radioLocation
  }

  private var indexKey: LiveMapIndexKey {
    LiveMapIndexKey(radioID: appState.currentRadioID, contactsVersion: appState.contactsVersion)
  }

  private var labels: RxLogHopLabels {
    RxLogHopLabels(
      localPublicKeyPrefix: appState.connectedDevice?.publicKeyPrefix,
      nodeNames: viewModel.nodeIndex.uniqueNodeNames
    )
  }

  /// Nil when accessibility text sizes leave no room for even the compact summary.
  private var collapsedHeight: CGFloat? {
    collapsedSummary.detentHeight(inWindowHeight: workspaceGeometry.size.height)
  }

  /// From iOS 26 the sheet floats at its smaller detents, clear of the home indicator.
  private static var sheetFloats: Bool {
    if #available(iOS 26, *) { true } else { false }
  }

  private var offersCollapsedDetent: Bool {
    collapsedHeight != nil
  }

  /// The sheet's height at its smallest offered detent, which the map controls sit above.
  private var smallestSheetHeight: CGFloat {
    collapsedHeight ?? mediumSheetHeight
  }

  private var legalOrnamentsFitBesideSheet: Bool {
    Self.legalOrnamentsFitBesideSheet(
      layoutMode: layoutMode,
      isSheetPresented: isSheetPresented,
      sheetFrame: sheetGeometry?.globalFrame,
      workspaceFrame: workspaceGeometry.globalFrame
    )
  }

  nonisolated static func legalOrnamentsFitBesideSheet(
    layoutMode: MapPanelLayoutPolicy.Mode,
    isSheetPresented: Bool,
    sheetFrame: CGRect?,
    workspaceFrame: CGRect
  ) -> Bool {
    guard layoutMode == .mapWithSheet, isSheetPresented, let sheetFrame else { return false }
    return sheetFrame.minX - workspaceFrame.minX >= legalOrnamentClearanceWidth
  }

  private var isCompactHeight: Bool {
    verticalSizeClass == .compact
  }

  /// The sheet covers the bottom bar, and compact-height landscape needs the full vertical height.
  private var hidesTabBar: Bool {
    MapPanelLayoutPolicy.liveMap().hidesTabBar(in: workspaceGeometry.size, isCompactHeight: isCompactHeight)
  }

  private var isAtSmallestDetent: Bool {
    viewModel.sheetDetent == (offersCollapsedDetent ? .collapsed : .medium)
  }

  private var isSheetExpanded: Bool {
    viewModel.sheetDetent.isExpanded || !offersCollapsedDetent
  }

  private var availableDetents: Set<PresentationDetent> {
    var detents: Set<PresentationDetent> = [.medium, .large]
    if let collapsedHeight {
      detents.insert(.height(collapsedHeight))
    }
    return detents
  }

  init() {
    _viewModel = State(initialValue: LiveMapViewModel())
  }

  init(viewModel: LiveMapViewModel) {
    _viewModel = State(initialValue: viewModel)
  }

  var body: some View {
    workspace
      .navigationTitle(L10n.Tools.Tools.LiveMap.title)
      .navigationBarTitleDisplayMode(.inline)
      .navigationBarBackButtonHidden(layoutMode == .mapWithSheet && isSheetPresented)
      .modifier(SheetTabBarHider(hides: hidesTabBar))
      .liquidGlassToolbarBackground()
      .toolbar {
        LiveMapToolbar(
          showsBack: layoutMode == .mapWithSheet && isSheetPresented,
          onBack: navigateBack,
          soundEngine: soundEngine
        )
      }
      .onGeometryChange(for: WorkspaceGeometry.self) {
        WorkspaceGeometry(size: $0.size, globalFrame: $0.frame(in: .global))
      } action: { geometry in
        workspaceGeometry = geometry
        applyLayout(for: geometry.size)
      }
      .onChange(of: verticalSizeClass) {
        applyLayout(for: workspaceGeometry.size)
      }
      .onChange(of: sheetCoverage) { viewModel.reapplyCameraIfUntouched() }
      .task(id: appState.servicesVersion) {
        guard isWorkspaceActive else { return }
        configure()
        await viewModel.subscribe()
      }
      .task(id: indexKey) {
        // Configure first: this task can start before the subscribe task.
        configure()
        await viewModel.rebuildIndex(for: indexKey)
      }
      .task(id: isWorkspaceActive && scenePhase == .active) {
        guard isWorkspaceActive, scenePhase == .active else { return }
        await viewModel.runCrossingDriver()
      }
      .onChange(of: isWorkspaceActive) { _, isActive in
        handleWorkspaceActiveChange(isActive)
      }
      .onChange(of: scenePhase) { _, phase in
        soundEngine.setActive(phase == .active && isWorkspaceActive)
      }
      .onChange(of: viewModel.selectedPacketHash) { _, hash in
        if hash != nil {
          viewModel.frameSelection()
        }
      }
      .onChange(of: radioLocation == nil) {
        viewModel.frameRadioIfNeeded(at: radioLocation)
      }
      .onAppear {
        appState.locationService.requestPermissionIfNeeded()
        viewModel.frameRadioIfNeeded(at: radioLocation)
      }
      .onDisappear {
        viewModel.dismissOutlierNotice()
        dismissSheets()
      }
      .mapOutlierNoticeAutoDismiss(notice: viewModel.outlierNotice) {
        viewModel.dismissOutlierNotice()
      }
  }

  // MARK: - Layout

  private var workspace: some View {
    Group {
      switch layoutMode {
      case .paired:
        LiveMapPairedLayout(
          columnWidth: MapPanelLayoutPolicy.liveMap().columnWidth(in: workspaceGeometry.size),
          panelBackground: opaqueSurface
        ) {
          mapCanvas(obscuredBottom: 0)
        } panel: {
          panel(isExpanded: true)
        } topOverlay: {
          LiveMapTopOverlay(viewModel: viewModel)
        }
      case .mapWithSheet, .mapOnly:
        ZStack(alignment: .top) {
          mapCanvas(obscuredBottom: isSheetPresented ? sheetCoverage ?? 0 : 0)
          LiveMapTopOverlay(viewModel: viewModel)
        }
      }
    }
    .sheet(item: presentedWorkspaceSheet) { presented in
      switch presented {
      case .panel:
        sheet
      case let .repeater(selection):
        LiveMapRepeaterDetailSheet(selection: selection, viewModel: viewModel)
      }
    }
  }

  private var presentedWorkspaceSheet: Binding<WorkspaceSheet?> {
    Binding(
      get: {
        if layoutMode == .mapWithSheet, isSheetPresented {
          return .panel
        }
        if layoutMode != .mapWithSheet, isWorkspaceActive, !isNavigatingBack, let repeater = viewModel.selectedRepeater {
          return .repeater(repeater)
        }
        return nil
      },
      set: { newValue in
        guard newValue == nil else { return }
        if layoutMode == .mapWithSheet {
          isSheetPresented = false
        } else {
          viewModel.selectedRepeaterID = nil
        }
      }
    )
  }

  private var sheet: some View {
    LiveMapRepeaterPresenter(
      viewModel: viewModel,
      isActiveHost: layoutMode == .mapWithSheet && isSheetPresented
    ) {
      panel(isExpanded: isSheetExpanded)
    }
    .ignoresSafeArea(
      .container,
      edges: collapsedSummary.extendsIntoBottomInset && viewModel.sheetDetent == .collapsed ? .bottom : []
    )
    .presentationDetents(availableDetents, selection: detentSelection)
    .presentationDragIndicator(.visible)
    .presentationBackgroundInteraction(.enabled)
    .presentationBackground { sheetBackground }
    .interactiveDismissDisabled()
    .onGeometryChange(for: SheetGeometry.self) {
      SheetGeometry(globalFrame: $0.frame(in: .global), bottomInset: $0.safeAreaInsets.bottom)
    } action: { geometry in
      sheetGeometry = geometry
      if !offersCollapsedDetent, viewModel.sheetDetent != .large {
        mediumSheetHeight = geometry.globalFrame.height
      }
      noteCollapsedSheetInset()
    }
    .onChange(of: viewModel.sheetDetent) { noteCollapsedSheetInset() }
    .task(id: SheetSettleKey(sheetTop: sheetGeometry?.globalFrame.minY, safeMaxY: workspaceGeometry.globalFrame.maxY)) {
      await settleSheetCoverage()
    }
  }

  private func settleSheetCoverage() async {
    guard let sheetTop = sheetGeometry?.globalFrame.minY else { return }
    do {
      try await Task.sleep(for: Self.sheetSettleDelay)
    } catch {
      return
    }
    let safeMaxY = workspaceGeometry.globalFrame.maxY
    guard isAtSmallestDetent, safeMaxY > sheetTop else { return }
    sheetCoverage = safeMaxY - sheetTop
  }

  /// The inset counts only at the collapsed detent; dragging the sheet up grows it.
  private func noteCollapsedSheetInset() {
    guard viewModel.sheetDetent == .collapsed, let sheetGeometry else { return }
    collapsedSummary.noteSheetBottomInset(
      sheetGeometry.bottomInset,
      sheetWidth: sheetGeometry.globalFrame.width
    )
  }

  private func panel(isExpanded: Bool) -> some View {
    LiveMapPanelContent(
      viewModel: viewModel,
      labels: labels,
      isConnected: isConnected,
      isExpanded: isExpanded,
      showsPacketRow: isExpanded || collapsedSummary.showsPacketRow(inWindowHeight: workspaceGeometry.size.height),
      bottomPadding: isExpanded ? LiveMapCollapsedSummary.minimumBottomPadding : collapsedSummary.bottomPadding,
      onSeeAll: { withAnimation { viewModel.sheetDetent = .medium } },
      onTopHeight: { collapsedSummary.topHeight = $0 },
      onPacketRowHeight: { collapsedSummary.packetRowHeight = $0 }
    )
  }

  /// Pads fits and lifts legal ornaments above the smallest detent, keeping them stable as the sheet expands.
  private func mapCanvas(obscuredBottom: CGFloat) -> some View {
    LiveMapMapCanvas(
      viewModel: viewModel,
      projector: projector,
      radioLocation: radioLocation,
      fitPadding: UIEdgeInsets(top: 0, left: 0, bottom: obscuredBottom > 0 ? obscuredBottom + Self.cameraSheetClearance : 0, right: 0),
      legalOrnamentBottomMargin: obscuredBottom > 0 && !legalOrnamentsFitBesideSheet
        ? obscuredBottom + Self.legalOrnamentSheetGap
        : nil,
      toolboxAnchor: layoutMode == .mapWithSheet && isSheetPresented
        ? .bottomAvoiding(sheetFrame: sheetGeometry?.globalFrame, fallbackPadding: smallestSheetHeight)
        : .bottom(),
      onRecenter: centerOnRadio
    )
  }

  /// See-through only at the collapsed detent, and never under Reduce Transparency or Increase Contrast.
  /// From iOS 26 a clear background leaves the system's sheet glass showing; earlier versions frost it instead.
  @ViewBuilder
  private var sheetBackground: some View {
    let showsMap = !isSheetExpanded && !reduceTransparency && colorSchemeContrast != .increased
    if #available(iOS 26, *) {
      opaqueSurface.opacity(showsMap ? 0 : 1)
    } else if showsMap {
      Rectangle().fill(.regularMaterial)
    } else {
      opaqueSurface
    }
  }

  private var opaqueSurface: Color {
    theme.surfaces?.canvas ?? Color(.systemBackground)
  }

  private var detentSelection: Binding<PresentationDetent> {
    Binding(
      get: { viewModel.sheetDetent.presentationDetent(collapsedHeight: collapsedHeight) },
      set: { viewModel.sheetDetent = LiveMapSheetDetent($0) }
    )
  }

  /// Reframes the selection only when the presentation changes, so the stream of
  /// size changes during a fold keeps the user's camera.
  private func applyLayout(for size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let previous = (layoutMode, isSheetPresented)
    layoutMode = MapPanelLayoutPolicy.liveMap().mode(in: size, isCompactHeight: isCompactHeight)
    switch layoutMode {
    case .paired, .mapOnly:
      isSheetPresented = false
    case .mapWithSheet:
      if !isNavigatingBack, isWorkspaceActive {
        isSheetPresented = true
      }
    }
    if previous != (layoutMode, isSheetPresented) {
      if viewModel.selectedPacketHash != nil {
        viewModel.frameSelection()
      } else {
        viewModel.reapplyCameraIfUntouched()
      }
    }
  }

  // MARK: - Navigation

  /// Dismiss the sheet, yield, then pop, so no sheet is left over the previous screen.
  private func navigateBack() {
    guard !isNavigatingBack else { return }
    isNavigatingBack = true
    dismissSheets()
    Task { @MainActor in
      await Task.yield()
      dismiss()
    }
  }

  private func dismissSheets() {
    viewModel.selectedRepeaterID = nil
    isSheetPresented = false
  }

  // MARK: - Lifecycle

  private func configure() {
    viewModel.configure(
      rxLogService: { [appState] in appState.services?.rxLogService },
      dataStore: { [appState] in appState.services?.dataStore },
      radioID: { [appState] in appState.currentRadioID },
      radioLocation: { [appState] in appState.radioLocation }
    )
    viewModel.crossingHandler = { [soundEngine, projector] crossings, packetsInFlight, radioLocation in
      soundEngine.play(
        crossings,
        packetsInFlight: packetsInFlight,
        radioLocation: radioLocation,
        mapHeading: projector.direction
      )
    }
  }

  private func handleWorkspaceActiveChange(_ isActive: Bool) {
    if isActive {
      viewModel.activate()
      soundEngine.setActive(scenePhase == .active)
      applyLayout(for: workspaceGeometry.size)
      configure()
      Task { await viewModel.subscribe() }
    } else {
      dismissSheets()
      viewModel.deactivate()
      soundEngine.setActive(false)
    }
  }

  // MARK: - Camera

  private func centerOnRadio() {
    guard let radioLocation else {
      appState.locationService.requestLocation()
      return
    }
    viewModel.center(on: radioLocation)
  }

  private enum WorkspaceSheet: Identifiable {
    case panel
    case repeater(MapCalloutSelection)

    var id: String {
      switch self {
      case .panel: "panel"
      case let .repeater(selection): "repeater-\(selection.id)"
      }
    }
  }
}

private struct WorkspaceGeometry: Equatable {
  static let zero = WorkspaceGeometry(size: .zero, globalFrame: .zero)

  let size: CGSize
  let globalFrame: CGRect
}

/// The sheet's frame and bottom inset, measured together so a new width always re-reports the inset.
private struct SheetGeometry: Equatable {
  let globalFrame: CGRect
  let bottomInset: CGFloat
}

private struct SheetSettleKey: Equatable {
  let sheetTop: CGFloat?
  let safeMaxY: CGFloat
}
