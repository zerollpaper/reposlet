// From RepoDeck v1.11.0. Copyright (c) 2026 Sergio Farfan.
// MIT License. See Resources/LICENSE-RepoDeck.
import Foundation

public struct GraphCommit: Identifiable, Hashable, Sendable {
    public let commit: Commit
    public let parents: [String]
    public var id: String { commit.hash }
    public var hash: String { commit.hash }
    public init(commit: Commit, parents: [String]) {
        self.commit = commit
        self.parents = parents
    }
}

public struct GraphLaneRow: Equatable, Sendable {
    public let column: Int
    public let width: Int
    public let incomingColumns: [Int]
    public let edges: [GraphLaneEdge]

    public static func layout(_ commits: [GraphCommit]) -> [GraphLaneRow] {
        var lanes: [String] = []
        return commits.map { node in
            if !lanes.contains(node.id) { lanes.append(node.id) }
            let before = lanes
            let column = lanes.firstIndex(of: node.id)!
            lanes.remove(at: column)
            for (offset, parent) in node.parents.enumerated() where !lanes.contains(parent) {
                lanes.insert(parent, at: min(column + offset, lanes.count))
            }
            var edges = before.enumerated().compactMap { index, oid -> GraphLaneEdge? in
                guard oid != node.id, let target = lanes.firstIndex(of: oid) else { return nil }
                return GraphLaneEdge(from: index, to: target, fromNode: false)
            }
            edges += node.parents.compactMap { parent in
                lanes.firstIndex(of: parent).map { GraphLaneEdge(from: column, to: $0, fromNode: true) }
            }
            return GraphLaneRow(column: column, width: max(before.count, lanes.count),
                                incomingColumns: Array(before.indices), edges: edges)
        }
    }
}

public struct GraphLaneEdge: Equatable, Sendable {
    public let from: Int
    public let to: Int
    public let fromNode: Bool
}
