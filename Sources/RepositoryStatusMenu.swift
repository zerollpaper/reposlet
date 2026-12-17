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

    let icon = NSImage(systemSymbolName: "point.3.connected.trianglepath.dotted", accessibilityDescription: "Reposlet")
      ?? NSImage(systemSymbolName: "folder", accessibilityDescription: "Reposlet")
    icon?.isTemplate = true
    statusItem.button?.image = icon
    statusItem.button?.setAccessibilityLabel("Reposlet")
    statusItem.button?.toolTip = "Reposlet"
    buildMenu()

    observation = inventory.$overview.combineLatest(inventory.$phase).sink { [weak self] overview, phase in
      self?.update(overview, phase: phase)
    }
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
