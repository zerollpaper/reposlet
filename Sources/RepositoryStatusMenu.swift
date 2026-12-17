import AppKit
import Combine

@MainActor
final class RepositoryStatusMenu: NSObject, NSMenuDelegate {
  private let inventory: RepositoryInventory
  private weak var appDelegate: AppDelegate?
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var rows: [RepositoryStatusFilter: NSMenuItem] = [:]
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
      let row = menu.addItem(withTitle: filter.title, action: #selector(open(_:)), keyEquivalent: "")
      row.target = self
      row.image = NSImage(systemSymbolName: filter.icon, accessibilityDescription: nil)
      row.representedObject = filter
      rows[filter] = row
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
    for (filter, row) in rows {
      let count = overview?.counts[filter]?.formatted(.number.locale(uiLocale)) ?? "—"
      row.title = "\(filter.title)  \(count)"
    }
    progress.title = phase == .discovering ? L("Finding repositories…") : L("Reading status…")
    progress.isHidden = phase == .ready
    warning.title = L("Some repository statuses are unavailable.")
    warning.isHidden = overview?.hasUnavailableStatuses != true
  }

  @objc private func open(_ sender: NSMenuItem) {
    appDelegate?.showRepositories(filter: sender.representedObject as? RepositoryStatusFilter)
  }

  @objc private func refresh() { inventory.refresh() }
}
