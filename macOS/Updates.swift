import Cocoa

struct Release: Decodable {
  let tag_name: String
  let draft, prerelease: Bool

  func newerURL(than current: String) -> URL? {
    func version(_ value: String) -> [Int]? {
      let parts = value.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 3,
        parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
      else { return nil }
      let numbers = parts.compactMap { Int($0) }
      return numbers.count == 3 ? numbers : nil
    }
    let tag = tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
    guard !draft, !prerelease, let installed = version(current), let latest = version(tag),
      installed.lexicographicallyPrecedes(latest)
    else { return nil }
    return URL(string: "https://github.com/SpaceX-Vision/CatCursor/releases/tag/" + tag_name)
  }
}

extension App {
  func scheduleUpdates() {
    updateTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      self?.checkUpdate()
    }
    checkUpdate()
  }

  func checkUpdate() {
    guard !checkingUpdate,
      let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        as? String
    else { return }
    checkingUpdate = true
    let url = URL(string: "https://api.github.com/repos/SpaceX-Vision/CatCursor/releases/latest")!
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.setValue("CatCursor", forHTTPHeaderField: "User-Agent")
    let session = URLSession(configuration: .ephemeral)
    session.dataTask(with: request) { [weak self] data, response, error in
      DispatchQueue.main.async {
        guard let self else { return }
        defer { self.checkingUpdate = false }
        guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
          let data, let release = try? JSONDecoder().decode(Release.self, from: data),
          let page = release.newerURL(than: installed)
        else { return }
        let alert = NSAlert()
        alert.messageText = localized("猫猫光标有新版本", "CatCursor Update Available")
        alert.informativeText = localized(
          "当前版本为 \(installed)，新版本为 \(release.tag_name)。请前往 GitHub 下载适合这台 Mac 的版本。选择稍后提醒，一小时后将再次检查。",
          "You’re using \(installed). Get \(release.tag_name) for your Mac on GitHub, or choose Remind Me Later to check again in an hour."
        )
        alert.addButton(withTitle: localized("前往 GitHub 下载", "View Release on GitHub"))
        alert.addButton(withTitle: localized("稍后提醒", "Remind Me Later")).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
          NSWorkspace.shared.open(page)
        } else {
          self.updateTimer?.fireDate = Date(timeIntervalSinceNow: 3600)
        }
      }
    }.resume()
    session.finishTasksAndInvalidate()
  }
}
