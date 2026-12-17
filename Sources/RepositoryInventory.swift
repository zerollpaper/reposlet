import Combine
import Foundation

@MainActor
final class RepositoryInventory: ObservableObject {
  struct Overview {
    let matchingPaths: [RepositoryStatusFilter: [String]]
    let hasUnavailableStatuses: Bool
  }

  enum Phase {
    case discovering, readingStatuses, ready
  }

  @Published private(set) var folders: [RepositoryFolder] = []
  @Published private(set) var paths: [String] = []
  @Published private(set) var summaries: [String: SummaryResult] = [:]
  @Published private(set) var phase: Phase = .discovering
  @Published private(set) var unreadable = 0
  @Published private(set) var overview: Overview?
  @Published private(set) var refreshVersion = 0
  @Published private(set) var repositoryRefreshes: [String: Int] = [:]

  private var scope: RepositorySearchScope?
  private var scanTask: Task<Void, Never>?
  private var watchedDirectories: [String: Set<String>] = [:]
  private var menuSession: UUID?
  private var menuMonitor: RepositoryChangeMonitor?
  private var pendingChanges: Set<String> = []
  private var changedStatusTask: Task<Void, Never>?

  func updateScope(_ scope: RepositorySearchScope) {
    guard self.scope != scope else { return }
    self.scope = scope
    overview = nil
    refresh()
  }

  func beginMenuUpdates() {
    guard menuSession == nil else { return }
    menuSession = UUID()
    installMenuMonitor()
    if scanTask == nil { refresh() }
  }

  func endMenuUpdates() {
    menuSession = nil
    menuMonitor = nil
    pendingChanges.removeAll()
    changedStatusTask?.cancel()
    changedStatusTask = nil
  }

  func refresh() {
    guard let scope else { return }
    scanTask?.cancel()
    changedStatusTask?.cancel()
    changedStatusTask = nil
    phase = .discovering
    refreshVersion += 1
    let version = refreshVersion
    scanTask = Task.detached(priority: .utility) { [weak self] in
      await self?.scan(scope: scope, version: version)
    }
  }

  func updateSummary(_ summary: SummaryResult, for path: String) {
    applySummaries([path: summary])
  }

  func count(_ filter: RepositoryStatusFilter, in paths: [String]) -> Int {
    matchingPaths(for: filter, in: paths).count
  }

  private func matchingPaths(for filter: RepositoryStatusFilter, in paths: [String]) -> LazyFilterSequence<[String]> {
    let filters: Set<RepositoryStatusFilter> = [filter]
    return paths.lazy.filter { [summaries] path in
      RepositoryStatusFilter.includes(summaries[path].flatMap { try? $0.get() }, matchingAny: filters)
    }
  }

  private func updateOverview() {
    let matchingPaths = Dictionary(uniqueKeysWithValues: RepositoryStatusFilter.allCases.map { filter in
      (filter, Array(matchingPaths(for: filter, in: paths)))
    })
    let hasUnavailableStatuses = unreadable > 0 || paths.contains { path in
      if case .failure = summaries[path] { return true }
      return false
    }
    overview = Overview(matchingPaths: matchingPaths, hasUnavailableStatuses: hasUnavailableStatuses)
  }

  private func applySummaries(_ updates: [String: SummaryResult]) {
    var didUpdate = false
    for (path, summary) in updates where paths.contains(path) && scope?.includes(path) == true {
      summaries[path] = summary
      repositoryRefreshes[path, default: 0] += 1
      didUpdate = true
    }
    if didUpdate, phase == .ready { updateOverview() }
  }

  private func installMenuMonitor() {
    menuMonitor = nil
    guard let session = menuSession, !watchedDirectories.isEmpty else { return }
    menuMonitor = RepositoryChangeMonitor(directories: Array(watchedDirectories.keys), onChanges: { [weak self] changes in
      guard let self, self.menuSession == session else { return }
      self.queueChangedRepositories(changes)
    })
  }

  private func queueChangedRepositories(_ changes: [RepositoryChangeMonitor.Change]) {
    for change in changes {
      var path = change.path
      while !path.isEmpty {
        if let repositories = watchedDirectories[path] { pendingChanges.formUnion(repositories) }
        if path == "/" { break }
        path = (path as NSString).deletingLastPathComponent
      }
      if change.includesDescendants {
        for (directory, repositories) in watchedDirectories where isInside(directory, change.path) {
          pendingChanges.formUnion(repositories)
        }
      }
    }
    refreshChangedRepositories()
  }

  private func refreshChangedRepositories() {
    guard let session = menuSession, scanTask == nil, changedStatusTask == nil, !pendingChanges.isEmpty else { return }
    let changedPaths = pendingChanges.intersection(paths).sorted()
    pendingChanges.removeAll()
    guard !changedPaths.isEmpty else { return }

    let version = refreshVersion
    let revisions = repositoryRefreshes
    changedStatusTask = Task.detached(priority: .utility) { [weak self] in
      var updates: [String: SummaryResult] = [:]
      for path in changedPaths {
        guard !Task.isCancelled else { return }
        updates[path] = Result { try RepositoryGit(path: path).summary() }
      }
      let completed = updates
      await MainRunLoop.perform { [weak self] in
        guard let self, self.menuSession == session, self.refreshVersion == version else { return }
        let current = completed.filter { path, _ in self.repositoryRefreshes[path, default: 0] == revisions[path, default: 0] }
        self.applySummaries(current)
        self.changedStatusTask = nil
        self.refreshChangedRepositories()
      }
    }
  }

  private nonisolated func scan(scope: RepositorySearchScope, version: Int) async {
    let result = findRepositories(in: scope)
    guard !Task.isCancelled else { return }
    let newFolders = RepositoryFolder.tree(paths: result.repos, scope: scope)
    var watched: [String: Set<String>] = [:]
    for path in result.repos {
      guard !Task.isCancelled else { return }
      for directory in RepositoryGit(path: path).changeMonitorDirectories() {
        watched[directory, default: []].insert(path)
      }
    }
    let directories = watched
    await MainRunLoop.perform {
      guard self.refreshVersion == version else { return }
      self.folders = newFolders
      self.paths = result.repos
      self.unreadable = result.unreadable.count
      let currentPaths = Set(result.repos)
      self.summaries = self.summaries.filter { path, _ in currentPaths.contains(path) }
      self.repositoryRefreshes = self.repositoryRefreshes.filter { path, _ in currentPaths.contains(path) }
      if self.watchedDirectories != directories {
        self.watchedDirectories = directories
        self.installMenuMonitor()
      }
      self.phase = .readingStatuses
    }

    for path in result.repos {
      let revision = await MainRunLoop.perform { self.repositoryRefreshes[path, default: 0] }
      guard !Task.isCancelled else { return }
      let summary = Result { try RepositoryGit(path: path).summary() }
      await MainRunLoop.perform {
        guard self.refreshVersion == version, self.repositoryRefreshes[path, default: 0] == revision else { return }
        self.summaries[path] = summary
      }
    }

    await MainRunLoop.perform {
      guard self.refreshVersion == version else { return }
      self.updateOverview()
      self.phase = .ready
      self.scanTask = nil
      self.refreshChangedRepositories()
    }
  }
}
