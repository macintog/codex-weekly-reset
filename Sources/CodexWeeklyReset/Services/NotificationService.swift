import Foundation
import OSLog
import UserNotifications

protocol UserNotificationManaging {
  func sendTest() async throws
  func authorizationStatus() async -> NotificationPermissionState
  func requestAuthorization() async -> NotificationPermissionState
  func notify(_ event: LimitNotificationEvent, previous: RateLimitSnapshot, current: RateLimitSnapshot) async throws
  func notify(_ alert: ResetCreditGrantAlert) async throws
  func notify(_ alert: ResetCreditExpiryAlert, availableCount: Int) async throws
}

final class SystemNotificationService: NSObject, UserNotificationManaging {
  private var sound: UNNotificationSound? {
    Preferences.load(from: .standard).sound ? .default : nil
  }

  func sendTest() async throws {
    try await requireAuthorization()
    let content = UNMutableNotificationContent()
    content.title = "Codex Weekly Reset"
    content.body = "Test notification. Your alerts are set up."
    content.sound = sound
    try await center.add(UNNotificationRequest(identifier: "weekly-test", content: content, trigger: nil))
  }

  private let center: UNUserNotificationCenter
  private let launchIdentifier: String
  private let logger = Logger(subsystem: "com.macintog.codexweeklyreset", category: "Notifications")

  init(
    center: UNUserNotificationCenter = .current(),
    launchIdentifier: String = UUID().uuidString
  ) {
    self.center = center
    self.launchIdentifier = launchIdentifier
    super.init()
    center.delegate = self
  }

  func authorizationStatus() async -> NotificationPermissionState {
    let settings = await notificationSettings()
    return NotificationPermissionState(settings.authorizationStatus)
  }

  func requestAuthorization() async -> NotificationPermissionState {
    do {
      _ = try await center.requestAuthorization(options: [.alert, .sound])
    } catch {
      return await authorizationStatus()
    }
    return await authorizationStatus()
  }

  func notify(_ event: LimitNotificationEvent, previous: RateLimitSnapshot, current: RateLimitSnapshot) async throws {
    try await requireAuthorization()

    let content = UNMutableNotificationContent()
    content.title = event.title
    content.body = event.body(previous: previous, current: current)
    content.sound = sound

    let request = UNNotificationRequest(
      identifier: "codex-weekly-reset-\(event.rawValue)-\(Int(current.checkedAt.timeIntervalSince1970))",
      content: content,
      trigger: nil
    )

    try await center.add(request)
  }

  func notify(_ alert: ResetCreditExpiryAlert, availableCount: Int) async throws {
    try await requireAuthorization()
    let now = Date()
    guard alert.expiry > now else { return }

    let content = UNMutableNotificationContent()
    content.body = alert.body(availableCount: availableCount, now: now)
    content.sound = sound

    let request = UNNotificationRequest(
      identifier: Self.resetExpiryRequestIdentifier(
        for: alert,
        launchIdentifier: launchIdentifier
      ),
      content: content,
      trigger: nil
    )

    try await center.add(request)
    logger.info("Submitted reset-expiry alert \(alert.level.rawValue, privacy: .public) for this launch")
  }

  func notify(_ alert: ResetCreditGrantAlert) async throws {
    try await requireAuthorization()

    let content = UNMutableNotificationContent()
    content.title = alert.title
    content.body = alert.body
    content.sound = sound

    let request = UNNotificationRequest(
      identifier: alert.notificationIdentifier,
      content: content,
      trigger: nil
    )

    try await center.add(request)
    logger.info("Submitted notification for \(alert.newlyAvailableCount) newly available reset credits")
  }

  static func resetExpiryRequestIdentifier(
    for alert: ResetCreditExpiryAlert,
    launchIdentifier: String
  ) -> String {
    "\(alert.notificationIdentifier)-launch-\(launchIdentifier)"
  }

  private func requireAuthorization() async throws {
    guard await authorizationStatus().allowsDelivery else {
      throw NotificationDeliveryError.notAuthorized
    }
  }

  private func notificationSettings() async -> UNNotificationSettings {
    await withCheckedContinuation { continuation in
      center.getNotificationSettings { settings in
        continuation.resume(returning: settings)
      }
    }
  }
}

private enum NotificationDeliveryError: Error {
  case notAuthorized
}

extension SystemNotificationService: UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
  }
}

struct FixedNotificationService: UserNotificationManaging {
  func sendTest() async throws { throw NotificationDeliveryError.notAuthorized }
  let state: NotificationPermissionState

  func authorizationStatus() async -> NotificationPermissionState {
    state
  }

  func requestAuthorization() async -> NotificationPermissionState {
    state
  }

  func notify(_ event: LimitNotificationEvent, previous: RateLimitSnapshot, current: RateLimitSnapshot) async throws {}

  func notify(_ alert: ResetCreditGrantAlert) async throws {}

  func notify(_ alert: ResetCreditExpiryAlert, availableCount: Int) async throws {}
}

private extension NotificationPermissionState {
  init(_ status: UNAuthorizationStatus) {
    switch status {
    case .notDetermined:
      self = .notDetermined
    case .denied:
      self = .denied
    case .authorized:
      self = .authorized
    case .provisional:
      self = .provisional
    @unknown default:
      self = .unknown
    }
  }
}
