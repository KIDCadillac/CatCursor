import ServiceManagement
import SwiftUI

func localized(_ chinese: String, _ english: String) -> String {
  UserDefaults.standard.string(forKey: "language") == "en" ? english : chinese
}

extension App {
  func updateLanguage() {
    status.button?.image = NSImage(
      systemSymbolName: "cat.fill", accessibilityDescription: localized("猫猫光标", "CatCursor"))
    status.button?.toolTip = nil
    settings?.title = localized("猫猫光标设置", "CatCursor Settings")
    menu()
  }

  func menu() {
    let m = NSMenu()
    func add(_ title: String, _ action: Selector, _ checked: Bool = false) {
      let item = m.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = self
      item.state = checked ? .on : .off
    }
    add(localized("设置…", "Settings…"), #selector(openSettings))
    m.items.first?.keyEquivalent = ","
    add(
      paused
        ? localized("恢复猫猫光标", "Resume CatCursor")
        : localized("暂停并恢复系统光标", "Pause and Restore System Pointer"), #selector(toggle))
    if remote.active {
      m.addItem(
        withTitle: localized("远程输入 · 已保留系统指针", "Remote input · System pointer visible"),
        action: nil, keyEquivalent: "")
    }
    m.addItem(.separator())
    add(localized("低占用模式（60 帧）", "Low Power Mode (60 FPS)"), #selector(togglePower), lowPower)
    add(localized("动物音效", "Animal Sounds"), #selector(toggleSounds), soundEnabled)
    add(
      localized("登录时启动", "Open at Login"), #selector(toggleLogin),
      SMAppService.mainApp.status == .enabled)
    m.addItem(.separator())
    for (index, animal) in Pet.all.enumerated() {
      add(animal.title, #selector(selectPet(_:)), animal.key == pet.key)
      m.items.last?.tag = index
    }
    m.addItem(.separator())
    add(localized("退出猫猫光标", "Quit CatCursor"), #selector(quit))
    status.menu = m
  }

  @objc func selectPet(_ sender: NSMenuItem) {
    defaults.set(Pet.all[sender.tag].key, forKey: "coat")
    sounds.stop()
    apply()
  }
  @objc func togglePower() {
    defaults.set(!lowPower, forKey: "lowPower")
    apply()
  }
  @objc func toggleSounds() {
    defaults.set(!soundEnabled, forKey: "sounds")
    apply()
  }
  @objc func toggleLogin() {
    let service = SMAppService.mainApp
    do {
      switch service.status {
      case .enabled: try service.unregister()
      case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
      default:
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      }
    } catch {
      NSAlert(error: error).runModal()
    }
    menu()
    refreshSettings()
  }

  @objc func openSettings() {
    if settings == nil {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 680),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.center()
      settings = window
    }
    updateLanguage()
    refreshSettings()
    settings?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func refreshSettings() {
    guard let settings else { return }
    settings.contentView = NSHostingView(
      rootView: Preferences(
        app: self, paused: paused,
        login: SMAppService.mainApp.status))
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    if settings?.isVisible == true {
      refreshSettings()
      menu()
    }
  }
}

struct Preferences: View {
  let app: App
  let paused: Bool
  let login: SMAppService.Status
  @AppStorage("language") var language = "zh-Hans"
  @AppStorage("coat") var coat = "black"
  @AppStorage("scale") var size = 0.78
  @AppStorage("opacity") var opacity = 1.0
  @AppStorage("pointer") var pointer = Pointer.laser.rawValue
  @AppStorage("showIcon") var showIcon = true
  @AppStorage("sounds") var sounds = true
  @AppStorage("lowPower") var lowPower = false

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section(localized("外观", "Appearance")) {
          Picker("语言 / Language", selection: $language) {
            Text("简体中文").tag("zh-Hans")
            Text("English").tag("en")
          }
          Picker(localized("动物", "Animal"), selection: $coat) {
            ForEach(Pet.all, id: \.key) { Text($0.title).tag($0.key) }
          }
          Picker(localized("大小", "Size"), selection: $size) {
            Text(localized("小", "Small")).tag(0.55)
            Text(localized("中", "Medium")).tag(0.78)
            Text(localized("大", "Large")).tag(1.16)
          }.pickerStyle(.segmented)
          LabeledContent(localized("动物和毛线球不透明度", "Pet and Yarn Opacity")) {
            Slider(value: $opacity, in: 0.1...1).frame(width: 162)
            Text(opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(
              width: 52)
          }
          Picker(localized("指针", "Pointer"), selection: $pointer) {
            ForEach(Pointer.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
          }
        }
        Section(localized("互动与性能", "Interaction and Performance")) {
          Toggle(localized("动物音效", "Animal Sounds"), isOn: $sounds)
          Toggle(localized("低占用模式（60 帧）", "Low Power Mode (60 FPS)"), isOn: $lowPower)
          Text(
            localized(
              "睡着后降至 10 帧，移动鼠标立即恢复。",
              "Animation drops to 10 FPS during sleep. Move the mouse to wake your pet.")
          ).font(.callout).foregroundStyle(.secondary)
        }
        Section(localized("启动与菜单栏", "Startup and Menu Bar")) {
          if login == .requiresApproval {
            Button(localized("前往系统设置批准登录项…", "Approve in System Settings…")) {
              SMAppService.openSystemSettingsLoginItems()
            }
          } else {
            Toggle(
              localized("登录时启动", "Open at Login"),
              isOn: Binding(get: { login == .enabled }, set: { _ in app.toggleLogin() }))
          }
          Toggle(localized("在菜单栏显示猫咪图标", "Show Cat Icon in Menu Bar"), isOn: $showIcon)
          Text(
            localized(
              "隐藏图标后，再次打开「猫猫光标」即可返回设置。",
              "If you hide the icon, reopen CatCursor to access settings.")
          ).font(.callout).foregroundStyle(.secondary)
        }
      }.formStyle(.grouped)
      Divider()
      HStack {
        Button(localized("退出猫猫光标", "Quit CatCursor")) { app.quit() }
        Spacer()
        Button(
          paused
            ? localized("恢复猫猫光标", "Resume CatCursor")
            : localized("暂停并恢复系统光标", "Pause and Restore System Pointer")
        ) { app.toggle() }
      }.padding()
    }.frame(width: 500, height: 680)
      .onChange(of: language) { app.updateLanguage() }
      .onChange(of: coat) {
        app.sounds.stop()
        app.apply()
      }
      .onChange(of: size) { app.apply() }
      .onChange(of: opacity) { app.apply() }
      .onChange(of: pointer) { app.apply() }
      .onChange(of: showIcon) { app.apply() }
      .onChange(of: sounds) { app.apply() }
      .onChange(of: lowPower) { app.apply() }
  }
}
