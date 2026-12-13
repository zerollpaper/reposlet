import Darwin
import Foundation

func isInside(_ path: String, _ base: String) -> Bool {
  path == base || path.hasPrefix(base + "/")
}

/// 探しも、タグを付けも外しもしない場所か（ホームフォルダの外・ホームフォルダそのもの・除外先・. で始まるフォルダの中）
func isExcluded(_ path: String, _ excludes: [String], root: String = FileManager.default.homeDirectoryForCurrentUser.path) -> Bool {
  guard path.hasPrefix(root + "/") else { return true }
  if excludes.contains(where: { isInside(path, $0) }) { return true }
  return path.dropFirst(root.count + 1).split(separator: "/").contains { $0.hasPrefix(".") }
}

/// ホームフォルダから、.git（フォルダでもファイルでもよい）のあるフォルダを探す。
/// .git の中と、除外先・. で始まるフォルダの中には入らない。シンボリックリンクはたどらない。
/// 速さのため、find と同じ OS の仕組み（fts）でたどり、ファイルの情報はほぼ取らない（Foundation の列挙だと数倍遅い）。
func findRepositories(excludes: [String], root: String = FileManager.default.homeDirectoryForCurrentUser.path) -> (repos: [String], unreadable: [(path: String, permission: Bool)]) {
  var repos = Set<String>()
  var unreadable: [(path: String, permission: Bool)] = []
  let rootEntry = strdup(root)
  defer { free(rootEntry) }
  var roots: [UnsafeMutablePointer<CChar>?] = [rootEntry, nil]
  guard let fts = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else {
    return ([], [(root, false)])
  }
  defer { fts_close(fts) }
  while let entry = fts_read(fts) {
    let path = String(cString: entry.pointee.fts_path)
    let isGit = path.hasSuffix("/.git")
    switch Int32(entry.pointee.fts_info) {
    case FTS_D:
      if isGit {
        repos.insert(String(path.dropLast(5)))
        fts_set(fts, entry, FTS_SKIP)
      } else if path != root && isExcluded(path, excludes, root: root) {
        fts_set(fts, entry, FTS_SKIP)
      }
    case FTS_DNR, FTS_ERR:
      let code = entry.pointee.fts_errno
      unreadable.append((path, code == EPERM || code == EACCES))
    default:
      // ファイルの .git（サブモジュールや worktree）。シンボリックリンクの .git は数えない
      if isGit {
        var st = stat()
        if lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG { repos.insert(String(path.dropLast(5))) }
      }
    }
  }
  return (repos.filter { !isExcluded($0, excludes, root: root) }.sorted(), unreadable)
}
