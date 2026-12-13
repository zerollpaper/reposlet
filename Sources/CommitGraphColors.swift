struct CommitGraphRowColors {
  let node: Int
  let edges: [Int]

  static func assign(commits: [GraphCommit], lanes: [GraphLaneRow]) -> [Self] {
    // Keep the checked-out branch's first-parent chain in the accent color.
    let commitsByID = Dictionary(uniqueKeysWithValues: commits.map { ($0.id, $0) })
    let head = commits.first { $0.commit.refs.contains { $0 == "HEAD" || $0.hasPrefix("HEAD -> ") } }
    var trunk: Set<String> = []
    var nextCommit = (head ?? commits.first)?.id
    while let id = nextCommit, trunk.insert(id).inserted {
      nextCommit = commitsByID[id]?.parents.first
    }

    var incoming: [Int: Int] = [:]
    var nextColor = 1
    func freshColor() -> Int {
      defer { nextColor += 1 }
      return nextColor
    }

    return zip(commits, lanes).map { commit, row in
      let node = trunk.contains(commit.id) ? 0 : incoming[row.column] ?? freshColor()
      var outgoing: [Int: Int] = [:]
      var parentIndex = 0
      let edgeColors = row.edges.map { edge in
        if !edge.fromNode {
          let color = incoming[edge.from] ?? freshColor()
          outgoing[edge.to] = color
          return color
        }
        // The layout emits parent edges in the same order as Git's parent list.
        let parent = commit.parents[parentIndex]
        let firstParent = parentIndex == 0
        parentIndex += 1
        let color = outgoing[edge.to] ?? (trunk.contains(parent) ? 0 : (firstParent ? node : freshColor()))
        outgoing[edge.to] = color
        return firstParent ? node : color
      }
      incoming = outgoing
      return Self(node: node, edges: edgeColors)
    }
  }

  struct BranchLabel {
    let name: String
    let tipRow: Int
  }

  static func branchLabels(
    commits: [GraphCommit], rows: [Self], branches: [RepositoryBranch]
  ) -> [Int: [BranchLabel]] {
    let rowByCommit = Dictionary(uniqueKeysWithValues: commits.enumerated().map { ($1.id, $0) })
    var result: [Int: [BranchLabel]] = [:]
    for branch in branches {
      guard let index = rowByCommit[branch.tip], rows.indices.contains(index) else { continue }
      result[rows[index].node, default: []].append(BranchLabel(name: branch.name, tipRow: index))
    }
    return result
  }

  static func visibleBranchNames(in labels: [BranchLabel], at row: Int) -> [String] {
    labels.compactMap { $0.tipRow <= row ? $0.name : nil }
  }
}
