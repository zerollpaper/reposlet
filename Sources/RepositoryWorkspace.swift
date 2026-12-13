import SwiftUI

struct RepositoryWorkspace: View {
  @ObservedObject var model: Model

  @State private var columns: NavigationSplitViewVisibility = .all
  @State private var folders: [RepositoryFolder] = []
  @State private var paths: [String] = []
  @State private var expanded: Set<String> = []
  @State private var summaries: [String: SummaryResult] = [:]
  @State private var selectedPath: String?
  @State private var maintenancePage: FinderPage?
  @State private var query = ""
  @State private var resultCursor = SearchResultCursor<String>()
  @FocusState private var searchFocused: Bool
  @State private var focusAfterShowingSidebar = false
  @State private var unreadable = 0
  @State private var scanning = true
  @State private var readingStatuses = false
  @State private var refresh = 0

  private struct ScanRequest: Equatable {
    let excludes: [String]
    let refresh: Int
  }

  private var selection: Binding<String?> {
    Binding(
      get: { maintenancePage == nil ? selectedPath : nil },
      set: { path in
        guard let path, paths.contains(path) else { return }
        selectedPath = path
        maintenancePage = nil
      }
    )
  }

  var body: some View {
    NavigationSplitView(columnVisibility: $columns) {
      sidebar
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(min: 235, ideal: 278, max: 312)
    } detail: {
      VStack(spacing: 0) {
        ZStack {
          Group {
            if let selectedPath {
              RepositoryDetail(git: RepositoryGit(path: selectedPath), summary: summaries[selectedPath], refresh: refresh, active: maintenancePage == nil)
                .id(selectedPath)
            } else {
              VStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                  .resizable().frame(width: 92, height: 92).accessibilityHidden(true)
                Text(L("Select a repository")).font(.title2.weight(.semibold))
                Text(L("Browse folders or search by repository name or path."))
                  .foregroundStyle(.secondary)
                if columns == .detailOnly {
                  Button(L("Toggle Sidebar")) { withAnimation { columns = .all } }
                }
              }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .opacity(maintenancePage == nil ? 1 : 0)
          .accessibilityHidden(maintenancePage != nil)
          .allowsHitTesting(maintenancePage == nil)

          if let maintenancePage {
            FinderWorkspace(model: model, page: maintenancePage, searchFocused: searchFocused)
          }
        }
        .id(model.language)
        if let message = model.message {
          Divider()
          HStack(spacing: 9) {
            if model.busy { ProgressView().controlSize(.small) }
            else { Image(systemName: "info.circle").foregroundStyle(.tint) }
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { model.message = nil } label: { Image(systemName: "xmark") }
              .buttonStyle(.borderless)
              .accessibilityLabel(L("Dismiss message"))
          }
          .padding(.horizontal, 18)
          .padding(.vertical, 10)
          .background(.bar)
        }
      }
      .frame(minWidth: 550, maxWidth: .infinity, maxHeight: .infinity)
      .background {
        LinearGradient(colors: [Color.accentColor.opacity(0.075), .clear],
                       startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.38))
          .background(Color(nsColor: .windowBackgroundColor))
          .ignoresSafeArea(.container, edges: .top)
      }
      .navigationTitle(maintenancePage?.title ?? selectedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? L("Repositories"))
      .navigationSubtitle(maintenancePage == nil ? selectedPath.map(shortPath) ?? "" : L("Finder Tags"))
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Button {
            withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
          } label: { Label(L("Toggle Sidebar"), systemImage: "sidebar.left") }
          .help(L("Toggle Sidebar"))
          .keyboardShortcut("s", modifiers: [.command, .control])
        }
        ToolbarItem(placement: .primaryAction) {
          Button { refresh += 1 } label: { Label(L("Refresh repositories"), systemImage: "arrow.clockwise") }
            .help(L("Refresh repositories"))
        }
      }
    }
    .navigationSplitViewStyle(.balanced)
    .onReceive(NotificationCenter.default.publisher(for: .findRepository)) { _ in
      if columns == .detailOnly {
        focusAfterShowingSidebar = true
        columns = .all
      } else {
        searchFocused = true
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .refreshRepositories)) { _ in
      refresh += 1
    }
    .onPreferenceChange(ChangedFileSearchAvailability.self) { model.canSearchChangedFiles = $0 }
    .task(id: ScanRequest(excludes: model.excludes, refresh: refresh)) {
      await scan(excludes: model.excludes)
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(L("Repositories"))
          .font(.headline.weight(.semibold)).foregroundStyle(.secondary)
          .accessibilityAddTraits(.isHeader)
        if !paths.isEmpty { Text(paths.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        Spacer()
        if scanning || readingStatuses { ProgressView().controlSize(.small) }
      }
      .padding(.horizontal, 15)
      .padding(.top, 8)
      .padding(.bottom, 10)

      searchField
        .padding(.horizontal, 12)
        .padding(.bottom, 8)

      repositoryList
        .frame(maxHeight: .infinity)

      if unreadable > 0 {
        Label(L("%d folders could not be read.", unreadable), systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
          .font(.caption)
          .padding(.horizontal, 14)
          .padding(.top, 4)
      }

      Text(L("Compared with locally fetched remote refs."))
        .foregroundStyle(.secondary)
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)

      Divider().padding(.horizontal, 12)
      finderNavigation
    }
    .id(model.language)
  }

  private var searchField: some View {
    ViewerSearchField(title: L("Search repositories"), shortcut: "⌘K", query: $query, focus: $searchFocused) { down in
      resultCursor.move(down: down, through: matches)
    } onSubmit: {
      guard let path = resultCursor.result(in: matches) else { return }
      selection.wrappedValue = path
      searchFocused = false
    }
    .onChange(of: query) { resultCursor.reset() }
    .onChange(of: searchFocused) { resultCursor.reset() }
    .task(id: focusAfterShowingSidebar) {
      guard focusAfterShowingSidebar else { return }
      // AppKit restores the split column's responder after attaching its view.
      // Defer focus until the column has settled.
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      guard columns != .detailOnly else { return }
      searchFocused = true
      focusAfterShowingSidebar = false
    }
  }

  private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var matches: [String] {
    let term = search
    guard !term.isEmpty else { return [] }
    return paths.filter { $0.localizedStandardContains(term) || shortPath($0).localizedStandardContains(term) }
  }

  @ViewBuilder private var repositoryList: some View {
    let isSearching = !search.isEmpty
    let results = isSearching ? matches : []
    if scanning && paths.isEmpty {
      ProgressView(L("Finding repositories…")).controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if paths.isEmpty || (isSearching && results.isEmpty) {
      ContentUnavailableView(isSearching ? L("No matching repositories") : L("No repositories found"),
                             systemImage: isSearching ? "magnifyingglass" : "folder")
    } else {
      ScrollViewReader { scroll in
        List(selection: selection) {
          if isSearching {
            ForEach(results, id: \.self) { path in
              repositoryRow(path, depth: 0, showPath: true)
                .searchCandidate(resultCursor.candidate == path)
                .id(path)
            }
          } else {
            ForEach(visibleEntries(folders)) { entry in
              let folder = entry.folder
              if folder.isRepository {
                repositoryRow(folder.id, depth: entry.depth, showPath: false, folder: folder)
              } else {
                Button { toggleFolder(folder.id) } label: {
                  HStack(spacing: 6) {
                    disclosure(for: folder.id)
                    Image(systemName: expanded.contains(folder.id) ? "folder.fill" : "folder")
                      .foregroundStyle(.secondary)
                    Text(folder.name).lineLimit(1)
                    Spacer(minLength: 0)
                  }
                  .padding(.leading, CGFloat(entry.depth) * 11)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(folder.name)
                .accessibilityValue(expanded.contains(folder.id) ? L("Expanded") : L("Collapsed"))
              }
            }
          }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 30)
        .task(id: resultCursor.candidate) {
          guard let path = resultCursor.candidate else { return }
          await Task.yield()
          if !Task.isCancelled { scroll.scrollTo(path) }
        }
      }
    }
  }

  private struct Entry: Identifiable {
    let folder: RepositoryFolder
    let depth: Int
    var id: String { folder.id }
  }

  private func visibleEntries(_ folders: [RepositoryFolder], depth: Int = 0) -> [Entry] {
    folders.flatMap { folder in
      [Entry(folder: folder, depth: depth)] +
        (expanded.contains(folder.id) ? visibleEntries(folder.folders, depth: depth + 1) : [])
    }
  }

  private func toggleFolder(_ path: String) {
    if expanded.contains(path) { expanded.remove(path) }
    else { expanded.insert(path) }
  }

  private func disclosure(for path: String) -> some View {
    Image(systemName: expanded.contains(path) ? "chevron.down" : "chevron.right")
      .font(.system(size: 8, weight: .semibold))
      .foregroundStyle(.secondary)
      .frame(width: 10)
      .accessibilityHidden(true)
  }

  private func repositoryRow(_ path: String, depth: Int, showPath: Bool, folder: RepositoryFolder? = nil) -> some View {
    HStack(spacing: 6) {
      if let folder, !folder.folders.isEmpty {
        Button { toggleFolder(path) } label: { disclosure(for: path) }
          .buttonStyle(.borderless)
          .accessibilityLabel(expanded.contains(path) ? L("Collapse folder") : L("Expand folder"))
      } else if !showPath {
        Spacer().frame(width: 10)
      }
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .foregroundStyle(.tint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(URL(fileURLWithPath: path).lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
        if showPath {
          Text(shortPath((path as NSString).deletingLastPathComponent))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
      }
      Spacer(minLength: 3)
      RepositoryStatusBadges(summary: summaries[path], compact: true)
    }
    .padding(.leading, CGFloat(depth) * 11)
    .padding(.vertical, showPath ? 3 : 0)
    .contentShape(Rectangle())
    .tag(path)
    .help(shortPath(path))
  }

  private var finderNavigation: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(L("Finder Tags")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button { model.openSettings(nil) } label: {
          Image(systemName: "gearshape")
        }
        .buttonStyle(.borderless)
        .help(L("Settings…"))
        .accessibilityLabel(L("Settings…"))
      }
      .padding(.horizontal, 6)
      .padding(.bottom, 2)

      ForEach(FinderPage.allCases) { page in
        let selected = maintenancePage == page
        Button { maintenancePage = page } label: {
          HStack(spacing: 8) {
            Image(systemName: page.symbol)
              .foregroundStyle(selected ? Color.accentColor : .secondary)
              .frame(width: 17)
              .accessibilityHidden(true)
            Text(page.title).font(.callout.weight(selected ? .semibold : .regular))
            Spacer()
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .contentShape(Rectangle())
          .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 8)
  }

  @MainActor private func scan(excludes: [String]) async {
    scanning = true
    readingStatuses = false
    let scan = await Task.detached(priority: .utility) { findRepositories(excludes: excludes) }.value
    guard !Task.isCancelled else { return }
    let newFolders = RepositoryFolder.tree(paths: scan.repos, root: home.path)
    if folders.isEmpty { expanded = Set(newFolders.map(\.id)) }
    folders = newFolders
    paths = scan.repos
    unreadable = scan.unreadable.count
    if let selectedPath, !paths.contains(selectedPath) { self.selectedPath = nil }
    let currentPaths = Set(paths)
    summaries = summaries.filter { path, _ in currentPaths.contains(path) }
    scanning = false
    readingStatuses = true

    for path in scan.repos {
      let summary = await Task.detached(priority: .utility) { Result { try RepositoryGit(path: path).summary() } }.value
      guard !Task.isCancelled else { return }
      summaries[path] = summary
    }
    readingStatuses = false
  }
}

private enum FinderPage: String, CaseIterable, Identifiable {
  case results, tagged

  var id: Self { self }

  var title: String {
    switch self {
    case .results: L("Last Run")
    case .tagged: L("Tagged Folders")
    }
  }

  var symbol: String {
    switch self {
    case .results: "clock.arrow.circlepath"
    case .tagged: "tag"
    }
  }
}

private struct FinderWorkspace: View {
  @ObservedObject var model: Model
  let page: FinderPage
  let searchFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if page == .results {
        schedule.padding(.horizontal, 20).frame(height: 28)
      }

      Group {
        switch page {
        case .results: ResultTab(model: model)
        case .tagged: TaggedTab(model: model)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .viewerPane()
      .padding(12)
    }
    .toolbar {
      if page == .results {
        ToolbarItemGroup(placement: .primaryAction) {
          Button { model.openFullLog() } label: { Label(L("Open Full Log"), systemImage: "doc.text.magnifyingglass") }
            .help(L("Open Full Log"))
          syncButton
        }
      }
    }
  }

  private var syncButton: some View {
    Button { model.syncNow() } label: {
      if model.syncing {
        HStack(spacing: 6) { ProgressView().controlSize(.small); Text(L("Syncing…")) }
      } else {
        Label(L("Sync Now"), systemImage: "arrow.triangle.2.circlepath")
      }
    }
    .labelStyle(.titleAndIcon)
    .keyboardShortcut(searchFocused ? nil : .defaultAction)
    .disabled(model.syncing || model.busy)
  }

  private var schedule: some View {
    HStack(spacing: 8) {
      if !model.settings.exists {
        Label(L("No scheduled sync (run install.sh)"), systemImage: "clock.badge.exclamationmark")
          .foregroundStyle(.orange)
      } else {
        Group {
          if let next = model.settings.nextRun() {
            Label(L("Next: %@", displayDate(next)), systemImage: "clock")
          } else {
            Label(L("No automatic sync"), systemImage: "pause.circle")
          }
        }
        .foregroundStyle(.secondary)
        .help(model.settings.runAtLoad ? L("%@, and at login", model.settings.summary) : model.settings.summary)
        Button(L("Change…")) { model.openSettings(.sync) }
          .controlSize(.small)
          .disabled(model.busy || model.syncing)
      }
    }
    .font(.callout)
  }
}
