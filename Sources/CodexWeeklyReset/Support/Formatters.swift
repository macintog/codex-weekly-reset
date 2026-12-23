import Foundation

enum DisplayFormatters {
  static let time: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter
  }()

  static let reset: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
  }()

  static func alertResetDayAndTime(
    _ date: Date,
    now: Date = Date(),
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    bankedResetExpiryDayAndTime(date, now: now, calendar: calendar, locale: locale)
  }

  static func bankedResetExpiryDayAndTime(
    _ date: Date,
    now: Date = Date(),
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    // Foundation reuses equivalent format styles across timeline updates.
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let time = date.formatted(style.hour().minute())
    let day: String
    if calendar.isDate(date, inSameDayAs: now) {
      day = "today"
    } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
              calendar.isDate(date, inSameDayAs: tomorrow) {
      day = "tomorrow"
    } else {
      let sameYear = calendar.component(.era, from: date) == calendar.component(.era, from: now)
        && calendar.component(.year, from: date) == calendar.component(.year, from: now)
      let shortDate = style.weekday(.abbreviated).month(.abbreviated).day()
      day = date.formatted(sameYear ? shortDate : shortDate.year())
    }
    return "\(day) at \(time)"
  }

  static func weeklyResetText(_ date: Date, now: Date = Date()) -> String {
    let prefix = date > now ? "Resets " : "Reset was scheduled "
    return prefix + alertResetDayAndTime(date, now: now)
  }

  static func percentage(_ value: Double) -> String {
    let clamped = min(100, max(0, value))
    if clamped > 0 && clamped < 1 {
      return "<1%"
    }
    return "\(Int(clamped.rounded()))%"
  }

  static func creditBalance(
    _ balance: Decimal,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    if balance > 0, balance < Decimal(string: "0.01")! {
      return "<0.01"
    }

    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = true
    formatter.minimumFractionDigits = 0
    if balance >= 100 {
      formatter.maximumFractionDigits = 0
      formatter.roundingMode = .halfUp
    } else {
      formatter.maximumFractionDigits = 2
      formatter.roundingMode = .halfUp
    }
    return formatter.string(from: NSDecimalNumber(decimal: balance)) ?? "\(balance)"
  }

  static func creditBalanceValue(
    _ state: UsageCreditsState,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    switch state {
    case .unlimited:
      return "Unlimited"
    case .available(let balance):
      return creditBalance(balance, locale: locale)
    case .availableAmountUnknown:
      return "Available"
    case .none:
      return "0"
    case .unknown:
      return "Unavailable"
    }
  }

  static func creditBalanceAccessible(
    _ state: UsageCreditsState,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    switch state {
    case .unlimited:
      return "Unlimited"
    case .available(let balance):
      let formatted = creditBalance(balance, locale: locale)
      let unit = balance == 1 ? "credit" : "credits"
      return "\(formatted) \(unit)"
    case .availableAmountUnknown:
      return "Credits available, amount unavailable"
    case .none:
      return "0 credits"
    case .unknown:
      return "Unavailable"
    }
  }

  static func shortWindowResetText(
    _ date: Date?,
    now: Date = Date(),
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    guard let date else {
      return "Reset time unavailable"
    }
    guard date > now else {
      return "Awaiting update"
    }
    return "Resets " + alertResetDayAndTime(date, now: now, calendar: calendar, locale: locale)
  }

  static func shortWindowTooltipResetText(
    _ date: Date?,
    now: Date = Date(),
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String? {
    guard let date else { return nil }
    guard date > now else { return "Awaiting update" }
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    if calendar.isDate(date, inSameDayAs: now) {
      return "Resets at " + date.formatted(style.hour().minute())
    }
    return "Resets " + alertResetDayAndTime(date, now: now, calendar: calendar, locale: locale)
  }

  static func shortPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path.hasPrefix(home) {
      return "~" + path.dropFirst(home.count)
    }
    return path
  }

  static func sourceLabel(_ source: String) -> String {
    if source.hasPrefix("Fixture:") {
      return "Fixture"
    }

    return shortPath(source)
  }
}
