import SwiftUI

struct CommitGraph: View {
  let history: RepositoryHistory
  @Binding var selection: String?
  let onSelect: () -> Void

  private let rowHeight: CGFloat = 34
  private let horizontalInset: CGFloat = 14
  private let hashWidth: CGFloat = 68
  private let dateWidth: CGFloat = 90

  var body: some View {
    GeometryReader { pane in
      graph(availableWidth: pane.size.width)
    }
  }

  private func graph(availableWidth: CGFloat) -> some View {
    let laneCount = CGFloat(history.lanes.map(\.width).max() ?? 1)
    let laneSpacing = min(13, 150 / laneCount)
    let width = max(38, laneCount * laneSpacing + 12)
    // Keep room for the subject even when several long refs point at one commit.
    let compactRefs = availableWidth - width < 740
    return VStack(spacing: 0) {
      HStack(spacing: 9) {
        Text(L("Graph")).frame(width: width, alignment: .leading)
        Text(L("Message"))
        Spacer()
        Text(L("Hash")).frame(width: hashWidth, alignment: .leading)
        Text(L("Date")).frame(width: dateWidth, alignment: .trailing)
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(.secondary)
      .padding(.horizontal, horizontalInset + 8)
      .frame(height: 27)
      .background(.primary.opacity(0.035))
      Divider()

      List(selection: Binding(get: { selection }, set: { value in
        selection = value
        if value != nil { onSelect() }
      })) {
        ForEach(Array(history.commits.enumerated()), id: \.element.id) { index, node in
          let row = history.lanes[index]
          let joinsPrevious = index > 0 && history.lanes[index - 1].edges.contains { $0.to == row.column }
          HStack(spacing: 9) {
            lanes(row, joinsPreviousRow: joinsPrevious, laneSpacing: laneSpacing, selected: selection == node.id)
              .frame(width: width, height: rowHeight)
              .accessibilityHidden(true)
            Text(node.commit.subject.isEmpty ? L("(No subject)") : node.commit.subject)
              .font(.callout.weight(selection == node.id ? .medium : .regular)).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            references(node.commit.refs, compact: compactRefs)
            Text(node.commit.shortHash)
              .font(.caption.monospaced()).foregroundStyle(.secondary)
              .frame(width: hashWidth, alignment: .leading)
            Text(node.commit.date.formatted(.dateTime.year().month(.abbreviated).day().locale(uiLocale)))
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .lineLimit(1).frame(width: dateWidth, alignment: .trailing)
          }
          .frame(height: rowHeight)
          .contentShape(Rectangle())
          .listRowInsets(EdgeInsets(top: 0, leading: horizontalInset, bottom: 0, trailing: horizontalInset))
          .listRowSeparator(.hidden)
          .tag(node.id)
          .help("\(node.commit.subject)\n\(node.commit.author) · \(displayDate(node.commit.date))")
        }
      }
      .listStyle(.plain)
      .environment(\.defaultMinListRowHeight, rowHeight)
    }
  }

  private func references(_ refs: [String], compact: Bool) -> some View {
    let limit = compact ? 1 : 2
    return HStack(spacing: 4) {
      ForEach(Array(refs.prefix(limit).enumerated()), id: \.offset) { _, ref in
        Text(compact && ref.hasPrefix("HEAD -> ") ? "HEAD" : ref)
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: compact ? 76 : 128).fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 5).padding(.vertical, 2)
          .foregroundStyle(ref.hasPrefix("HEAD") ? Color.accentColor : .secondary)
          .background(Color.accentColor.opacity(ref.hasPrefix("HEAD") ? 0.16 : 0.08),
                      in: Capsule())
      }
      if refs.count > limit { Text("+\(refs.count - limit)").fixedSize().foregroundStyle(.secondary) }
    }
    .font(.caption2.weight(.medium))
    .help(refs.joined(separator: ", "))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(refs.joined(separator: ", "))
  }

  private func lanes(_ row: GraphLaneRow, joinsPreviousRow: Bool,
                     laneSpacing: CGFloat, selected: Bool) -> some View {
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
      let radius = min(selected ? 5.0 : 3.4, laneSpacing / 2)
      let dot = CGRect(x: x(row.column) - radius, y: center - radius, width: 2 * radius, height: 2 * radius)
      context.fill(Path(ellipseIn: dot), with: .color(.accentColor))
      if selected {
        context.stroke(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(.accentColor.opacity(0.6)), lineWidth: 1)
      }
    }
  }
}

struct PatchView: NSViewRepresentable {
  let text: String

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.borderType = .noBorder
    let editor = NSTextView()
    editor.isEditable = false
    editor.isRichText = false
    editor.isHorizontallyResizable = true
    editor.isVerticallyResizable = true
    editor.textContainerInset = NSSize(width: 12, height: 10)
    editor.textContainer?.widthTracksTextView = false
    editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    editor.setAccessibilityLabel(L("Diff"))
    scrollView.documentView = editor
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let editor = scrollView.documentView as? NSTextView, editor.string != text else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
      .foregroundColor: NSColor.labelColor
    ]
    let patch = NSMutableAttributedString(string: text, attributes: attributes)
    let contents = text as NSString
    var insideHunk = false
    contents.enumerateSubstrings(in: NSRange(location: 0, length: contents.length), options: .byLines) {
      line, range, _, _ in
      guard let line else { return }
      let color: NSColor
      let background: NSColor?
      if line.hasPrefix("diff ") {
        insideHunk = false
        color = .labelColor
        background = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)
        patch.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), range: range)
      } else if line.hasPrefix("@@") {
        insideHunk = true
        color = .systemBlue
        background = NSColor.systemBlue.withAlphaComponent(0.10)
      } else if insideHunk && line.hasPrefix("+") {
        color = .systemGreen
        background = NSColor.systemGreen.withAlphaComponent(0.09)
      } else if insideHunk && line.hasPrefix("-") {
        color = .systemRed
        background = NSColor.systemRed.withAlphaComponent(0.09)
      } else if line.hasPrefix("+++ ") || line.hasPrefix("--- ") || line.hasPrefix("index ") {
        color = .secondaryLabelColor
        background = nil
      } else {
        return
      }
      patch.addAttribute(.foregroundColor, value: color, range: range)
      if let background { patch.addAttribute(.backgroundColor, value: background, range: range) }
    }
    editor.textStorage?.setAttributedString(patch)
    editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
  }
}
