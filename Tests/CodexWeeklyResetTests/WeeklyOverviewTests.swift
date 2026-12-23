import AppKit
import SwiftUI
import XCTest
@testable import CodexWeeklyReset

final class WeeklyOverviewTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_797_111_000)

  private func snapshot(_ percent: Double, seconds: Double = 302_400,
                        credits: RateLimitResetCredits? = nil) -> RateLimitSnapshot {
    RateLimitSnapshot(limitId: "codex", limitName: nil, usedPercent: 100 - percent,
      remainingPercent: percent, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(seconds),
      checkedAt: now, planType: nil, sourcePath: "Fixture", resetCredits: credits)
  }

  func testEvenPaceUsesFivePointToleranceAndRequiresCurrentWeek() {
    XCTAssertEqual(WeeklyPace(snapshot: snapshot(45), now: now)?.isRunningLow, false)
    XCTAssertEqual(WeeklyPace(snapshot: snapshot(44), now: now)?.isRunningLow, true)
    XCTAssertEqual(WeeklyPace(snapshot: snapshot(0), now: now)?.summary, "Weekly limit reached")
    for seconds in [-1.0, 0, 604_801] {
      XCTAssertNil(WeeklyPace(snapshot: snapshot(20, seconds: seconds), now: now))
    }
    for (seconds, expected) in [(0, nil), (10, "<1m"), (120, "2m"), (3720, "1h 2m"), (180000, "2d 2h")] {
      XCTAssertEqual(DisplayFormatters.countdown(until: now.addingTimeInterval(Double(seconds)), now: now), expected)
    }
  }

  @MainActor
  func testMenuGlyphReusesOnlyMatchingCellsAndBand() {
    _ = NSApplication.shared
    func glyph(_ remaining: Double) -> NSImage {
      MenuBarLimitGlyphImage.image(for: MenuBarLimitPresentation(state: .ready(snapshot(remaining))))
    }
    let full = glyph(100)
    XCTAssertTrue(full === glyph(99))
    let low = glyph(8)
    XCTAssertFalse(full === low)
    XCTAssertFalse(low.isTemplate)
    XCTAssertFalse(glyph(0) === MenuBarLimitGlyphImage.image(for: MenuBarLimitPresentation(state: .loading)))
  }

  @MainActor
  func testMenuHelpUpdatesCountdownAndRemovesFailedValue() {
    let state = MonitorState.ready(snapshot(62, seconds: 720))
    XCTAssertEqual(MenuBarStatusLabel.tooltip(for: state, now: now), "62% weekly remaining · Resets in 12m")
    XCTAssertEqual(MenuBarStatusLabel.tooltip(for: state, now: now.addingTimeInterval(60)),
                   "62% weekly remaining · Resets in 11m")
    XCTAssertEqual(MenuBarStatusLabel.tooltip(for: .failed("Offline"), now: now), "Unavailable")
  }

  func testMissingBalanceCannotAppearToBeNewGrant() throws {
    let balance = RateLimitResetCredits(availableCount: 2)
    for json in ["{}", #"{"rateLimitResetCredits":{"credits":[]}}"#, #"{"rateLimitResetCredits":{"availableCount":null}}"#] {
      let envelope = try JSONDecoder().decode(RateLimitsEnvelope.self, from: Data(json.utf8))
      XCTAssertNil(envelope.rateLimitResetCredits)
      XCTAssertNil(ResetCreditGrantPolicy.alert(previous: snapshot(20, credits: envelope.rateLimitResetCredits),
                                                current: snapshot(20, credits: balance)))
    }
    let partial = RateLimitResetCredits(availableCount: 2, credits: [])
    let full = RateLimitResetCredits(availableCount: 2, credits: [credit("A", 300), credit("B", 400)])
    XCTAssertNil(ResetCreditGrantPolicy.alert(previous: snapshot(20, credits: partial),
                                              current: snapshot(20, credits: full)))
  }

  private func credit(_ id: String, _ seconds: Double, status: String = "available") -> RateLimitResetCredit {
    RateLimitResetCredit(id: id, resetType: nil, status: status, grantedAt: nil,
      expiresAt: now.addingTimeInterval(seconds).timeIntervalSince1970, title: nil, description: nil)
  }

  func testDeadlinesAreOrderedAndLimitedToAvailableBalance() {
    let rows = [credit("old", -1), credit("A", 300), credit("B", 100),
                credit("spent", 50, status: "redeemed"), credit("extra", 400)]
    XCTAssertEqual(RateLimitResetCredits(availableCount: 2, credits: rows).deadlines(after: now),
                   [now.addingTimeInterval(100), now.addingTimeInterval(300)])
    XCTAssertNil(RateLimitResetCredits(availableCount: 0, credits: rows).earliestAvailableExpiry(after: now))
  }

  func testLateIDsAreNotGrantsButDistinctGrantDatesAre() {
    func reading(_ id: String?, granted: Double) -> RateLimitSnapshot {
      let row = RateLimitResetCredit(id: id, resetType: nil, status: "available", grantedAt: granted,
                                     expiresAt: nil, title: nil, description: nil)
      return snapshot(20, credits: RateLimitResetCredits(availableCount: 1, credits: [row]))
    }
    let old = reading(nil, granted: 10)
    XCTAssertNil(ResetCreditGrantPolicy.alert(previous: old, current: reading("A", granted: 10)))
    XCTAssertEqual(ResetCreditGrantPolicy.alert(previous: old, current: reading(nil, granted: 12))?.newlyAvailableCount, 1)
    let unknown = RateLimitSnapshot(limitId: "codex", limitName: nil, usedPercent: 80,
      remainingPercent: 20, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(3600),
      checkedAt: now.addingTimeInterval(-60), planType: nil, sourcePath: "Fixture", resetCredits: nil)
    XCTAssertNil(ResetCreditGrantPolicy.alert(previous: unknown, current: old))
    let recent = reading("new", granted: now.timeIntervalSince1970 - 30)
    XCTAssertEqual(ResetCreditGrantPolicy.alert(previous: unknown, current: recent)?.newlyAvailableCount, 1)
  }

  func testDisabledPriorityDoesNotMaskEnabledCrossings() {
    var prefs = Preferences()
    prefs.exhausted = false
    XCTAssertEqual(LimitNotificationPolicy.event(previous: snapshot(15), current: snapshot(0),
                                                  preferences: prefs), .redQuota)
    prefs.alertCritical = false
    XCTAssertEqual(LimitNotificationPolicy.event(previous: snapshot(25), current: snapshot(0),
                                                  preferences: prefs), .lowQuota)
    let balance = RateLimitResetCredits(availableCount: 1, credits: [credit("A", 150)])
    prefs.oneHour = false
    XCTAssertEqual(ResetCreditExpiryPolicy.alert(resetCredits: balance, now: now, preferences: prefs)?.level, .warning)
    prefs.oneDay = false
    XCTAssertNil(ResetCreditExpiryPolicy.alert(resetCredits: balance, now: now, preferences: prefs))
  }

  func testExpiryEmphasisFollowsSettingsWithoutHidingDeadlines() {
    let balance = RateLimitResetCredits(availableCount: 2,
      credits: [credit("A", 45 * 60), credit("B", 48 * 3600)])
    var prefs = Preferences()
    func card() -> ResetCreditPresentation {
      ResetCreditPresentation(resetCredits: balance, now: now, preferences: prefs)
    }
    let original = card()
    XCTAssertEqual(original.expiryAlert?.level, .critical)
    prefs.oneHour = false
    XCTAssertEqual(card().expiryAlert?.level, .warning)
    prefs.oneDay = false
    let muted = card()
    XCTAssertNil(muted.expiryAlert)
    XCTAssertEqual(muted.dates.count, 2)
    XCTAssertEqual(muted.firstText, original.firstText)
    XCTAssertEqual(muted.secondText, original.secondText)
    prefs.oneHour = true
    XCTAssertEqual(card().expiryAlert?.level, .critical)
    let later = RateLimitResetCredits(availableCount: 1, credits: [credit("B", 12 * 3600)])
    XCTAssertNil(ResetCreditPresentation(resetCredits: later, now: now, preferences: prefs).expiryAlert)
  }

  func testPreferencesRoundTripAndGateThresholds() throws {
    let suite = "WeeklyOverviewTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var prefs = Preferences.load(from: defaults)
    XCTAssertEqual(prefs, Preferences())
    prefs.display = .both
    prefs.sound = false
    prefs.low = 32
    prefs.critical = 13
    prefs.save(to: defaults)
    XCTAssertEqual(Preferences.load(from: defaults), prefs)
    func event(_ start: Double, _ end: Double) -> LimitNotificationEvent? {
      LimitNotificationPolicy.event(previous: snapshot(start), current: snapshot(end), preferences: prefs)
    }
    XCTAssertEqual(event(35, 32), .lowQuota)
    XCTAssertEqual(event(13, 12), .redQuota)
    prefs.alertLow = false
    prefs.alertCritical = false
    prefs.restored = false
    prefs.exhausted = false
    XCTAssertNil(event(35, 32))
    XCTAssertNil(event(13, 12))
    XCTAssertNil(event(10, 0))
    XCTAssertNil(event(0, 100))
    prefs.critical = 32
    prefs.save(to: defaults)
    XCTAssertEqual(Preferences.load(from: defaults), Preferences())
  }

  @MainActor
  func testOverviewAndSettingsFitNativeWidth() async throws {
    _ = NSApplication.shared
    let config = AppConfiguration(configuredCodexPath: nil, fixturePath: "Fixture",
      notificationOverride: .authorized, pollInterval: 300, disableCodexFallbacks: true)
    let monitor = LimitMonitor.live(configuration: config)
    await monitor.checkPermissions()
    let updater = AppUpdater(startingUpdater: false)
    let credits = RateLimitResetCredits(availableCount: 3, credits: [
      credit("A", 57_600), credit("B", 512_000), credit("C", 827_000)
    ])
    let fullSnapshot = RateLimitSnapshot(
      limitId: "codex", limitName: nil, usedPercent: 94, remainingPercent: 6,
      windowDurationMins: 10080, resetsAt: now.addingTimeInterval(302_400),
      checkedAt: now, planType: "plus", sourcePath: "Fixture", resetCredits: credits,
      shortWindow: ShortLimitSnapshot(
        usedPercent: 100, remainingPercent: 0, windowDurationMins: 300,
        resetsAt: now.addingTimeInterval(4_320)
      ),
      credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: "40224.7993550000"),
      ordinaryUsageAllowed: false, spendControlReached: false,
      rateLimitReachedType: "rate_limit_reached"
    )
    let ready = WeeklyOverviewView(snapshot: snapshot(62, credits: credits), now: now, preferences: monitor.preferences)
    let creditsReady = WeeklyOverviewView(snapshot: fullSnapshot, now: now, preferences: monitor.preferences)
    let settings = PreferencesView(monitor: monitor, updater: updater, done: {})
    for view in [AnyView(ready), AnyView(creditsReady), AnyView(settings), AnyView(WeeklyOverviewView(
      snapshot: snapshot(8, credits: credits), now: now, preferences: monitor.preferences))] {
      let host = NSHostingView(rootView: view.fixedSize().padding(18))
      XCTAssertLessThanOrEqual(host.fittingSize.width, 386)
      XCTAssertLessThan(host.fittingSize.height, 620)
    }

    let deniedConfig = AppConfiguration(configuredCodexPath: nil, fixturePath: "Fixture",
      notificationOverride: .denied, pollInterval: 300, disableCodexFallbacks: true)
    let deniedMonitor = LimitMonitor.live(configuration: deniedConfig)
    await deniedMonitor.checkPermissions()
    let fullPopover = VStack(spacing: 16) {
      WeeklyOverviewView(snapshot: fullSnapshot, now: now, preferences: deniedMonitor.preferences)
      NotificationSettingsLink()
      Divider()
      HStack(spacing: 12) {
        Button("Refresh") {}
        Spacer()
        Image(systemName: "gearshape").frame(width: 24, height: 24)
        Button("Quit") {}
      }
    }
    .padding(18)
    .frame(width: 386)
    let fullHost = NSHostingView(rootView: fullPopover.fixedSize())
    XCTAssertLessThanOrEqual(fullHost.fittingSize.width, 386)
    XCTAssertLessThan(fullHost.fittingSize.height, 620)
  }
}
