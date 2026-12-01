import CoreLocation
import SwiftUI

/// Live Map workspace: one view model, a full-bleed map, and the panel as a bottom
/// sheet or, before iOS 27, a docked column when the measured size fits one.
struct LiveMapView: View {
  @Environment(\.appState) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.appTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  @State private var viewModel = LiveMapViewModel()
  @State private var projector = LiveMapProjector()
  @State private var soundEngine = LiveMapSoundEngine()
  @State private var layoutMode: LiveMapLayoutMode = .mapWithSheet
  @State private var workspaceSize: CGSize = .zero
  @State private var isSheetPresented = false
  @State private var isNavigatingBack = false
  @State private var collapsedSummary = LiveMapCollapsedSummary(extendsIntoBottomInset: Self.sheetFloats)
  /// The sheet's height at medium, measured when collapsed is not offered.
  @State private var mediumSheetHeight: CGFloat = 0
  @State private var sheetWidth: CGFloat = 0
  @State private var sheetInsetSample: SheetInsetSample?
  /// The workspace's leading edge and safe bottom edge, both in global coordinates.
  @State private var workspaceFrame = WorkspaceFrame(minX: 0, safeMaxY: 0)
  @State private var sheetLeft: CGFloat?
  @State private var sheetTop: CGFloat?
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
    collapsedSummary.detentHeight(inWindowHeight: workspaceSize.height)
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

  /// The map toolbox's width: one control column inside the toolbar's padding.
  private static let toolboxWidth = MapControlButtonMetrics.size + 2 * MapToolboxColumn.toolbarGlassPadding

  /// A sheet narrower than the window leaves room for the toolbox beside it, so the toolbox
  /// stays at the bottom instead of riding above the sheet.
  private var toolboxFitsBesideSheet: Bool {
    sheetWidth > 0 && (workspaceSize.width - sheetWidth) / 2 >= Self.toolboxWidth
  }

  private var legalOrnamentsFitBesideSheet: Bool {
    Self.legalOrnamentsFitBesideSheet(
      layoutMode: layoutMode,
      isSheetPresented: isSheetPresented,
      sheetLeft: sheetLeft,
      workspaceLeft: workspaceFrame.minX
    )
  }

  nonisolated static func legalOrnamentsFitBesideSheet(
    layoutMode: LiveMapLayoutMode,
    isSheetPresented: Bool,
    sheetLeft: CGFloat?,
    workspaceLeft: CGFloat
  ) -> Bool {
    guard layoutMode == .mapWithSheet, isSheetPresented, let sheetLeft else { return false }
    return sheetLeft - workspaceLeft >= legalOrnamentClearanceWidth
  }

  /// The sheet covers the bottom bar, so it hides once the workspace has been measured.
  private var hidesTabBar: Bool {
    LiveMapLayoutMode.policy.hidesTabBar(in: workspaceSize)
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
      .onGeometryChange(for: CGSize.self) { $0.size } action: { applyLayout(for: $0) }
      .onGeometryChange(for: WorkspaceFrame.self) {
        WorkspaceFrame(minX: $0.frame(in: .global).minX, safeMaxY: $0.frame(in: .global).maxY)
      } action: { workspaceFrame = $0 }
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
      .task(id: isWorkspaceActive) {
        guard isWorkspaceActive else { return }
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
  }

  // MARK: - Layout

  @ViewBuilder
  private var workspace: some View {
    switch layoutMode {
    case .paired:
      LiveMapPairedLayout(
        columnWidth: LiveMapLayoutMode.policy.columnWidth(in: workspaceSize),
        panelBackground: opaqueSurface
      ) {
        mapCanvas(obscuredBottom: 0)
      } panel: {
        panel(isExpanded: true)
      }
    case .mapWithSheet:
      mapCanvas(obscuredBottom: isSheetPresented ? sheetCoverage ?? 0 : 0)
        .sheet(isPresented: $isSheetPresented) {
          sheet
        }
    }
  }

  private var sheet: some View {
    panel(isExpanded: isSheetExpanded)
      .ignoresSafeArea(
        .container,
        edges: collapsedSummary.extendsIntoBottomInset && viewModel.sheetDetent == .collapsed ? .bottom : []
      )
      .presentationDetents(availableDetents, selection: detentSelection)
      .presentationDragIndicator(.visible)
      .presentationBackgroundInteraction(.enabled)
      .presentationBackground { sheetBackground }
      .interactiveDismissDisabled()
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sheetWidth = $0 }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
        if !offersCollapsedDetent, viewModel.sheetDetent != .large {
          mediumSheetHeight = height
        }
      }
      .onGeometryChange(for: SheetInsetSample.self) {
        SheetInsetSample(width: $0.size.width, bottomInset: $0.safeAreaInsets.bottom)
      } action: { sample in
        sheetInsetSample = sample
        noteCollapsedSheetInset()
      }
      .onChange(of: viewModel.sheetDetent) { noteCollapsedSheetInset() }
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { sheetLeft = $0 }
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { sheetTop = $0 }
      .task(id: SheetSettleKey(sheetTop: sheetTop, safeMaxY: workspaceFrame.safeMaxY)) {
        await settleSheetCoverage()
      }
  }

  private func settleSheetCoverage() async {
    guard let sheetTop else { return }
    do {
      try await Task.sleep(for: Self.sheetSettleDelay)
    } catch {
      return
    }
    guard isAtSmallestDetent, workspaceFrame.safeMaxY > sheetTop else { return }
    sheetCoverage = workspaceFrame.safeMaxY - sheetTop
  }

  /// The inset counts only at the collapsed detent; dragging the sheet up grows it.
  private func noteCollapsedSheetInset() {
    guard viewModel.sheetDetent == .collapsed, let sheetInsetSample else { return }
    collapsedSummary.noteSheetBottomInset(sheetInsetSample.bottomInset, sheetWidth: sheetInsetSample.width)
  }

  private func panel(isExpanded: Bool) -> some View {
    LiveMapRepeaterPresenter(viewModel: viewModel) {
      LiveMapPanelContent(
        viewModel: viewModel,
        labels: labels,
        isConnected: isConnected,
        isExpanded: isExpanded,
        showsPacketRow: isExpanded || collapsedSummary.showsPacketRow(inWindowHeight: workspaceSize.height),
        bottomPadding: collapsedSummary.bottomPadding,
        onSeeAll: { withAnimation { viewModel.sheetDetent = .medium } },
        onTopHeight: { collapsedSummary.topHeight = $0 },
        onPacketRowHeight: { collapsedSummary.packetRowHeight = $0 }
      )
    }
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
      mapOverlayBottomPadding: layoutMode == .mapWithSheet && isSheetPresented && !toolboxFitsBesideSheet
        ? smallestSheetHeight : 0,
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
    workspaceSize = size
    layoutMode = LiveMapLayoutMode.preferred(in: size, prefersSheet: LiveMapLayoutMode.prefersSheet)
    if layoutMode == .paired {
      isSheetPresented = false
    } else if !isNavigatingBack, isWorkspaceActive {
      isSheetPresented = true
    }
    if viewModel.selectedPacketHash != nil, previous != (layoutMode, isSheetPresented) {
      viewModel.frameSelection()
    }
  }

  // MARK: - Navigation

  /// Dismiss the sheet, yield, then pop, so no sheet is left over the previous screen.
  private func navigateBack() {
    guard !isNavigatingBack else { return }
    isNavigatingBack = true
    viewModel.selectedRepeaterID = nil
    isSheetPresented = false
    Task { @MainActor in
      await Task.yield()
      dismiss()
    }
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
      if layoutMode == .mapWithSheet, !isNavigatingBack {
        isSheetPresented = true
      }
      configure()
      Task { await viewModel.subscribe() }
    } else {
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
}

/// The sheet's width and bottom inset, measured together so a new width always re-reports the inset.
private struct SheetInsetSample: Equatable {
  let width: CGFloat
  let bottomInset: CGFloat
}

private struct WorkspaceFrame: Equatable {
  let minX: CGFloat
  let safeMaxY: CGFloat
}

private struct SheetSettleKey: Equatable {
  let sheetTop: CGFloat?
  let safeMaxY: CGFloat
}
