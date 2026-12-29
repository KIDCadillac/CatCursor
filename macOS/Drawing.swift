import AppKit
import JavaScriptCore

// The VM has no host callbacks, file access, DOM or network APIs.
final class Motion {
  private let vm = JSContext()!
  private var update: JSValue!
  private var ball: JSValue!
  private var error: String?

  init() {
    vm.exceptionHandler = { [weak self] _, value in self?.error = value?.toString() }
    for name in ["animals", "yarn", "Geometry"] {
      guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
        let source = try? String(contentsOf: url, encoding: .utf8)
      else {
        error = localized("缺少资源 ", "Missing resource ") + name
        return
      }
      vm.evaluateScript(source)
    }
    update = vm.objectForKeyedSubscript("updatePet")
    ball = vm.objectForKeyedSubscript("ballFrame")
  }

  func reset() { vm.evaluateScript("reset()") }

  // Copy while the typed-array pointer is valid, before making another VM call.
  private func paths(_ result: JSValue?) throws -> [Double] {
    guard error == nil, let result, result.isObject,
      let ref = JSValueToObject(vm.jsGlobalContextRef, result.jsValueRef, nil),
      JSValueGetTypedArrayType(vm.jsGlobalContextRef, ref, nil) == kJSTypedArrayTypeFloat64Array,
      case let capacity = JSObjectGetTypedArrayLength(vm.jsGlobalContextRef, ref, nil),
      capacity >= 5,
      let bytes = JSObjectGetTypedArrayBytesPtr(vm.jsGlobalContextRef, ref, nil)
    else {
      throw NSError(
        domain: "Motion", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey: error ?? localized("动画数据无效", "Invalid animation data")
        ])
    }
    let start = bytes.assumingMemoryBound(to: Double.self)
    guard start[0] >= 5 && start[0] <= Double(capacity) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return Array(UnsafeBufferPointer(start: start, count: Int(start[0])))
  }

  func next(_ args: [Any]) throws -> ([Double], [Double]) {
    let pet = try paths(update?.call(withArguments: args))
    return (pet, try paths(ball?.call(withArguments: [])))
  }
}

// A window spanning a Retina and a non-Retina screen can briefly show a
// second copy of its backing store. Keep each backing store on one display.
final class DisplayOverlay {
  let display: NSScreen
  let frame: NSRect
  let panel: NSPanel
  let ball: NSPanel
  let body: Drawing
  let wool: Drawing

  init(frame: NSRect, display: NSScreen) {
    self.display = display
    self.frame = frame
    let size = NSSize(width: min(300, frame.width), height: min(300, frame.height))
    let rect = NSRect(origin: frame.origin, size: size)
    panel = overlay(rect, level: -2)
    ball = overlay(rect, level: -1)
    body = Drawing(frame: NSRect(origin: .zero, size: size))
    wool = Drawing(frame: NSRect(origin: .zero, size: size))
    panel.contentView = body
    ball.contentView = wool
  }

  func hide() {
    panel.orderOut(nil)
    ball.orderOut(nil)
  }

  func show(_ commands: [Double], in view: Drawing, on window: NSPanel, desktop: NSRect) {
    guard commands.count > 5 else {
      if window.isVisible { window.orderOut(nil) }
      return
    }
    let canvas = NSRect(x: desktop.minX + commands[1] - 150,
                        y: desktop.maxY - commands[2] - 110, width: 300, height: 300)
    guard frame.intersects(canvas) else {
      if window.isVisible { window.orderOut(nil) }
      return
    }
    // Keep the window size stable. Shift the flipped drawing inside it at an edge.
    let current = window.frame
    let origin = NSPoint(
      x: max(frame.minX, min(canvas.minX, frame.maxX - current.width)),
      y: max(frame.minY, min(canvas.minY, frame.maxY - current.height)))
    if origin != current.origin { window.setFrameOrigin(origin) }
    view.offset = NSPoint(x: canvas.minX - origin.x, y: origin.y + current.height - canvas.maxY)
    view.commands = commands
    view.needsDisplay = true
    if !window.isVisible {
      // Replace the previous crossing's pixels before making this slice visible.
      view.displayIfNeeded()
      window.orderFrontRegardless()
    }
  }
}

final class Drawing: NSView {
  var offset = NSPoint.zero
  var commands = [Double]()
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let g = NSGraphicsContext.current?.cgContext else { return }
    g.clear(dirtyRect)
    render(g)
  }

  // The geometry producer and this decoder share a fixed command format.
  func render(_ g: CGContext) {
    g.saveGState()
    defer { g.restoreGState() }
    g.translateBy(x: offset.x, y: offset.y)
    g.clip(to: CGRect(x: 0, y: 0, width: 300, height: 300))
    g.setLineCap(.round)
    g.setLineJoin(.round)
    var path = CGMutablePath()
    var i = 5
    func read() -> CGFloat {
      defer { i += 1 }
      return CGFloat(commands[i])
    }
    func point() -> CGPoint { CGPoint(x: read(), y: read()) }
    func paint(_ stroke: Bool) {
      let rgb = Int(read())
      let alpha = read()
      let r = CGFloat(rgb >> 16 & 255) / 255
      let b = CGFloat(rgb & 255) / 255
      let green = CGFloat(rgb >> 8 & 255) / 255
      if stroke {
        g.setStrokeColor(red: r, green: green, blue: b, alpha: alpha)
      } else {
        g.setFillColor(red: r, green: green, blue: b, alpha: alpha)
      }
    }
    while i < commands.count {
      switch read() {
      case 1: g.saveGState()
      case 2: g.restoreGState()
      case 3: g.translateBy(x: read(), y: read())
      case 4: g.scaleBy(x: read(), y: read())
      case 5: g.rotate(by: read())
      case 6:
        g.concatenate(
          CGAffineTransform(a: read(), b: read(), c: read(), d: read(), tx: read(), ty: read()))
      case 7: path = CGMutablePath()
      case 8: path.move(to: point())
      case 9: path.addLine(to: point())
      case 10: path.closeSubpath()
      case 11:
        let control = point()
        path.addQuadCurve(to: point(), control: control)
      case 12:
        let a = point()
        let b = point()
        path.addCurve(to: point(), control1: a, control2: b)
      case 13:
        let center = point()
        let radius = read()
        let start = read()
        let end = read()
        let backwards = read() != 0
        if abs(end - start) >= 2 * .pi {
          path.addEllipse(
            in: CGRect(
              x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
        } else {
          path.addArc(
            center: center, radius: radius, startAngle: start, endAngle: end, clockwise: backwards)
        }
      case 14:
        let c = point()
        let w = read()
        let h = read()
        let angle = read()
        path.addEllipse(
          in: CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h),
          transform: CGAffineTransform(translationX: c.x, y: c.y).rotated(by: angle))
      case 15:
        g.addPath(path)
        g.clip(using: read() == 1 ? .evenOdd : .winding)
      case 16:
        let rule: CGPathFillRule = read() == 1 ? .evenOdd : .winding
        paint(false)
        g.addPath(path)
        g.fillPath(using: rule)
      case 17:
        g.setLineWidth(read())
        paint(true)
        g.addPath(path)
        g.strokePath()
      case 18: path.addRect(CGRect(x: read(), y: read(), width: read(), height: read()))
      default: return
      }
    }
  }
}
