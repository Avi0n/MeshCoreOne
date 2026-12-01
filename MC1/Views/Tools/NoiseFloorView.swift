import Charts
import SwiftUI

struct NoiseFloorView: View {
  @Environment(\.appState) private var appState
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.scenePhase) private var scenePhase
  @State private var viewModel = NoiseFloorViewModel()

  private var isConnected: Bool {
    appState.services?.session != nil
  }

  private var isWorkspaceActive: Bool {
    appState.navigation.isToolWorkspaceActive(.noiseFloor)
  }

  private var activeSessionID: ObjectIdentifier? {
    isWorkspaceActive && scenePhase == .active
      ? appState.services.map { ObjectIdentifier($0.session) }
      : nil
  }

  var body: some View {
    Group {
      if !isConnected {
        disconnectedState
      } else if viewModel.readings.isEmpty {
        collectingState
      } else {
        mainContent
      }
    }
    .navigationTitle(L10n.Tools.Tools.noiseFloor)
    .task(id: activeSessionID) {
      guard activeSessionID != nil else { return }
      viewModel.configure(session: { [appState] in appState.services?.session })
      await viewModel.runPolling()
    }
  }
}

// MARK: - Empty States

extension NoiseFloorView {
  private var disconnectedState: some View {
    ContentUnavailableView {
      Label(L10n.Tools.Tools.RxLog.notConnected, systemImage: "antenna.radiowaves.left.and.right.slash")
    } description: {
      Text(L10n.Tools.Tools.NoiseFloor.notConnectedDescription)
    }
  }

  private var collectingState: some View {
    ContentUnavailableView {
      Label(L10n.Tools.Tools.NoiseFloor.collectingData, systemImage: "antenna.radiowaves.left.and.right")
    } description: {
      Text(L10n.Tools.Tools.NoiseFloor.collectingDataDescription)
    }
  }
}

// MARK: - Main Content

extension NoiseFloorView {
  private var mainContent: some View {
    VStack(spacing: 16) {
      if let error = viewModel.errorMessage {
        ErrorBanner(message: error)
      }

      ChartSection(viewModel: viewModel)

      if horizontalSizeClass == .compact {
        VStack(spacing: 16) {
          CurrentReadingSection(viewModel: viewModel)
          StatisticsSection(viewModel: viewModel)
        }
      } else {
        HStack(spacing: 16) {
          CurrentReadingSection(viewModel: viewModel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          StatisticsSection(viewModel: viewModel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding()
  }
}

// MARK: - Error Banner

private struct ErrorBanner: View {
  let message: String

  var body: some View {
    HStack {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.yellow)
      Text(message)
        .font(.subheadline)
      Spacer()
    }
    .padding()
    .liquidGlass(in: .rect(cornerRadius: 12))
  }
}

// MARK: - Current Reading Section

private struct CurrentReadingSection: View {
  let viewModel: NoiseFloorViewModel

  private var displayValue: Int16 {
    viewModel.currentReading?.noiseFloor ?? 0
  }

  var body: some View {
    VStack(spacing: 8) {
      Spacer(minLength: 0)

      Text(displayValue, format: .number)
        .font(.largeTitle)
        .fontDesign(.rounded)
        .monospacedDigit()

      Text(L10n.Tools.Tools.NoiseFloor.dBm)
        .font(.title3)
        .foregroundStyle(.secondary)

      qualityBadge

      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding()
    .liquidGlass(in: .rect(cornerRadius: 12))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(.updatesFrequently)
  }

  @ViewBuilder
  private var qualityBadge: some View {
    let quality = viewModel.qualityLevel
    if quality != .unknown {
      HStack(spacing: 4) {
        Image(systemName: quality.icon)
        Text(quality.label)
      }
      .font(.subheadline.weight(.medium))
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(quality.color.opacity(0.2), in: .capsule)
      .foregroundStyle(quality.color)
    }
  }

  private var accessibilityLabel: String {
    guard let reading = viewModel.currentReading else {
      return L10n.Tools.Tools.NoiseFloor.noReading
    }
    let quality = viewModel.qualityLevel
    return "\(reading.noiseFloor) \(L10n.Tools.Tools.NoiseFloor.dBm), \(quality.label)"
  }
}

// MARK: - Chart Section

private struct ChartSection: View {
  let viewModel: NoiseFloorViewModel

  private var trendDescription: String {
    let readings = viewModel.readings
    guard readings.count >= 4 else { return L10n.Tools.Tools.NoiseFloor.trendStable }

    let halfCount = readings.count / 2
    let firstHalf = readings.prefix(halfCount)
    let secondHalf = readings.suffix(halfCount)

    let firstAvg = firstHalf.map { Int($0.noiseFloor) }.reduce(0, +) / max(1, halfCount)
    let secondAvg = secondHalf.map { Int($0.noiseFloor) }.reduce(0, +) / max(1, halfCount)

    if secondAvg > firstAvg + 3 {
      return L10n.Tools.Tools.NoiseFloor.trendIncreasing
    } else if secondAvg < firstAvg - 3 {
      return L10n.Tools.Tools.NoiseFloor.trendDecreasing
    }
    return L10n.Tools.Tools.NoiseFloor.trendStable
  }

  private var chartAccessibilityLabel: String {
    let count = viewModel.readings.count
    guard count > 0, let stats = viewModel.statistics else {
      return L10n.Tools.Tools.NoiseFloor.chartAccessibilityEmpty
    }

    return L10n.Tools.Tools.NoiseFloor.chartAccessibility(count, Int(stats.min), Int(stats.max), Int(stats.average), trendDescription)
  }

  private var startTime: Date {
    viewModel.chartStartTime ?? viewModel.readings.first?.timestamp ?? Date()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(L10n.Tools.Tools.noiseFloor)
        .font(.headline)

      Chart(viewModel.readings) { reading in
        let elapsed = reading.timestamp.timeIntervalSince(startTime)
        LineMark(
          x: .value("Time", elapsed),
          y: .value("dBm", reading.noiseFloor)
        )
        .foregroundStyle(.blue.gradient)

        AreaMark(
          x: .value("Time", elapsed),
          yStart: .value("Min", -130),
          yEnd: .value("dBm", reading.noiseFloor)
        )
        .foregroundStyle(.blue.opacity(0.1))
      }
      .chartYScale(domain: -130 ... -60)
      .chartXScale(domain: viewModel.chartDomain)
      .chartXAxis {
        AxisMarks(values: .stride(by: 60)) { value in
          AxisGridLine()
          AxisValueLabel {
            if let seconds = value.as(Double.self) {
              let minute = Int(seconds) / 60
              Text("\(minute):00")
                .monospacedDigit()
            }
          }
        }
      }
      .chartPlotStyle { content in
        content.clipped()
      }
      .frame(maxHeight: .infinity)
      .accessibilityLabel(chartAccessibilityLabel)
    }
    .frame(maxHeight: .infinity)
    .padding()
    .liquidGlass(in: .rect(cornerRadius: 12))
  }
}

// MARK: - Statistics Section

private struct StatisticsSection: View {
  let viewModel: NoiseFloorViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(L10n.Tools.Tools.NoiseFloor.statistics)
        .font(.headline)

      if let stats = viewModel.statistics {
        Grid(alignment: .leading, verticalSpacing: 6) {
          statRow(label: L10n.Tools.Tools.NoiseFloor.minimum, value: Int(stats.min), unit: L10n.Tools.Tools.NoiseFloor.dBm)
          statRow(label: L10n.Tools.Tools.NoiseFloor.average, value: stats.average, unit: L10n.Tools.Tools.NoiseFloor.dBm, precision: 1)
          statRow(label: L10n.Tools.Tools.NoiseFloor.maximum, value: Int(stats.max), unit: L10n.Tools.Tools.NoiseFloor.dBm)

          Divider()
            .gridCellColumns(4)

          if let reading = viewModel.currentReading {
            statRow(label: L10n.Tools.Tools.NoiseFloor.lastRssi, value: Int(reading.lastRSSI), unit: L10n.Tools.Tools.NoiseFloor.dBm)
            statRow(label: L10n.Tools.Tools.NoiseFloor.lastSnr, value: reading.lastSNR, unit: L10n.Tools.Tools.NoiseFloor.db, precision: 1)
          }
        }
        .font(.subheadline)
      }

      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding()
    .liquidGlass(in: .rect(cornerRadius: 12))
  }

  private func statRow(label: String, value: Int, unit: String) -> some View {
    GridRow {
      Text(label)
        .foregroundStyle(.secondary)
      Spacer()
      Text(value, format: .number)
        .monospacedDigit()
      Text(unit)
        .foregroundStyle(.secondary)
    }
  }

  private func statRow(label: String, value: Double, unit: String, precision: Int) -> some View {
    GridRow {
      Text(label)
        .foregroundStyle(.secondary)
      Spacer()
      Text(value, format: .number.precision(.fractionLength(precision)))
        .monospacedDigit()
      Text(unit)
        .foregroundStyle(.secondary)
    }
  }
}

#Preview {
  NavigationStack {
    NoiseFloorView()
  }
  .environment(\.appState, AppState())
}
