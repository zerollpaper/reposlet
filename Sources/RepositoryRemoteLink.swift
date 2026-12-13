import Foundation

struct RepositoryRemoteLink: Identifiable, Equatable, Sendable {
  let id: Data
  let url: URL

  var name: String { displayGitPath(id) }

  init?(name: Data, remoteURL: String) {
    guard let url = Self.browserURL(for: remoteURL) else { return nil }
    self.id = name
    self.url = url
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
