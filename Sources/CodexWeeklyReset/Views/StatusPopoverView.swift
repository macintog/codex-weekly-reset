import SwiftUI

struct StatusPopoverView: View {
  @ObservedObject var monitor: LimitMonitor
  @ObservedObject var updater: AppUpdater
  @State private var settings = false

  var body: some View {
    VStack(spacing: 16) {
      if settings {
        PreferencesView(monitor: monitor, updater: updater) { settings = false }
      } else {
        TimelineView(.periodic(from: .now, by: 30)) { context in
          overview(now: context.date)
        }
        if monitor.notificationState == .denied { NotificationSettingsLink() }
        Divider()
        HStack(spacing: 12) {
          Button(action: monitor.refreshNow) {
            Label(monitor.isRefreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
          }
          .disabled(monitor.isRefreshing)
          .accessibilityIdentifier("refreshButton")
          .keyboardShortcut("r")
          Spacer()
          Button { settings = true } label: {
            Image(systemName: "gearshape")
              .font(.system(size: 16))
              .overlay(alignment: .topTrailing) {
                if updater.availableUpdate != nil {
                  Circle().fill(.blue).frame(width: 7, height: 7)
                }
              }
              .frame(width: 24, height: 24)
          }
          .buttonStyle(.plain)
          .help(updater.availableUpdate ?? "Settings")
          .accessibilityIdentifier("settingsButton")
          .accessibilityLabel("Settings")
          .keyboardShortcut(",")
          Button("Quit", action: monitor.quit)
            .accessibilityIdentifier("quitButton")
            .keyboardShortcut("q")
        }
      }
    }
    .padding(18)
    .frame(width: 386)
    .modifier(PopoverContentMeasurement())
    .task { await monitor.checkPermissions() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      Task { await monitor.checkPermissions() }
    }
  }

  @ViewBuilder
  private func overview(now: Date) -> some View {
    switch monitor.state {
    case .idle, .loading:
      HStack(spacing: 12) {
        ProgressView().controlSize(.small)
        Text("Checking weekly capacity…").foregroundStyle(.secondary)
      }.frame(height: 84)
    case .ready(let snapshot):
      WeeklyOverviewView(snapshot: snapshot, now: now, preferences: monitor.preferences)
    case .failed(let message):
      UnavailableView(message: message, lastSuccess: monitor.lastSuccess)
    }
  }
}

struct UnavailableView: View {
  let message: String
  let lastSuccess: Date?
  @State private var details = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.largeTitle).foregroundStyle(.orange)
        VStack(alignment: .leading, spacing: 4) {
          Text("Weekly limit unavailable").font(.title3.bold())
          if let lastSuccess {
            Text("Last checked \(DisplayFormatters.reset.string(from: lastSuccess))")
              .accessibilityIdentifier("lastCheckValue")
          } else {
            Text("Check your Codex connection and refresh.")
          }
        }
      }
      DisclosureGroup("Error details", isExpanded: $details) {
        ScrollView {
          Text(message).font(.callout).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("lastErrorValue")
        }.frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
      }.foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct WeeklyOverviewView: View {
  let snapshot: RateLimitSnapshot
  let now: Date
  let preferences: Preferences
  @State private var expanded = false

  var body: some View {
    WeeklyOverviewContent(snapshot: snapshot, now: now, preferences: preferences, expanded: $expanded)
  }
}

struct WeeklyOverviewContent: View {
  let snapshot: RateLimitSnapshot
  let now: Date
  let preferences: Preferences
  @Binding var expanded: Bool
  @Environment(\.colorScheme) private var colorScheme

  private var warningText: Color {
    colorScheme == .dark ? .orange : Color(red: 0.61, green: 0.28, blue: 0.02)
  }

  private var healthyText: Color {
    colorScheme == .dark ? .green : Color(red: 0.02, green: 0.43, blue: 0.25)
  }

  private var creditsAccent: Color {
    Color(nsColor: .systemBlue)
  }

  private var usageSource: UsageSourcePresentation? {
    UsageSourcePresentation.derive(from: snapshot)
  }

  private var creditsState: UsageCreditsState {
    UsageCreditsState(credits: snapshot.credits)
  }

  var body: some View {
    VStack(spacing: 16) {
      HStack(spacing: 22) {
        ZStack {
          LimitRingView(percent: snapshot.remainingPercent, size: 98, lineWidth: 10)
            .accessibilityHidden(true)
          Text(DisplayFormatters.percentage(snapshot.remainingPercent))
            .font(.system(size: 28, weight: .bold, design: .rounded))
            .monospacedDigit()
            .accessibilityIdentifier("weeklyRemainingValue")
            .accessibilityLabel("Weekly remaining")
            .accessibilityValue(DisplayFormatters.percentage(snapshot.remainingPercent))
        }
        VStack(alignment: .leading, spacing: 6) {
          Text("Weekly remaining").font(.system(size: 21, weight: .semibold, design: .rounded))
          heroSupportingStatus
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 6).padding(.vertical, 8)

      Divider()
      HStack(spacing: 12) {
        icon("calendar", color: .blue)
        VStack(alignment: .leading, spacing: 4) {
          Text(snapshot.resetsAt > now ? "Weekly reset" : "Scheduled reset").font(.headline)
          Text(DisplayFormatters.alertResetDayAndTime(snapshot.resetsAt, now: now))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("resetTimeValue")
        }
        Spacer(minLength: 0)
        if let duration = DisplayFormatters.countdown(until: snapshot.resetsAt, now: now) {
          Text(duration).monospacedDigit().font(.headline)
            .accessibilityIdentifier("resetCountdown")
        }
      }
      if snapshot.shortWindow != nil || creditsState.shouldDisplayRow {
        Divider()
        secondaryUsageDetails
      }
      if let credits = snapshot.resetCredits {
        banked(credits)
      }
    }
  }

  // Reserve a consistent two-line height beside the ring so switching between
  // weekly pacing and active usage source never shifts the popover height.
  private var heroSupportingStatus: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 6) {
        Label("Using credits", systemImage: "checkmark.circle.fill")
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
        Text("58% of the week left")
          .lineLimit(1)
      }
      .opacity(0)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 6) {
        if let usageSource {
          Label {
            Text(usageSource.status)
              .foregroundStyle(usageSource.style == .creditsActive ? Color.primary : warningText)
          } icon: {
            Image(systemName: usageSource.symbolName)
              .foregroundStyle(usageSource.style == .creditsActive ? creditsAccent : warningText)
          }
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.9)
          .accessibilityIdentifier("usageSourceStatus")
          .accessibilityLabel("Usage source")
          .accessibilityValue(usageSource.status)

          Text(usageSource.detail)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityIdentifier("usageSourceReason")
        } else if let pace = WeeklyPace(snapshot: snapshot, now: now) {
          let warning = pace.isRunningLow || pace.capacity <= 0
          Label(pace.summary, systemImage: warning ? "gauge.with.dots.needle.67percent" : "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(warning ? warningText : healthyText)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityIdentifier("paceStatus")
            .help("Compares remaining capacity with the fraction of the week left. A gap over 5 percentage points warns of faster use.")
          Text("\(DisplayFormatters.percentage(pace.timeRemaining)) of the week left")
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if snapshot.resetsAt <= now {
          Text("Awaiting updated quota")
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
  }

  private var secondaryUsageDetails: some View {
    let isCreditsActive = usageSource?.isCreditsActive == true
    return VStack(alignment: .leading, spacing: 12) {
      if let short = snapshot.shortWindow {
        HStack(spacing: 12) {
          Image(systemName: "clock")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(short.isExhausted ? warningText : .secondary)
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Text("5-hour limit")
                .font(.headline)
              Spacer(minLength: 4)
              Text("\(DisplayFormatters.percentage(short.remainingPercent)) left")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(short.isExhausted ? warningText : .primary)
                .accessibilityIdentifier("fiveHourRemainingValue")
                .accessibilityLabel("5-hour limit remaining")
                .accessibilityValue(DisplayFormatters.percentage(short.remainingPercent))
            }
            HStack(spacing: 8) {
              let shortResetText = DisplayFormatters.shortWindowResetText(short.resetsAt, now: now)
              Text(shortResetText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("fiveHourResetTimeValue")
                .accessibilityLabel("5-hour limit reset")
                .accessibilityValue(shortResetText)
              Spacer(minLength: 4)
              if let resetDate = short.resetsAt,
                 let countdown = DisplayFormatters.countdown(until: resetDate, now: now) {
                Text(countdown)
                  .monospacedDigit()
                  .foregroundStyle(.secondary)
                  .accessibilityIdentifier("fiveHourResetCountdown")
              }
            }
          }
        }
      }

      if creditsState.shouldDisplayRow {
        HStack(spacing: 12) {
          Image(systemName: "creditcard")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isCreditsActive ? creditsAccent : .secondary)
            .frame(width: 34, height: 24)
            .accessibilityHidden(true)
          HStack(spacing: 6) {
            Text("Credits")
              .font(.headline)
              .foregroundStyle(isCreditsActive ? .primary : .secondary)
            if isCreditsActive {
              Text("· Active")
                .foregroundStyle(creditsAccent)
                .accessibilityHidden(true)
            }
          }
          Spacer(minLength: 4)
          Text(DisplayFormatters.creditBalanceValue(creditsState))
            .font(.headline)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .accessibilityIdentifier("usageCreditBalanceValue")
            .accessibilityLabel("Credit balance")
            .accessibilityValue(DisplayFormatters.creditBalanceAccessible(creditsState))
        }
      }
    }
  }

  private func icon(_ name: String, color: Color) -> some View {
    Image(systemName: name).font(.system(size: 17, weight: .medium))
      .foregroundStyle(color).frame(width: 34, height: 34)
      .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      .accessibilityHidden(true)
  }

  private func banked(_ credits: RateLimitResetCredits) -> some View {
    BankedResetCard(presentation: ResetCreditPresentation(resetCredits: credits, now: now, preferences: preferences),
                    weeklyReset: snapshot.resetsAt, now: now,
                    warningText: warningText, expanded: $expanded)
  }
}

private struct BankedResetCard: View {
  let presentation: ResetCreditPresentation
  let weeklyReset: Date
  let now: Date
  let warningText: Color
  @Binding var expanded: Bool

  private var dates: [Date] { presentation.dates }
  private var before: Bool { dates.first.map { $0 < weeklyReset } ?? false }
  private var tint: Color {
    if presentation.expiryAlert?.level == .critical { return .red }
    return presentation.expiryAlert != nil ? .orange : .purple
  }

  private var deadlineText: Color {
    switch presentation.expiryAlert?.level {
    case .critical: Color(nsColor: .systemRed)
    case .warning: warningText
    case nil: .secondary
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if dates.count > 1 {
        Button { expanded.toggle() } label: {
          HStack {
            heading
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").foregroundStyle(.secondary)
              .rotationEffect(.degrees(expanded ? 180 : 0))
          }
          .frame(minHeight: 24)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bankedDetailsButton")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint(expanded ? "Hide other expirations" : "Show other expirations")
        details
      } else {
        heading
        if let expiry = presentation.firstText {
          Text("Expires " + expiry).foregroundStyle(.secondary)
            .accessibilityIdentifier("resetCreditExpiryValue")
        }
        if before { warning }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    .transaction { $0.animation = nil }
    .onChange(of: dates.count > 1) { _, available in
      if !available { expanded = false }
    }
  }

  private var heading: some View {
    Label {
      Text(presentation.countText).font(.headline)
        .accessibilityIdentifier("resetCreditCountValue")
    } icon: {
      Image(systemName: "ticket.fill").foregroundStyle(tint)
    }
  }

  private var warning: some View {
    Label("Expires before your weekly reset", systemImage: "clock.badge.exclamationmark")
      .font(.callout.weight(.medium))
      .foregroundStyle(deadlineText)
      .accessibilityIdentifier("expiryBeforeReset")
  }

  // Measure the summary and the two dates together. Toggling changes only
  // visibility, keeping the native host and its footer in place.
  private var details: some View {
    ZStack(alignment: .leading) {
      VStack(alignment: .leading, spacing: 6) {
        if let first = presentation.firstText {
          Text("First expires " + first).accessibilityIdentifier("resetCreditExpiryValue")
        }
        if before {
          warning
        } else if let first = dates.first,
                  let remaining = DisplayFormatters.countdown(until: first, now: now) {
          Label("Expires in " + remaining, systemImage: "clock").foregroundStyle(.secondary)
        }
      }
      .opacity(expanded ? 0 : 1)
      .accessibilityHidden(expanded)

      VStack(alignment: .leading, spacing: 6) {
        if let first = presentation.firstText { row(0, first) }
        if let second = presentation.secondText { row(1, second) }
      }
      .opacity(expanded && dates.count == 2 ? 1 : 0)
      .accessibilityHidden(!expanded || dates.count != 2)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .topLeading) {
      // An overlay gets the two-row viewport without affecting its size.
      if expanded && dates.count > 2 {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(dates.indices, id: \.self) { index in
              row(index, DisplayFormatters.alertResetDayAndTime(dates[index], now: now))
            }
          }
        }
      }
    }
  }

  private func row(_ index: Int, _ text: String) -> some View {
    HStack(spacing: 8) {
      Text("#\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
      Text(text).foregroundStyle(index == 0 && presentation.expiryAlert != nil ? deadlineText : Color.primary)
      if dates[index] < weeklyReset {
        Image(systemName: "clock.badge.exclamationmark")
          .foregroundStyle(.secondary)
          .accessibilityLabel("Expires before your weekly reset")
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("bankedDeadline\(index)")
  }
}

struct PopoverContentMeasurement: ViewModifier {
  func body(content: Content) -> some View {
    // Feed the reader directly from the padded content's ideal-height geometry.
    // Do not round-trip through root @State/preferences: the native menu-bar
    // host can retain the reader without propagating that state update to it.
    content
      .fixedSize(horizontal: false, vertical: true)
      .background {
        GeometryReader { geometry in
          PopoverWindowReader(contentSize: geometry.size)
        }
      }
  }
}

struct ResetCreditPresentation: Equatable {
  let countText: String
  let dates: [Date]
  let firstText: String?
  let secondText: String?
  let expiryAlert: ResetCreditExpiryAlert?

  init(resetCredits: RateLimitResetCredits, now: Date = Date(), preferences: Preferences) {
    let count = resetCredits.availableCount
    countText = "\(count) banked \(count == 1 ? "reset" : "resets") available"
    dates = resetCredits.deadlines(after: now)
    firstText = dates.first.map { DisplayFormatters.alertResetDayAndTime($0, now: now) }
    secondText = dates.dropFirst().first.map { DisplayFormatters.alertResetDayAndTime($0, now: now) }
    expiryAlert = dates.first.flatMap {
      ResetCreditExpiryPolicy.alert(expiry: $0, now: now, preferences: preferences)
    }
  }
}
