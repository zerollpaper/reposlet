import Foundation

struct ReposletRelease: Decodable {
  let tag: String

  private enum CodingKeys: String, CodingKey {
    case tag = "tag_name"
  }

  private static let repository = "zerollpaper/reposlet"

  var page: URL {
    URL(string: "https://github.com/\(Self.repository)/releases/tag")!.appendingPathComponent(tag)
  }

  static func latest() async throws -> Self {
    let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Reposlet", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  func isNewer(than installedVersion: String) throws -> Bool {
    try Self.versionParts(installedVersion).lexicographicallyPrecedes(Self.versionParts(tag))
  }

  private static func versionParts(_ version: String) throws -> [Int] {
    let number = version.hasPrefix("v") ? version.dropFirst() : version[...]
    let parts = number.split(separator: ".", omittingEmptySubsequences: false)
    let values = parts.compactMap { part in
      part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
    }
    guard parts.count == 3, values.count == parts.count else { throw URLError(.cannotParseResponse) }
    return values
  }
}
