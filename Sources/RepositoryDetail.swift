import SwiftUI

struct RepositoryDetail: View {
  let git: RepositoryGit
  let summary: SummaryResult?
  let refresh: Int

  @State private var branchID: String?
  @State private var selectedCommitID: String?
  @State private var baseID: String?
  @State private var comparisonBranchID: String?
  @State private var limit = 200
  @State private var mode: DiffMode = .commit
  @State private var history: RepositoryHistory?
  @State private var historyError: String?
  @State private var historyLoading = true
  @State private var remoteLinks: [RepositoryRemoteLink] = []
  @Environment(\.openURL) private var openURL

  private enum DiffMode: String {
    case commit, worktree, comparison
  }

  private struct HistoryRequest: Equatable {
    let branch: RepositoryBranch?
    let limit: Int
    let refresh: Int
  }

  private var details: RepositorySummary? { summary.flatMap { try? $0.get() } }
  private var branches: [RepositoryBranch] { details?.branches ?? [] }
  private var branch: RepositoryBranch? { branches.first { $0.id == branchID } }
  private var selectedCommit: GraphCommit? { history?.commits.first { $0.id == selectedCommitID } }
  private var comparisonBranch: RepositoryBranch? { branches.first { $0.id == comparisonBranchID } }
  private var base: RepositoryBranch? { branches.first { $0.id == baseID && $0.id != comparisonBranchID } }
  private var headBranchID: String? {
    details?.status.branch.map { "refs/heads/" + $0 }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      HistoryDiffSplit(history: historyPane, diff: diffPane)
    }
    .task(id: HistoryRequest(branch: branch, limit: limit, refresh: refresh)) {
      await loadHistory()
    }
    .task(id: refresh) {
      let git = git
      let links = await Task.detached(priority: .utility) { (try? git.remoteLinks()) ?? [] }.value
      guard !Task.isCancelled else { return }
      remoteLinks = links
    }
    .onChange(of: branches, initial: true) { _, current in
      guard details != nil else { return }
      if !current.contains(where: { $0.id == branchID }) { branchID = nil }
      if !current.contains(where: { $0.id == baseID }) { baseID = nil }
      if !current.contains(where: { $0.id == comparisonBranchID }) {
        comparisonBranchID = current.first { $0.id == headBranchID }?.id
      }
    }
    .onChange(of: branchID) {
      limit = 200
      history = nil
      selectedCommitID = nil
      if let branchID { comparisonBranchID = branchID }
    }
    .onChange(of: comparisonBranchID) {
      if baseID == comparisonBranchID { baseID = nil }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Image(systemName: "point.3.connected.trianglepath.dotted")
          .font(.system(size: 20, weight: .medium))
          .foregroundStyle(.tint)
          .frame(width: 40, height: 40)
          .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 3) {
          Text(URL(fileURLWithPath: git.path).lastPathComponent)
            .font(.title2.weight(.semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
          Text(shortPath(git.path)).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }

        Spacer()

        remoteControls
        Button { revealInFinder(git.path) } label: { Image(systemName: "folder") }
          .help(L("Show in Finder"))
          .accessibilityLabel(L("Show in Finder"))
      }

      HStack(spacing: 10) {
        if let head = details?.status.branch {
          Label(head == "(detached)" ? L("Detached HEAD") : head, systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
            .font(.caption.weight(.medium))
            .foregroundStyle(.tint)
            .lineLimit(1)
            .help(L("Checked-out branch"))
          Divider().frame(height: 13)
        }
        RepositoryStatusBadges(summary: summary)
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
  }

  @ViewBuilder private var remoteControls: some View {
    if remoteLinks.count == 1, let link = remoteLinks.first {
      Link(destination: link.url) {
        Label(link.name, systemImage: "arrow.up.right")
          .lineLimit(1)
      }
      .help(link.url.absoluteString)
      .accessibilityLabel(L("Open %@ in Browser", link.name))
    } else if !remoteLinks.isEmpty {
      Menu {
        ForEach(remoteLinks) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label(L("Remotes"), systemImage: "arrow.up.right")
      }
      .fixedSize()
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
      Text(branch.name + (branch.id == headBranchID ? "  (HEAD)" : ""))
        .tag(Optional(branch.id))
    }
  }

  private var historyPane: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Label(L("Commit history"), systemImage: "point.3.connected.trianglepath.dotted")
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        if historyLoading { ProgressView().controlSize(.small) }
        if history?.hasMore == true {
          Button(L("Load older commits")) { limit += 200 }.disabled(historyLoading)
        }
        Picker(L("Branch"), selection: $branchID) {
          Text(L("All branches")).tag(nil as String?)
          branchOptions(branches)
        }
        .labelsHidden()
        .frame(idealWidth: 180, maxWidth: 240)
      }
      .controlSize(.small)
      .padding(.horizontal, 14)
      .frame(height: 37)
      Divider()
      if let historyError {
        ContentUnavailableView(L("History unavailable"), systemImage: "exclamationmark.circle",
                               description: Text(historyError))
      } else if let history, !history.commits.isEmpty {
        CommitGraph(history: history, selection: $selectedCommitID) { mode = .commit }
      } else if !historyLoading {
        ContentUnavailableView(L("No commits"), systemImage: "clock")
      } else {
        Spacer()
      }
    }
  }

  private var diffPane: some View {
    VStack(alignment: .leading, spacing: 0) {
      diffToolbar
      Divider()
      diffContext
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 38)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
      Divider()
      GeometryReader { pane in
        diffContent.frame(width: pane.size.width, height: pane.size.height)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var diffToolbar: some View {
    HStack(spacing: 10) {
      Label(L("Diff"), systemImage: "plus.forwardslash.minus").font(.headline)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      Picker(L("Diff"), selection: $mode) {
        Text(L("Commit")).tag(DiffMode.commit)
        Text(L("Working tree")).tag(DiffMode.worktree)
        Text(L("Branch comparison")).tag(DiffMode.comparison)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
    }
    .padding(.horizontal, 14)
    .frame(height: 38)
    .background(.bar)
  }

  @ViewBuilder private var diffContext: some View {
    switch mode {
    case .commit:
      if let selectedCommit {
        commitContext(selectedCommit)
      } else {
        Label(L("Select a commit"), systemImage: "point.3.connected.trianglepath.dotted")
          .font(.callout).foregroundStyle(.secondary)
      }
    case .worktree:
      worktreeContext
    case .comparison:
      comparisonControls
    }
  }

  @ViewBuilder private var diffContent: some View {
    switch mode {
    case .commit:
      if let selectedCommit {
        revisionFiles(.commit(selectedCommit.hash))
      } else {
        diffPlaceholder(L("Select a commit"), description: L("Choose a commit in the history to see its changed files."))
      }
    case .worktree:
      if let details {
        FileDiffBrowser(git: git, source: .worktree(details.status.changes), refresh: refresh)
      } else if case .failure = summary {
        diffPlaceholder(L("Status unavailable"))
      } else {
        ProgressView(L("Reading status…")).controlSize(.small)
      }
    case .comparison:
      if let base, let comparisonBranch {
        revisionFiles(.branches(base: base.tip, tip: comparisonBranch.tip))
      } else {
        diffPlaceholder(comparisonBranch == nil ? L("Select a branch") : L("Select a base branch"),
                        description: L("Changes from the common ancestor to the selected branch."))
      }
    }
  }

  private func revisionFiles(_ comparison: RevisionComparison) -> some View {
    FileDiffBrowser(git: git, source: .revision(comparison), refresh: refresh).id(comparison)
  }

  private func diffPlaceholder(_ message: String, description: String? = nil) -> some View {
    ContentUnavailableView(message, systemImage: "doc.text.magnifyingglass", description: description.map { Text($0) })
  }

  private func commitContext(_ commit: GraphCommit) -> some View {
    HStack(spacing: 8) {
      Text(commit.commit.shortHash).font(.caption.monospaced().weight(.semibold))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
        .help(commit.hash)
      Text(commit.commit.author).font(.callout)
      Text(displayDate(commit.commit.date)).font(.caption).foregroundStyle(.secondary)
      Spacer()
      Text(commit.parents.isEmpty ? L("Diff for root commit") : L("Diff against first parent"))
        .font(.caption).foregroundStyle(.secondary)
    }
    .lineLimit(1)
  }

  private var worktreeContext: some View {
    let groups = Dictionary(grouping: details?.status.changes ?? [], by: \.area)
    return HStack(spacing: 8) {
      Label(L("Uncommitted changes"), systemImage: "square.and.pencil")
        .font(.callout)
        .foregroundStyle(.secondary)
      Spacer(minLength: 4)
      if details?.status.didHitLimit == true {
        Label(L("Showing a partial list"), systemImage: "ellipsis.circle")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        ForEach(ChangeArea.diffOrder, id: \.self) { area in
          if let files = groups[area] {
            Text(L("%1$@ %2$d", area.diffLabel, files.count))
              .font(.caption.weight(.medium).monospacedDigit())
              .padding(.horizontal, 7).padding(.vertical, 3)
              .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
          }
        }
      }
    }
    .lineLimit(1)
  }

  private var comparisonControls: some View {
    HStack(spacing: 9) {
      Picker(L("Base branch"), selection: $baseID) {
        Text(L("Choose…")).tag(nil as String?)
        branchOptions(branches.filter { $0.id != comparisonBranchID })
      }
      .frame(maxWidth: 250)
      .help(base?.name ?? L("Select a base branch"))
      Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
      Picker(L("Compare branch"), selection: $comparisonBranchID) {
        Text(L("Choose…")).tag(nil as String?)
        branchOptions(branches)
      }
      .frame(maxWidth: 250)
      .help(comparisonBranch?.name ?? L("Select a branch"))
      Spacer(minLength: 0)
      Image(systemName: "info.circle")
        .foregroundStyle(.secondary)
        .help(L("Changes from the common ancestor to the selected branch."))
        .accessibilityLabel(L("Changes from the common ancestor to the selected branch."))
    }
    .controlSize(.small)
    .lineLimit(1)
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

}

private struct HistoryDiffSplit<History: View, Diff: View>: View {
  let history: History
  let diff: Diff

  @Namespace private var splitSpace
  @State private var historyFraction = 0.43
  @State private var hoveringDivider = false

  private let dividerHeight: CGFloat = 6

  var body: some View {
    GeometryReader { geometry in
      let height = max(0, geometry.size.height - dividerHeight)
      let upperHeight = constrained(height * historyFraction, in: height)

      VStack(spacing: 0) {
        history.frame(height: upperHeight)
        Rectangle()
          .fill(hoveringDivider ? Color.accentColor.opacity(0.25) : Color(nsColor: .windowBackgroundColor))
          .frame(height: dividerHeight)
          .overlay { Divider() }
          .contentShape(Rectangle())
          .onHover { hovering in
            hoveringDivider = hovering
            (hovering ? NSCursor.resizeUpDown : NSCursor.arrow).set()
          }
          .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(splitSpace)).onChanged { drag in
            moveDivider(to: drag.location.y - dividerHeight / 2, height: height)
          })
          .accessibilityElement()
          .accessibilityLabel(L("Resize history and diff panes"))
          .accessibilityValue(height > 0 ? Double(upperHeight / height).formatted(.percent.precision(.fractionLength(0))) : "")
          .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: moveDivider(to: upperHeight + 24, height: height)
            case .decrement: moveDivider(to: upperHeight - 24, height: height)
            @unknown default: break
            }
          }
        diff.frame(height: height - upperHeight, alignment: .topLeading)
      }
      .coordinateSpace(name: splitSpace)
    }
  }

  private func constrained(_ position: CGFloat, in height: CGFloat) -> CGFloat {
    let minimum = min(142, height)
    let maximum = max(minimum, height - 205)
    return min(maximum, max(minimum, position))
  }

  private func moveDivider(to position: CGFloat, height: CGFloat) {
    guard height > 0 else { return }
    historyFraction = constrained(position, in: height) / height
  }
}
