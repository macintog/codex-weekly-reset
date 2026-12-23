import Foundation

struct WeeklyPace: Equatable {
  let timeRemaining: Double
  let capacity: Double

  init?(snapshot: RateLimitSnapshot, now: Date) {
    let seconds = snapshot.resetsAt.timeIntervalSince(now)
    let week: TimeInterval = 7 * 24 * 3600
    guard snapshot.windowDurationMins == 10_080, seconds > 0, seconds <= week else { return nil }
    timeRemaining = 100 * seconds / week
    capacity = snapshot.remainingPercent
  }

  // Compare with an even weekly budget, without extrapolating usage history.
  var isRunningLow: Bool { timeRemaining - capacity > 5 }
  var summary: String {
    if capacity <= 0 { return "Weekly limit reached" }
    return isRunningLow ? "Using quota quickly" : "On pace"
  }
}

struct UsageSourcePresentation: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case creditsConfirmed
    case creditsProbable
    case restricted
    case blocked
    case shortWindowExhaustedUnknownSource
  }

  enum Style: Equatable, Sendable {
    case creditsActive
    case warning
  }

  let kind: Kind
  let style: Style
  let status: String
  let detail: String
  let symbolName: String

  var isCreditsActive: Bool {
    kind == .creditsConfirmed || kind == .creditsProbable
  }

  static func derive(from snapshot: RateLimitSnapshot) -> UsageSourcePresentation? {
    if snapshot.ordinaryUsageAllowed == true {
      return nil
    }

    let weeklyExhausted = snapshot.remainingPercent <= 0
    let shortExhausted = snapshot.shortWindow?.isExhausted == true
    let creditsState = UsageCreditsState(credits: snapshot.credits)
    let reason = exhaustionReason(shortExhausted: shortExhausted, weeklyExhausted: weeklyExhausted)

    if let restriction = explicitRestriction(from: snapshot) {
      return UsageSourcePresentation(
        kind: .restricted,
        style: .warning,
        status: restriction,
        detail: reason,
        symbolName: "exclamationmark.circle"
      )
    }

    if snapshot.ordinaryUsageAllowed == false {
      if hasUnknownRateLimitReachedType(snapshot.rateLimitReachedType) {
        return UsageSourcePresentation(
          kind: .restricted,
          style: .warning,
          status: "Included usage unavailable",
          detail: reason,
          symbolName: "exclamationmark.circle"
        )
      }

      switch creditsState {
      case .unlimited, .available:
        if snapshot.spendControlReached == false {
          return UsageSourcePresentation(
            kind: .creditsConfirmed,
            style: .creditsActive,
            status: "Using credits",
            detail: reason,
            symbolName: "creditcard"
          )
        }
        return UsageSourcePresentation(
          kind: .creditsProbable,
          style: .creditsActive,
          status: "Credits may be used",
          detail: reason,
          symbolName: "creditcard"
        )

      case .availableAmountUnknown:
        return UsageSourcePresentation(
          kind: .creditsProbable,
          style: .creditsActive,
          status: "Credits may be used",
          detail: reason,
          symbolName: "creditcard"
        )

      case .none:
        if shortExhausted && !weeklyExhausted {
          return UsageSourcePresentation(
            kind: .blocked,
            style: .warning,
            status: "Paused",
            detail: "5-hour limit reached · No credits",
            symbolName: "exclamationmark.circle"
          )
        }
        if weeklyExhausted {
          return UsageSourcePresentation(
            kind: .blocked,
            style: .warning,
            status: "Weekly limit reached",
            detail: "No credits available",
            symbolName: "gauge.with.dots.needle.67percent"
          )
        }
        return UsageSourcePresentation(
          kind: .blocked,
          style: .warning,
          status: "Included usage unavailable",
          detail: "No credits available",
          symbolName: "exclamationmark.circle"
        )

      case .unknown:
        let status: String
        if shortExhausted && !weeklyExhausted {
          status = "5-hour limit reached"
        } else if weeklyExhausted {
          status = "Weekly limit reached"
        } else {
          status = "Included usage unavailable"
        }
        return UsageSourcePresentation(
          kind: .blocked,
          style: .warning,
          status: status,
          detail: "Credit availability unknown",
          symbolName: "exclamationmark.circle"
        )
      }
    }

    // Legacy payloads without ordinaryUsageAllowed: surface confirmed 5-hour
    // exhaustion honestly without inferring credit consumption.
    if shortExhausted && !weeklyExhausted {
      return UsageSourcePresentation(
        kind: .shortWindowExhaustedUnknownSource,
        style: .warning,
        status: "5-hour limit reached",
        detail: creditsState == .none ? "No credits available" : "Usage source unknown",
        symbolName: "exclamationmark.circle"
      )
    }

    return nil
  }

  private static func exhaustionReason(shortExhausted: Bool, weeklyExhausted: Bool) -> String {
    switch (shortExhausted, weeklyExhausted) {
    case (true, true):
      return "5-hour & weekly limits reached"
    case (true, false):
      return "5-hour limit reached"
    case (false, true):
      return "Weekly limit reached"
    case (false, false):
      return "Included usage unavailable"
    }
  }

  private static func explicitRestriction(from snapshot: RateLimitSnapshot) -> String? {
    if snapshot.spendControlReached == true {
      return "Spending limit reached"
    }
    switch snapshot.rateLimitReachedType {
    case "workspace_owner_credits_depleted", "workspace_member_credits_depleted":
      return "Workspace credits depleted"
    case "workspace_owner_usage_limit_reached", "workspace_member_usage_limit_reached":
      return "Workspace limit reached"
    default:
      return nil
    }
  }

  private static func hasUnknownRateLimitReachedType(_ value: String?) -> Bool {
    guard let value, !value.isEmpty else { return false }
    switch value {
    case "rate_limit_reached",
         "workspace_owner_credits_depleted",
         "workspace_member_credits_depleted",
         "workspace_owner_usage_limit_reached",
         "workspace_member_usage_limit_reached":
      return false
    default:
      return true
    }
  }
}

extension DisplayFormatters {
  static func countdown(until date: Date, now: Date) -> String? {
    let seconds = date.timeIntervalSince(now)
    guard seconds > 0, seconds.isFinite else { return nil }
    if seconds < 60 { return "<1m" }
    let minutes = Int(min(seconds / 60, 525_600_000))
    let hours = minutes / 60
    if hours >= 24 { return "\(hours / 24)d \(hours % 24)h" }
    if hours > 0 { return "\(hours)h \(minutes % 60)m" }
    return "\(minutes)m"
  }
}

extension RateLimitResetCredits {
  func deadlines(after now: Date) -> [Date] {
    guard availableCount > 0 else { return [] }
    return Array((credits ?? []).filter(\.isAvailable).compactMap(\.expiryDate)
      .filter { $0 > now }.sorted().prefix(availableCount))
  }
}

enum MenuDisplay: String, CaseIterable, Codable {
  case indicator = "Indicator"
  case percentage = "Percentage"
  case both = "Both"
}

struct Preferences: Codable, Equatable {
  var display = MenuDisplay.indicator
  var low = 20
  var critical = 10
  var alertLow = true
  var alertCritical = true
  var exhausted = true
  var restored = true
  var grants = true
  var oneDay = true
  var oneHour = true
  var sound = true

  static let key = "weeklyPreferences.v1"
  static func load(from defaults: UserDefaults?) -> Self {
    guard let data = defaults?.data(forKey: key),
          let value = try? JSONDecoder().decode(Self.self, from: data),
          (1...99).contains(value.low), (1..<value.low).contains(value.critical)
    else { return Self() }
    return value
  }

  func save(to defaults: UserDefaults?) {
    if let data = try? JSONEncoder().encode(self) { defaults?.set(data, forKey: Self.key) }
  }
}
