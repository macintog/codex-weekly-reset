import Foundation

enum LimitNotificationPolicy {
  static func event(
    previous: RateLimitSnapshot?,
    current: RateLimitSnapshot,
    preferences: Preferences = Preferences()
  ) -> LimitNotificationEvent? {
    guard let previous else {
      return nil
    }

    if preferences.exhausted, current.remainingPercent <= 0, previous.remainingPercent > 0 {
      return .quotaExhausted
    }

    if preferences.alertCritical, current.remainingPercent < Double(preferences.critical),
       previous.remainingPercent >= Double(preferences.critical) {
      return .redQuota
    }

    if preferences.alertLow, current.remainingPercent <= Double(preferences.low),
       previous.remainingPercent > Double(preferences.low) {
      return .lowQuota
    }

    let previousSlots = QuotaIndicatorSlots.filledSlots(forRemainingPercent: previous.remainingPercent)
    let currentSlots = QuotaIndicatorSlots.filledSlots(forRemainingPercent: current.remainingPercent)

    if preferences.restored, currentSlots > previousSlots {
      return .quotaIncreased
    }

    return nil
  }
}

enum LimitNotificationEvent: String, Equatable, Sendable {
  case lowQuota
  case redQuota
  case quotaExhausted
  case quotaIncreased

  var title: String {
    switch self {
    case .lowQuota:
      return "Codex weekly quota is low"
    case .redQuota:
      return "Codex weekly quota is low"
    case .quotaExhausted:
      return "Codex weekly limit exhausted"
    case .quotaIncreased:
      return "Codex weekly quota increased"
    }
  }

  func body(previous: RateLimitSnapshot, current: RateLimitSnapshot, now: Date = Date()) -> String {
    let remaining = DisplayFormatters.percentage(current.remainingPercent)

    switch self {
    case .lowQuota, .redQuota:
      return "\(remaining) weekly remaining."
    case .quotaExhausted:
      guard current.resetsAt > now else {
        return "The scheduled reset time has passed. Awaiting updated quota."
      }
      return "Reset is in \(resetDurationText(from: now, to: current.resetsAt))."
    case .quotaIncreased:
      return "Weekly remaining is now \(remaining)."
    }
  }

  private func resetDurationText(from start: Date, to end: Date) -> String {
    let seconds = max(0, end.timeIntervalSince(start))
    let totalHours = Int(seconds / 3_600)

    guard totalHours > 0 else {
      return "less than 1 hour"
    }

    let days = totalHours / 24
    let hours = totalHours % 24
    var parts: [String] = []

    if days > 0 {
      parts.append("\(days) \(days == 1 ? "day" : "days")")
    }

    if hours > 0 {
      parts.append("\(hours) \(hours == 1 ? "hour" : "hours")")
    }

    return parts.joined(separator: " ")
  }
}

struct ResetCreditGrantAlert: Equatable, Sendable {
  let newlyAvailableCount: Int
  let availableCount: Int
  let observedAt: Date

  var notificationIdentifier: String {
    "codex-weekly-reset-reset-granted-\(newlyAvailableCount)-\(Int(observedAt.timeIntervalSince1970))"
  }

  var title: String {
    newlyAvailableCount == 1
      ? "New Codex reset available"
      : "New Codex resets available"
  }

  var body: String {
    let noun = availableCount == 1 ? "reset" : "resets"
    return "You now have \(availableCount) banked \(noun) available."
  }
}

enum ResetCreditGrantPolicy {
  static func alert(
    previous: RateLimitSnapshot?,
    current: RateLimitSnapshot
  ) -> ResetCreditGrantAlert? {
    guard let previous, let currentCredits = current.resetCredits, currentCredits.availableCount > 0 else {
      return nil
    }

    guard let previousCredits = previous.resetCredits else {
      // An unknown balance alone proves nothing. A server grant timestamp
      // inside the observed interval can still prove a first grant.
      let recent = Set((currentCredits.credits ?? []).filter { row in
        guard row.isAvailable, let date = row.grantedDate else { return false }
        return previous.checkedAt < date && date <= current.checkedAt
      }.compactMap(\.grantedDate))
      guard !recent.isEmpty else { return nil }
      return ResetCreditGrantAlert(newlyAvailableCount: min(recent.count, currentCredits.availableCount),
        availableCount: currentCredits.availableCount, observedAt: current.checkedAt)
    }

    let countIncrease = max(
      0,
      currentCredits.availableCount - previousCredits.availableCount
    )
    let detailedIncrease = newlyAvailableCreditCount(previous: previousCredits, current: currentCredits)
    let newlyAvailableCount = max(countIncrease, detailedIncrease)

    guard newlyAvailableCount > 0 else {
      return nil
    }

    return ResetCreditGrantAlert(
      newlyAvailableCount: newlyAvailableCount,
      availableCount: currentCredits.availableCount,
      observedAt: current.checkedAt
    )
  }

  private static func newlyAvailableCreditCount(
    previous: RateLimitResetCredits,
    current: RateLimitResetCredits
  ) -> Int {
    // Partial rows and newly populated IDs are not grants. Compare only when
    // both complete sets have the same kind of unambiguous identity.
    let old = (previous.credits ?? []).filter(\.isAvailable)
    let new = (current.credits ?? []).filter(\.isAvailable)
    guard old.count == previous.availableCount, new.count == current.availableCount else { return 0 }
    func difference<Key: Hashable>(_ key: (RateLimitResetCredit) -> Key?) -> Int? {
      let before = Set(old.compactMap(key))
      let after = Set(new.compactMap(key))
      guard before.count == old.count, after.count == new.count else { return nil }
      return after.subtracting(before).count
    }
    if let byID = difference({ $0.id?.isEmpty == false ? $0.id : nil }) { return byID }
    return difference(\.grantedAt) ?? 0
  }
}

struct ResetCreditExpiryAlert: Equatable, Hashable, Sendable {
  enum Level: String, Equatable, Hashable, Sendable {
    case warning
    case critical
  }

  let level: Level
  let expiry: Date

  var notificationIdentifier: String {
    "codex-weekly-reset-reset-expiry-\(level.rawValue)-\(Int(expiry.timeIntervalSince1970))"
  }

  func body(availableCount: Int, now: Date = Date()) -> String {
    guard expiry > now else {
      return "The banked reset expiry time has passed. Refresh to check available resets."
    }
    let expiryText = DisplayFormatters.alertResetDayAndTime(expiry, now: now)

    switch level {
    case .warning:
      if availableCount == 1 {
        return "Your banked reset expires \(expiryText)."
      }
      return "One of your \(availableCount) banked resets expires \(expiryText)."
    case .critical:
      return "Use the reset before \(expiryText) to avoid losing it."
    }
  }
}

enum ResetCreditExpiryPolicy {
  static let warningInterval: TimeInterval = 24 * 60 * 60
  static let criticalInterval: TimeInterval = 60 * 60

  static func alert(
    resetCredits: RateLimitResetCredits?,
    now: Date,
    preferences: Preferences = Preferences()
  ) -> ResetCreditExpiryAlert? {
    guard let expiry = resetCredits?.earliestAvailableExpiry(after: now) else {
      return nil
    }
    return alert(expiry: expiry, now: now, preferences: preferences)
  }

  static func alert(expiry: Date, now: Date, preferences: Preferences) -> ResetCreditExpiryAlert? {
    let remaining = expiry.timeIntervalSince(now)
    guard remaining > 0 else {
      return nil
    }

    if preferences.oneHour, remaining <= criticalInterval {
      return ResetCreditExpiryAlert(level: .critical, expiry: expiry)
    }

    if preferences.oneDay, remaining <= warningInterval {
      return ResetCreditExpiryAlert(level: .warning, expiry: expiry)
    }

    return nil
  }
}
