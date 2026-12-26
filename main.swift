import Cocoa
import WebKit

// A private, local visual aid. It does not send input or listen to the
// user's keyboard. Computer Use still performs every real action itself.
let aiPointNotification = Notification.Name("io.github.catcursor.macos.aiPoint")
let aiEndNotification = Notification.Name("io.github.catcursor.macos.aiEnd")
let aiNoticeNotification = Notification.Name("io.github.catcursor.macos.aiNotice")
let aiStatusURL = FileManager.default.temporaryDirectory.appendingPathComponent("catcursor-ai-status.json")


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

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  let dot = overlay(NSRect(x: 0, y: 0, width: 24, height: 24), level: 0)
  let panel = overlay(.zero, level: -1)
  let web: WKWebView = {
    let config = WKWebViewConfiguration()
    // WebKit otherwise limits canvas requestAnimationFrame to about 60 Hz.
    // This preference belongs to this WKWebView only.
    let prefs = config.preferences
    let api = WKPreferences.self as AnyObject
    let features = NSSelectorFromString("_features")
    let setter = NSSelectorFromString("_setEnabled:forFeature:")
    if api.responds(to: features), prefs.responds(to: setter),
      let list = api.perform(features)?.takeUnretainedValue() as? [NSObject],
      let cap = list.first(where: {
        $0.responds(to: NSSelectorFromString("key"))
          && $0.value(forKey: "key") as? String == "PreferPageRenderingUpdatesNear60FPSEnabled"
      })
    {
      typealias SetFeature = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
      unsafeBitCast(prefs.method(for: setter), to: SetFeature.self)(prefs, setter, false, cap)
    }
    return WKWebView(frame: .zero, configuration: config)
  }()
  lazy var supported = enableBackgroundCursor()
  var remote = RemoteInput()
  var sessionTimer: Timer?
  // Wait for the first physical movement rather than hiding an already
  // remote user's pointer during launch, before the first event arrives.
  var keepPointer: Bool { aiOnly || alwaysKeep || remote.active || remote.awaitingInput }
  lazy var aiOnly = defaults.bool(forKey: "aiOnly")
  private var aiPoint: NSPoint?
  private var aiStamp: TimeInterval = 0
  private var aiMarkers = 0
  private let aiTimeout: TimeInterval = 8
  private var autoNotice = false
  private var autoUntil: TimeInterval = 0
  private var activeNotices: [String:TimeInterval] = [:]
  private let noticeBadge = overlay(NSRect(x:0,y:0,width:122,height:30),level:0)

  @objc func aiNotice(_ note: Notification) {
    guard aiOnly,!paused,let info=note.userInfo,let phase=info["phase"] as? String,
      let token=info["token"] as? String,token.count<=80,
      let primary=NSScreen.screens.first else { return }
    let now=ProcessInfo.processInfo.systemUptime
    if phase=="start" {
      activeNotices[token]=now+180
      autoUntil=now+2.5
    } else if phase=="end" {
      activeNotices.removeValue(forKey:token)
      autoUntil=now+2.5
    } else { return }
    // No tool-coordinate claim: this is a clearly labelled status indicator.
    autoNotice=true
    aiPoint=NSPoint(x:primary.frame.maxX-180,y:primary.frame.maxY-110)
    aiStamp=now
    releaseCursor()
    let p=aiPoint!
    noticeBadge.setFrameOrigin(NSPoint(x:p.x-61,y:p.y+10))
    noticeBadge.orderFrontRegardless()
    move(testPoint:p,testLeft:false)
    aiStatus(true)
  }

  func aiStatus(_ visible: Bool) {
    let state: [String:Any] = ["mode": aiOnly ? "ai" : "manual", "visible": visible,
       "markers": aiMarkers, "systemPointerPreserved": keepPointer]
    if let bytes = try? JSONSerialization.data(withJSONObject: state) {
      try? bytes.write(to: aiStatusURL, options: .atomic)
    }
  }
  @objc func toggleAI() {
    aiOnly.toggle()
    defaults.set(aiOnly, forKey: "aiOnly")
    aiPoint = nil
    autoNotice=false
    activeNotices.removeAll()
    restore()
    updatePointerMode()
    if !aiOnly { move() }
    aiStatus(false)
    menu()
  }
  @objc func aiMark(_ note: Notification) {
    guard aiOnly, !paused, let info = note.userInfo,
      let x = info["x"] as? NSNumber, let y = info["y"] as? NSNumber,
      let primary = NSScreen.screens.first else { return }
    // Quartz display coordinates use a top-left origin. Convert to AppKit.
    let p = NSPoint(x: x.doubleValue, y: primary.frame.maxY-y.doubleValue)
    guard p.x.isFinite, p.y.isFinite, NSScreen.screens.contains(where: {$0.frame.contains(p)}) else { return }
    let requested=info["action"] as? String ?? ""
    let action=["left","right","both"].contains(requested) ? requested : ""
    autoNotice=false
    noticeBadge.orderOut(nil)
    aiPoint=p
    aiStamp=ProcessInfo.processInfo.systemUptime
    aiMarkers+=1
    // The normal cursor is never hidden by AI mode. Only the decorative
    // non-interactive panel and its dot are moved to the marked coordinate.
    releaseCursor()
    move(action, testPoint:p, testLeft:false)
    aiStatus(true)
  }
  @objc func aiEnd(_ note: Notification) {
    guard aiOnly else { return }
    aiPoint=nil
    autoNotice=false
    activeNotices.removeAll()
    restore()
    aiStatus(false)
  }
  lazy var alwaysKeep = defaults.bool(forKey: "keepPointer")
  lazy var lowPower =
    defaults.bool(forKey: "lowPower") || CommandLine.arguments.contains("--low-power")
  var lastRefresh = -Double.infinity
  var lastMode = false

  func updatePointerMode() {
    guard keepPointer != lastMode else { return }
    lastMode = keepPointer
    if keepPointer { releaseCursor() }
    previous = nil
    menu()
  }

  func releaseCursor() {
    if hidden {
      CGDisplayShowCursor(0)
      hidden = false
    }
  }

  func configureRate() {
    timer?.preferredFrameRateRange =
      lowPower
      ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
      : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    if ready { web.evaluateJavaScript("setLowPower(\(lowPower))") }
    lastRefresh = -Double.infinity
  }

  @objc func toggleRate() {
    lowPower.toggle()
    defaults.set(lowPower, forKey: "lowPower")
    configureRate()
    menu()
  }
  @objc func togglePointer() {
    alwaysKeep.toggle()
    defaults.set(alwaysKeep, forKey: "keepPointer")
    updatePointerMode()
    menu()
  }
  let visible = dlsym(dlopen(nil, 0), "CGCursorIsVisible").map {
    unsafeBitCast($0, to: (@convention(c) () -> Bool).self)
  }
  var nextCheck: TimeInterval = 0
  var hidden = false, paused = false, ready = false, drawn = false
  var screen: NSRect?
  var previous: NSPoint?
  var pressOrigin: NSPoint?
  var dragging = false
  var timer: CADisplayLink?
  var monitors = [Any]()
  let defaults = UserDefaults.standard
  var coat: String { defaults.string(forKey: "coat") ?? "black" }
  var scale: Double { defaults.double(forKey: "scale") }
  func applicationDidFinishLaunching(_ note: Notification) {
    defaults.register(defaults: ["scale": 0.78])
    status.button?.image =
      NSImage(systemSymbolName: "cat.fill", accessibilityDescription: "猫猫光标")
      ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "猫猫光标")
    remote.checkUU()
    lastMode = keepPointer
    sessionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      guard let self, !self.paused, !self.keepPointer,
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.netease.uuremote")
          .isEmpty
      else { return }
      self.remote.checkUU()
      self.updatePointerMode()
    }
    let notificationCenter = DistributedNotificationCenter.default()
    notificationCenter.addObserver(self, selector:#selector(aiMark(_:)), name:aiPointNotification, object:nil, suspensionBehavior:.deliverImmediately)
    notificationCenter.addObserver(self, selector:#selector(aiEnd(_:)), name:aiEndNotification, object:nil, suspensionBehavior:.deliverImmediately)
    notificationCenter.addObserver(self, selector:#selector(aiNotice(_:)), name:aiNoticeNotification, object:nil, suspensionBehavior:.deliverImmediately)
    let badgeView=NSView(frame:noticeBadge.contentView!.bounds)
    badgeView.wantsLayer=true
    badgeView.layer?.backgroundColor=NSColor(srgbRed:0.12,green:0.13,blue:0.15,alpha:0.90).cgColor
    badgeView.layer?.cornerRadius=14
    let badgeLabel=NSTextField(labelWithString:"AI 正在操作")
    badgeLabel.textColor = .white
    badgeLabel.font=NSFont.systemFont(ofSize:13,weight:.semibold)
    badgeLabel.alignment = .center
    badgeLabel.frame=NSRect(x:0,y:5,width:122,height:20)
    badgeView.addSubview(badgeLabel)
    noticeBadge.contentView=badgeView
    aiStatus(false)
    menu()
    dot.contentView = Laser(frame: dot.contentView!.bounds)
    web.setValue(false, forKey: "drawsBackground")
    web.configuration.userContentController.add(self, name: "status")
    web.navigationDelegate = self
    panel.contentView = web
    let url = Bundle.main.url(forResource: "index", withExtension: "html")!
    web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    let mask: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown,
      .otherMouseDown,
      .scrollWheel,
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
    let clock = panel.displayLink(target: self, selector: #selector(refresh(_:)))
    timer = clock
    configureRate()
    clock.add(to: .main, forMode: .common)
  }
  let benchmarkDrag = CommandLine.arguments.contains("--benchmark-drag")
  @objc func refresh(_ clock: CADisplayLink) {
    if lowPower && clock.timestamp - lastRefresh < 1.0 / 60 - 0.002 { return }
    lastRefresh = clock.timestamp
    if aiOnly && !benchmarkDrag {
      let now=ProcessInfo.processInfo.systemUptime
      activeNotices=activeNotices.filter{$0.value>now}
      if autoNotice {
        if let p=aiPoint, !activeNotices.isEmpty || now<autoUntil {
          // A small stroll under the AI activity badge, never a false click.
          let animated=NSPoint(x:p.x+35*sin(now*1.45),y:p.y)
          move(testPoint:animated,testLeft:false)
        } else {
          autoNotice=false
          aiPoint=nil
          restore()
          aiStatus(false)
        }
      } else if let p=aiPoint, now-aiStamp<aiTimeout {
        move(testPoint:p,testLeft:false)
      } else if aiPoint != nil {
        aiPoint=nil
        restore()
        aiStatus(false)
      }
      return
    }
    if benchmarkDrag {
      let t = clock.timestamp
      move(testPoint: NSPoint(x: 650 + 220 * sin(t * 3), y: 480 + 100 * cos(t * 2)), testLeft: true)
    } else {
      move()
    }
  }
  func menu() {
    let m = NSMenu()
    func item(_ title: String, _ action: Selector, _ tag: Int = 0, _ checked: Bool = false) {
      let i = m.addItem(withTitle: title, action: action, keyEquivalent: "")
      i.target = self
      i.tag = tag
      i.state = checked ? .on : .off
    }
    item(paused ? "恢复猫猫光标" : "暂停并恢复系统光标", #selector(toggle))
    item("AI 专属光标（实验）", #selector(toggleAI), 0, aiOnly)
    item("低占用模式（60 帧）", #selector(toggleRate), 0, lowPower)
    item("始终保留系统指针", #selector(togglePointer), 0, defaults.bool(forKey: "keepPointer"))
    if remote.active {
      m.addItem(withTitle: "远程输入 · 已保留系统指针", action: nil, keyEquivalent: "")
    }
    if !keepPointer && !supported {
      m.addItem(withTitle: "此系统保留原指针", action: nil, keyEquivalent: "")
    }
    m.addItem(.separator())
    item("黑猫", #selector(color(_:)), 0, coat == "black")
    item("橘猫", #selector(color(_:)), 1, coat == "orange")
    item("三花猫", #selector(color(_:)), 2, coat == "calico")
    m.addItem(.separator())
    for (n, title) in [(55, "小"), (78, "中"), (116, "大")] {
      item(title, #selector(size(_:)), n, scale == Double(n) / 100)
    }
    m.addItem(.separator())
    item("退出猫猫光标", #selector(quit))
    status.menu = m
  }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func color(_ item: NSMenuItem) {
    let coats = ["black", "orange", "calico"]
    guard coats.indices.contains(item.tag) else { return }
    defaults.set(coats[item.tag], forKey: "coat")
    previous = nil
    menu()
  }
  @objc func size(_ item: NSMenuItem) {
    defaults.set(Double(item.tag) / 100, forKey: "scale")
    previous = nil
    menu()
  }
  @objc func toggle() {
    paused.toggle()
    timer?.isPaused = paused
    if paused {
      restore()
    } else {
      remote.checkUU()
      updatePointerMode()
      move()
    }
    menu()
  }
  func restore() {
    releaseCursor()
    dot.orderOut(nil)
    noticeBadge.orderOut(nil)
    panel.orderOut(nil)
    previous = nil
    pressOrigin = nil
    dragging = false
    screen = nil
    if ready { web.evaluateJavaScript("stopCat()") }
  }
  func applicationWillTerminate(_ notification: Notification) {
    DistributedNotificationCenter.default().removeObserver(self)
    aiStatus(false)
    sessionTimer?.invalidate()
    timer?.invalidate()
    monitors.forEach(NSEvent.removeMonitor)
    restore()
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) {
    screen = nil
    previous = nil
  }
  func event(_ e: NSEvent) {
    // In AI-only mode the actual mouse's movement/clicks do not animate the cat.
    guard !aiOnly else { return }
    let before = remote.active
    remote.inspect(e)
    if keepPointer != lastMode { updatePointerMode() } else if before != remote.active { menu() }
    guard !paused else { return }
    switch e.type {
    case .mouseMoved, .leftMouseDragged: return  // coalesce movement on the display link
    case .scrollWheel: move("scroll", e.scrollingDeltaX, -e.scrollingDeltaY)
    case .leftMouseUp: move()
    case .leftMouseDown: move(e.modifierFlags.contains(.control) ? "right" : "left")
    case .rightMouseDown: move("right")
    default: move("both")
    }
  }
  func move(
    _ action: String = "", _ dx: CGFloat = 0, _ dy: CGFloat = 0, testPoint: NSPoint? = nil,
    testLeft: Bool? = nil
  ) {
    guard ready, !paused else { return }
    if aiOnly && testPoint == nil { return }
    // Other apps can reveal the system cursor when changing its shape.
    // Release our previous hide before renewing it to keep counts balanced.
    let now = ProcessInfo.processInfo.systemUptime
    if !keepPointer && hidden && now >= nextCheck {
      nextCheck = now + 0.008
      if visible?() == true {
        CGDisplayShowCursor(0)
        hidden = CGDisplayHideCursor(0) == .success
      }
    }
    let p = testPoint ?? NSEvent.mouseLocation
    let left = testLeft ?? (NSEvent.pressedMouseButtons & 1 != 0)
    let wasDragging = dragging
    if left {
      if let start = pressOrigin {
        if hypot(p.x - start.x, p.y - start.y) >= 3 { dragging = true }
      } else {
        pressOrigin = p
      }
    } else {
      dragging = false
      pressOrigin = nil
    }
    guard p != previous || !action.isEmpty || dragging != wasDragging else { return }
    previous = p
    dot.setFrameOrigin(NSPoint(x: p.x - 12, y: p.y - 12))
    if dragging || autoNotice {
      if dot.isVisible { dot.orderOut(nil) }
    } else if !dot.isVisible {
      dot.orderFrontRegardless()
    }
    if drawn && !keepPointer && supported && !hidden { hidden = CGDisplayHideCursor(0) == .success }
    guard
      let frame = NSScreen.screens.first(where: { $0.frame.contains(p) })?.frame ?? screen
        ?? NSScreen.main?.frame
    else { return }
    if screen != frame {
      screen = frame
      panel.setFrame(frame, display: true)
      panel.orderFrontRegardless()
      web.evaluateJavaScript("stopCat()")
    }
    let command = dragging ? "drag" : (wasDragging ? "drop" : action)
    web.evaluateJavaScript(
      "input(\(p.x-frame.minX),\(frame.maxY-p.y),'\(coat)',\(scale),'\(command)',\(dx),\(dy))"
    ) { [weak self] _, error in
      if let error { self?.fail(error.localizedDescription) }
    }
  }
  func fail(_ error: String) {
    NSLog("CatCursor: %@", error)
    paused = true
    restore()
    menu()
    status.button?.toolTip = error
  }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if let info = message.body as? String, info.hasPrefix("fps ") {
      status.button?.toolTip =
        "猫咪动画 · " + info.replacingOccurrences(of: "worstMs", with: "最长帧间隔 (ms)")
      if benchmarkDrag || CommandLine.arguments.contains("--benchmark") {
        print(info)
        quit()
      }
      return
    }
    switch message.body as? String {
    case "ready":
      ready = true
      configureRate()
      move()
    case "drawn":
      drawn = true
      previous = nil
      move()
      if CommandLine.arguments.contains("--self-test") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          let active = self.hidden != self.keepPointer && self.visible?() == self.keepPointer
          self.toggle()
          let restored = !self.dot.isVisible && !self.panel.isVisible && self.visible?() == true
          self.toggle()
          let resumed =
            self.dot.isVisible && self.panel.isVisible && self.visible?() == self.keepPointer
          print("remote", self.remote.active, "mode", active, "pause", restored, "resume", resumed)
          self.timer?.invalidate()
          let p = NSPoint(x: 400, y: 480)
          let q = NSPoint(x: 450, y: 480)
          self.move("left", testPoint: p, testLeft: true)
          let click = self.dot.isVisible
          self.move(testPoint: q, testLeft: true)
          let drag = !self.dot.isVisible && self.dragging
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.web.evaluateJavaScript("held && grabbed && !ballCanvas.hidden && !!yarn") {
              value, error in
              print("click", click, "drag", drag, "yarn", value as? Bool == true)
              self.move(testPoint: q, testLeft: false)
              print("laser restored", self.dot.isVisible && !self.dragging)
              DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                self.web.evaluateJavaScript("!held && !yarn && ballCanvas.hidden") { result, _ in
                  print("fade", result as? Bool == true)
                  self.quit()
                }
              }
            }
          }
        }
      }
    default: fail(String(describing: message.body))
    }
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    ready = false
    drawn = false
    restore()
    webView.reload()
  }
}
// Explicit marking endpoint for the agent. This is a visual-only process,
// never an input driver. All callers still use authorized Computer Use.
let args=CommandLine.arguments
if args.count>=2 && args[1]=="--ai-status" {
  if let data=try? Data(contentsOf:aiStatusURL), let message=String(data:data,encoding:.utf8) { print(message) }
  else { print("AI overlay not running") }
  exit(0)
}
if args.count>=2 && args[1]=="--ai-notice" {
  guard args.count==4,["start","end"].contains(args[2]),args[3].count<=80 else {exit(2)}
  DistributedNotificationCenter.default().postNotificationName(aiNoticeNotification,object:nil,
    userInfo:["phase":args[2],"token":args[3]],deliverImmediately:true)
  exit(0)
}
if args.count>=2 && args[1]=="--ai-end" {
  DistributedNotificationCenter.default().postNotificationName(aiEndNotification, object:nil, userInfo:nil, deliverImmediately:true)
  exit(0)
}
if args.count>=2 && args[1]=="--ai-point" {
  guard args.count>=4, let x=Double(args[2]),let y=Double(args[3]),x.isFinite,y.isFinite else { fputs("usage: --ai-point x y [left|right|both]\n",stderr);exit(2) }
  let action=args.count>=5 ? args[4]:""
  DistributedNotificationCenter.default().postNotificationName(aiPointNotification,object:nil,
      userInfo:["x":x,"y":y,"action":action], deliverImmediately:true)
  exit(0)
}
if args.count>=2 && args[1]=="--ai-window-point" {
  guard args.count>=7,let px=Double(args[3]),let py=Double(args[4]),let w=Double(args[5]),let h=Double(args[6]),
    w>0,h>0,px>=0,py>=0,px<=w,py<=h,
    let target=NSRunningApplication.runningApplications(withBundleIdentifier:args[2]).first?.processIdentifier,
    let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]],
    windows.contains(where:{($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==target})
  else { fputs("Target window not visible or coordinates invalid\n",stderr);exit(2) }
  let candidates=windows.compactMap { win -> (x:CGFloat,y:CGFloat,width:CGFloat,height:CGFloat,score:Double)? in
    guard (win[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==target,
      (win[kCGWindowLayer as String] as? NSNumber)?.intValue==0,
      let b=win[kCGWindowBounds as String] as? [String:CGFloat],
      let x=b["X"],let y=b["Y"],let width=b["Width"],let height=b["Height"],
      width>=80,height>=80 else { return nil }
    let score=abs(log(Double(width/height)/(w/h)))
    return (x,y,width,height,score)
  }.sorted {$0.score<$1.score}
  guard let b=candidates.first,b.score<0.20,
    candidates.count==1 || candidates[1].score-b.score>0.02
    else { fputs("Cannot uniquely match the screenshot to a window\n",stderr);exit(3) }
  let action=args.count>=8 ? args[7]:""
  let pointX=b.x+b.width*px/w,pointY=b.y+b.height*py/h
  DistributedNotificationCenter.default().postNotificationName(aiPointNotification,object:nil,
      userInfo:["x":pointX,"y":pointY,"action":action],deliverImmediately:true)
  print("Visual marker requested for",args[2])
  exit(0)
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
