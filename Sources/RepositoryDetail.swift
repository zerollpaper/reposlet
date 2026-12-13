import SwiftUI

struct RepositoryDetail: View {
  let git: RepositoryGit
  let summary: SummaryResult?
  let refresh: Int

  @State private var branchID: String?
  @State private var selectedCommitID: String?
  @State private var selectedChangeID: String?
  @State private var baseID: String?
  @State private var comparisonBranchID: String?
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
  private var comparisonBranch: RepositoryBranch? { branches.first { $0.id == comparisonBranchID } }
  private var base: RepositoryBranch? { branches.first { $0.id == baseID && $0.id != comparisonBranchID } }
  private var headBranchID: String? {
    details?.status.branch.map { "refs/heads/" + $0 }
  }

  private var diff: RepositoryDiff? {
    switch mode {
    case .commit: selectedCommit.map { .commit($0.hash) }
    case .worktree: selectedChange.map { .worktree($0) }
    case .comparison:
      if let comparisonBranch, let base { .branches(base: base.tip, tip: comparisonBranch.tip) } else { nil }
    }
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
    .task(id: PatchRequest(diff: diff, refresh: refresh)) {
      await loadPatch()
    }
    .onChange(of: changes, initial: true) { _, current in
      if !current.contains(where: { $0.id == selectedChangeID }) { selectedChangeID = current.first?.id }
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
      Divider()

      switch mode {
      case .commit:
        if let selectedCommit {
          commitContext(selectedCommit)
          Divider()
        }
        patchContent
      case .worktree:
        if changes.isEmpty {
          patchContent
        } else {
          HSplitView {
            changedFiles
              .frame(minWidth: 145, idealWidth: 215, maxWidth: 240)
            VStack(alignment: .leading, spacing: 0) {
              if let selectedChange {
                Text(selectedChange.originalPath.map { "\($0) → \(selectedChange.path)" } ?? selectedChange.path)
                  .font(.caption.monospaced())
                  .lineLimit(1).truncationMode(.middle)
                  .padding(.horizontal, 12)
                  .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                Divider()
              }
              patchContent
            }
            .frame(minWidth: 305, maxWidth: .infinity)
          }
        }
      case .comparison:
        comparisonControls
        Divider()
        patchContent
      }
    }
  }

  private func commitContext(_ commit: GraphCommit) -> some View {
    HStack(spacing: 8) {
      Text(commit.commit.shortHash).font(.caption.monospaced().weight(.semibold))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
        .help(commit.hash)
      Text(commit.commit.author).font(.caption)
      Text(displayDate(commit.commit.date)).font(.caption).foregroundStyle(.secondary)
      Spacer()
      Text(commit.parents.isEmpty ? L("Diff for root commit") : L("Diff against first parent"))
        .font(.caption).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .padding(.horizontal, 14)
    .frame(height: 31)
  }

  private var comparisonControls: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 9) {
        Picker(L("Base branch"), selection: $baseID) {
          Text(L("Select a base branch")).tag(nil as String?)
          branchOptions(branches.filter { $0.id != comparisonBranchID })
        }
        Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
        Picker(L("Compare branch"), selection: $comparisonBranchID) {
          Text(L("Select a branch")).tag(nil as String?)
          branchOptions(branches)
        }
      }
      .controlSize(.small)
      Text(L("Changes from the common ancestor to the selected branch."))
        .font(.caption).foregroundStyle(.secondary)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  private var changedFiles: some View {
    List(selection: $selectedChangeID) {
      ForEach([ChangeArea.staged, .unstaged, .untracked, .unmerged], id: \.self) { area in
        let files = changes.filter { $0.area == area }
        if !files.isEmpty {
          Section(changeLabel(area)) {
            ForEach(files) { change in
              HStack(spacing: 6) {
                Text(change.statusLetter).font(.caption.monospaced().weight(.semibold))
                  .foregroundStyle(area == .unmerged ? Color.orange : .accentColor)
                  .frame(minWidth: 16)
                Text(change.path).font(.callout).lineLimit(1).truncationMode(.middle)
              }
              .tag(change.id)
              .help(change.path)
            }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .accessibilityLabel(L("Changed files"))
    .scrollContentBackground(.hidden)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder private var patchContent: some View {
    if let patchError {
      ContentUnavailableView(L("Diff unavailable"), systemImage: "exclamationmark.circle",
                             description: Text(patchError))
    } else if patchLoading {
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let patch, !patch.text.isEmpty {
      PatchView(text: patch.text)
      if patch.truncated {
        Divider()
        Text(L("Showing the first 512 KiB of this diff."))
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14).padding(.vertical, 5)
      }
    } else {
      ContentUnavailableView(emptyDiffMessage, systemImage: "doc.text.magnifyingglass")
    }
  }

  private var emptyDiffMessage: String {
    switch mode {
    case .commit: selectedCommit == nil ? L("Select a commit") : L("No changes")
    case .worktree:
      if case .failure = summary { L("Status unavailable") }
      else if summary == nil { L("Reading status…") }
      else { changes.isEmpty ? L("No changed files") : L("No patch for this file") }
    case .comparison:
      if comparisonBranch == nil { L("Select a branch") }
      else if base == nil { L("Select a base branch") }
      else { L("No changes") }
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
        diff.frame(height: height - upperHeight)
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
