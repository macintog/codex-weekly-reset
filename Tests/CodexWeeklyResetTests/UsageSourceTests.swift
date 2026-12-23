import Foundation
import XCTest
@testable import CodexWeeklyReset

final class UsageSourceTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_047_000)

  private func makeSnapshot(
    weeklyRemaining: Double = 6,
    shortRemaining: Double? = 0,
    shortResetOffset: TimeInterval? = 5_239,
    credits: RateLimitCredits? = RateLimitCredits(hasCredits: true, unlimited: false, balance: "40224.7993550000"),
    ordinaryUsageAllowed: Bool? = false,
    spendControlReached: Bool? = false,
    rateLimitReachedType: String? = "rate_limit_reached"
  ) -> RateLimitSnapshot {
    let short = shortRemaining.map { remaining in
      ShortLimitSnapshot(
        usedPercent: 100 - remaining,
        remainingPercent: remaining,
        windowDurationMins: 300,
        resetsAt: shortResetOffset.map { now.addingTimeInterval($0) }
      )
    }
    return RateLimitSnapshot(
      limitId: "codex",
      limitName: nil,
      usedPercent: 100 - weeklyRemaining,
      remainingPercent: weeklyRemaining,
      windowDurationMins: 10080,
      resetsAt: now.addingTimeInterval(278_668),
      checkedAt: now,
      planType: "plus",
      sourcePath: "Fixture",
      resetCredits: nil,
      shortWindow: short,
      credits: credits,
      ordinaryUsageAllowed: ordinaryUsageAllowed,
      spendControlReached: spendControlReached,
      rateLimitReachedType: rateLimitReachedType
    )
  }

  func testParsesLiveCreditsAndShortWindowPayload() throws {
    let json = """
    {
      "ordinaryUsageAllowed": false,
      "rateLimitsByLimitId": {
        "codex": {
          "limitId": "codex",
          "limitName": null,
          "primary": { "usedPercent": 100, "windowDurationMins": 300, "resetsAt": 1798052239 },
          "secondary": { "usedPercent": 94, "windowDurationMins": 10080, "resetsAt": 1798325668 },
          "credits": { "hasCredits": true, "unlimited": false, "balance": "40224.7993550000" },
          "spendControlReached": false,
          "planType": "plus",
          "rateLimitReachedType": "rate_limit_reached"
        }
      }
    }
    """
    let envelope = try JSONDecoder().decode(RateLimitsEnvelope.self, from: Data(json.utf8))
    let snapshot = try RateLimitSnapshot.mainCodexWeekly(from: envelope, checkedAt: now, sourcePath: "Fixture")

    XCTAssertEqual(snapshot.ordinaryUsageAllowed, false)
    XCTAssertEqual(snapshot.spendControlReached, false)
    XCTAssertEqual(snapshot.rateLimitReachedType, "rate_limit_reached")
    XCTAssertEqual(snapshot.remainingPercent, 6, accuracy: 0.001)
    XCTAssertEqual(snapshot.shortWindow?.remainingPercent, 0)
    XCTAssertEqual(snapshot.shortWindow?.windowDurationMins, 300)
    XCTAssertEqual(snapshot.shortWindow?.resetsAt, Date(timeIntervalSince1970: 1_798_052_239))
    XCTAssertEqual(
      UsageCreditsState(credits: snapshot.credits),
      .available(balance: Decimal(string: "40224.7993550000", locale: Locale(identifier: "en_US_POSIX"))!)
    )

    let source = UsageSourcePresentation.derive(from: snapshot)
    XCTAssertEqual(source?.kind, .creditsConfirmed)
    XCTAssertEqual(source?.status, "Using credits")
    XCTAssertEqual(source?.detail, "5-hour limit reached")
  }

  func testWindowSelectionHandlesSwappedSlotsAndRejectsShortOnlySecondary() throws {
    let swapped = """
    {
      "rateLimitsByLimitId": {
        "codex": {
          "limitId": "codex",
          "primary": { "usedPercent": 20, "windowDurationMins": 10080, "resetsAt": 1798325668 },
          "secondary": { "usedPercent": 100, "windowDurationMins": 300, "resetsAt": null }
        }
      }
    }
    """
    let envelope = try JSONDecoder().decode(RateLimitsEnvelope.self, from: Data(swapped.utf8))
    let snapshot = try RateLimitSnapshot.mainCodexWeekly(from: envelope, checkedAt: now, sourcePath: "Fixture")
    XCTAssertEqual(snapshot.remainingPercent, 80, accuracy: 0.001)
    XCTAssertEqual(snapshot.shortWindow?.remainingPercent, 0)
    XCTAssertNil(snapshot.shortWindow?.resetsAt)

    let shortOnlySecondary = """
    {
      "rateLimitsByLimitId": {
        "codex": {
          "limitId": "codex",
          "primary": null,
          "secondary": { "usedPercent": 50, "windowDurationMins": 300, "resetsAt": 1798052239 }
        }
      }
    }
    """
    let badEnvelope = try JSONDecoder().decode(RateLimitsEnvelope.self, from: Data(shortOnlySecondary.utf8))
    XCTAssertThrowsError(try RateLimitSnapshot.mainCodexWeekly(from: badEnvelope, sourcePath: "Fixture")) { error in
      XCTAssertEqual(error as? RateLimitSelectionError, .missingWeeklyWindow)
    }
  }

  func testCreditsStateHandlesUnlimitedAndConflictingPayloads() {
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: true, unlimited: true, balance: nil)),
      .unlimited
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: false, unlimited: true, balance: nil)),
      .unknown
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: nil)),
      .availableAmountUnknown
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: "0")),
      .unknown
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: "12abc")),
      .unknown
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: "-5")),
      .unknown
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: false, unlimited: false, balance: "0")),
      .none
    )
    XCTAssertEqual(
      UsageCreditsState(credits: RateLimitCredits(hasCredits: false, unlimited: false, balance: "10")),
      .unknown
    )
    XCTAssertEqual(UsageCreditsState(credits: nil), .unknown)
  }

  func testUsageSourceDecisionMatrix() {
    XCTAssertNil(UsageSourcePresentation.derive(from: makeSnapshot(ordinaryUsageAllowed: true)))

    let weeklyExhaustedCredits = UsageSourcePresentation.derive(
      from: makeSnapshot(weeklyRemaining: 0, shortRemaining: 40)
    )
    XCTAssertEqual(weeklyExhaustedCredits?.status, "Using credits")
    XCTAssertEqual(weeklyExhaustedCredits?.detail, "Weekly limit reached")

    let bothExhaustedUnlimited = UsageSourcePresentation.derive(
      from: makeSnapshot(
        weeklyRemaining: 0,
        shortRemaining: 0,
        credits: RateLimitCredits(hasCredits: true, unlimited: true, balance: nil)
      )
    )
    XCTAssertEqual(bothExhaustedUnlimited?.status, "Using credits")
    XCTAssertEqual(bothExhaustedUnlimited?.detail, "5-hour & weekly limits reached")

    let probableSpendControlNil = UsageSourcePresentation.derive(
      from: makeSnapshot(spendControlReached: nil)
    )
    XCTAssertEqual(probableSpendControlNil?.kind, .creditsProbable)
    XCTAssertEqual(probableSpendControlNil?.status, "Credits may be used")

    let probableUnknownAmount = UsageSourcePresentation.derive(
      from: makeSnapshot(credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: nil))
    )
    XCTAssertEqual(probableUnknownAmount?.kind, .creditsProbable)
    XCTAssertEqual(probableUnknownAmount?.status, "Credits may be used")

    let spendControlBlocked = UsageSourcePresentation.derive(
      from: makeSnapshot(spendControlReached: true)
    )
    XCTAssertEqual(spendControlBlocked?.kind, .restricted)
    XCTAssertEqual(spendControlBlocked?.status, "Spending limit reached")
    XCTAssertEqual(spendControlBlocked?.detail, "5-hour limit reached")

    let workspaceDepleted = UsageSourcePresentation.derive(
      from: makeSnapshot(rateLimitReachedType: "workspace_owner_credits_depleted")
    )
    XCTAssertEqual(workspaceDepleted?.status, "Workspace credits depleted")

    let workspaceLimit = UsageSourcePresentation.derive(
      from: makeSnapshot(rateLimitReachedType: "workspace_member_usage_limit_reached")
    )
    XCTAssertEqual(workspaceLimit?.status, "Workspace limit reached")

    let unknownRestriction = UsageSourcePresentation.derive(
      from: makeSnapshot(rateLimitReachedType: "future_policy_block")
    )
    XCTAssertEqual(unknownRestriction?.kind, .restricted)
    XCTAssertEqual(unknownRestriction?.status, "Included usage unavailable")

    let pausedNoCredits = UsageSourcePresentation.derive(
      from: makeSnapshot(credits: RateLimitCredits(hasCredits: false, unlimited: false, balance: "0"))
    )
    XCTAssertEqual(pausedNoCredits?.status, "Paused")
    XCTAssertEqual(pausedNoCredits?.detail, "5-hour limit reached · No credits")

    let weeklyNoCredits = UsageSourcePresentation.derive(
      from: makeSnapshot(
        weeklyRemaining: 0,
        shortRemaining: 40,
        credits: RateLimitCredits(hasCredits: false, unlimited: false, balance: "0")
      )
    )
    XCTAssertEqual(weeklyNoCredits?.status, "Weekly limit reached")
    XCTAssertEqual(weeklyNoCredits?.detail, "No credits available")

    let unknownCredits = UsageSourcePresentation.derive(from: makeSnapshot(credits: nil))
    XCTAssertEqual(unknownCredits?.status, "5-hour limit reached")
    XCTAssertEqual(unknownCredits?.detail, "Credit availability unknown")

    let legacyShortExhausted = UsageSourcePresentation.derive(
      from: makeSnapshot(ordinaryUsageAllowed: nil, spendControlReached: nil, rateLimitReachedType: nil)
    )
    XCTAssertEqual(legacyShortExhausted?.kind, .shortWindowExhaustedUnknownSource)
    XCTAssertEqual(legacyShortExhausted?.status, "5-hour limit reached")
    XCTAssertEqual(legacyShortExhausted?.detail, "Usage source unknown")
  }

  func testFormattingPercentageCreditsAndShortReset() {
    let us = Locale(identifier: "en_US")
    XCTAssertEqual(DisplayFormatters.percentage(0), "0%")
    XCTAssertEqual(DisplayFormatters.percentage(0.4), "<1%")
    XCTAssertEqual(DisplayFormatters.percentage(0.99), "<1%")
    XCTAssertEqual(DisplayFormatters.percentage(1), "1%")
    XCTAssertEqual(DisplayFormatters.percentage(6), "6%")
    XCTAssertEqual(DisplayFormatters.percentage(100), "100%")

    func dec(_ s: String) -> Decimal { Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))! }
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("40224.7993550000"), locale: us), "40,225")
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("40231"), locale: us), "40,231")
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("12"), locale: us), "12")
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("0.4"), locale: us), "0.4")
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("0.034"), locale: us), "0.03")
    XCTAssertEqual(DisplayFormatters.creditBalance(dec("0.001"), locale: us), "<0.01")
    XCTAssertEqual(DisplayFormatters.creditBalanceAccessible(.available(balance: dec("1")), locale: us), "1 credit")
    XCTAssertEqual(DisplayFormatters.creditBalanceAccessible(.available(balance: dec("40224.79")), locale: us), "40,225 credits")
    XCTAssertEqual(DisplayFormatters.creditBalanceAccessible(.unlimited, locale: us), "Unlimited")

    XCTAssertEqual(DisplayFormatters.shortWindowResetText(nil, now: now), "Reset time unavailable")
    XCTAssertEqual(DisplayFormatters.shortWindowResetText(now.addingTimeInterval(-5), now: now), "Awaiting update")
  }

  func testMenuBarTooltipAndAccessibilityReflectUsageSourceWithoutExposingBalance() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
    let locale = Locale(identifier: "en_US")

    let active = makeSnapshot()
    let activeTooltip = MenuBarStatusLabel.tooltip(
      for: .ready(active), now: now, calendar: calendar, locale: locale
    ).replacingOccurrences(of: "\u{202F}", with: " ")
    XCTAssertTrue(activeTooltip.contains("6% weekly remaining · Resets in 3d 5h"))
    XCTAssertTrue(activeTooltip.contains("Using credits · 5-hour limit resets at"))
    XCTAssertFalse(activeTooltip.contains("40,225"))
    XCTAssertFalse(activeTooltip.contains("40224"))

    let activeA11y = MenuBarLimitPresentation(state: .ready(active)).accessibilityValue
    XCTAssertEqual(activeA11y, "6% weekly remaining. 5-hour limit reached. Using credits.")

    let normal = makeSnapshot(weeklyRemaining: 64, shortRemaining: 72, ordinaryUsageAllowed: true)
    let normalTooltip = MenuBarStatusLabel.tooltip(
      for: .ready(normal), now: now, calendar: calendar, locale: locale
    )
    XCTAssertTrue(normalTooltip.contains("64% weekly remaining"))
    XCTAssertTrue(normalTooltip.contains("72% of 5-hour limit remaining"))
    XCTAssertFalse(normalTooltip.contains("40,225"))
    XCTAssertEqual(MenuBarLimitPresentation(state: .ready(normal)).accessibilityValue, "64% weekly remaining")
  }
}
