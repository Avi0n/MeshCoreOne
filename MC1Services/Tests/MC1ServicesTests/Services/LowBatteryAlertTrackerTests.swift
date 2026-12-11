import Foundation
@testable import MC1Services
import Testing

@Suite("Low battery alert tracker")
struct LowBatteryAlertTrackerTests {
  @Test
  func `a crossing is announced once until the battery recovers`() {
    var tracker = LowBatteryAlertTracker()
    let policy = LowBatteryAlertPolicy(threshold: 20)
    let radioID = UUID()

    let crossed = tracker.unnotifiedCrossedThresholds(percentage: 20, for: radioID, policy: policy)
    #expect(crossed == [20])
    tracker.markNotified(crossed, for: radioID)

    for rebound in 21...24 {
      tracker.rearmRecovered(percentage: rebound, for: radioID)
      #expect(tracker.unnotifiedCrossedThresholds(percentage: 20, for: radioID, policy: policy).isEmpty)
    }

    tracker.rearmRecovered(percentage: 25, for: radioID)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 19, for: radioID, policy: policy) == [20])
  }

  @Test
  func `recovery re-arms only the thresholds the battery has cleared`() {
    var tracker = LowBatteryAlertTracker()
    let policy = LowBatteryAlertPolicy(threshold: 20)
    let radioID = UUID()
    tracker.markNotified([20, 5], for: radioID)

    tracker.rearmRecovered(percentage: 10, for: radioID)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: policy) == [5])
  }

  @Test
  func `a jump below both levels is one crossing that marks both`() {
    var tracker = LowBatteryAlertTracker()
    let policy = LowBatteryAlertPolicy(threshold: 20)
    let radioID = UUID()

    #expect(tracker.unnotifiedCrossedThresholds(percentage: 30, for: radioID, policy: policy).isEmpty)
    let crossed = tracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: policy)
    #expect(crossed == [20, 5])
    tracker.markNotified(crossed, for: radioID)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: policy).isEmpty)
  }

  @Test
  func `two radios keep separate alert state`() {
    var tracker = LowBatteryAlertTracker()
    let policy = LowBatteryAlertPolicy(threshold: 20)
    let first = UUID()
    let second = UUID()
    tracker.markNotified([20], for: first)

    #expect(tracker.unnotifiedCrossedThresholds(percentage: 18, for: first, policy: policy).isEmpty)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 18, for: second, policy: policy) == [20])
  }

  @Test
  func `changing the threshold mid-session alerts only for a level not yet sent`() {
    var tracker = LowBatteryAlertTracker()
    let radioID = UUID()
    let original = LowBatteryAlertPolicy(threshold: 20)
    tracker.markNotified(
      tracker.unnotifiedCrossedThresholds(percentage: 18, for: radioID, policy: original),
      for: radioID
    )

    let lowered = LowBatteryAlertPolicy(threshold: 15)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 18, for: radioID, policy: lowered).isEmpty)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 14, for: radioID, policy: lowered) == [15])

    var raisedTracker = LowBatteryAlertTracker()
    let tight = LowBatteryAlertPolicy(threshold: 10)
    raisedTracker.markNotified(
      raisedTracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: tight),
      for: radioID
    )
    let raised = LowBatteryAlertPolicy(threshold: 20)
    #expect(raisedTracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: raised) == [20])
  }

  @Test
  func `unmarking a rejected alert lets the same crossing post again`() {
    var tracker = LowBatteryAlertTracker()
    let policy = LowBatteryAlertPolicy(threshold: 20)
    let radioID = UUID()
    tracker.markNotified([20, 5], for: radioID)
    tracker.unmarkNotified([20, 5], for: radioID)
    #expect(tracker.unnotifiedCrossedThresholds(percentage: 4, for: radioID, policy: policy) == [20, 5])
  }
}
