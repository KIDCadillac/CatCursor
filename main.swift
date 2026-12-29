import Cocoa
import ServiceManagement

// A background menu bar app otherwise gets success even while the arrow stays visible.
func enableBackgroundCursor() -> Bool {
  let handle = dlopen(nil, 0)
  guard let get = dlsym(handle, "CGSMainConnectionID"),
    let set = dlsym(handle, "CGSSetConnectionProperty")
  else { return false }
  let id = unsafeBitCast(get, to: (@convention(c) () -> Int32).self)()
  let property = unsafeBitCast(
    set, to: (@convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32).self)
  return property(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
}

// Inspect only the sender of mouse input. A running remote application by
// itself is not evidence that a person is controlling this Mac.
struct RemoteInput {
  private var lastPID: pid_t = -1
  private var lastName = ""
  private var remoteSender = false
  private(set) var awaitingInput = true
  private var lastRemote = -Double.infinity
  private var uuOverlay = false
  private(set) var active = false

  static func isRemote(_ name: String) -> Bool {
    let source = name.lowercased()
    let names = [
      "uuremoteserver", "uuremoteservice", "uuremote", "sunlogin", "rustdesk",
      "todesk", "teamviewer", "anydesk", "screensharingd", "screensharingagent",
      "ardagent", "remoting_host", "parsecd", "splashtop", "srserver", "jumpdesktopconnect",
    ]
    return names.contains { source.hasPrefix($0) }
  }

  mutating func inspect(_ event: NSEvent) {
    guard let cg = event.cgEvent else { return }
    let pid = pid_t(truncatingIfNeeded: cg.getIntegerValueField(.eventSourceUnixProcessID))
    if lastPID != pid {
      lastPID = pid
      lastName = ""
      if pid > 0 {
        var buffer = [CChar](repeating: 0, count: 1024)
        let count = proc_name(pid, &buffer, UInt32(buffer.count))
        if count > 0 {
          lastName = String(cString: buffer)
        } else {
          lastName =
            NSRunningApplication(processIdentifier: pid)?.executableURL?.lastPathComponent ?? ""
        }
      }
      remoteSender = pid > 0 && Self.isRemote(lastName)
    }
    let hardware =
      !remoteSender && (active || awaitingInput)
      && (pid == 0 || lastName == "WindowServer"
        || CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) < 0.1)
      && (event.type == .mouseMoved || event.type == .leftMouseDragged)
      && (event.deltaX != 0 || event.deltaY != 0)
    input(remote: remoteSender, local: hardware, now: event.timestamp)
  }

  mutating func input(remote: Bool, local: Bool, now: TimeInterval) {
    if remote || local { awaitingInput = false }
    if remote {
      active = true
      lastRemote = now
    } else if local && now - lastRemote > 0.5 {
      active = false
    }
  }

  // UU's host overlay appears on connection, even before the first mouse event.
  // Only react to its rising edge so a physical mouse can take over again.
  mutating func checkUU() {
    guard
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
        as? [[String: Any]]
    else { return }
    let present = windows.contains { w in
      guard w[kCGWindowOwnerName as String] as? String == "UURemoteServer",
        let level = w[kCGWindowLayer as String] as? Int,
        level >= Int(CGWindowLevelForKey(.cursorWindow)),
        let bounds = w[kCGWindowBounds as String] as? [String: CGFloat],
        let width = bounds["Width"], let height = bounds["Height"]
      else { return false }
      return NSScreen.screens.contains {
        width >= $0.frame.width - 1 && height >= $0.frame.height - 1
      }
    }
    if present && !uuOverlay { active = true }
    uuOverlay = present
  }
}

func overlay(_ rect: NSRect, level: Int) -> NSPanel {
  let panel = NSPanel(
    contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  panel.backgroundColor = .clear
  panel.isOpaque = false
  panel.hasShadow = false
  panel.hidesOnDeactivate = false
  panel.ignoresMouseEvents = true
  panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
  panel.level = .init(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) + level)
  panel.animationBehavior = .none
  return panel
}

final class Laser: NSView {
  override func draw(_ dirtyRect: NSRect) {
    let red = NSColor(srgbRed: 1, green: 0.045, blue: 0.08, alpha: 1)
    NSGradient(starting: red.withAlphaComponent(0.8), ending: red.withAlphaComponent(0))!
      .draw(in: NSBezierPath(ovalIn: bounds), relativeCenterPosition: .zero)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 7, dy: 7)).fill()
    red.setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 8.5, dy: 8.5)).fill()
    NSColor.white.withAlphaComponent(0.85).setFill()
    NSBezierPath(ovalIn: bounds.insetBy(dx: 11, dy: 11)).fill()
  }
}

enum Pointer: String, CaseIterable {
  case laser = "激光红点"
  case system = "系统指针"
  case both = "系统指针和红点"

  var title: String {
    switch self {
    case .laser: localized(rawValue, "Laser Dot")
    case .system: localized(rawValue, "System Pointer")
    case .both: localized(rawValue, "System Pointer and Laser Dot")
    }
  }
}

final class App: NSObject, NSApplicationDelegate {
  let defaults = UserDefaults.standard
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  let dot = overlay(NSRect(x: 0, y: 0, width: 24, height: 24), level: 0)
  var overlays = [DisplayOverlay]()
  var activeDisplay = 0
  var panel: NSPanel { overlays[activeDisplay].panel }
  let motion = Motion()
  let volume = OutputVolume()
  let sounds = PetSounds()
  var remote = RemoteInput()
  lazy var supported = enableBackgroundCursor()
  let visible = dlsym(dlopen(nil, 0), "CGCursorIsVisible").map {
    unsafeBitCast($0, to: (@convention(c) () -> Bool).self)
  }
  var hidden = false, paused = false, sleeping = false, turning = false
  var dragging = false, blocked = false
  var pressOrigin: NSPoint?
  var desktopFrame: NSRect?
  var monitors = [Any]()
  var clock: CADisplayLink?
  var sleepTimer: Timer?, sessionTimer: Timer?, updateTimer: Timer?
  var checkingUpdate = false
  var settings: NSWindow?
  var lastFrame = 0.0, statsStart = 0.0, worst = 0.0
  var frames = 0
  var lastPosition: NSPoint?
  var activeUntil = 0.0
  func mouseActivity() {
    activeUntil = now + 0.5
    wake()
  }
  var pet: Pet { Pet.all.first { $0.key == defaults.string(forKey: "coat") } ?? Pet.all[0] }
  var pointer: Pointer { Pointer(rawValue: defaults.string(forKey: "pointer") ?? "") ?? .laser }
  var lowPower: Bool { defaults.bool(forKey: "lowPower") || args.contains("--low-power") }
  var keepPointer: Bool { pointer != .laser || remote.active || remote.awaitingInput || blocked }
  var soundEnabled: Bool { defaults.bool(forKey: "sounds") && !testing }
  let args = CommandLine.arguments
  var testing: Bool {
    args.contains("--self-test") || args.contains("--benchmark-drag")
      || args.contains("--benchmark")
  }
  var now: Double { ProcessInfo.processInfo.systemUptime }

  func applicationDidFinishLaunching(_ note: Notification) {
    defaults.register(defaults: [
      "coat": "black", "scale": 0.78, "sounds": true, "opacity": 1.0,
      "showIcon": true,
      "pointer": defaults.bool(forKey: "keepPointer")
        ? Pointer.both.rawValue : Pointer.laser.rawValue,
    ])
    updateLanguage()
    dot.contentView = Laser(frame: dot.contentView!.bounds)
    remote.checkUU()
    NotificationCenter.default.addObserver(
      self, selector: #selector(visibilityChanged),
      name: NSWindow.didChangeOcclusionStateNotification, object: dot)
    // A separate guard runs even when the display link is asleep or suppressed.
    sessionTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      self?.guardSession()
    }
    let mask: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
      .rightMouseDown, .otherMouseDown, .scrollWheel, .rightMouseDragged, .otherMouseDragged,
    ]
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: mask, handler: { [weak self] e in self?.event(e) })
    {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { [weak self] e in
        self?.event(e)
        return e
      })
    {
      monitors.append(local)
    }
    volume.silence = { [weak self] in self?.sounds.stop() }
    volume.changed = { [weak self] up in
      guard let self, !self.paused, !self.dragging, !self.testing else { return }
      self.wake()
      self.drawFrame(up ? "up" : "down")
    }
    volume.start()
    apply()
    if !testing { scheduleUpdates() }
    if !status.isVisible && !testing && !openedAtLogin { openSettings() }
    if args.contains("--self-test") {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.selfTest() }
    }
  }

  var openedAtLogin: Bool {
    let event = NSAppleEventManager.shared().currentAppleEvent
    return event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
      == keyAELaunchedAsLogInItem
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    openSettings()
    return true
  }

  func applicationDidChangeScreenParameters(_ notification: Notification) {
    clearDisplays()
    if !paused {
      wake()
      drawFrame()
    }
  }

  func applicationWillTerminate(_ note: Notification) {
    paused = true
    NotificationCenter.default.removeObserver(self)
    sessionTimer?.invalidate()
    updateTimer?.invalidate()
    clock?.invalidate()
    volume.stop()
    monitors.forEach(NSEvent.removeMonitor)
    restore()
  }

  var nextUU = 0.0
  func guardSession() {
    guard !paused else { return }
    if now >= nextUU {
      nextUU = now + 2
      let before = remote.active
      if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote")
        .isEmpty
      {
        remote.checkUU()
      }
      if before != remote.active { menu() }
    }
    visibilityChanged()
    if !testing && sleeping && NSEvent.mouseLocation != lastPosition { mouseActivity() }
  }

  // Hide the real arrow only while the replacement itself is visible.
  // During a drag the animal is the replacement. Never wait for a new frame
  // to give the pointer back when WindowServer suppresses our windows.
  @objc func visibilityChanged() {
    guard !paused, !overlays.isEmpty else {
      releaseCursor()
      return
    }
    let replacement = dragging ? panel : dot
    blocked =
      !panel.isVisible || !replacement.isVisible || !replacement.occlusionState.contains(.visible)
      || !panel.occlusionState.contains(.visible)
    if keepPointer || testing {
      releaseCursor()
      return
    }
    guard supported else { return }
    if hidden && visible?() == true { releaseCursor() }
    if !hidden { hidden = CGDisplayHideCursor(0) == .success }
  }
  func releaseCursor() {
    if hidden {
      CGDisplayShowCursor(0)
      hidden = false
    }
  }

  func configureRate() {
    let cap: Float = lowPower ? 60 : 120
    clock?.preferredFrameRateRange = CAFrameRateRange(
      minimum: min(cap, 60), maximum: cap, preferred: cap)
    clock?.isPaused = paused || sleeping
    statsStart = 0
    frames = 0
    worst = 0
  }
  func sleep() {
    guard !sleeping, !paused else { return }
    sleeping = true
    configureRate()
    let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.drawFrame() }
    sleepTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  func wake() {
    guard sleeping else { return }
    sleepTimer?.invalidate()
    sleepTimer = nil
    sleeping = false
    configureRate()
  }

  func apply() {
    status.isVisible = defaults.bool(forKey: "showIcon")
    applyOpacity()
    if !soundEnabled { sounds.stop() }
    configureRate()
    if !paused {
      wake()
      drawFrame()
    }
    menu()
  }

  @objc func toggle() {
    paused.toggle()
    if paused {
      restore()
    } else {
      remote.checkUU()
      apply()
    }
    menu()
    refreshSettings()
  }

  func restore() {
    releaseCursor()
    wake()
    clock?.isPaused = true
    sounds.stop()
    turning = false
    dragging = false
    pressOrigin = nil
    overlays.forEach { $0.hide() }
    dot.orderOut(nil)
    motion.reset()
  }

  @objc func quit() { NSApp.terminate(nil) }

  func event(_ e: NSEvent) {
    guard !paused, !testing else { return }
    let before = remote.active
    remote.inspect(e)
    if before != remote.active { menu() }
    if keepPointer { releaseCursor() }
    mouseActivity()
    switch e.type {
    case .scrollWheel: drawFrame("scroll", e.scrollingDeltaX, -e.scrollingDeltaY)
    case .leftMouseDown: drawFrame(e.modifierFlags.contains(.control) ? "right" : "left")
    case .rightMouseDown: drawFrame("right")
    case .otherMouseDown: drawFrame("both")
    case .leftMouseUp: drawFrame()
    default:
      if !dragging && pointer != .system { moveDot(NSEvent.mouseLocation) }
    }
  }

  @objc func refresh(_ link: CADisplayLink) {
    guard !paused, !sleeping else { return }
    if lowPower && now - lastFrame < 1.0 / 60 - 0.002 { return }
    if args.contains("--benchmark-drag") {
      let t = link.timestamp
      drawFrame(
        testPoint: NSPoint(x: 650 + 220 * sin(t * 3), y: 480 + 100 * cos(t * 2)), testLeft: true)
    } else {
      drawFrame()
    }
  }

  func moveDot(_ p: NSPoint) {
    dot.setFrameOrigin(NSPoint(x: p.x - 12, y: p.y - 12))
  }
  func applyOpacity() {
    let opacity = min(1, max(0.1, defaults.double(forKey: "opacity")))
    for layer in overlays {
      layer.panel.alphaValue = opacity
      layer.ball.alphaValue = opacity
    }
  }

  func clearDisplays() {
    clock?.invalidate()
    clock = nil
    desktopFrame = nil
    for layer in overlays {
      NotificationCenter.default.removeObserver(
        self, name: NSWindow.didChangeOcclusionStateNotification, object: layer.panel)
      layer.hide()
    }
    overlays.removeAll()
    activeDisplay = 0
    releaseCursor()
  }

  func configureDisplays() {
    for display in NSScreen.screens where !overlays.contains(where: { $0.frame == display.frame }) {
      let layer = DisplayOverlay(frame: display.frame, display: display)
      overlays.append(layer)
      NotificationCenter.default.addObserver(
        self, selector: #selector(visibilityChanged),
        name: NSWindow.didChangeOcclusionStateNotification, object: layer.panel)
    }
    guard !overlays.isEmpty else { return }
    desktopFrame = Self.desktopBounds(overlays.map { $0.frame })
    applyOpacity()
    motion.reset()
    sounds.stop()
    turning = false
  }

  func selectDisplay(at point: NSPoint) {
    let index = overlays.firstIndex { $0.frame.contains(point) } ?? activeDisplay
    guard clock == nil || index != activeDisplay else { return }
    let previous = overlays[activeDisplay]
    activeDisplay = index
    if clock != nil,
      previous.display.maximumFramesPerSecond == overlays[index].display.maximumFramesPerSecond
    {
      return
    }
    clock?.invalidate()
    // A window-based link stops when its slice is ordered out during a crossing.
    if overlays.count == 1 {
      clock = panel.displayLink(target: self, selector: #selector(refresh(_:)))
    } else {
      clock = overlays[index].display.displayLink(
        target: self, selector: #selector(refresh(_:)))
    }
    configureRate()
    clock?.add(to: .main, forMode: .common)
  }

  static func desktopBounds(_ displays: [NSRect]) -> NSRect {
    displays.reduce(.null) { $0.union($1) }
  }

  func drawFrame(
    _ action: String = "", _ dx: CGFloat = 0, _ dy: CGFloat = 0,
    testPoint: NSPoint? = nil, testLeft: Bool? = nil
  ) {
    guard !paused else { return }
    let p = testPoint ?? (testing ? NSPoint(x: 450, y: 400) : NSEvent.mouseLocation)
    // Keep one coordinate space across seams, including displays left of or above the primary.
    if desktopFrame == nil { configureDisplays() }
    guard let frame = desktopFrame else { return }
    selectDisplay(at: p)
    let t = now
    let dt = min(sleeping ? 0.15 : 0.05, max(0.001, t - lastFrame))
    lastFrame = t
    lastPosition = p
    let wasDragging = dragging
    if testLeft ?? (!testing && NSEvent.pressedMouseButtons & 1 != 0) {
      if let start = pressOrigin {
        if hypot(p.x - start.x, p.y - start.y) >= 3 { dragging = true }
      } else {
        pressOrigin = p
      }
    } else {
      dragging = false
      pressOrigin = nil
    }
    if dragging || pointer == .system {
      if dot.isVisible { dot.orderOut(nil) }
    } else {
      moveDot(p)
      if !dot.isVisible { dot.orderFrontRegardless() }
    }
    let command = dragging ? "drag" : (wasDragging ? "drop" : action)
    let animal = pet
    do {
      let (a, b) = try motion.next([
        t * 1000, dt, p.x - frame.minX, frame.maxY - p.y, frame.width, frame.height,
        animal.key, defaults.double(forKey: "scale"), command, dx, dy,
      ])
      for layer in overlays {
        layer.show(a, in: layer.body, on: layer.panel, desktop: frame)
        layer.show(b, in: layer.wool, on: layer.ball, desktop: frame)
      }
      visibilityChanged()
      if turning != (a[4] == 1) {
        turning = a[4] == 1
        if turning && soundEnabled && volume.audible {
          sounds.turn(animal)
        } else {
          sounds.endTurn()
        }
      }
      if soundEnabled && volume.audible && (command == "up" || command == "down") {
        sounds.call(animal, up: command == "up")
      }
      if a[3] == 1 && t >= activeUntil { sleep() } else { wake() }
      stats(t)
    } catch {
      paused = true
      restore()
      menu()
      status.button?.toolTip = error.localizedDescription
      if testing {
        print(error.localizedDescription)
        exit(1)
      }
    }
  }

  func stats(_ t: Double) {
    if statsStart == 0 {
      statsStart = t
      previousTick = t
      return
    }
    frames += 1
    worst = max(worst, t - previousTick)
    previousTick = t
    if t - statsStart >= 3 {
      let report = String(
        format: localized("%.1f FPS · 最长帧间隔 %.1f ms", "%.1f FPS · Longest frame %.1f ms"),
        Double(frames) / (t - statsStart), worst * 1000)
      status.button?.toolTip = report
      if args.contains("--benchmark-drag") || args.contains("--benchmark") {
        print(report)
        quit()
      }
      statsStart = t
      frames = 0
      worst = 0
    }
  }
  var previousTick = 0.0
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
