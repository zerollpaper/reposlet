import SwiftUI

/// Use the same paths for pointer detection and drawing, including curves between columns.
struct CommitGraphDrawing {
  let node: CGPoint
  let nodeLane: Int
  let spacing: CGFloat
  let paths: [Int: Path]

  init(row: GraphLaneRow, colors: CommitGraphRowColors, joinsPreviousRow: Bool, spacing: CGFloat, height: CGFloat) {
    let center = height / 2
    func x(_ column: Int) -> CGFloat { 8 + CGFloat(column) * spacing }
    node = CGPoint(x: x(row.column), y: center)
    nodeLane = colors.node
    self.spacing = spacing
    var paths: [Int: Path] = [:]
    for (edge, lane) in zip(row.edges, colors.edges) {
      let start = CGPoint(x: x(edge.from), y: edge.fromNode ? center : 0)
      let end = CGPoint(x: x(edge.to), y: height)
      paths[lane, default: Path()].move(to: start)
      if edge.from == edge.to {
        paths[lane, default: Path()].addLine(to: end)
      } else {
        let bend = (start.y + end.y) / 2
        paths[lane, default: Path()].addCurve(to: end, control1: CGPoint(x: start.x, y: bend),
                                             control2: CGPoint(x: end.x, y: bend))
      }
    }
    if joinsPreviousRow {
      paths[nodeLane, default: Path()].move(to: CGPoint(x: node.x, y: 0))
      paths[nodeLane, default: Path()].addLine(to: node)
    }
    self.paths = paths
  }

  func lane(at point: CGPoint, preferred: Int?) -> Int? {
    let radius = min(5, spacing / 2)
    if hypot(point.x - node.x, point.y - node.y) <= radius { return nodeLane }

    // Resolve intersections by distance, keeping the previously highlighted line on ties.
    for width: CGFloat in [3, 6, 9] {
      let style = StrokeStyle(lineWidth: width, lineCap: .round)
      let hits = paths.filter { $0.value.strokedPath(style).contains(point) }
      if let preferred, hits[preferred] != nil { return preferred }
      if let lane = hits.keys.min() { return lane }
    }
    return nil
  }
}
