import SwiftUI

struct CommitGraph: View {
  let history: RepositoryHistory
  @Binding var selection: String?

  private let laneSpacing: CGFloat = 12
  private let rowHeight: CGFloat = 32

  var body: some View {
    let width = CGFloat(history.lanes.map(\.width).max() ?? 1) * laneSpacing + 12
    List(selection: $selection) {
      ForEach(Array(history.commits.enumerated()), id: \.element.id) { index, node in
        let row = history.lanes[index]
        let joinsPreviousRow = index > 0 && history.lanes[index - 1].edges.contains { $0.to == row.column }
        HStack(spacing: 8) {
          lanes(row, joinsPreviousRow: joinsPreviousRow)
            .frame(width: width, height: rowHeight)
            .accessibilityHidden(true)
          Text(node.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
          Text(node.commit.subject.isEmpty ? L("(No subject)") : node.commit.subject)
            .lineLimit(1).layoutPriority(1)
          Spacer(minLength: 0)
          if !node.commit.refs.isEmpty {
            Text(node.commit.refs.joined(separator: ", "))
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
              .help(node.commit.refs.joined(separator: ", "))
          }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 8))
        .listRowSeparator(.hidden)
        .tag(node.id)
        .help("\(node.commit.subject)\n\(node.commit.author) · \(displayDate(node.commit.date))")
      }
    }
    .listStyle(.plain)
    .environment(\.defaultMinListRowHeight, rowHeight)
  }

  private func lanes(_ row: GraphLaneRow, joinsPreviousRow: Bool) -> some View {
    Canvas { context, size in
      let center = size.height / 2
      func x(_ column: Int) -> CGFloat { 8 + CGFloat(column) * laneSpacing }

      var lines = Path()
      for edge in row.edges {
        let start = CGPoint(x: x(edge.from), y: edge.fromNode ? center : 0)
        let end = CGPoint(x: x(edge.to), y: size.height)
        lines.move(to: start)
        if edge.from == edge.to {
          lines.addLine(to: end)
        } else {
          let bend = (start.y + end.y) / 2
          lines.addCurve(to: end, control1: CGPoint(x: start.x, y: bend), control2: CGPoint(x: end.x, y: bend))
        }
      }
      if joinsPreviousRow {
        lines.move(to: CGPoint(x: x(row.column), y: 0))
        lines.addLine(to: CGPoint(x: x(row.column), y: center))
      }
      context.stroke(lines, with: .color(.accentColor.opacity(0.65)), lineWidth: 1.5)
      let dot = CGRect(x: x(row.column) - 3.5, y: center - 3.5, width: 7, height: 7)
      context.fill(Path(ellipseIn: dot), with: .color(.accentColor))
    }
  }
}

struct PatchView: NSViewRepresentable {
  let text: String

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.borderType = .bezelBorder
    let editor = NSTextView()
    editor.isEditable = false
    editor.isRichText = false
    editor.isHorizontallyResizable = true
    editor.isVerticallyResizable = true
    editor.textContainerInset = NSSize(width: 6, height: 6)
    editor.textContainer?.widthTracksTextView = false
    editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.setAccessibilityLabel(L("Diff"))
    scrollView.documentView = editor
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let editor = scrollView.documentView as? NSTextView, editor.string != text else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
      .foregroundColor: NSColor.labelColor
    ]
    let patch = NSMutableAttributedString(string: text, attributes: attributes)
    let contents = text as NSString
    contents.enumerateSubstrings(in: NSRange(location: 0, length: contents.length), options: .byLines) {
      line, range, _, _ in
      guard let line else { return }
      let color: NSColor
      if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") { color = .secondaryLabelColor }
      else if line.hasPrefix("+") { color = .systemGreen }
      else if line.hasPrefix("-") { color = .systemRed }
      else if line.hasPrefix("@@") { color = .systemBlue }
      else { return }
      patch.addAttribute(.foregroundColor, value: color, range: range)
    }
    editor.textStorage?.setAttributedString(patch)
    editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
  }
}
