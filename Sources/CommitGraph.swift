import SwiftUI

struct CommitGraph: View {
  let history: RepositoryHistory
  let branches: [RepositoryBranch]
  @Binding var selection: String?
  let onSelect: () -> Void

  @State private var hoveredLane: LaneHover?

  private struct LaneHover: Equatable {
    let commitID: String
    let lane: Int
  }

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
    let rowColors = CommitGraphRowColors.assign(commits: history.commits, lanes: history.lanes)
    let labelsByLane = CommitGraphRowColors.branchLabels(commits: history.commits, rows: rowColors, branches: branches)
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
          let drawing = CommitGraphDrawing(row: row, colors: rowColors[index], joinsPreviousRow: joinsPrevious,
                                           spacing: laneSpacing, height: rowHeight)
          HStack(spacing: 9) {
            lanes(drawing, selected: selection == node.id)
              .frame(width: width, height: rowHeight)
              .contentShape(Rectangle())
              .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                  let lane = drawing.lane(at: point, preferred: hoveredLane?.lane)
                  if let lane {
                    let next = LaneHover(commitID: node.id, lane: lane)
                    if hoveredLane != next { hoveredLane = next }
                  } else {
                    clearHover(on: node.id)
                  }
                case .ended:
                  clearHover(on: node.id)
                }
              }
              .accessibilityHidden(true)
            Text(node.commit.subject.isEmpty ? L("(No subject)") : node.commit.subject)
              .font(.callout.weight(selection == node.id ? .medium : .regular)).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            references(node.commit.refs, compact: compactRefs, color: laneColor(rowColors[index].node))
            Text(node.commit.shortHash)
              .font(.caption.monospaced()).foregroundStyle(.secondary)
              .frame(width: hashWidth, alignment: .leading)
            Text(node.commit.date.formatted(.dateTime.year().month(.abbreviated).day().locale(uiLocale)))
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .lineLimit(1).frame(width: dateWidth, alignment: .trailing)
          }
          .frame(height: rowHeight)
          .overlay(alignment: .leading) {
            if let hover = hoveredLane, hover.commitID == node.id {
              let labels = labelsByLane[hover.lane] ?? []
              let names = CommitGraphRowColors.visibleBranchNames(in: labels, at: index)
              let upcoming = names.isEmpty ? labels.min(by: { $0.tipRow < $1.tipRow })?.name : nil
              laneLabel(hover.lane, names: names, upcoming: upcoming)
                .offset(x: width + 8)
                .allowsHitTesting(false)
            }
          }
          .onDisappear { clearHover(on: node.id) }
          .contentShape(Rectangle())
          .listRowInsets(EdgeInsets(top: 0, leading: horizontalInset, bottom: 0, trailing: horizontalInset))
          .listRowSeparator(.hidden)
          .tag(node.id)
          .help(hoveredLane?.commitID == node.id ? "" : "\(node.commit.subject)\n\(node.commit.author) · \(displayDate(node.commit.date))")
        }
      }
      .listStyle(.plain)
      .environment(\.defaultMinListRowHeight, rowHeight)
    }
  }

  private func references(_ refs: [String], compact: Bool, color: Color) -> some View {
    let limit = compact ? 1 : 2
    return HStack(spacing: 4) {
      ForEach(Array(refs.prefix(limit).enumerated()), id: \.offset) { _, ref in
        Text(compact && ref.hasPrefix("HEAD -> ") ? "HEAD" : ref)
          .lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: compact ? 76 : 128).fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 5).padding(.vertical, 2)
          .foregroundStyle(ref.hasPrefix("HEAD") ? Color.accentColor : .primary)
          .background(color.opacity(0.15),
                      in: Capsule())
      }
      if refs.count > limit { Text("+\(refs.count - limit)").fixedSize().foregroundStyle(.secondary) }
    }
    .font(.caption2.weight(.medium))
    .help(refs.joined(separator: ", "))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(refs.joined(separator: ", "))
  }

  private func clearHover(on commitID: String) {
    if hoveredLane?.commitID == commitID { hoveredLane = nil }
  }

  private func laneLabel(_ lane: Int, names: [String], upcoming: String?) -> some View {
    let fallback = upcoming.map { L("Leads to %@", $0) } ?? L("No branch label on this line")
    let text = names.isEmpty ? fallback : names.prefix(2).joined(separator: ", ")
    return HStack(spacing: 6) {
      Circle().fill(laneColor(lane)).frame(width: 6, height: 6).accessibilityHidden(true)
      Text(text)
        .lineLimit(1)
        .truncationMode(.middle)
      if names.count > 2 { Text("+\(names.count - 2)").foregroundStyle(.secondary) }
    }
    .font(.caption.weight(.medium))
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: 280)
    .fixedSize(horizontal: true, vertical: true)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(laneColor(lane).opacity(0.45)) }
    .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(names.isEmpty ? fallback : names.joined(separator: ", "))
  }

  private func laneColor(_ index: Int) -> Color {
    let branches: [Color] = [.teal, .purple, .orange, .pink, .indigo]
    return index == 0 ? .accentColor : branches[(index - 1) % branches.count]
  }

  private func lanes(_ drawing: CommitGraphDrawing, selected: Bool) -> some View {
    Canvas { context, _ in
      let highlighted = hoveredLane?.lane
      for lane in drawing.paths.keys.sorted() where lane != highlighted {
        if let path = drawing.paths[lane] {
          context.stroke(path, with: .color(laneColor(lane).opacity(0.8)), lineWidth: 1.5)
        }
      }
      if let highlighted, let path = drawing.paths[highlighted] {
        let color = laneColor(highlighted)
        context.stroke(path, with: .color(color.opacity(0.24)), lineWidth: 5)
        context.stroke(path, with: .color(color), lineWidth: 2.5)
      }
      let emphasized = highlighted == drawing.nodeLane
      let radius = min(selected || emphasized ? 5.0 : 3.4, drawing.spacing / 2)
      let dot = CGRect(x: drawing.node.x - radius, y: drawing.node.y - radius, width: 2 * radius, height: 2 * radius)
      let nodeColor = laneColor(drawing.nodeLane)
      context.fill(Path(ellipseIn: dot), with: .color(nodeColor))
      if selected || emphasized {
        context.stroke(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(nodeColor.opacity(0.6)), lineWidth: 1)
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
