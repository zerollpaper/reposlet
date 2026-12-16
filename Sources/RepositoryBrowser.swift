import SwiftUI

struct RepositoryFolder: Identifiable {
  let id: String
  let isRepository: Bool
  let folders: [RepositoryFolder]
  var name: String { URL(fileURLWithPath: id).lastPathComponent }

  static func tree(paths: [String], scope: RepositorySearchScope) -> [RepositoryFolder] {
    let repositories = Set(paths)
    var children: [String: Set<String>] = [:]
    for path in paths {
      guard let root = scope.roots.first(where: { isInside(path, $0) }) else { continue }
      var folder = path
      while folder != root {
        let parent = (folder as NSString).deletingLastPathComponent
        if !children[parent, default: []].insert(folder).inserted { break }
        folder = parent
      }
    }
    func sortedPaths(_ paths: Set<String>) -> [String] {
      paths.sorted {
        let order = $0.localizedStandardCompare($1)
        return order == .orderedSame ? $0 < $1 : order == .orderedAscending
      }
    }
    func descend(_ path: String) -> RepositoryFolder {
      RepositoryFolder(id: path, isRepository: repositories.contains(path),
                       folders: sortedPaths(children[path] ?? []).map(descend))
    }
    var topLevel = scope.roots.contains(scope.home) ? children[scope.home, default: []] : []
    for root in scope.roots where root != scope.home {
      if repositories.contains(root) || children[root] != nil { topLevel.insert(root) }
    }
    return sortedPaths(topLevel).map(descend)
  }
}

typealias SummaryResult = Result<RepositorySummary, Error>

struct RepositoryRowForeground: ShapeStyle {
  let color: Color

  func resolve(in environment: EnvironmentValues) -> Color {
    environment.backgroundProminence == .increased
      ? Color(nsColor: .alternateSelectedControlTextColor) : color
  }
}

struct RepositoryStatusBadges: View {
  let summary: SummaryResult?
  var compact = false

  var body: some View {
    HStack(spacing: compact ? 6 : 12) {
      switch summary {
      case nil:
        if compact {
          Image(systemName: "ellipsis")
            .foregroundStyle(.secondary)
            .help(L("Reading status…"))
            .accessibilityLabel(L("Reading status…"))
        } else {
          Text(L("Reading status…")).foregroundStyle(.secondary)
        }
      case .failure(let error):
        badge(L("Status unavailable"), icon: "exclamationmark.circle", color: .orange)
          .help(gitErrorMessage(error))
      case .success(let summary):
        let count = summary.changedFileCount
        if !compact || summary.hasUncommittedChanges {
          let countLabel = summary.status.didHitLimit ? "\(count)+" : "\(count)"
          badge(L("%@ changed files", countLabel), count: countLabel,
                icon: "square.and.pencil", color: count > 0 ? .orange : .secondary)
        }
        switch summary.comparison {
        case .noRemote:
          badge(L("No remote"), icon: "link", color: .secondary)
        case .noRemoteRefs:
          badge(L("No fetched remote refs"), icon: "questionmark.circle", color: .secondary)
        case .localOnly(let count):
          if !compact || count > 0 {
            badge(L("%d unpushed commits", count), count: "\(count)",
                  icon: "arrow.up.circle", color: count > 0 ? Color(nsColor: .systemPurple) : .secondary)
          } else if !summary.hasUncommittedChanges {
            badge(L("Clean"), icon: "checkmark", color: .secondary)
          }
        }
      }
    }
    .font(.caption)
    .fixedSize()
  }

  private func badge(_ label: String, count: String? = nil, icon: String, color: Color) -> some View {
    HStack(spacing: 3) {
      Image(systemName: icon)
      if let text = compact ? count : label { Text(text).monospacedDigit() }
    }
    .foregroundStyle(RepositoryRowForeground(color: color))
    .padding(.horizontal, compact ? 0 : 6)
    .padding(.vertical, compact ? 0 : 3)
    .background(color.opacity(compact ? 0 : 0.1), in: Capsule())
    .help(label)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }
}

func gitErrorMessage(_ error: Error) -> String {
  guard let gitError = error as? RepositoryGitError else { return error.localizedDescription }
  guard let status = gitError.status else { return L("Could not read Git %@ output.", gitError.command) }
  return L("Git %1$@ failed (exit %2$d).", gitError.command, Int(status))
}
