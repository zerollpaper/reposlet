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
  @State private var statusFilters: Set<RepositoryStatusFilter> = []
  @State private var showFilterOptions = false
  @State private var collapsedFilteredFolders: Set<String> = []
  @State private var resultCursor = SearchResultCursor<String>()
  @FocusState private var searchFocused: Bool
  @State private var focusAfterShowingSidebar = false
  @State private var unreadable = 0
  @State private var scanning = true
  @State private var readingStatuses = false
  @State private var refresh = 0
  @StateObject private var terminals = RepositoryTerminals()
  @State private var showsTerminal = false
  @State private var terminalFocus: TerminalFocusRequest?
  @State private var terminalRefreshTasks: [String: Task<Void, Never>] = [:]
  @State private var pendingTerminalRefreshes: Set<String> = []
  @State private var repositoryRefreshes: [String: Int] = [:]

  private struct ScanRequest: Equatable {
    let scope: RepositorySearchScope
    let refresh: Int
  }

  private struct TerminalFocusRequest {
    let sessionID: UUID
    let id = UUID()
  }

  private var terminalTargetPath: String? {
    maintenancePage == nil ? selectedPath : nil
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
    let scope = model.searchScope
    let terminalDirectoryChanged = terminalTargetPath.map { terminals.isDirectoryChanged(at: $0) } ?? false
    return NavigationSplitView(columnVisibility: $columns) {
      sidebar
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(min: 235, ideal: 278, max: 312)
    } detail: {
      VStack(spacing: 0) {
        ZStack {
          Group {
            if let selectedPath {
              RepositoryDetail(git: RepositoryGit(path: selectedPath), summary: summaries[selectedPath],
                               refresh: refresh + repositoryRefreshes[selectedPath, default: 0],
                               active: maintenancePage == nil)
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
        if showsTerminal, let path = terminalTargetPath {
          let session = terminals.selected(at: path)
          Divider()
          RepositoryTerminalPane(path: path, sessions: terminals.sessions(at: path),
                                 session: session, directoryChanged: terminalDirectoryChanged,
                                 focusRequest: terminalFocus?.sessionID == session?.id ? terminalFocus?.id : nil,
                                 select: selectTerminal,
                                 add: { focusTerminal(terminals.add(at: path)) },
                                 close: { closeTerminal(at: path) })
        }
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
        if let target = terminalTargetPath {
          ToolbarItem(placement: .primaryAction) {
            let action = showsTerminal && !terminalDirectoryChanged && terminals.selected(at: target)?.finished == false
              ? L("Focus Terminal") : L("Open Terminal")
            Button { focusTerminal(terminals.open(at: target)) } label: { Label(action, systemImage: "terminal") }
              .help(action)
          }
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
    .onReceive(terminals.repositoryChanges, perform: requestTerminalRefresh)
    .onChange(of: terminalTargetPath) { terminalFocus = nil }
    .onPreferenceChange(ChangedFileSearchAvailability.self) { model.canSearchChangedFiles = $0 }
    .task(id: ScanRequest(scope: scope, refresh: refresh)) {
      await scan(scope: scope)
    }
    .onDisappear {
      terminals.closeAll()
      showsTerminal = false
      terminalFocus = nil
      for task in terminalRefreshTasks.values { task.cancel() }
      terminalRefreshTasks.removeAll()
      pendingTerminalRefreshes.removeAll()
    }
  }

  private func focusTerminal(_ session: RepositoryTerminalSession?) {
    showsTerminal = true
    terminalFocus = session.map { TerminalFocusRequest(sessionID: $0.id) }
  }

  private func selectTerminal(_ session: RepositoryTerminalSession) {
    terminals.select(session)
    focusTerminal(session)
  }

  private func closeTerminal(at path: String) {
    if let next = terminals.closeSelected(at: path) {
      focusTerminal(next)
    } else {
      showsTerminal = false
      terminalFocus = nil
    }
  }

  private func requestTerminalRefresh(_ path: String) {
    guard paths.contains(path) else { return }
    if terminalRefreshTasks[path] != nil {
      pendingTerminalRefreshes.insert(path)
      return
    }
    terminalRefreshTasks[path] = Task { @MainActor in
      repeat {
        pendingTerminalRefreshes.remove(path)
        let summary = await Task.detached(priority: .utility) { Result { try RepositoryGit(path: path).summary() } }.value
        guard !Task.isCancelled else { return }
        if paths.contains(path), model.searchScope.includes(path) {
          summaries[path] = summary
          repositoryRefreshes[path, default: 0] += 1
        }
      } while pendingTerminalRefreshes.contains(path)
      terminalRefreshTasks[path] = nil
    }
  }

  private var sidebar: some View {
    let searchMatches = repositoriesMatchingSearch
    let matchingPaths = isFiltering ? searchMatches.filter {
      RepositoryStatusFilter.includes(summaries[$0].flatMap { try? $0.get() }, matchingAny: statusFilters)
    } : searchMatches
    let flatSearch = !search.isEmpty && !isFiltering
    let entries = flatSearch
      ? matchingPaths.map { Entry(folder: RepositoryFolder(id: $0, isRepository: true, folders: []), depth: 0) }
      : visibleEntries(isFiltering ? RepositoryFolder.tree(paths: matchingPaths, scope: model.searchScope) : folders)
    let candidates = search.isEmpty ? [] : entries.filter { $0.folder.isRepository }.map(\.id)
    let heading = HStack(spacing: 8) {
      Text(L("Repositories"))
        .font(.headline.weight(.semibold)).foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      if !paths.isEmpty {
        Text(isFiltering ? L("%1$d of %2$d repositories", matchingPaths.count, paths.count) : paths.count.formatted())
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      if scanning || readingStatuses { ProgressView().controlSize(.small) }
    }
    let overview = statusOverview(paths: searchMatches)

    return VStack(alignment: .leading, spacing: 0) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          heading.fixedSize(horizontal: true, vertical: false)
          Spacer(minLength: 0)
          overview.fixedSize(horizontal: true, vertical: false)
        }

        VStack(alignment: .leading, spacing: 5) {
          heading
          overview
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, 15)
      .padding(.top, 8)
      .padding(.bottom, 10)

      HStack(spacing: 6) {
        searchField(candidates: candidates)
        filterMenu
        if isFiltering {
          Button { statusFilters.removeAll() } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.borderless)
            .help(L("Clear repository filter"))
            .accessibilityLabel(L("Clear repository filter"))
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 8)

      repositoryList(entries: entries, empty: matchingPaths.isEmpty, flatSearch: flatSearch)
        .frame(maxHeight: .infinity)

      if searchMatches.contains(where: { path in
        if case .failure = summaries[path] { return true }
        return false
      }) {
        Label(L("Some repository statuses are unavailable."), systemImage: "exclamationmark.circle")
          .foregroundStyle(.secondary)
          .font(.caption)
          .padding(.horizontal, 14)
          .padding(.top, 4)
      }

      if unreadable > 0 {
        Label(L("%d folders could not be read.", unreadable), systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
          .font(.caption)
          .padding(.horizontal, 14)
          .padding(.top, 4)
      }

      Text(L("Uses local state and fetched remote refs."))
        .foregroundStyle(.secondary)
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)

      Divider().padding(.horizontal, 12)
      finderNavigation
    }
    .id(model.language)
  }

  private var isFiltering: Bool { !statusFilters.isEmpty }

  private func filterTitle(_ filter: RepositoryStatusFilter) -> String {
    switch filter {
    case .uncommittedChanges: L("Uncommitted")
    case .localOnlyCommits: L("Unpushed")
    case .noRemote: L("No remote")
    }
  }

  private var selectedFilterTitle: String {
    if !isFiltering { return L("All repositories") }
    return RepositoryStatusFilter.allCases.filter { statusFilters.contains($0) }
      .map(filterTitle).joined(separator: " · ")
  }

  private func filterSelection(for option: RepositoryStatusFilter) -> Binding<Bool> {
    Binding(
      get: { statusFilters.contains(option) },
      set: { selected in
        if selected { statusFilters.insert(option) }
        else { statusFilters.remove(option) }
      }
    )
  }

  private var filterMenu: some View {
    Button { showFilterOptions.toggle() } label: {
      Label(L("Filter repositories"), systemImage: isFiltering
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        .labelStyle(.iconOnly)
        .foregroundStyle(isFiltering ? Color.accentColor : .secondary)
        .frame(width: 24, height: 24)
    }
    .buttonStyle(.borderless)
    .help(selectedFilterTitle)
    .accessibilityValue(selectedFilterTitle)
    .popover(isPresented: $showFilterOptions, arrowEdge: .top) {
      VStack(alignment: .leading, spacing: 9) {
        Toggle(L("All repositories"), isOn: Binding(
          get: { !isFiltering },
          set: { _ in statusFilters.removeAll() }
        ))
        Divider()
        ForEach(RepositoryStatusFilter.allCases, id: \.self) { option in
          Toggle(filterTitle(option), isOn: filterSelection(for: option))
        }
      }
      .toggleStyle(.checkbox)
      .frame(minWidth: 138, alignment: .leading)
      .padding(12)
    }
    .onChange(of: statusFilters) {
      resultCursor.reset()
      collapsedFilteredFolders.removeAll()
    }
  }

  private func statusOverview(paths: [String]) -> some View {
    HStack(spacing: 8) {
      ForEach(RepositoryStatusFilter.allCases, id: \.self) { filter in
        statusCountButton(filter, in: paths)
      }
    }
    .font(.caption.weight(.medium))
  }

  private func statusCountButton(_ filter: RepositoryStatusFilter, in paths: [String]) -> some View {
    let title = filterTitle(filter)
    let count = statusCount(for: filter, in: paths)
    let selection = filterSelection(for: filter)
    let selected = selection.wrappedValue
    return Button {
      selection.wrappedValue.toggle()
    } label: {
      HStack(spacing: 3) {
        Image(systemName: filter.icon)
        Text(count).monospacedDigit()
      }
      .foregroundStyle(selected ? filter.color : .secondary)
      .padding(.horizontal, 4)
      .padding(.vertical, 2)
      .background(selected ? filter.color.opacity(0.18) : .clear, in: Capsule())
      .overlay {
        if selected {
          Capsule().strokeBorder(filter.color.opacity(0.8), lineWidth: 1)
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .statusTooltip(title)
    .accessibilityLabel(Text("\(title) \(count)"))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func statusCount(for filter: RepositoryStatusFilter, in paths: [String]) -> String {
    guard !scanning && !readingStatuses else { return "—" }
    let filters: Set<RepositoryStatusFilter> = [filter]
    return paths.count { path in
      RepositoryStatusFilter.includes(summaries[path].flatMap { try? $0.get() }, matchingAny: filters)
    }.formatted()
  }

  private func searchField(candidates: [String]) -> some View {
    ViewerSearchField(title: L("Search repositories"), shortcut: "⌘K", query: $query, focus: $searchFocused) { down in
      resultCursor.move(down: down, through: candidates)
    } onSubmit: {
      guard let path = resultCursor.result(in: candidates) else { return }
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

  private var repositoriesMatchingSearch: [String] {
    let term = search
    if term.isEmpty { return paths }
    return paths.filter { path in
      path.localizedStandardContains(term) || shortPath(path).localizedStandardContains(term)
    }
  }

  @ViewBuilder private func repositoryList(entries: [Entry], empty: Bool, flatSearch: Bool) -> some View {
    if scanning && paths.isEmpty {
      ProgressView(L("Finding repositories…")).controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if empty && isFiltering && (scanning || readingStatuses) {
      ProgressView(L("Reading status…")).controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if empty {
      let constrained = isFiltering || !search.isEmpty
      ContentUnavailableView(constrained ? L("No matching repositories") : L("No repositories found"),
                             systemImage: constrained ? "magnifyingglass" : "folder")
    } else {
      ScrollViewReader { scroll in
        List(selection: selection) {
          ForEach(entries) { entry in
            let folder = entry.folder
            if folder.isRepository {
              repositoryRow(folder.id, depth: entry.depth, showPath: flatSearch, folder: folder)
                .searchCandidate(resultCursor.candidate == folder.id)
                .id(folder.id)
            } else {
              folderRow(entry)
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
        (isExpanded(folder.id) ? visibleEntries(folder.folders, depth: depth + 1) : [])
    }
  }

  private func isExpanded(_ path: String) -> Bool {
    isFiltering ? (!search.isEmpty || !collapsedFilteredFolders.contains(path)) : expanded.contains(path)
  }

  private func toggleFolder(_ path: String) {
    if isFiltering {
      if isExpanded(path) { collapsedFilteredFolders.insert(path) }
      else { collapsedFilteredFolders.remove(path) }
    } else if expanded.contains(path) {
      expanded.remove(path)
    } else {
      expanded.insert(path)
    }
  }

  private func disclosure(for path: String) -> some View {
    Image(systemName: isExpanded(path) ? "chevron.down" : "chevron.right")
      .font(.system(size: 8, weight: .semibold))
      .foregroundStyle(.secondary)
      .frame(width: 10)
      .accessibilityHidden(true)
  }

  private func folderRow(_ entry: Entry) -> some View {
    let folder = entry.folder
    return Button { toggleFolder(folder.id) } label: {
      HStack(spacing: 6) {
        disclosure(for: folder.id)
        Image(systemName: isExpanded(folder.id) ? "folder.fill" : "folder")
          .foregroundStyle(.secondary)
        Text(folder.name).lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.leading, CGFloat(entry.depth) * 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isFiltering && !search.isEmpty)
    .accessibilityLabel(folder.name)
    .accessibilityValue(isExpanded(folder.id) ? L("Expanded") : L("Collapsed"))
  }

  private func repositoryRow(_ path: String, depth: Int, showPath: Bool, folder: RepositoryFolder? = nil) -> some View {
    HStack(spacing: 6) {
      if let folder, !folder.folders.isEmpty {
        Button { toggleFolder(path) } label: { disclosure(for: path) }
          .buttonStyle(.borderless)
          .disabled(isFiltering && !search.isEmpty)
          .accessibilityLabel(isExpanded(path) ? L("Collapse folder") : L("Expand folder"))
      } else if !showPath {
        Spacer().frame(width: 10)
      }
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .foregroundStyle(RepositoryRowForeground(color: .accentColor))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(URL(fileURLWithPath: path).lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
        if showPath {
          Text(shortPath((path as NSString).deletingLastPathComponent))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
      }
      .help(shortPath(path))
      Spacer(minLength: 3)
      RepositoryStatusBadges(summary: summaries[path], compact: true)
    }
    .padding(.leading, CGFloat(depth) * 11)
    .padding(.vertical, showPath ? 3 : 0)
    .contentShape(Rectangle())
    .tag(path)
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

  @MainActor private func scan(scope: RepositorySearchScope) async {
    scanning = true
    readingStatuses = false
    let scan = await Task.detached(priority: .utility) { findRepositories(in: scope) }.value
    guard !Task.isCancelled else { return }
    let newFolders = RepositoryFolder.tree(paths: scan.repos, scope: scope)
    let newTopLevel = Set(newFolders.map(\.id))
    expanded.formUnion(newTopLevel.subtracting(folders.map(\.id)))
    folders = newFolders
    paths = scan.repos
    unreadable = scan.unreadable.count
    if let selectedPath, !paths.contains(selectedPath) { self.selectedPath = nil }
    let currentPaths = Set(paths)
    summaries = summaries.filter { path, _ in currentPaths.contains(path) }
    repositoryRefreshes = repositoryRefreshes.filter { path, _ in currentPaths.contains(path) }
    scanning = false
    readingStatuses = true

    for path in scan.repos {
      let revision = repositoryRefreshes[path, default: 0]
      let summary = await Task.detached(priority: .utility) { Result { try RepositoryGit(path: path).summary() } }.value
      guard !Task.isCancelled else { return }
      if repositoryRefreshes[path, default: 0] == revision { summaries[path] = summary }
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
