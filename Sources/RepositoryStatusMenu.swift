import AppKit
import Combine

@MainActor
final class RepositoryStatusMenu: NSObject, NSMenuDelegate {
  private struct StatusRow {
    let item: NSMenuItem
    let submenu: NSMenu
    var paths: [String] = []
  }

  private let inventory: RepositoryInventory
  private weak var appDelegate: AppDelegate?
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var rows: [RepositoryStatusFilter: StatusRow] = [:]
  private let progress = NSMenuItem()
  private let warning = NSMenuItem()
  private var observation: AnyCancellable?

  init(appDelegate: AppDelegate) {
    self.inventory = appDelegate.model.repositories
    self.appDelegate = appDelegate
    super.init()

    statusItem.button?.image = Self.tagIcon()
    statusItem.button?.setAccessibilityLabel("Reposlet")
    statusItem.button?.toolTip = "Reposlet"
    buildMenu()

    observation = inventory.$overview.combineLatest(inventory.$phase).sink { [weak self] overview, phase in
      self?.update(overview, phase: phase)
    }
  }

  private static func tagIcon() -> NSImage {
    let icon = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      context.translateBy(x: rect.midX, y: rect.midY)
      context.rotate(by: -.pi / 9)
      context.beginTransparencyLayer(auxiliaryInfo: nil)

      // Give the app icon's tag and branch room to read at menu bar size.
      let tag = CGMutablePath()
      tag.move(to: CGPoint(x: -4.3, y: -5.75))
      tag.addLine(to: CGPoint(x: 7.4, y: -5.75))
      tag.addQuadCurve(to: CGPoint(x: 9.25, y: -4), control: CGPoint(x: 9.25, y: -5.75))
      tag.addLine(to: CGPoint(x: 9.25, y: 4))
      tag.addQuadCurve(to: CGPoint(x: 7.4, y: 5.75), control: CGPoint(x: 9.25, y: 5.75))
      tag.addLine(to: CGPoint(x: -4.3, y: 5.75))
      tag.addQuadCurve(to: CGPoint(x: -5.8, y: 5.05), control: CGPoint(x: -5.2, y: 5.75))
      tag.addLine(to: CGPoint(x: -9, y: 0.9))
      tag.addQuadCurve(to: CGPoint(x: -9, y: -0.9), control: CGPoint(x: -9.7, y: 0))
      tag.addLine(to: CGPoint(x: -5.8, y: -5.05))
      tag.addQuadCurve(to: CGPoint(x: -4.3, y: -5.75), control: CGPoint(x: -5.2, y: -5.75))
      tag.closeSubpath()
      context.setFillColor(gray: 0, alpha: 1)
      context.addPath(tag)
      context.fillPath()

      // Cut out the hole and branch so AppKit can tint the whole tag as one template.
      context.setBlendMode(.destinationOut)
      context.fillEllipse(in: CGRect(x: -7.3, y: -1.1, width: 2.2, height: 2.2))
      let branch = CGMutablePath()
      branch.move(to: CGPoint(x: -0.45, y: -1.82))
      branch.addLine(to: CGPoint(x: -0.45, y: 1.92))
      branch.move(to: CGPoint(x: 5.15, y: -1.32))
      branch.addCurve(to: CGPoint(x: -0.45, y: 1.92),
                      control1: CGPoint(x: 5.15, y: 1.4), control2: CGPoint(x: -0.45, y: 0.5))
      let radius: CGFloat = 1.18
      let nodes = [CGPoint(x: -0.45, y: -3), CGPoint(x: -0.45, y: 3.1), CGPoint(x: 5.15, y: -2.5)]
      for node in nodes {
        branch.addEllipse(in: CGRect(x: node.x - radius, y: node.y - radius, width: 2 * radius, height: 2 * radius))
      }
      context.setStrokeColor(gray: 0, alpha: 1)
      context.setLineWidth(1.3)
      context.setLineCap(.round)
      context.addPath(branch)
      context.strokePath()

      context.endTransparencyLayer()
      context.restoreGState()
      return true
    }
    icon.isTemplate = true
    return icon
  }

  func buildMenu() {
    let menu = NSMenu()
    menu.delegate = self
    for filter in RepositoryStatusFilter.allCases {
      let item = menu.addItem(withTitle: filter.title, action: nil, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: filter.icon, accessibilityDescription: nil)
      item.isEnabled = false
      let submenu = NSMenu(title: filter.title)
      submenu.addItem(.separator())
      let openList = submenu.addItem(withTitle: L("Open Matching Repositories"), action: #selector(open(_:)), keyEquivalent: "")
      openList.target = self
      openList.representedObject = filter
      rows[filter] = StatusRow(item: item, submenu: submenu)
    }
    statusItem.menu?.removeItem(progress)
    statusItem.menu?.removeItem(warning)
    menu.addItem(progress)
    menu.addItem(warning)

    menu.addItem(.separator())
    menu.addItem(withTitle: L("Open Repositories"), action: #selector(open(_:)), keyEquivalent: "").target = self
    menu.addItem(withTitle: L("Refresh repositories"), action: #selector(refresh), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: L("Settings…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: "").target = appDelegate
    menu.addItem(withTitle: L("About Reposlet"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "").target = appDelegate
    menu.addItem(withTitle: L("Check for Updates…"), action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "").target = appDelegate
    menu.addItem(.separator())
    menu.addItem(withTitle: L("Quit Reposlet"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
    statusItem.menu = menu
    update(inventory.overview, phase: inventory.phase)
  }

  func menuWillOpen(_ menu: NSMenu) {
    if let appDelegate, let window = appDelegate.window,
       !NSApp.isActive || !window.isOnActiveSpace || !window.isVisible || window.isMiniaturized {
      // Let Launch Services reopen the app so macOS can switch to the window's Space.
      MainRunLoop.enqueue { [weak menu, weak appDelegate] in
        menu?.cancelTrackingWithoutAnimation()
        guard let appDelegate, appDelegate.window != nil else { return }
        if !NSWorkspace.shared.open(Bundle.main.bundleURL) { appDelegate.showRepositories() }
      }
      return
    }
    inventory.beginMenuUpdates()
  }

  func menuDidClose(_ menu: NSMenu) {
    inventory.endMenuUpdates()
  }

  private func update(_ overview: RepositoryInventory.Overview?, phase: RepositoryInventory.Phase) {
    for filter in RepositoryStatusFilter.allCases {
      let paths = overview?.matchingPaths[filter]
      let count = paths?.count.formatted(.number.locale(uiLocale)) ?? "—"
      updateRow(filter, paths: paths ?? [], count: count)
    }
    progress.title = phase == .discovering ? L("Finding repositories…") : L("Reading status…")
    progress.isHidden = phase == .ready
    warning.title = L("Some repository statuses are unavailable.")
    warning.isHidden = overview?.hasUnavailableStatuses != true
  }

  private func updateRow(_ filter: RepositoryStatusFilter, paths: [String], count: String) {
    guard var row = rows[filter] else { return }
    let title = "\(filter.title)  \(count)"
    if row.item.title != title { row.item.title = title }
    guard row.paths != paths else { return }
    row.paths = paths
    rows[filter] = row

    let repositories = paths.map { (path: $0, name: ($0 as NSString).lastPathComponent) }.sorted { lhs, rhs in
      let order = lhs.name.localizedStandardCompare(rhs.name)
      return order == .orderedSame ? lhs.path < rhs.path : order == .orderedAscending
    }
    let names = Dictionary(grouping: repositories) { $0.name }
    let remaining = Set(paths)
    for item in row.submenu.items {
      if let path = item.representedObject as? String, !remaining.contains(path) {
        row.submenu.removeItem(item)
      }
    }
    for (index, repository) in repositories.enumerated() {
      let title = names[repository.name, default: []].count > 1
        ? "\(repository.name)  ·  \(shortPath((repository.path as NSString).deletingLastPathComponent))"
        : repository.name
      if let item = row.submenu.item(at: index), item.representedObject as? String == repository.path {
        if item.title != title { item.title = title }
      } else {
        let item = NSMenuItem(title: title, action: #selector(openRepository(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = repository.path
        item.toolTip = shortPath(repository.path)
        row.submenu.insertItem(item, at: index)
      }
    }
    if paths.isEmpty {
      row.item.submenu = nil
    } else if row.item.submenu == nil {
      row.item.submenu = row.submenu
    }
    row.item.isEnabled = !paths.isEmpty
  }

  @objc private func open(_ sender: NSMenuItem) {
    let navigation = (sender.representedObject as? RepositoryStatusFilter).map(RepositoryNavigation.filter)
    appDelegate?.showRepositories(navigation: navigation)
  }

  @objc private func openRepository(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }
    appDelegate?.showRepositories(navigation: .repository(path))
  }

  @objc private func refresh() { inventory.refresh() }
}
