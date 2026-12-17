import AppKit
import Combine
import CoreFoundation

@MainActor
final class RepositoryInventory: ObservableObject {
  struct Overview {
    let counts: [RepositoryStatusFilter: Int]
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

  func updateScope(_ scope: RepositorySearchScope) {
    guard self.scope != scope else { return }
    self.scope = scope
    overview = nil
    refresh()
  }

  func refreshIfIdle() {
    guard scanTask == nil else { return }
    refresh()
  }

  func refresh() {
    guard let scope else { return }
    scanTask?.cancel()
    phase = .discovering
    refreshVersion += 1
    let version = refreshVersion
    scanTask = Task.detached(priority: .utility) { [weak self] in
      await self?.scan(scope: scope, version: version)
    }
  }

  func updateSummary(_ summary: SummaryResult, for path: String) {
    guard paths.contains(path), scope?.includes(path) == true else { return }
    summaries[path] = summary
    repositoryRefreshes[path, default: 0] += 1
    if phase == .ready { updateOverview() }
  }

  func count(_ filter: RepositoryStatusFilter, in paths: [String]) -> Int {
    let filters: Set<RepositoryStatusFilter> = [filter]
    return paths.count { path in
      RepositoryStatusFilter.includes(summaries[path].flatMap { try? $0.get() }, matchingAny: filters)
    }
  }

  private func updateOverview() {
    let counts = Dictionary(uniqueKeysWithValues: RepositoryStatusFilter.allCases.map { ($0, count($0, in: paths)) })
    let hasUnavailableStatuses = unreadable > 0 || paths.contains { path in
      if case .failure = summaries[path] { return true }
      return false
    }
    overview = Overview(counts: counts, hasUnavailableStatuses: hasUnavailableStatuses)
  }

  private nonisolated func scan(scope: RepositorySearchScope, version: Int) async {
    let result = findRepositories(in: scope)
    guard !Task.isCancelled else { return }
    let newFolders = RepositoryFolder.tree(paths: result.repos, scope: scope)
    await Self.onMainRunLoop {
      guard self.refreshVersion == version else { return }
      self.folders = newFolders
      self.paths = result.repos
      self.unreadable = result.unreadable.count
      let currentPaths = Set(result.repos)
      self.summaries = self.summaries.filter { path, _ in currentPaths.contains(path) }
      self.repositoryRefreshes = self.repositoryRefreshes.filter { path, _ in currentPaths.contains(path) }
      self.phase = .readingStatuses
    }

    for path in result.repos {
      let revision = await Self.onMainRunLoop { self.repositoryRefreshes[path, default: 0] }
      guard !Task.isCancelled else { return }
      let summary = Result { try RepositoryGit(path: path).summary() }
      await Self.onMainRunLoop {
        guard self.refreshVersion == version, self.repositoryRefreshes[path, default: 0] == revision else { return }
        self.summaries[path] = summary
      }
    }

    await Self.onMainRunLoop {
      guard self.refreshVersion == version else { return }
      self.updateOverview()
      self.phase = .ready
      self.scanTask = nil
    }
  }

  private nonisolated static func onMainRunLoop<T: Sendable>(_ update: @escaping @MainActor @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      // AppKit tracks an open menu in a separate run loop mode.
      let runLoop = CFRunLoopGetMain()
      let modes = [RunLoop.Mode.common.rawValue, RunLoop.Mode.eventTracking.rawValue] as CFArray
      CFRunLoopPerformBlock(runLoop, modes) {
        continuation.resume(returning: MainActor.assumeIsolated { update() })
      }
      CFRunLoopWakeUp(runLoop)
    }
  }
}
