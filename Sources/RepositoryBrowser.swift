import SwiftUI

struct RepositoryFolder: Identifiable {
  let id: String
  let isRepository: Bool
  let folders: [RepositoryFolder]
  var name: String { URL(fileURLWithPath: id).lastPathComponent }
  var children: [RepositoryFolder]? { folders.isEmpty ? nil : folders }

  static func tree(paths: [String], root: String) -> [RepositoryFolder] {
    let repositories = Set(paths)
    var children: [String: Set<String>] = [:]
    for path in paths {
      var folder = path
      while folder != root {
        let parent = (folder as NSString).deletingLastPathComponent
        if !children[parent, default: []].insert(folder).inserted { break }
        folder = parent
      }
    }
    func descend(_ path: String) -> RepositoryFolder {
      let folders = (children[path] ?? []).sorted {
        let order = $0.localizedStandardCompare($1)
        return order == .orderedSame ? $0 < $1 : order == .orderedAscending
      }.map(descend)
      return RepositoryFolder(id: path, isRepository: repositories.contains(path), folders: folders)
    }
    let top = descend(root)
    return top.isRepository ? [top] : top.folders
  }
}

private typealias SummaryResult = Result<RepositorySummary, Error>

struct RepositoryBrowser: View {
  let excludes: [String]
  let isActive: Bool

  @State private var folders: [RepositoryFolder] = []
  @State private var summaries: [String: SummaryResult] = [:]
  @State private var selectedPath: String?
  @State private var unreadable = 0
  @State private var scanning = true
  @State private var readingStatuses = false
  @State private var refresh = 0
  @State private var completedScan: ScanRequest?

  private struct ScanRequest: Equatable {
    let excludes: [String]
    let refresh: Int
    let active: Bool
  }

  var body: some View {
    HSplitView {
      sidebar.frame(minWidth: 245, idealWidth: 295, maxWidth: 330)
      Group {
        if let selectedPath {
          RepositoryDetail(git: RepositoryGit(path: selectedPath), summary: summaries[selectedPath], refresh: refresh)
            .id(selectedPath)
        } else {
          ContentUnavailableView(L("Select a repository"), systemImage: "point.3.connected.trianglepath.dotted")
        }
      }
      .frame(minWidth: 470, maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: ScanRequest(excludes: excludes, refresh: refresh, active: isActive)) {
      let request = ScanRequest(excludes: excludes, refresh: refresh, active: isActive)
      if isActive && completedScan != request { await scan(request) }
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(L("Repositories")).font(.headline)
        Spacer()
        if scanning || readingStatuses { ProgressView().controlSize(.small) }
        Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }
          .help(L("Refresh repositories"))
          .accessibilityLabel(L("Refresh repositories"))
      }
      .padding(.horizontal, 8)

      if folders.isEmpty && !scanning {
        ContentUnavailableView(L("No repositories found"), systemImage: "folder")
      } else {
        List(selection: $selectedPath) {
          OutlineGroup(folders, children: \.children) { folder in
            if folder.isRepository {
              HStack(spacing: 5) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                  .foregroundStyle(.secondary)
                Text(folder.name).lineLimit(1)
                Spacer(minLength: 4)
                RepositoryStatusBadges(summary: summaries[folder.id], compact: true)
              }
              .tag(folder.id)
              .help(shortPath(folder.id))
            } else {
              Label(folder.name, systemImage: "folder").foregroundStyle(.secondary)
            }
          }
        }
        .listStyle(.sidebar)
      }

      VStack(alignment: .leading, spacing: 3) {
        Text(L("Compared with locally fetched remote refs."))
        if unreadable > 0 { Text(L("%d folders could not be read.", unreadable)) }
      }
      .font(.caption).foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.trailing, 4)
  }

  @MainActor private func scan(_ request: ScanRequest) async {
    scanning = true
    readingStatuses = false
    let exclusions = request.excludes
    let scan = await Task.detached(priority: .utility) {
      findRepositories(excludes: exclusions)
    }.value
    guard !Task.isCancelled else { return }
    folders = RepositoryFolder.tree(paths: scan.repos, root: home.path)
    unreadable = scan.unreadable.count
    if let selectedPath, !scan.repos.contains(selectedPath) { self.selectedPath = nil }
    let paths = Set(scan.repos)
    summaries = summaries.filter { paths.contains($0.key) }
    scanning = false
    readingStatuses = true

    for path in scan.repos {
      let summary = await Task.detached(priority: .utility) {
        Result { try RepositoryGit(path: path).summary() }
      }.value
      guard !Task.isCancelled else { return }
      summaries[path] = summary
    }
    readingStatuses = false
    completedScan = request
  }
}

private struct RepositoryStatusBadges: View {
  let summary: SummaryResult?
  var compact = false

  var body: some View {
    HStack(spacing: compact ? 6 : 12) {
      switch summary {
      case nil:
        if compact {
          Image(systemName: "ellipsis").foregroundStyle(.secondary).accessibilityLabel(L("Reading status…"))
        } else {
          Text(L("Reading status…")).foregroundStyle(.secondary)
        }
      case .failure(let error):
        badge(L("Status unavailable"), short: nil, icon: "exclamationmark.circle", color: .orange)
          .help(gitErrorMessage(error))
      case .success(let summary):
        let count = summary.changedFileCount
        if !compact || count > 0 || summary.status.didHitLimit {
          let countLabel = summary.status.didHitLimit ? "\(count)+" : "\(count)"
          badge(L("%@ changed files", countLabel), short: countLabel,
                icon: "square.and.pencil", color: count > 0 ? .orange : .secondary)
        }
        switch summary.comparison {
        case .noRemote:
          badge(L("No remote"), short: L("No remote"), icon: "link", color: .secondary)
        case .noRemoteRefs:
          badge(L("No fetched remote refs"), short: L("No refs"), icon: "questionmark.circle", color: .secondary)
        case .localOnly(let count):
          if !compact || count > 0 {
            badge(L("%d local-only commits", count), short: "\(count)",
                  icon: "arrow.up.circle", color: count > 0 ? .accentColor : .secondary)
          } else if summary.changedFileCount == 0 && !summary.status.didHitLimit {
            badge(L("Clean"), short: nil, icon: "checkmark", color: .secondary)
          }
        }
      }
    }
    .font(.caption)
    .fixedSize()
  }

  private func badge(_ label: String, short: String?, icon: String, color: Color) -> some View {
    HStack(spacing: 3) {
      Image(systemName: icon)
      if !compact || short != nil { Text(compact ? (short ?? label) : label).monospacedDigit() }
    }
    .foregroundStyle(color)
    .help(label)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }
}

private func gitErrorMessage(_ error: Error) -> String {
  guard let gitError = error as? RepositoryGitError else { return error.localizedDescription }
  guard let status = gitError.status else { return L("Could not read Git %@ output.", gitError.command) }
  return L("Git %1$@ failed (exit %2$d).", gitError.command, Int(status))
}

private struct RepositoryDetail: View {
  let git: RepositoryGit
  let summary: SummaryResult?
  let refresh: Int

  @State private var branchID: String?
  @State private var selectedCommitID: String?
  @State private var selectedChangeID: String?
  @State private var baseID: String?
  @State private var limit = 200
  @State private var mode: DiffMode = .commit
  @State private var history: RepositoryHistory?
  @State private var historyError: String?
  @State private var historyLoading = true
  @State private var patch: GitPatch?
  @State private var patchError: String?
  @State private var patchLoading = false

  private enum DiffMode: String {
    case commit, worktree, comparison
  }

  private struct HistoryRequest: Equatable {
    let branch: RepositoryBranch?
    let limit: Int
    let refresh: Int
  }

  private struct PatchRequest: Equatable {
    let diff: RepositoryDiff?
    let refresh: Int
  }

  private var details: RepositorySummary? { summary.flatMap { try? $0.get() } }
  private var branches: [RepositoryBranch] { details?.branches ?? [] }
  private var branch: RepositoryBranch? { branches.first { $0.id == branchID } }
  private var selectedCommit: GraphCommit? { history?.commits.first { $0.id == selectedCommitID } }
  private var changes: [FileChange] { details?.status.changes ?? [] }
  private var selectedChange: FileChange? { changes.first { $0.id == selectedChangeID } }
  private var base: RepositoryBranch? { branches.first { $0.id == baseID && $0.id != branchID } }

  private var diff: RepositoryDiff? {
    switch mode {
    case .commit: selectedCommit.map { .commit($0.hash) }
    case .worktree: selectedChange.map { .worktree($0) }
    case .comparison:
      if let branch, let base { .branches(base: base.tip, tip: branch.tip) } else { nil }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      VSplitView {
        historyPane.frame(minHeight: 125, idealHeight: 250)
        diffPane.frame(minHeight: 160, idealHeight: 270)
      }
    }
    .padding(.leading, 8)
    .task(id: HistoryRequest(branch: branch, limit: limit, refresh: refresh)) {
      await loadHistory()
    }
    .task(id: PatchRequest(diff: diff, refresh: refresh)) {
      await loadPatch()
    }
    .onChange(of: changes, initial: true) { _, current in
      if !current.contains(where: { $0.id == selectedChangeID }) { selectedChangeID = current.first?.id }
    }
    .onChange(of: branches) { _, current in
      guard details != nil else { return }
      if !current.contains(where: { $0.id == branchID }) { branchID = nil }
      if !current.contains(where: { $0.id == baseID }) { baseID = nil }
    }
    .onChange(of: branchID) {
      limit = 200
      history = nil
      selectedCommitID = nil
      if baseID == branchID { baseID = nil }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(URL(fileURLWithPath: git.path).lastPathComponent).font(.title2.weight(.semibold)).lineLimit(1)
      Text(shortPath(git.path)).font(.caption).foregroundStyle(.secondary)
        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
      HStack {
        RepositoryStatusBadges(summary: summary)
        Spacer()
        Picker(L("Branch"), selection: $branchID) {
          Text(L("All branches")).tag(nil as String?)
          branchOptions(branches)
        }
        .frame(maxWidth: 300)
      }
    }
  }

  @ViewBuilder private func branchOptions(_ branches: [RepositoryBranch]) -> some View {
    let local = branches.filter { !$0.isRemote }
    let remote = branches.filter(\.isRemote)
    if !local.isEmpty { Section(L("Local branches")) { branchItems(local) } }
    if !remote.isEmpty { Section(L("Fetched remote branches")) { branchItems(remote) } }
  }

  private func branchItems(_ branches: [RepositoryBranch]) -> some View {
    ForEach(branches) { branch in
      Text(branch.name + (branch.id == "refs/heads/" + (details?.status.branch ?? "") ? "  (HEAD)" : ""))
        .tag(Optional(branch.id))
    }
  }

  private var historyPane: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(L("Commit history")).font(.headline)
        Spacer()
        if historyLoading { ProgressView().controlSize(.small) }
        if history?.hasMore == true {
          Button(L("Load older commits")) { limit += 200 }.disabled(historyLoading)
        }
      }
      if let historyError {
        ContentUnavailableView(L("History unavailable"), systemImage: "exclamationmark.circle",
                               description: Text(historyError))
      } else if let history, !history.commits.isEmpty {
        CommitGraph(history: history, selection: $selectedCommitID)
      } else if !historyLoading {
        ContentUnavailableView(L("No commits"), systemImage: "clock")
      } else {
        Spacer()
      }
    }
    .padding(.bottom, 5)
  }

  private var diffPane: some View {
    VStack(alignment: .leading, spacing: 7) {
      Picker(L("Diff"), selection: $mode) {
        Text(L("Commit")).tag(DiffMode.commit)
        Text(L("Working tree")).tag(DiffMode.worktree)
        Text(L("Branch comparison")).tag(DiffMode.comparison)
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      switch mode {
      case .commit:
        if let selectedCommit {
          HStack {
            Text(selectedCommit.commit.shortHash).monospaced()
            Text(selectedCommit.commit.author)
            Text(displayDate(selectedCommit.commit.date))
            Spacer()
            if selectedCommit.parents.isEmpty {
              Text(L("Diff for root commit")).foregroundStyle(.secondary)
            } else {
              Text(L("Diff against first parent")).foregroundStyle(.secondary)
            }
          }
          .font(.caption).lineLimit(1)
        }
      case .worktree:
        if !changes.isEmpty {
          Picker(L("Changed file"), selection: $selectedChangeID) {
            ForEach(changes) { change in
              let path = change.originalPath.map { "\($0) → \(change.path)" } ?? change.path
              Text(L("%1$@ · %2$@ · %3$@", changeLabel(change.area), change.statusLetter, path))
                .tag(Optional(change.id))
            }
          }
        }
      case .comparison:
        if branch != nil {
          Picker(L("Base branch"), selection: $baseID) {
            Text(L("Select a base branch")).tag(nil as String?)
            branchOptions(branches.filter { $0.id != branchID })
          }
          Text(L("Changes from the common ancestor to the selected branch."))
            .font(.caption).foregroundStyle(.secondary)
        }
      }

      if let patchError {
        ContentUnavailableView(L("Diff unavailable"), systemImage: "exclamationmark.circle",
                               description: Text(patchError))
      } else if patchLoading {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let patch, !patch.text.isEmpty {
        PatchView(text: patch.text)
        if patch.truncated {
          Text(L("Showing the first 512 KiB of this diff.")).font(.caption).foregroundStyle(.secondary)
        }
      } else {
        ContentUnavailableView(emptyDiffMessage, systemImage: "doc.text.magnifyingglass")
      }
    }
    .padding(.top, 7)
  }

  private var emptyDiffMessage: String {
    switch mode {
    case .commit: selectedCommit == nil ? L("Select a commit") : L("No changes")
    case .worktree:
      if case .failure = summary { L("Status unavailable") }
      else if summary == nil { L("Reading status…") }
      else { changes.isEmpty ? L("No changed files") : L("No patch for this file") }
    case .comparison:
      branch == nil ? L("Select a branch above") : base == nil ? L("Select a base branch") : L("No changes")
    }
  }

  private func changeLabel(_ area: ChangeArea) -> String {
    switch area {
    case .staged: L("Staged")
    case .unstaged: L("Unstaged")
    case .untracked: L("Untracked")
    case .unmerged: L("Conflict")
    }
  }

  @MainActor private func loadHistory() async {
    let git = git
    let request = HistoryRequest(branch: branch, limit: limit, refresh: refresh)
    historyLoading = true
    historyError = nil
    let result = await Task.detached(priority: .userInitiated) {
      Result { try git.history(branch: request.branch, limit: request.limit) }
    }.value
    guard !Task.isCancelled else { return }
    historyLoading = false
    switch result {
    case .success(let history):
      self.history = history
      if !history.commits.contains(where: { $0.id == selectedCommitID }) {
        selectedCommitID = history.commits.first?.id
      }
    case .failure(let error):
      history = nil
      selectedCommitID = nil
      historyError = gitErrorMessage(error)
    }
  }

  @MainActor private func loadPatch() async {
    patchError = nil
    patch = nil
    patchLoading = false
    guard let diff else { return }
    patchLoading = true
    let git = git
    let result = await Task.detached(priority: .userInitiated) { Result { try git.patch(for: diff) } }.value
    guard !Task.isCancelled else { return }
    patchLoading = false
    switch result {
    case .success(let patch): self.patch = patch
    case .failure(let error): patchError = gitErrorMessage(error)
    }
  }
}
