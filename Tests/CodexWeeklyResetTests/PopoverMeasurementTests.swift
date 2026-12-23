import AppKit
import SwiftUI
import XCTest
@testable import CodexWeeklyReset

final class PopoverMeasurementTests: XCTestCase {
  @Observable fileprivate final class Disclosure {
    var expanded = false
  }

  @MainActor
  func testDisclosureDoesNotResizeTheMeasuredPopover() async throws {
    _ = NSApplication.shared
    let now = Date(timeIntervalSince1970: 1_797_114_600)
    for count in [2, 3, 24] {
      let credits = (0..<count).map { index in
        RateLimitResetCredit(id: String(index), resetType: nil, status: "available", grantedAt: nil,
          expiresAt: now.timeIntervalSince1970 + (count == 2 ? 720 : 710_000) + Double(index * 86_400),
          title: nil, description: nil)
      }
      let snapshot = RateLimitSnapshot(limitId: "codex", limitName: nil, usedPercent: 31,
        remainingPercent: 69, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(572_400),
        checkedAt: now, planType: nil, sourcePath: "Fixture",
        resetCredits: RateLimitResetCredits(availableCount: count, credits: credits))
      @Bindable var disclosure = Disclosure()
      let host = NSHostingView(rootView: WeeklyOverviewContent(
        snapshot: snapshot, now: now, preferences: Preferences(), expanded: $disclosure.expanded
      ).padding(18).frame(width: 386).modifier(PopoverContentMeasurement()))
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 386, height: 420),
                            styleMask: .borderless, backing: .buffered, defer: false)
      window.contentView = host
      defer { window.contentView = nil }
      var baseline: CGSize?
      var collapsedPixels: Data?
      for iteration in 0..<12 {
        disclosure.expanded = !iteration.isMultiple(of: 2)
        await withCheckedContinuation { continuation in
          DispatchQueue.main.async { continuation.resume() }
        }
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let measured = try XCTUnwrap(findReader(in: host)?.measuredContentSize)
        if baseline == nil { baseline = measured }
        XCTAssertEqual(measured.width, 386)
        XCTAssertEqual(measured, baseline, "Disclosure changed the host size with \(count) deadlines")
        if iteration < 2 {
          let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
          host.cacheDisplay(in: host.bounds, to: rep)
          let pixels = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
          if iteration == 0 { collapsedPixels = pixels }
          else { XCTAssertNotEqual(pixels, collapsedPixels, "The disclosure must actually change the rendered content") }
        }
      }
    }
  }

  @MainActor
  func testUsageSourceTransitionsDoNotResizeTheMeasuredPopover() async throws {
    _ = NSApplication.shared
    let now = Date(timeIntervalSince1970: 1_797_114_600)
    let banked = RateLimitResetCredits(
      availableCount: 1,
      credits: [
        RateLimitResetCredit(
          id: "1", resetType: "codexRateLimits", status: "available", grantedAt: nil,
          expiresAt: now.timeIntervalSince1970 + 180_000, title: nil, description: nil
        )
      ]
    )
    let balance = RateLimitCredits(hasCredits: true, unlimited: false, balance: "40224.7993550000")
    func makeSnapshot(
      weeklyRemaining: Double,
      shortRemaining: Double,
      shortResetOffset: TimeInterval? = 4_320,
      ordinaryAllowed: Bool?,
      spendControl: Bool? = false,
      reachedType: String? = nil
    ) -> RateLimitSnapshot {
      RateLimitSnapshot(
        limitId: "codex", limitName: nil,
        usedPercent: 100 - weeklyRemaining, remainingPercent: weeklyRemaining,
        windowDurationMins: 10080, resetsAt: now.addingTimeInterval(302_400),
        checkedAt: now, planType: "plus", sourcePath: "Fixture", resetCredits: banked,
        shortWindow: ShortLimitSnapshot(
          usedPercent: 100 - shortRemaining, remainingPercent: shortRemaining,
          windowDurationMins: 300,
          resetsAt: shortResetOffset.map { now.addingTimeInterval($0) }
        ),
        credits: balance,
        ordinaryUsageAllowed: ordinaryAllowed,
        spendControlReached: spendControl,
        rateLimitReachedType: reachedType
      )
    }

    let states: [RateLimitSnapshot] = [
      makeSnapshot(weeklyRemaining: 64, shortRemaining: 72, ordinaryAllowed: true),
      makeSnapshot(weeklyRemaining: 6, shortRemaining: 30, ordinaryAllowed: true),
      makeSnapshot(weeklyRemaining: 6, shortRemaining: 0, ordinaryAllowed: false, reachedType: "rate_limit_reached"),
      makeSnapshot(weeklyRemaining: 0, shortRemaining: 40, ordinaryAllowed: false, reachedType: "rate_limit_reached"),
      makeSnapshot(weeklyRemaining: 0, shortRemaining: 0, ordinaryAllowed: false, reachedType: "rate_limit_reached"),
      makeSnapshot(weeklyRemaining: 6, shortRemaining: 0, shortResetOffset: -60, ordinaryAllowed: false, reachedType: "rate_limit_reached"),
      makeSnapshot(weeklyRemaining: 6, shortRemaining: 0, shortResetOffset: nil, ordinaryAllowed: false, spendControl: true),
      makeSnapshot(weeklyRemaining: 6, shortRemaining: 0, ordinaryAllowed: nil)
    ]

    let host = NSHostingView(rootView: WeeklyOverviewView(
      snapshot: states[0], now: now, preferences: Preferences()
    ).padding(18).frame(width: 386).modifier(PopoverContentMeasurement()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 386, height: 520),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    var baseline: CGSize?
    for (index, state) in states.enumerated() {
      host.rootView = WeeklyOverviewView(
        snapshot: state, now: now, preferences: Preferences()
      ).padding(18).frame(width: 386).modifier(PopoverContentMeasurement())
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      host.frame.size = host.fittingSize
      host.layoutSubtreeIfNeeded()
      let measured = try XCTUnwrap(findReader(in: host)?.measuredContentSize)
      if baseline == nil { baseline = measured }
      XCTAssertEqual(measured.width, 386, accuracy: 0.5)
      XCTAssertLessThan(measured.height, 620)
      XCTAssertEqual(measured.height, baseline!.height, accuracy: 0.5,
                     "Usage source state \(index) changed the popover height")
    }
  }

  @MainActor
  func testContentSizeUsesNativeFrameOverrideForPlacement() {
    _ = NSApplication.shared
    let window = PlacementTestWindow(
      contentRect: NSRect(x: 20, y: 20, width: 386, height: 574),
      styleMask: .borderless, backing: .buffered, defer: false
    )
    window.nativeOriginForTest = NSPoint(x: 120, y: 200)
    window.setContentSize(NSSize(width: 386, height: 371))
    XCTAssertEqual(window.frame.origin, NSPoint(x: 120, y: 200),
                   "AppKit must dispatch through the host's frame override")
    XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size,
                   NSSize(width: 386, height: 371))
  }

  @MainActor
  func testMeasurementExcludesOversizedNativeProposalAndTracksContentChanges() async throws {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: specimen(height: 335))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 386, height: 574),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    for height in [CGFloat(335), 420, 300, 335] {
      host.rootView = specimen(height: height)
      host.frame = NSRect(x: 0, y: 0, width: 386, height: 574)
      host.layoutSubtreeIfNeeded()
      await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
      }
      host.layoutSubtreeIfNeeded()
      let reader = try XCTUnwrap(findReader(in: host))
      let size = try XCTUnwrap(reader.measuredContentSize)
      XCTAssertEqual(size.width, 386, accuracy: 0.5)
      XCTAssertEqual(size.height, height + 36, accuracy: 0.5,
                     "Measure app padding once, excluding native flexible space")
    }
  }

  @MainActor
  private func findReader(in view: NSView) -> WindowReportingView? {
    if let reader = view as? WindowReportingView { return reader }
    return view.subviews.lazy.compactMap { self.findReader(in: $0) }.first
  }

  @MainActor
  private func specimen(height: CGFloat) -> some View {
    Color.clear.frame(height: height)
      .padding(18)
      .frame(width: 386)
      .modifier(PopoverContentMeasurement())
      // Model the flexible wrapper in the native menu-bar host.
      .frame(maxHeight: .infinity)
  }
}

@MainActor
private final class PlacementTestWindow: NSWindow {
  var nativeOriginForTest: NSPoint?

  override func setFrame(_ frameRect: NSRect, display flag: Bool) {
    var frame = frameRect
    if let nativeOriginForTest { frame.origin = nativeOriginForTest }
    super.setFrame(frame, display: flag)
  }
}
