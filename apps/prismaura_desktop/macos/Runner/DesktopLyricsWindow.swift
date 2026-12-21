import Cocoa
import FlutterMacOS

final class DesktopLyricsController: NSObject {
  private var panel: NSPanel?
  private var contentView: DesktopLyricsContentView?
  private weak var channel: FlutterMethodChannel?

  private var locked = false
  private var isPlaying = false
  private var twoLines = true
  private var fontSize: CGFloat = 28
  private var hasCustomPos = false
  private var primaryText = "PrismAura 桌面歌词"
  private var secondaryText = ""

  func register(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "prismaura/desktop_lyrics",
      binaryMessenger: messenger
    )
    self.channel = ch
    ch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "show":
        let x = (args["x"] as? NSNumber)?.doubleValue
        let y = (args["y"] as? NSNumber)?.doubleValue
        let fs = (args["fontSize"] as? NSNumber)?.doubleValue ?? Double(self.fontSize)
        let lk = (args["locked"] as? Bool) ?? self.locked
        let tl = (args["twoLines"] as? Bool) ?? self.twoLines
        self.show(x: x, y: y, fontSize: CGFloat(fs), locked: lk, twoLines: tl)
        result(true)
      case "hide":
        self.hide()
        result(true)
      case "setLocked":
        let lk = (args["locked"] as? Bool) ?? false
        self.setLocked(lk)
        result(true)
      case "setFontSize":
        let fs = (args["fontSize"] as? NSNumber)?.doubleValue ?? Double(self.fontSize)
        self.setFontSize(CGFloat(fs))
        result(true)
      case "updateLyric":
        let primary = (args["primary"] as? String) ?? ""
        let secondary = (args["secondary"] as? String) ?? ""
        let playing = (args["isPlaying"] as? Bool) ?? self.isPlaying
        let tl = (args["twoLines"] as? Bool) ?? self.twoLines
        self.updateLyric(primary: primary, secondary: secondary, isPlaying: playing, twoLines: tl)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func ensurePanel() {
    if panel != nil { return }
    let rect = NSRect(x: 0, y: 0, width: 780, height: 136)
    let p = NSPanel(
      contentRect: rect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.isMovableByWindowBackground = false

    let view = DesktopLyricsContentView(frame: rect)
    view.onAction = { [weak self] action in
      guard let self = self else { return }
      if action == "lock" {
        self.setLocked(true)
        self.channel?.invokeMethod("onAction", arguments: ["action": "lock", "locked": true])
      } else if action == "close" {
        self.hide()
        self.channel?.invokeMethod("onAction", arguments: ["action": "close"])
      } else {
        self.channel?.invokeMethod("onAction", arguments: ["action": action])
      }
    }
    view.onPositionChanged = { [weak self] origin in
      guard let self = self else { return }
      self.hasCustomPos = true
      self.channel?.invokeMethod(
        "onAction",
        arguments: ["action": "position", "x": Double(origin.x), "y": Double(origin.y)]
      )
    }

    p.contentView = view
    self.panel = p
    self.contentView = view
  }

  private func desiredSize() -> NSSize {
    let w = min(max(fontSize * 27.0, 620), 1080)
    let line1 = fontSize * 1.55
    let line2 = twoLines ? fontSize * 1.1 : 0
    let h = 44 + line1 + line2 + 14
    return NSSize(width: w, height: h)
  }

  func show(x: Double?, y: Double?, fontSize: CGFloat, locked: Bool, twoLines: Bool) {
    self.fontSize = min(max(fontSize, 18), 48)
    self.locked = locked
    self.twoLines = twoLines
    ensurePanel()
    guard let panel = panel, let view = contentView else { return }

    let size = desiredSize()
    var origin = panel.frame.origin
    if let x = x, let y = y {
      hasCustomPos = true
      origin = NSPoint(x: x, y: y)
    } else if !hasCustomPos, let screen = NSScreen.main {
      let vf = screen.visibleFrame
      origin = NSPoint(
        x: vf.origin.x + (vf.width - size.width) / 2.0,
        y: vf.origin.y + 36.0
      )
    }
    panel.setFrame(NSRect(origin: origin, size: size), display: true)
    panel.ignoresMouseEvents = locked
    view.update(
      primary: primaryText,
      secondary: secondaryText,
      isPlaying: isPlaying,
      twoLines: twoLines,
      fontSize: self.fontSize,
      locked: locked
    )
    panel.orderFrontRegardless()
  }

  func hide() {
    panel?.orderOut(nil)
  }

  func setLocked(_ locked: Bool) {
    self.locked = locked
    panel?.ignoresMouseEvents = locked
    contentView?.setLocked(locked)
  }

  func setFontSize(_ fontSize: CGFloat) {
    self.fontSize = min(max(fontSize, 18), 48)
    guard let panel = panel, let view = contentView else { return }
    let size = desiredSize()
    let oldFrame = panel.frame
    let newOrigin = NSPoint(
      x: oldFrame.midX - size.width / 2.0,
      y: oldFrame.origin.y
    )
    panel.setFrame(NSRect(origin: newOrigin, size: size), display: true)
    view.update(
      primary: primaryText,
      secondary: secondaryText,
      isPlaying: isPlaying,
      twoLines: twoLines,
      fontSize: self.fontSize,
      locked: locked
    )
  }

  func updateLyric(primary: String, secondary: String, isPlaying: Bool, twoLines: Bool) {
    self.primaryText = primary.isEmpty ? "PrismAura" : primary
    self.secondaryText = secondary
    self.isPlaying = isPlaying
    self.twoLines = twoLines
    guard let view = contentView else { return }
    view.update(
      primary: primaryText,
      secondary: secondaryText,
      isPlaying: isPlaying,
      twoLines: twoLines,
      fontSize: fontSize,
      locked: locked
    )
  }
}

private final class DesktopLyricsContentView: NSView {
  struct ButtonSpec {
    let action: String
    let label: String
    let rect: NSRect
  }

  var onAction: ((String) -> Void)?
  var onPositionChanged: ((NSPoint) -> Void)?

  private var primaryText = "PrismAura 桌面歌词"
  private var secondaryText = ""
  private var isPlaying = false
  private var twoLines = true
  private var fontSize: CGFloat = 28
  private var locked = false
  private var hovered = false
  private var hoveredButtonIndex = -1
  private var buttons: [ButtonSpec] = []
  private var trackingArea: NSTrackingArea?

  override var isFlipped: Bool { true }

  func setLocked(_ locked: Bool) {
    self.locked = locked
    if locked {
      hovered = false
      hoveredButtonIndex = -1
    }
    needsDisplay = true
  }

  func update(
    primary: String,
    secondary: String,
    isPlaying: Bool,
    twoLines: Bool,
    fontSize: CGFloat,
    locked: Bool
  ) {
    self.primaryText = primary
    self.secondaryText = secondary
    self.isPlaying = isPlaying
    self.twoLines = twoLines
    self.fontSize = fontSize
    self.locked = locked
    rebuildButtons()
    needsDisplay = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
    rebuildButtons()
  }

  private func rebuildButtons() {
    buttons.removeAll()
    let btnW: CGFloat = 30
    let btnH: CGFloat = 24
    let gap: CGFloat = 6
    let specs: [(String, String)] = [
      ("prev", "⏮"),
      ("toggle_play", isPlaying ? "⏸" : "▶"),
      ("next", "⏭"),
      ("font_smaller", "A-"),
      ("font_larger", "A+"),
      ("lock", "🔒"),
      ("close", "✕"),
    ]
    let totalW = CGFloat(specs.count) * btnW + CGFloat(specs.count - 1) * gap
    var x = (bounds.width - totalW) / 2.0
    for (action, label) in specs {
      buttons.append(ButtonSpec(action: action, label: label, rect: NSRect(x: x, y: 8, width: btnW, height: btnH)))
      x += btnW + gap
    }
  }

  private func hitButton(at point: NSPoint) -> Int {
    guard !locked, hovered else { return -1 }
    for (i, b) in buttons.enumerated() {
      if b.rect.contains(point) { return i }
    }
    return -1
  }

  override func mouseEntered(with event: NSEvent) {
    guard !locked else { return }
    hovered = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    hoveredButtonIndex = -1
    needsDisplay = true
  }

  override func mouseMoved(with event: NSEvent) {
    guard !locked else { return }
    let pt = convert(event.locationInWindow, from: nil)
    let idx = hitButton(at: pt)
    if idx != hoveredButtonIndex {
      hoveredButtonIndex = idx
      needsDisplay = true
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard !locked else { return }
    let pt = convert(event.locationInWindow, from: nil)
    let idx = hitButton(at: pt)
    if idx >= 0 {
      onAction?(buttons[idx].action)
      return
    }
    window?.performDrag(with: event)
    if let origin = window?.frame.origin {
      onPositionChanged?(origin)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.clear.setFill()
    dirtyRect.fill()

    if !locked && hovered {
      let bgRect = bounds.insetBy(dx: 2, dy: 2)
      let path = NSBezierPath(roundedRect: bgRect, xRadius: 16, yRadius: 16)
      NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 0.62).setFill()
      path.fill()
      NSColor(calibratedWhite: 1.0, alpha: 0.28).setStroke()
      path.lineWidth = 1
      path.stroke()

      let para = NSMutableParagraphStyle()
      para.alignment = .center
      let btnFont = NSFont.systemFont(ofSize: 12, weight: .medium)
      for (i, b) in buttons.enumerated() {
        if i == hoveredButtonIndex {
          let pill = NSBezierPath(roundedRect: b.rect, xRadius: 6, yRadius: 6)
          NSColor(calibratedWhite: 1.0, alpha: 0.25).setFill()
          pill.fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [
          .font: btnFont,
          .foregroundColor: NSColor(calibratedWhite: 0.96, alpha: 0.95),
          .paragraphStyle: para,
        ]
        let str = NSAttributedString(string: b.label, attributes: attrs)
        str.draw(in: NSRect(x: b.rect.minX, y: b.rect.minY + 4, width: b.rect.width, height: b.rect.height - 4))
      }
    }

    let padX: CGFloat = 20
    let contentW = bounds.width - padX * 2
    let primaryY: CGFloat = 38
    let primaryH = fontSize * 1.45

    drawOutlinedLine(
      primaryText,
      in: NSRect(x: padX, y: primaryY, width: contentW, height: primaryH),
      font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
      fillColor: NSColor(calibratedRed: 0.99, green: 0.95, blue: 0.85, alpha: 1.0),
      strokeWidth: -3.5
    )

    if twoLines && !secondaryText.isEmpty {
      let secSize = max(14, fontSize * 0.64)
      drawOutlinedLine(
        secondaryText,
        in: NSRect(x: padX, y: primaryY + primaryH + 2, width: contentW, height: secSize * 1.45),
        font: NSFont.systemFont(ofSize: secSize, weight: .regular),
        fillColor: NSColor(calibratedWhite: 0.93, alpha: 0.94),
        strokeWidth: -2.8
      )
    }
  }

  private func drawOutlinedLine(
    _ text: String,
    in rect: NSRect,
    font: NSFont,
    fillColor: NSColor,
    strokeWidth: CGFloat
  ) {
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    para.lineBreakMode = .byTruncatingTail

    let shadow = NSShadow()
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.68)
    shadow.shadowOffset = NSSize(width: 0, height: -1.5)
    shadow.shadowBlurRadius = 4

    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: fillColor,
      .strokeColor: NSColor(calibratedRed: 0.06, green: 0.06, blue: 0.08, alpha: 0.9),
      .strokeWidth: strokeWidth,
      .paragraphStyle: para,
      .shadow: shadow,
    ]
    NSAttributedString(string: text, attributes: attrs).draw(in: rect)
  }
}
