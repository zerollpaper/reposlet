import SwiftUI

struct ChangedFileSearchAvailability: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct FileDiffBrowser: View {
  enum Source {
    case revision(RevisionComparison)
    case worktree([FileChange])
  }

  let git: RepositoryGit
  let source: Source
  let refresh: Int
  let active: Bool
  var webRevision: RepositoryWebRevision? = nil

  @State private var query = ""
  @State private var resultCursor = SearchResultCursor<Entry.ID>()
  @FocusState private var searchFocused: Bool
  @State private var selection: Entry.ID?
  @State private var collapsedFolders: Set<FolderID> = []
  @State private var listing: Listing?
  @State private var loadedPatch: LoadedPatch?

  private struct FolderID: Hashable {
    let area: ChangeArea?
    let path: Data
  }

  private enum Entry: Hashable, Identifiable {
    case revision(RevisionFile)
    case worktree(FileChange)

    enum ID: Hashable {
      case revision(RevisionFile)
      case worktree(String)
    }

    var id: ID {
      switch self {
      case .revision(let file): .revision(file)
      case .worktree(let file): .worktree(file.id)
      }
    }

    var path: String {
      switch self {
      case .revision(let file): file.path
      case .worktree(let file): file.path
      }
    }

    var pathBytes: Data {
      switch self {
      case .revision(let file): file.pathBytes
      case .worktree(let file): Data(file.path.utf8)
      }
    }

    var originalPath: String? {
      switch self {
      case .revision(let file): file.originalPath
      case .worktree(let file): file.originalPath
      }
    }

    var area: ChangeArea? {
      if case .worktree(let file) = self { return file.area }
      return nil
    }

    var statusLetter: String {
      switch self {
      case .revision(let file): file.statusLetter
      case .worktree(let file): file.statusLetter
      }
    }

    var fullPath: String {
      originalPath.map { "\($0) → \(path)" } ?? path
    }
  }

  private struct Listing {
    let refresh: Int
    let result: Result<[RevisionFile], Error>
  }

  private struct PatchRequest: Equatable {
    let target: RepositoryDiff?
    let refresh: Int
  }

  private struct LoadedPatch {
    let request: PatchRequest
    let result: Result<GitPatch, Error>
  }

  private var entries: [Entry] {
    switch source {
    case .revision:
      return (try? currentListing?.get())?.map(Entry.revision) ?? []
    case .worktree(let files):
      return files.map(Entry.worktree)
    }
  }

  private var currentListing: Result<[RevisionFile], Error>? {
    guard let listing, listing.refresh == refresh else { return nil }
    return listing.result
  }

  private func patchRequest(for file: Entry?) -> PatchRequest {
    let target: RepositoryDiff?
    switch (source, file) {
    case (.revision(let revision), .revision(let file)):
      target = .revision(revision, file)
    case (.worktree, .worktree(let file)):
      target = .worktree(file)
    default:
      target = nil
    }
    return PatchRequest(target: target, refresh: refresh)
  }

  private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    let files = entries
    let matches = search.isEmpty ? files : files.filter {
      $0.path.localizedStandardContains(search) || $0.originalPath?.localizedStandardContains(search) == true
    }
    let selectedFile = matches.first { $0.id == selection }
    let request = patchRequest(for: selectedFile)
    Group {
      if case .revision = source, currentListing == nil {
        ProgressView(L("Reading changed files…")).controlSize(.small)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if case .failure(let error) = currentListing {
        ContentUnavailableView(L("Changed files unavailable"), systemImage: "exclamationmark.circle",
                               description: Text(gitErrorMessage(error)))
      } else if files.isEmpty {
        ContentUnavailableView(L("No changed files"), systemImage: "doc.text")
      } else {
        GeometryReader { pane in
          // Both panes use the available height, even when the diff is a short placeholder.
          HSplitView {
            fileList(matches, total: files.count)
              .frame(height: pane.size.height, alignment: .topLeading)
              .frame(minWidth: 150, idealWidth: 215, maxWidth: 260)
            VStack(alignment: .leading, spacing: 0) {
              if let selectedFile {
                fileHeader(selectedFile)
                Divider()
              }
              VStack(spacing: 0) { patchContent(request) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: pane.size.height, alignment: .topLeading)
            .frame(minWidth: 285, maxWidth: .infinity)
          }
        }
      }
    }
    .preference(key: ChangedFileSearchAvailability.self, value: active && !files.isEmpty)
    .onReceive(NotificationCenter.default.publisher(for: .findChangedFile)) { _ in
      if active && !files.isEmpty { searchFocused = true }
    }
    .task(id: refresh) { await loadFiles() }
    .task(id: request) { await loadPatch(request) }
    .onChange(of: files.map(\.id)) { _, current in
      if let selection, !current.contains(selection) { self.selection = nil }
    }
  }

  private func fileHeader(_ selectedFile: Entry) -> some View {
    HStack(spacing: 7) {
      Image(systemName: "doc.text").foregroundStyle(.secondary).accessibilityHidden(true)
      Text(selectedFile.fullPath)
        .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
        .help(selectedFile.fullPath)
      Spacer(minLength: 0)
      if case .revision(let file) = selectedFile, let url = webRevision?.fileURL(file) {
        RepositoryBrowserLink(url: url, title: L("Open file in browser"))
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(.primary.opacity(0.035))
  }

  private struct FileSection {
    let area: ChangeArea?
    let rows: [DiffFileTreeRow<Entry>]
  }

  private func sections(for files: [Entry]) -> [FileSection] {
    switch source {
    case .revision:
      return [FileSection(area: nil, rows: fileRows(files, area: nil))]
    case .worktree:
      let groups = Dictionary(grouping: files, by: \.area)
      return ChangeArea.diffOrder.compactMap { area in
        guard let group = groups[area] else { return nil }
        return FileSection(area: area, rows: fileRows(group, area: area))
      }
    }
  }

  private func fileList(_ files: [Entry], total: Int) -> some View {
    let sections = sections(for: files)
    // Take candidate IDs from the rendered rows so arrows follow the visible tree and section order.
    let candidates: [Entry.ID] = search.isEmpty ? [] : sections.flatMap { section in
      section.rows.compactMap { row in
        if case .file(let file) = row.item { return file.id }
        return nil
      }
    }
    return VStack(alignment: .leading, spacing: 0) {
      Text(search.isEmpty ? L("Changed files (%d)", total) : L("%1$d of %2$d changed files", files.count, total))
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .accessibilityAddTraits(.isHeader)
      ViewerSearchField(title: L("Search changed files"), shortcut: "⌘F", query: $query, focus: $searchFocused) { down in
        resultCursor.move(down: down, through: candidates)
      } onSubmit: {
        guard let id = resultCursor.result(in: candidates) else { return }
        selection = id
        searchFocused = false
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 7)
      Divider()
      if files.isEmpty {
        Text(L("No matching changed files"))
          .font(.callout).foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { scroll in
          List(selection: $selection) {
            ForEach(sections, id: \.area) { section in
              if let area = section.area {
                Section(area.diffLabel) { fileTree(section) }
              } else {
                fileTree(section)
              }
            }
          }
          // The filtered tree expands folders, so give it its own list identity.
          .id(search.isEmpty)
          .listStyle(.sidebar)
          .accessibilityLabel(L("Changed files"))
          .scrollContentBackground(.hidden)
          .task(id: resultCursor.candidate) {
            guard let id = resultCursor.candidate else { return }
            await Task.yield()
            if !Task.isCancelled { scroll.scrollTo(id) }
          }
        }
      }
    }
    .onChange(of: query) { resultCursor.reset() }
    .onChange(of: searchFocused) { resultCursor.reset() }
    .background(.primary.opacity(0.025))
  }

  private func fileRows(_ files: [Entry], area: ChangeArea?) -> [DiffFileTreeRow<Entry>] {
    DiffFileTreeRow.rows(for: files, path: \.pathBytes) { path in
      search.isEmpty && collapsedFolders.contains(FolderID(area: area, path: path))
    }
  }

  private func fileTree(_ section: FileSection) -> some View {
    ForEach(section.rows) { row in
      switch row.item {
      case .file(let file):
        fileRow(file, depth: row.depth)
          .searchCandidate(resultCursor.candidate == file.id)
          .id(file.id)
      case .folder(let path, let name, let count):
        folderRow(FolderID(area: section.area, path: path), name: displayGitPath(name), count: count, depth: row.depth)
      }
    }
  }

  private func folderRow(_ id: FolderID, name: String, count: Int, depth: Int) -> some View {
    let expanded = !search.isEmpty || !collapsedFolders.contains(id)
    return Button {
      if expanded { collapsedFolders.insert(id) }
      else { collapsedFolders.remove(id) }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
          .font(.system(size: 8, weight: .semibold))
          .frame(width: 10)
        Image(systemName: expanded ? "folder.fill" : "folder")
        Text(name).font(.callout.weight(.medium)).foregroundStyle(.primary)
          .lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 3)
        Text(count.formatted()).font(.caption.monospacedDigit())
      }
      .foregroundStyle(.secondary)
      .padding(.leading, indentation(for: depth))
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!search.isEmpty)
    .accessibilityLabel(L("%1$@, %2$d changed files", name, count))
    .accessibilityValue(expanded ? L("Expanded") : L("Collapsed"))
    .help(displayGitPath(id.path))
  }

  private func fileRow(_ file: Entry, depth: Int) -> some View {
    let name = file.pathBytes.split(separator: 47).last.map(displayGitPath) ?? file.path
    let (color, label) = statusStyle(file)
    return HStack(spacing: 6) {
      Text(file.statusLetter)
        .font(.caption.monospaced().weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 3)
        .frame(minWidth: 18)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(label)
      Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
    }
    .padding(.leading, indentation(for: depth) + 10)
    .padding(.vertical, 3)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .tag(file.id)
    .help(file.fullPath)
  }

  private func indentation(for depth: Int) -> CGFloat {
    CGFloat(min(depth, 4)) * 11
  }

  private func statusStyle(_ file: Entry) -> (Color, String) {
    if case .worktree(let change) = file {
      if change.area == .unmerged { return (.orange, L("Conflict")) }
      if change.area == .untracked { return (.green, L("Untracked")) }
    }
    switch file.statusLetter {
    case "A": return (.green, L("Added file"))
    case "D": return (.red, L("Deleted file"))
    case "R": return (.purple, L("Renamed file"))
    case "C": return (.purple, L("Copied file"))
    case "T": return (.orange, L("File type changed"))
    default: return (.accentColor, L("Modified file"))
    }
  }

  @ViewBuilder private func patchContent(_ request: PatchRequest) -> some View {
    if request.target == nil {
      ContentUnavailableView {
        Label(L("Select a changed file"), systemImage: "doc.text")
      } actions: {
        Button { searchFocused = true } label: {
          Label(L("Search changed files"), systemImage: "magnifyingglass")
        }
        .help(L("Search changed files") + " (⌘F)")
      }
    } else if let loadedPatch, loadedPatch.request == request {
      switch loadedPatch.result {
      case .failure(let error):
        ContentUnavailableView(L("Diff unavailable"), systemImage: "exclamationmark.circle",
                               description: Text(gitErrorMessage(error)))
      case .success(let patch):
        let text = patch.fileContent
        if text.trimmingCharacters(in: .newlines).isEmpty {
          ContentUnavailableView(L("No patch for this file"), systemImage: "doc.text")
        } else {
          PatchView(text: text)
          if patch.truncated {
            Divider()
            Text(L("Showing the first 512 KiB of this diff."))
              .font(.caption).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 14).padding(.vertical, 5)
          }
        }
      }
    } else {
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @MainActor private func loadFiles() async {
    guard case .revision(let comparison) = source else { return }
    let currentRefresh = refresh
    let git = git
    let result = await Task.detached(priority: .userInitiated) {
      Result { try git.changedFiles(in: comparison) }
    }.value
    guard !Task.isCancelled else { return }
    listing = Listing(refresh: currentRefresh, result: result)
  }

  @MainActor private func loadPatch(_ request: PatchRequest) async {
    guard let target = request.target else { return }
    let git = git
    let result = await Task.detached(priority: .userInitiated) { Result { try git.patch(for: target) } }.value
    guard !Task.isCancelled else { return }
    loadedPatch = LoadedPatch(request: request, result: result)
  }
}

extension ChangeArea {
  static let diffOrder: [Self] = [.staged, .unstaged, .untracked, .unmerged]

  var diffLabel: String {
    switch self {
    case .staged: L("Staged")
    case .unstaged: L("Unstaged")
    case .untracked: L("Untracked")
    case .unmerged: L("Conflict")
    }
  }
}

private extension GitPatch {
  var fileContent: String {
    guard text.hasPrefix("diff ") else { return text }
    let lines = text.components(separatedBy: "\n")
    let header = lines.prefix { !$0.hasPrefix("@@") }
    // Keep metadata such as rename, file-mode and binary-file changes.
    let metadata = header.dropFirst().filter {
      !$0.hasPrefix("index ") && !$0.hasPrefix("--- ") && !$0.hasPrefix("+++ ")
    }
    return (metadata + lines.dropFirst(header.count)).joined(separator: "\n")
  }
}
