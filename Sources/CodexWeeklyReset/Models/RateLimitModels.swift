import Foundation

struct RateLimitWindow: Codable, Equatable, Sendable {
  let usedPercent: Double
  let windowDurationMins: Int?
  let resetsAt: TimeInterval?

  var remainingPercent: Double {
    min(100, max(0, 100 - usedPercent))
  }

  var isExhausted: Bool {
    remainingPercent <= 0
  }

  var resetDate: Date? {
    resetsAt.map(Date.init(timeIntervalSince1970:))
  }
}

struct RateLimitCredits: Codable, Equatable, Sendable {
  let hasCredits: Bool?
  let unlimited: Bool?
  let balance: String?

  var parsedBalance: Decimal? {
    Self.parseDecimal(balance)
  }

  static func parseDecimal(_ raw: String?) -> Decimal? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var sawDigit = false
    var sawDot = false
    for scalar in trimmed.unicodeScalars {
      if scalar >= "0" && scalar <= "9" {
        sawDigit = true
      } else if scalar == "." && !sawDot {
        sawDot = true
      } else {
        return nil
      }
    }
    guard sawDigit,
          let value = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")),
          !value.isNaN,
          value >= 0 else {
      return nil
    }
    return value
  }
}

enum UsageCreditsState: Equatable, Sendable {
  case unlimited
  case available(balance: Decimal)
  case availableAmountUnknown
  case none
  case unknown

  init(credits: RateLimitCredits?) {
    guard let credits else {
      self = .unknown
      return
    }

    if credits.unlimited == true {
      if credits.hasCredits == false {
        self = .unknown
      } else {
        self = .unlimited
      }
      return
    }

    let rawBalance = credits.balance?.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasRawBalance = rawBalance.map { !$0.isEmpty } ?? false
    let parsed = credits.parsedBalance

    if credits.hasCredits == true {
      if hasRawBalance {
        if let parsed, parsed > 0 {
          self = .available(balance: parsed)
        } else {
          self = .unknown
        }
      } else {
        self = .availableAmountUnknown
      }
      return
    }

    if credits.hasCredits == false {
      if hasRawBalance {
        if let parsed, parsed == 0 {
          self = .none
        } else {
          self = .unknown
        }
      } else {
        self = .none
      }
      return
    }

    self = .unknown
  }

  var isUsable: Bool {
    switch self {
    case .unlimited, .available, .availableAmountUnknown:
      return true
    case .none, .unknown:
      return false
    }
  }

  var shouldDisplayRow: Bool {
    isUsable
  }
}

struct RateLimitResetCredit: Codable, Equatable, Sendable {
  let id: String?
  let resetType: String?
  let status: String?
  let grantedAt: TimeInterval?
  let expiresAt: TimeInterval?
  let title: String?
  let description: String?

  var grantedDate: Date? {
    grantedAt.map(Date.init(timeIntervalSince1970:))
  }

  var expiryDate: Date? {
    expiresAt.map(Date.init(timeIntervalSince1970:))
  }

  var isAvailable: Bool {
    status == "available"
  }
}

struct RateLimitResetCredits: Codable, Equatable, Sendable {
  let availableCount: Int
  let credits: [RateLimitResetCredit]?

  init(availableCount: Int, credits: [RateLimitResetCredit]? = nil) {
    self.availableCount = availableCount
    self.credits = credits
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    availableCount = try container.decode(Int.self, forKey: .availableCount)
    credits = try container.decodeIfPresent([RateLimitResetCredit].self, forKey: .credits)
  }

  // Keep the server's count intact, but do not let stale expired rows mask
  // the next actionable deadline.
  func earliestAvailableExpiry(after now: Date) -> Date? {
    deadlines(after: now).first
  }

  private enum CodingKeys: String, CodingKey {
    case availableCount
    case credits
  }
}

struct RateLimitBucket: Codable, Equatable, Sendable {
  static let weeklyDurationMins = 7 * 24 * 60
  static let fiveHourDurationMins = 5 * 60

  let limitId: String
  let limitName: String?
  let primary: RateLimitWindow?
  let secondary: RateLimitWindow?
  let credits: RateLimitCredits?
  let planType: String?
  let spendControlReached: Bool?
  let rateLimitReachedType: String?

  var weeklyWindow: RateLimitWindow? {
    if let secondary, secondary.windowDurationMins == Self.weeklyDurationMins {
      return secondary
    }
    if let primary, primary.windowDurationMins == Self.weeklyDurationMins {
      return primary
    }

    // Older app-server versions consistently placed the weekly window in
    // secondary, even when the reported duration was not exactly seven days.
    // Never let an explicitly identified 5-hour window masquerade as weekly.
    if let secondary, secondary.windowDurationMins != Self.fiveHourDurationMins {
      return secondary
    }

    return nil
  }

  var shortWindow: RateLimitWindow? {
    let weekly = weeklyWindow
    if let primary, primary.windowDurationMins == Self.fiveHourDurationMins, primary != weekly {
      return primary
    }
    if let secondary, secondary.windowDurationMins == Self.fiveHourDurationMins, secondary != weekly {
      return secondary
    }
    return nil
  }
}

struct RateLimitsEnvelope: Codable, Equatable, Sendable {
  let ordinaryUsageAllowed: Bool?
  let rateLimits: RateLimitBucket?
  let rateLimitsByLimitId: [String: RateLimitBucket]?
  let rateLimitResetCredits: RateLimitResetCredits?

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    ordinaryUsageAllowed = try fields.decodeIfPresent(Bool.self, forKey: .ordinaryUsageAllowed)
    rateLimits = try fields.decodeIfPresent(RateLimitBucket.self, forKey: .rateLimits)
    rateLimitsByLimitId = try fields.decodeIfPresent([String: RateLimitBucket].self, forKey: .rateLimitsByLimitId)
    // A partial credit response must not turn into a synthetic zero balance.
    struct Balance: Decodable {
      let availableCount: Int?
      let credits: [RateLimitResetCredit]?
    }
    let balance = try fields.decodeIfPresent(Balance.self, forKey: .rateLimitResetCredits)
    rateLimitResetCredits = balance?.availableCount.flatMap {
      $0 >= 0 ? RateLimitResetCredits(availableCount: $0, credits: balance?.credits) : nil
    }
  }
}

struct ShortLimitSnapshot: Codable, Equatable, Sendable {
  let usedPercent: Double
  let remainingPercent: Double
  let windowDurationMins: Int
  let resetsAt: Date?

  var isExhausted: Bool {
    remainingPercent <= 0
  }
}

struct RateLimitSnapshot: Codable, Equatable, Sendable {
  let limitId: String
  let limitName: String?
  let usedPercent: Double
  let remainingPercent: Double
  let windowDurationMins: Int
  let resetsAt: Date
  let checkedAt: Date
  let planType: String?
  let sourcePath: String
  let resetCredits: RateLimitResetCredits?
  let shortWindow: ShortLimitSnapshot?
  let credits: RateLimitCredits?
  let ordinaryUsageAllowed: Bool?
  let spendControlReached: Bool?
  let rateLimitReachedType: String?

  init(
    limitId: String,
    limitName: String?,
    usedPercent: Double,
    remainingPercent: Double,
    windowDurationMins: Int,
    resetsAt: Date,
    checkedAt: Date,
    planType: String?,
    sourcePath: String,
    resetCredits: RateLimitResetCredits?,
    shortWindow: ShortLimitSnapshot? = nil,
    credits: RateLimitCredits? = nil,
    ordinaryUsageAllowed: Bool? = nil,
    spendControlReached: Bool? = nil,
    rateLimitReachedType: String? = nil
  ) {
    self.limitId = limitId
    self.limitName = limitName
    self.usedPercent = usedPercent
    self.remainingPercent = remainingPercent
    self.windowDurationMins = windowDurationMins
    self.resetsAt = resetsAt
    self.checkedAt = checkedAt
    self.planType = planType
    self.sourcePath = sourcePath
    self.resetCredits = resetCredits
    self.shortWindow = shortWindow
    self.credits = credits
    self.ordinaryUsageAllowed = ordinaryUsageAllowed
    self.spendControlReached = spendControlReached
    self.rateLimitReachedType = rateLimitReachedType
  }

  var remainingRounded: Int {
    Int(remainingPercent.rounded())
  }

  var usedRounded: Int {
    Int(usedPercent.rounded())
  }

  func withResetCredits(_ resetCredits: RateLimitResetCredits?) -> RateLimitSnapshot {
    RateLimitSnapshot(
      limitId: limitId,
      limitName: limitName,
      usedPercent: usedPercent,
      remainingPercent: remainingPercent,
      windowDurationMins: windowDurationMins,
      resetsAt: resetsAt,
      checkedAt: checkedAt,
      planType: planType,
      sourcePath: sourcePath,
      resetCredits: resetCredits,
      shortWindow: shortWindow,
      credits: credits,
      ordinaryUsageAllowed: ordinaryUsageAllowed,
      spendControlReached: spendControlReached,
      rateLimitReachedType: rateLimitReachedType
    )
  }

  static func mainCodexWeekly(
    from envelope: RateLimitsEnvelope,
    checkedAt: Date = Date(),
    sourcePath: String
  ) throws -> RateLimitSnapshot {
    let bucket = envelope.rateLimitsByLimitId?["codex"] ?? {
      guard envelope.rateLimits?.limitId == "codex" else {
        return nil
      }
      return envelope.rateLimits
    }()

    guard let bucket else {
      throw RateLimitSelectionError.missingMainCodexBucket
    }

    guard let weekly = bucket.weeklyWindow, let weeklyResetDate = weekly.resetDate else {
      throw RateLimitSelectionError.missingWeeklyWindow
    }

    let shortSnapshot = bucket.shortWindow.map { short in
      ShortLimitSnapshot(
        usedPercent: short.usedPercent,
        remainingPercent: short.remainingPercent,
        windowDurationMins: short.windowDurationMins ?? RateLimitBucket.fiveHourDurationMins,
        resetsAt: short.resetDate
      )
    }

    return RateLimitSnapshot(
      limitId: bucket.limitId,
      limitName: bucket.limitName,
      usedPercent: weekly.usedPercent,
      remainingPercent: weekly.remainingPercent,
      windowDurationMins: weekly.windowDurationMins ?? RateLimitBucket.weeklyDurationMins,
      resetsAt: weeklyResetDate,
      checkedAt: checkedAt,
      planType: bucket.planType,
      sourcePath: sourcePath,
      resetCredits: envelope.rateLimitResetCredits,
      shortWindow: shortSnapshot,
      credits: bucket.credits,
      ordinaryUsageAllowed: envelope.ordinaryUsageAllowed,
      spendControlReached: bucket.spendControlReached,
      rateLimitReachedType: bucket.rateLimitReachedType
    )
  }
}

enum RateLimitSelectionError: LocalizedError, Equatable {
  case missingMainCodexBucket
  case missingWeeklyWindow

  var errorDescription: String? {
    switch self {
    case .missingMainCodexBucket:
      return "The main Codex limit bucket was not returned."
    case .missingWeeklyWindow:
      return "The main Codex bucket did not include a weekly window."
    }
  }
}

enum NotificationPermissionState: String, Codable, Equatable, Sendable {
  case notDetermined
  case denied
  case authorized
  case provisional
  case unknown

  var displayName: String {
    switch self {
    case .notDetermined:
      return "Setting up"
    case .denied:
      return "Denied"
    case .authorized:
      return "Allowed"
    case .provisional:
      return "Provisional"
    case .unknown:
      return "Unknown"
    }
  }

  var allowsDelivery: Bool {
    self == .authorized || self == .provisional
  }
}

enum MonitorState: Equatable {
  case idle
  case loading
  case ready(RateLimitSnapshot)
  case failed(String)

  var snapshot: RateLimitSnapshot? {
    guard case let .ready(snapshot) = self else {
      return nil
    }
    return snapshot
  }
}
