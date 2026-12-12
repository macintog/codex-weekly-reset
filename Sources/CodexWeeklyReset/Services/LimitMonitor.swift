import AppKit
import Combine
import Foundation
import os

@MainActor
final class LimitMonitor: ObservableObject {
  @Published private(set) var state: MonitorState = .idle
  @Published private(set) var isRefreshing = false
  @Published private(set) var notificationState: NotificationPermissionState = .notDetermined
  @Published private(set) var sourcePath = "Resolving"
  @Published private(set) var lastError: String?
  @Published var preferences: Preferences {
    didSet { preferences.save(to: defaults) }
  }
  private let defaults: UserDefaults?
  var isFixture: Bool { configuration.fixturePath != nil || configuration.notificationOverride != nil }
  var lastSuccess: Date? { previousSnapshot?.checkedAt }

  let buildIdentity: BuildIdentity

  private let configuration: AppConfiguration
  private let resolver: CodexExecutableResolver
  private let notifier: UserNotificationManaging
  private let appServerRequestTimeout: TimeInterval
  private let startupRetryDelayNanoseconds: UInt64
  private let logger = Logger(subsystem: "com.macintog.codexweeklyreset", category: "LimitMonitor")

  private var client: CodexAppServerClient?
  private var clientPath: String?
  private var previousSnapshot: RateLimitSnapshot?
  private var handledResetExpiryAlerts: Set<ResetCreditExpiryAlert> = []
  private var pollTask: Task<Void, Never>?
  private var notificationAuthorizationTask: Task<Void, Never>?
  private var hasStarted = false
  private var needsUpdateRefresh = false
  private var isUpdateFollowup = false
  private var wakePending = false

  init(
    configuration: AppConfiguration,
    resolver: CodexExecutableResolver,
    notifier: UserNotificationManaging,
    defaults: UserDefaults? = nil,
    buildIdentity: BuildIdentity = .current,
    appServerRequestTimeout: TimeInterval = 8,
    startupRetryDelayNanoseconds: UInt64 = 250_000_000
  ) {
    self.configuration = configuration
    self.resolver = resolver
    self.notifier = notifier
    self.defaults = defaults
    self.preferences = Preferences.load(from: defaults)
    self.buildIdentity = buildIdentity
    self.appServerRequestTimeout = appServerRequestTimeout
    self.startupRetryDelayNanoseconds = startupRetryDelayNanoseconds
  }

  static func live(configuration: AppConfiguration = .live()) -> LimitMonitor {
    let notifier: UserNotificationManaging
    if let override = configuration.notificationOverride {
      notifier = FixedNotificationService(state: override)
    } else {
      notifier = SystemNotificationService()
    }

    return LimitMonitor(
      configuration: configuration,
      resolver: CodexExecutableResolver(
        configuredPath: configuration.configuredCodexPath,
        includeFallbacks: !configuration.disableCodexFallbacks
      ),
      notifier: notifier,
      defaults: configuration.fixturePath == nil && configuration.notificationOverride == nil ? .standard : nil
    )
  }

  func start() {
    guard !hasStarted else {
      return
    }
    hasStarted = true

    notificationAuthorizationTask = Task { [weak self] in
      await self?.updateNotificationAuthorization()
    }
    Task { [weak self] in
      guard let self else { return }
      await refresh(trigger: .startup)
      startPolling()
    }
  }

  func refreshNow() {
    Task {
      await refresh(trigger: .manual)
    }
  }

  func didWake() async {
    state = .loading
    lastError = nil
    if isRefreshing {
      wakePending = true
      return
    }
    await refresh(trigger: .wake)
  }

  func checkPermissions() async {
    await notificationAuthorizationTask?.value
    let status = await notifier.authorizationStatus()
    if status != notificationState { notificationState = status }
  }

  func sendTest() async throws {
    try await notifier.sendTest()
  }

  func quit() {
    Task {
      await client?.stop()
      NSApplication.shared.terminate(nil)
    }
  }

  deinit { pollTask?.cancel() }

  private func startPolling() {
    pollTask?.cancel()
    let delay = UInt64(configuration.pollInterval * 1_000_000_000)
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: delay)
        } catch {
          return
        }
        await self?.refresh(trigger: .scheduled)
      }
    }
  }

  private func updateNotificationAuthorization() async {
    notificationState = await notifier.authorizationStatus()
    logger.info("Notification authorization status \(self.notificationState.rawValue, privacy: .public)")
    if notificationState == .notDetermined {
      let previousActivationPolicy = NSApp.activationPolicy()
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)

      notificationState = await notifier.requestAuthorization()

      if previousActivationPolicy != .regular {
        NSApp.setActivationPolicy(previousActivationPolicy)
      }

      logger.info("Notification authorization request completed with \(self.notificationState.rawValue, privacy: .public)")
    }
  }

  private func refresh(trigger: RefreshTrigger) async {
    guard !isRefreshing else {
      return
    }

    isRefreshing = true
    if state == .idle {
      state = .loading
    }

    defer {
      isRefreshing = false
      isUpdateFollowup = false
      needsUpdateRefresh = false
      if wakePending {
        wakePending = false
        Task { await didWake() }
      }
    }

    for pass in 0..<2 {
      isUpdateFollowup = pass == 1
      needsUpdateRefresh = false
      do {
        let effectiveTrigger: RefreshTrigger = pass == 0 ? trigger : .update
        let snapshot = try await readSnapshotWithRecovery(trigger: effectiveTrigger)
        if wakePending { return }
        apply(snapshot)
        lastError = nil
        logger.info("Updated weekly remaining \(snapshot.remainingPercent, privacy: .public)")
      } catch {
        if wakePending { return }
        let message = error.localizedDescription
        lastError = message
        logger.error("Refresh failed: \(message, privacy: .public)")
        state = .failed(message)
      }
      if !needsUpdateRefresh { break }
    }
  }

  private func readSnapshotWithRecovery(trigger: RefreshTrigger) async throws -> RateLimitSnapshot {
    do {
      return try await readSnapshot()
    } catch let error as MonitorError {
      guard trigger == .startup || trigger == .wake,
            case .appServerReadFailed = error, !wakePending else {
        throw error
      }

      logger.info("Retrying a transient app-server failure")
      try await Task.sleep(nanoseconds: trigger == .wake ? 2_000_000_000 : startupRetryDelayNanoseconds)
      if wakePending { throw error }
      return try await readSnapshot()
    }
  }

  private func readSnapshot() async throws -> RateLimitSnapshot {
    if let fixturePath = configuration.fixturePath {
      sourcePath = "Fixture"
      return try FixtureRateLimitSource.snapshot(from: fixturePath)
    }

    guard let executable = await resolver.resolve() else {
      sourcePath = "Not found"
      throw MonitorError.codexNotFound
    }

    sourcePath = executable.path

    if client == nil || clientPath != executable.path {
      await client?.stop()

      let newClient = CodexAppServerClient(
        executablePath: executable.path,
        requestTimeout: appServerRequestTimeout
      )
      await newClient.setRateLimitUpdateHandler { [weak self] update in
        Task { @MainActor in
          await self?.handleRateLimitUpdate(update)
        }
      }
      client = newClient
      clientPath = executable.path
    }

    guard let client else {
      throw MonitorError.clientUnavailable
    }

    do {
      let envelope = try await client.readRateLimits()
      return try RateLimitSnapshot.mainCodexWeekly(
        from: envelope,
        sourcePath: executable.path
      )
    } catch {
      logger.warning("Codex app-server read failed: \(error.localizedDescription, privacy: .public)")
      await client.stop()
      self.client = nil
      self.clientPath = nil
      throw MonitorError.appServerReadFailed(error.localizedDescription)
    }
  }

  func handleRateLimitUpdate(_ update: RateLimitUpdate) async {
    // The protocol permits an absent ID, but a named different bucket cannot
    // change this utility's main Codex quota.
    guard update.limitId == nil || update.limitId == "codex" else { return }
    // One follow-up catches updates received during a read. The final read
    // coalesces further notifications, including server echoes, so it cannot
    // recursively trigger reads. A later identical notification is still valid.
    if isRefreshing {
      if !isUpdateFollowup { needsUpdateRefresh = true }
      return
    }
    await refresh(trigger: .update)
  }

  private func apply(_ snapshot: RateLimitSnapshot) {
    let previous = previousSnapshot

    if let previous, let event = LimitNotificationPolicy.event(
      previous: previous, current: snapshot, preferences: preferences
    ) {
      Task {
        await notificationAuthorizationTask?.value
        try? await notifier.notify(event, previous: previous, current: snapshot)
        notificationState = await notifier.authorizationStatus()
      }
    }

    if preferences.grants, let alert = ResetCreditGrantPolicy.alert(previous: previous, current: snapshot) {
      Task {
        await notificationAuthorizationTask?.value
        try? await notifier.notify(alert)
        notificationState = await notifier.authorizationStatus()
      }
    }

    handledResetExpiryAlerts = handledResetExpiryAlerts.filter { $0.expiry > snapshot.checkedAt }
    if let alert = ResetCreditExpiryPolicy.alert(
      resetCredits: snapshot.resetCredits,
      now: snapshot.checkedAt, preferences: preferences
    ), handledResetExpiryAlerts.insert(alert).inserted {
      let availableCount = snapshot.resetCredits?.availableCount ?? 0
      Task {
        await notificationAuthorizationTask?.value
        do {
          try await notifier.notify(alert, availableCount: availableCount)
        } catch {
          handledResetExpiryAlerts.remove(alert)
        }
        notificationState = await notifier.authorizationStatus()
      }
    }

    // Keep the last known balance for grant comparisons only. Never display it
    // or schedule an expiry when the new response omits reset information.
    previousSnapshot = snapshot.withResetCredits(snapshot.resetCredits ?? previous?.resetCredits)
    state = .ready(snapshot)
  }

}

enum RefreshTrigger {
  case wake
  case startup
  case manual
  case scheduled
  case update
}

enum MonitorError: LocalizedError {
  case codexNotFound
  case clientUnavailable
  case appServerReadFailed(String)

  var errorDescription: String? {
    switch self {
    case .codexNotFound:
      return "Codex was not found. Install Codex.app or add codex to PATH."
    case .clientUnavailable:
      return "Codex app-server client was not ready."
    case let .appServerReadFailed(message):
      return "Codex app-server did not return live limits: \(message)"
    }
  }
}
