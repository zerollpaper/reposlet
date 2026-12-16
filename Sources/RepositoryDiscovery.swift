import Darwin
import Foundation

func isInside(_ path: String, _ base: String) -> Bool {
  path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
}

func isHiddenSearchPath(_ path: String) -> Bool {
  path.split(separator: "/").contains { $0.hasPrefix(".") }
}

func isGitMetadataPath(_ path: String) -> Bool {
  path.hasSuffix("/.git") || path.contains("/.git/")
}

struct RepositorySearchPreferences: Codable, Equatable {
  var folders: [String]
  var excludesHiddenFolders = true
}

struct SearchFolderSettings {
  let url: URL
  let home: String

  func load() throws -> RepositorySearchPreferences {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return RepositorySearchPreferences(folders: [URL(fileURLWithPath: home).standardizedFileURL.path])
    }
    let decoder = JSONDecoder()
    let preferences: RepositorySearchPreferences
    if let stored = try? decoder.decode(RepositorySearchPreferences.self, from: data) {
      preferences = stored
    } else if let folders = try? decoder.decode([String].self, from: data) {
      preferences = RepositorySearchPreferences(folders: folders)
    } else {
      throw CocoaError(.fileReadCorruptFile)
    }
    guard preferences.folders.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var seen = Set<String>()
    let folders = preferences.folders.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
      .filter { seen.insert($0).inserted }
    return RepositorySearchPreferences(folders: folders, excludesHiddenFolders: preferences.excludesHiddenFolders)
  }

  func save(_ preferences: RepositorySearchPreferences) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(preferences).write(to: url, options: .atomic)
  }

  func loadForAddingFolders() throws -> RepositorySearchPreferences {
    do {
      return try load()
    } catch CocoaError.fileReadCorruptFile {
      let backup = url.appendingPathExtension("invalid-\(UUID().uuidString)")
      try FileManager.default.copyItem(at: url, to: backup)
      return RepositorySearchPreferences(folders: [])
    }
  }
}

struct RepositorySearchScope: Sendable, Equatable {
  let roots: [String]
  let unavailableRoots: [String]
  let excludes: [String]
  let home: String
  let excludesHiddenFolders: Bool
  private let excludedDirectories: Set<SearchDirectoryID>
  private let homeDirectory: SearchDirectoryID?

  init(roots: [String], excludes: [String], home: String, excludesHiddenFolders: Bool = true) {
    let excludedPaths = excludes.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    let excludedDirectories = Set(excludedPaths.compactMap(SearchDirectoryID.init(path:)))
    self.excludes = excludedPaths
    self.excludedDirectories = excludedDirectories
    self.home = URL(fileURLWithPath: home).standardizedFileURL.path
    self.excludesHiddenFolders = excludesHiddenFolders
    self.homeDirectory = SearchDirectoryID(path: home)
    let eligible = Set(roots.map { URL(fileURLWithPath: $0).standardizedFileURL.path }).filter { path in
      !Self.skipsByName(path, excludesHiddenFolders: excludesHiddenFolders)
        && !excludedPaths.contains { isInside(path, $0) }
        && !hasExcludedDirectory(path, matching: excludedDirectories)
    }
    let distinct = eligible.filter { path in
      !eligible.contains { $0 != path && isInside(path, $0) }
    }.sorted()
    var knownDirectories = Set<SearchDirectoryID>()
    var available: [String] = []
    var unavailable: [String] = []
    for path in distinct {
      let url = URL(fileURLWithPath: path)
      guard url.resolvingSymlinksInPath().standardizedFileURL.path == path else {
        unavailable.append(path)
        continue
      }
      if let identity = SearchDirectoryID(path: path), !knownDirectories.insert(identity).inserted { continue }
      available.append(path)
    }
    self.roots = available
    self.unavailableRoots = unavailable
  }

  func skips(_ path: String, device: dev_t, inode: ino_t) -> Bool {
    Self.skipsByName(path, excludesHiddenFolders: excludesHiddenFolders) || excludes.contains { isInside(path, $0) }
      || excludedDirectories.contains(SearchDirectoryID(device: device, inode: inode))
  }

  func includes(_ path: String) -> Bool {
    let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
    return normalized != home && roots.contains { isInside(normalized, $0) }
      && !Self.skipsByName(normalized, excludesHiddenFolders: excludesHiddenFolders)
      && !excludes.contains { isInside(normalized, $0) }
      && (homeDirectory == nil || SearchDirectoryID(path: normalized) != homeDirectory)
      && !hasExcludedDirectory(normalized, matching: excludedDirectories)
  }

  private static func skipsByName(_ path: String, excludesHiddenFolders: Bool) -> Bool {
    excludesHiddenFolders ? isHiddenSearchPath(path) : isGitMetadataPath(path)
  }
}

/// ファイルシステムの別名で同じディレクトリをたどっても、除外と重複排除を維持する。
private struct SearchDirectoryID: Hashable, Sendable {
  let device: dev_t
  let inode: ino_t

  init(device: dev_t, inode: ino_t) {
    self.device = device
    self.inode = inode
  }

  init?(path: String) {
    var info = stat()
    guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
    self.init(device: info.st_dev, inode: info.st_ino)
  }
}

private func hasExcludedDirectory(_ path: String, matching excluded: Set<SearchDirectoryID>) -> Bool {
  guard !excluded.isEmpty else { return false }
  var ancestor = path
  while !ancestor.isEmpty {
    if let identity = SearchDirectoryID(path: ancestor), excluded.contains(identity) { return true }
    if ancestor == "/" { break }
    ancestor = (ancestor as NSString).deletingLastPathComponent
  }
  return false
}

/// .git のあるフォルダを探す。シンボリックリンクや探索範囲から除外されたフォルダはたどらない。
func findRepositories(in scope: RepositorySearchScope) -> (repos: [String], unreadable: [(path: String, permission: Bool)]) {
  var repos = Set<String>()
  var unreadable = scope.unavailableRoots.map { (path: $0, permission: false) }
  guard !scope.roots.isEmpty else { return ([], unreadable) }
  var roots = scope.roots.map { strdup($0) }
  defer { for root in roots { free(root) } }
  guard !roots.contains(nil) else { return ([], unreadable + scope.roots.map { ($0, false) }) }
  let searchRoots = Set(scope.roots)
  roots.append(nil)
  guard let fts = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else {
    return ([], unreadable + scope.roots.map { ($0, false) })
  }
  defer { fts_close(fts) }
  while let entry = fts_read(fts) {
    let path = String(cString: entry.pointee.fts_path)
    let isGit = path.hasSuffix("/.git")
    switch Int32(entry.pointee.fts_info) {
    case FTS_D:
      if isGit {
        repos.insert((path as NSString).deletingLastPathComponent)
        fts_set(fts, entry, FTS_SKIP)
      } else if scope.skips(path, device: entry.pointee.fts_dev, inode: entry.pointee.fts_ino) {
        fts_set(fts, entry, FTS_SKIP)
      }
    case FTS_DNR, FTS_ERR:
      let code = entry.pointee.fts_errno
      unreadable.append((path, code == EPERM || code == EACCES))
    case FTS_DP:
      break
    default:
      // ファイルの .git（サブモジュールや worktree）。シンボリックリンクの .git は数えない
      if searchRoots.contains(path) {
        let code = entry.pointee.fts_errno
        unreadable.append((path, code == EPERM || code == EACCES))
      } else if isGit {
        var st = stat()
        if lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
          repos.insert((path as NSString).deletingLastPathComponent)
        }
      }
    }
  }
  var knownDirectories = Set<SearchDirectoryID>()
  let distinct = repos.filter(scope.includes).sorted().filter { path in
    guard let identity = SearchDirectoryID(path: path) else { return false }
    return knownDirectories.insert(identity).inserted
  }
  return (distinct, unreadable)
}
