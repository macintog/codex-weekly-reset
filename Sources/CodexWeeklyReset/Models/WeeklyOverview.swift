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
    if capacity <= 0 { return "Limit reached" }
    return isRunningLow ? "Using quota quickly" : "On pace"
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
