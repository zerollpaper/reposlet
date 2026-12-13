import SwiftUI

struct RepositoryFolder: Identifiable {
  let id: String
  let isRepository: Bool
  let folders: [RepositoryFolder]
  var name: String { URL(fileURLWithPath: id).lastPathComponent }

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

typealias SummaryResult = Result<RepositorySummary, Error>

struct RepositoryStatusBadges: View {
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
    .padding(.horizontal, compact ? 0 : 6)
    .padding(.vertical, compact ? 0 : 3)
    .background(color.opacity(compact ? 0 : 0.1), in: RoundedRectangle(cornerRadius: 4))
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
