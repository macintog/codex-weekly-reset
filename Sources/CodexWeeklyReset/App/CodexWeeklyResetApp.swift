import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var wakeObserver: NSObjectProtocol?
  private var tooltipUpdates: AnyCancellable?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    AppServices.monitor.start()
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in await AppServices.monitor.didWake() }
    }
    PopoverDiagnostics.record("launch")
    let clock = Timer.publish(every: 30, tolerance: 3, on: .main, in: .common).autoconnect().prepend(Date())
    tooltipUpdates = AppServices.monitor.$state
      .combineLatest(AppServices.monitor.$preferences.map(\.display).removeDuplicates(), clock)
      .receive(on: DispatchQueue.main)
      .sink { state, _, _ in
        PopoverAnchorController.shared.updateTooltip(MenuBarStatusLabel.tooltip(for: state, now: Date()))
      }
  }
}

@MainActor
enum AppServices {
  static let monitor = LimitMonitor.live()
  static let updater = AppUpdater(startingUpdater: !monitor.isFixture)
}

@MainActor
@main
struct CodexWeeklyResetApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var monitor: LimitMonitor
  @StateObject private var updater: AppUpdater

  init() {
    let monitor = AppServices.monitor
    let updater = AppServices.updater
    _monitor = StateObject(wrappedValue: monitor)
    _updater = StateObject(wrappedValue: updater)
  }

  var body: some Scene {
    MenuBarExtra {
      StatusPopoverView(monitor: monitor, updater: updater)
    } label: {
      MenuBarStatusLabel(state: monitor.state, isRefreshing: monitor.isRefreshing, display: monitor.preferences.display)
    }
    .menuBarExtraStyle(.window)
  }
}
