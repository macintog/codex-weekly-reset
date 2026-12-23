import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
  let state: MonitorState
  let isRefreshing: Bool
  var display: MenuDisplay = .indicator

  private var presentation: MenuBarLimitPresentation {
    MenuBarLimitPresentation(state: state)
  }

  var body: some View {
    Group {
      if let snapshot = state.snapshot {
        let percent = DisplayFormatters.percentage(snapshot.remainingPercent)
        switch display {
        case .indicator: glyph
        case .percentage: Text(percent).monospacedDigit()
        case .both: Label { Text(percent).monospacedDigit() } icon: { glyph }.labelStyle(.titleAndIcon)
        }
      } else if case .failed = state {
        Image(systemName: "exclamationmark.triangle")
      } else {
        Image(systemName: "ellipsis.circle")
      }
    }
      .opacity(isRefreshing ? 0.72 : 1)
      .help(Self.tooltip(for: state, now: Date()))
      .accessibilityIdentifier("menuBarStatusLabel")
      .accessibilityLabel("Codex weekly remaining")
      .accessibilityValue(presentation.accessibilityValue)
  }

  private var glyph: Image { Image(nsImage: MenuBarLimitGlyphImage.image(for: presentation)) }

  static func tooltip(
    for state: MonitorState,
    now: Date,
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let presentation = MenuBarLimitPresentation(state: state)
    guard let snapshot = state.snapshot else { return presentation.accessibilityValue }
    let weekly = "\(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly remaining"
    let reset = DisplayFormatters.countdown(until: snapshot.resetsAt, now: now)
      .map { "Resets in \($0)" } ?? "Awaiting reset"
    var lines = ["\(weekly) · \(reset)"]

    if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
      if let short = snapshot.shortWindow, short.isExhausted,
         let shortReset = DisplayFormatters.shortWindowTooltipResetText(
           short.resetsAt, now: now, calendar: calendar, locale: locale
         ) {
        let shortPhrase = shortReset.hasPrefix("Resets ")
          ? "5-hour limit " + shortReset.prefix(1).lowercased() + shortReset.dropFirst()
          : "5-hour limit · \(shortReset)"
        lines.append("\(usageSource.status) · \(shortPhrase)")
      } else {
        lines.append("\(usageSource.status) · \(usageSource.detail)")
      }
    } else if let short = snapshot.shortWindow {
      lines.append("\(DisplayFormatters.percentage(short.remainingPercent)) of 5-hour limit remaining")
    }

    return lines.joined(separator: "\n")
  }
}

struct MenuBarLimitPresentation: Equatable {
  let band: QuotaIndicatorBand
  let filledCells: Int
  let accessibilityValue: String

  init(state: MonitorState) {
    switch state {
    case .idle, .loading:
      band = .unknown
      filledCells = 0
      accessibilityValue = "Checking"
    case let .ready(snapshot):
      filledCells = QuotaIndicatorSlots.filledSlots(forRemainingPercent: snapshot.remainingPercent)
      band = QuotaIndicatorBand(filledSlots: filledCells)
      let base = "\(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly remaining"
      if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
        accessibilityValue = "\(base). \(usageSource.detail). \(usageSource.status)."
      } else {
        accessibilityValue = base
      }
    case .failed:
      band = .failed
      filledCells = 0
      accessibilityValue = "Unavailable"
    }
  }

}

enum MenuBarLimitGlyphImage {
  // The percentage and tooltip can change without changing any of the nine
  // cells. Keep just the current glyph, drawn at the destination scale.
  @MainActor private static var last: (cells: Int, band: QuotaIndicatorBand, image: NSImage)?

  @MainActor
  static func image(for presentation: MenuBarLimitPresentation) -> NSImage {
    if let last, last.cells == presentation.filledCells, last.band == presentation.band {
      return last.image
    }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      draw(presentation)
      return true
    }
    image.isTemplate = presentation.band == .healthy || presentation.band == .unknown
    last = (presentation.filledCells, presentation.band, image)
    return image
  }

  private static func draw(_ presentation: MenuBarLimitPresentation) {
    let color = color(for: presentation.band)
    let outlineColor = NSColor.labelColor
    let emptyOutlineColor = outlineColor.withAlphaComponent(0.36)
    let cellWidth: CGFloat = 4
    let cellHeight: CGFloat = 3.6
    let slant: CGFloat = 1.05
    let gapX: CGFloat = 1.25
    let gapY: CGFloat = 1.6
    let origin = CGPoint(x: 1.8, y: 2.6)

    for index in 0..<9 {
      let row = index / 3
      let column = index % 3
      let x = origin.x + CGFloat(column) * (cellWidth + gapX)
      let y = origin.y + CGFloat(2 - row) * (cellHeight + gapY)
      let path = cellPath(
        x: x,
        y: y,
        width: cellWidth,
        height: cellHeight,
        slant: slant
      )

      if isFilledCell(index, filledCells: presentation.filledCells) {
        color.setFill()
        path.fill()
        outlineColor.setStroke()
      } else {
        emptyOutlineColor.setStroke()
      }

      path.lineWidth = 0.7
      path.stroke()
    }
  }

  private static func color(for band: QuotaIndicatorBand) -> NSColor {
    switch band {
    case .unknown, .healthy:
      return .labelColor
    case .caution:
      return .systemOrange
    case .alarm, .failed:
      return .systemRed
    }
  }

  static func isFilledCell(_ index: Int, filledCells: Int) -> Bool {
    index >= 9 - filledCells
  }

  private static func cellPath(
    x: CGFloat,
    y: CGFloat,
    width: CGFloat,
    height: CGFloat,
    slant: CGFloat
  ) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: CGPoint(x: x, y: y))
    path.line(to: CGPoint(x: x + width, y: y))
    path.line(to: CGPoint(x: x + width + slant, y: y + height))
    path.line(to: CGPoint(x: x + slant, y: y + height))
    path.close()
    return path
  }
}
