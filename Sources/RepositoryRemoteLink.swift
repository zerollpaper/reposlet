import Foundation

struct RepositoryRemoteLink: Identifiable, Equatable, Sendable {
  let id: Data
  let url: URL
  let fetchRefspecs: [String]

  var name: String { displayGitPath(id) }

  init?(name: Data, remoteURL: String, fetchRefspecs: [String] = []) {
    guard let url = Self.browserURL(for: remoteURL) else { return nil }
    self.id = name
    self.url = url
    self.fetchRefspecs = fetchRefspecs
  }

  private var routes: (branch: String, commit: String, file: String)? {
    switch url.host?.lowercased() {
    case "github.com": ("tree", "commit", "blob")
    case "gitlab.com": ("-/tree", "-/commit", "-/blob")
    case "bitbucket.org": ("src", "commits", "src")
    case "codeberg.org": ("src/branch", "commit", "src/commit")
    default: nil
    }
  }

  var supportsRevisionLinks: Bool { routes != nil }

  func branchURL(_ ref: String) -> URL? {
    guard let routes, ref.hasPrefix("refs/heads/") else { return nil }
    let name = String(ref.dropFirst("refs/heads/".count))
    // Bitbucket Cloud's source view only accepts branch names without a slash.
    if url.host == "bitbucket.org", name.contains("/") { return nil }
    return address(routes.branch, path: name, query: url.host == "gitlab.com" ? "ref_type=heads" : nil)
  }

  func commitURL(_ hash: String) -> URL? {
    guard Self.isObjectID(hash), let routes else { return nil }
    return address(routes.commit, path: hash)
  }

  func fileURL(_ path: Data, at hash: String) -> URL? {
    guard Self.isObjectID(hash), let routes, let path = String(data: path, encoding: .utf8) else { return nil }
    return address(routes.file, path: hash + "/" + path)
  }

  static func isObjectID(_ hash: String) -> Bool {
    (hash.utf8.count == 40 || hash.utf8.count == 64) &&
      hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private func address(_ route: String, path: String, query: String? = nil) -> URL? {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
          let escaped = path.addingPercentEncoding(withAllowedCharacters: allowed),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.percentEncodedPath += "/" + route + "/" + escaped
    components.percentEncodedQuery = query
    return components.url
  }

  /// Reverse this remote's fetch refspecs to recover the original branch.
  func fetchedBranchRefs(for trackingRef: String) -> Set<Data> {
    let exclusions = fetchRefspecs.filter { $0.hasPrefix("^") }.map { String($0.dropFirst()) }
    return Set(fetchRefspecs.compactMap { spec in
      guard !spec.hasPrefix("^") else { return nil }
      let fields = spec.drop(while: { $0 == "+" }).split(separator: ":", omittingEmptySubsequences: false)
      guard fields.count == 2, let capture = Self.match(trackingRef, pattern: String(fields[1])) else { return nil }
      let source = String(fields[0]).replacingOccurrences(of: "*", with: capture)
      guard source.hasPrefix("refs/heads/"),
            !exclusions.contains(where: { Self.match(source, pattern: $0) != nil }) else { return nil }
      return Data(source.utf8)
    })
  }

  /// An exact match yields an empty capture. A wildcard yields the matched text.
  private static func match(_ value: String, pattern: String) -> String? {
    let parts = pattern.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false)
    if parts.count == 1 { return value.utf8.elementsEqual(pattern.utf8) ? "" : nil }
    let prefix = parts[0].utf8
    let suffix = parts[1].utf8
    let bytes = value.utf8
    guard bytes.count >= prefix.count + suffix.count,
          bytes.starts(with: prefix), bytes.suffix(suffix.count).elementsEqual(suffix) else { return nil }
    return String(bytes: bytes.dropFirst(prefix.count).dropLast(suffix.count), encoding: .utf8)
  }

  private static func browserURL(for remoteURL: String) -> URL? {
    guard !remoteURL.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
    var components: URLComponents
    if remoteURL.contains("://") {
      guard let parsed = URLComponents(string: remoteURL),
            let host = parsed.host?.lowercased(), !host.isEmpty else { return nil }
      components = parsed
      switch parsed.scheme?.lowercased() {
      case "https", "http":
        components.scheme = parsed.scheme?.lowercased()
      case "ssh":
        guard let webHost = sshWebHost(host) else { return nil }
        components.scheme = "https"
        components.host = webHost
        components.port = nil
      default:
        return nil
      }
    } else {
      // Git also accepts SCP-style remotes, such as git@github.com:owner/repo.git.
      let parts = remoteURL.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, let host = parts[0].split(separator: "@").last,
            let webHost = sshWebHost(host.lowercased()), !parts[0].contains("/"),
            !parts[1].contains("?"), !parts[1].contains("#") else { return nil }
      components = URLComponents()
      components.scheme = "https"
      components.host = webHost
      components.path = parts[1].hasPrefix("/") ? String(parts[1]) : "/" + parts[1]
    }

    var path = components.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    if path.hasSuffix(".git") { path.removeLast(4) }
    guard path.count > 1, path.hasPrefix("/") else { return nil }

    if components.host?.lowercased() == "git.overleaf.com" {
      guard !path.dropFirst().contains("/") else { return nil }
      components.scheme = "https"
      components.host = "www.overleaf.com"
      components.port = nil
      path = "/project" + path
    }

    // Clone URLs can contain credentials or access tokens.
    components.user = nil
    components.password = nil
    components.query = nil
    components.fragment = nil
    components.percentEncodedPath = path
    return components.url
  }

  private static func sshWebHost(_ host: String) -> String? {
    switch host {
    case "github.com", "ssh.github.com": "github.com"
    case "gitlab.com", "altssh.gitlab.com": "gitlab.com"
    case "bitbucket.org", "ssh.bitbucket.org", "altssh.bitbucket.org": "bitbucket.org"
    case "codeberg.org": "codeberg.org"
    default: nil
    }
  }
}

struct RepositoryWebBranch {
  let remote: RepositoryRemoteLink
  let ref: String

  static func forTrackingRef(_ ref: String, remotes: [RepositoryRemoteLink]) -> Self? {
    var match: Self?
    for remote in remotes {
      let sources = remote.fetchedBranchRefs(for: ref)
      if sources.isEmpty { continue }
      guard match == nil, sources.count == 1, let source = sources.first,
            let branch = String(data: source, encoding: .utf8) else { return nil }
      match = Self(remote: remote, ref: branch)
    }
    return match
  }
}

struct RepositoryWebRevision: Sendable {
  let remote: RepositoryRemoteLink
  let hash: String

  var commitURL: URL? { remote.commitURL(hash) }

  func fileURL(_ file: RevisionFile) -> URL? {
    guard file.statusLetter != "D" else { return nil }
    return remote.fileURL(file.pathBytes, at: hash)
  }
}
