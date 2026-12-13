import Foundation

struct DiffFileTreeRow<File: Identifiable>: Identifiable {
  enum Item {
    case file(File)
    case folder(path: Data, name: Data, count: Int)
  }

  enum ID: Hashable {
    case file(File.ID)
    case folder(Data)
  }

  let item: Item
  let depth: Int

  var id: ID {
    switch item {
    case .file(let file): .file(file.id)
    case .folder(let path, _, _): .folder(path)
    }
  }

  static func rows(
    for files: [File],
    path: (File) -> Data,
    isCollapsed: (Data) -> Bool
  ) -> [Self] {
    typealias Location = (file: File, components: [Data])

    func descend(_ locations: [Location], under parent: Data, depth: Int) -> [Self] {
      var rows: [Self] = []
      var folders: [Data: [Location]] = [:]

      for location in locations {
        if depth + 1 < location.components.count {
          folders[location.components[depth], default: []].append(location)
        } else {
          rows.append(Self(item: .file(location.file), depth: depth))
        }
      }

      for name in folders.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
        guard let children = folders[name] else { continue }
        // Keep folder identities byte-exact, just like revision file identities.
        let path = parent.isEmpty ? name : parent + Data([47]) + name
        rows.append(Self(item: .folder(path: path, name: name, count: children.count), depth: depth))
        if !isCollapsed(path) {
          rows.append(contentsOf: descend(children, under: path, depth: depth + 1))
        }
      }
      return rows
    }

    let locations = files.map { (file: $0, components: path($0).split(separator: 47).map { Data($0) }) }
    return descend(locations, under: Data(), depth: 0)
  }
}
