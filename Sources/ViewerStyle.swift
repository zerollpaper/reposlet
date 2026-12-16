import Carbon.HIToolbox
import SwiftUI

extension View {
  func viewerPane() -> some View {
    let outline = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return background(Color(nsColor: .textBackgroundColor))
      .clipShape(outline)
      .overlay { outline.strokeBorder(.primary.opacity(0.075)).allowsHitTesting(false) }
  }

  func statusTooltip(_ text: String) -> some View {
    background { StatusTooltip(text: text) }
  }
}

// Keep the native tooltip area independent of SwiftUI's accessibility grouping and List rows.
private struct StatusTooltip: NSViewRepresentable {
  let text: String

  func makeNSView(context: Context) -> TooltipView { TooltipView() }

  func updateNSView(_ view: TooltipView, context: Context) {
    if view.toolTip != text {
      view.toolTip = text
    }
  }

  final class TooltipView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

/// Keep the platform segmented picker on older macOS versions.
struct ViewerPicker<Value: Hashable>: View {
  let title: String
  @Binding var selection: Value
  let items: [(value: Value, title: String)]

  @ViewBuilder var body: some View {
    #if compiler(>=6.2)
    if #available(macOS 26, *) {
      HStack(spacing: 0) {
        ForEach(items, id: \.value) { item in
          let selected = selection == item.value
          Button {
            selection = item.value
          } label: {
            Text(item.title)
              .font(.callout.weight(.medium))
              .lineLimit(1)
              .padding(.horizontal, 12)
              .frame(height: 26)
              .foregroundStyle(selected ? Color.white : Color.primary)
              .background(selected ? Color.accentColor : Color.clear, in: Capsule())
              .contentShape(Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      .padding(3)
      .glassEffect(.regular, in: Capsule())
      .accessibilityElement(children: .contain)
      .accessibilityLabel(title)
    } else {
      standardPicker
    }
    #else
    standardPicker
    #endif
  }

  private var standardPicker: some View {
    Picker(title, selection: $selection) {
      ForEach(items, id: \.value) { item in Text(item.title).tag(item.value) }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }
}

struct SearchResultCursor<ID: Hashable> {
  private(set) var candidate: ID?

  mutating func move(down: Bool, through results: [ID]) -> Bool {
    guard !results.isEmpty else { return false }
    if let candidate, let index = results.firstIndex(of: candidate) {
      let next = index + (down ? 1 : -1)
      self.candidate = results[min(max(0, next), results.count - 1)]
    } else {
      candidate = down ? results.first : results.last
    }
    return true
  }

  func result(in results: [ID]) -> ID? {
    if let candidate, results.contains(candidate) { return candidate }
    return results.count == 1 ? results.first : nil
  }

  mutating func reset() { candidate = nil }
}

extension View {
  func searchCandidate(_ highlighted: Bool) -> some View {
    listRowBackground(Capsule().fill(highlighted ? Color.accentColor.opacity(0.22) : .clear))
      .accessibilityAddTraits(highlighted ? .isSelected : [])
  }
}

struct ViewerSearchField: View {
  let title: String
  let shortcut: String
  @Binding var query: String
  var focus: FocusState<Bool>.Binding
  var moveResult: (Bool) -> Bool
  var onSubmit: () -> Void

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(title, text: $query)
        .textFieldStyle(.plain)
        .focused(focus)
        .onSubmit(onSubmit)
        .background {
          SearchArrowEvents { down in
            focus.wrappedValue && moveResult(down)
          }
        }
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
          .buttonStyle(.borderless)
          .accessibilityLabel(L("Clear search"))
      }
    }
    .onExitCommand {
      if focus.wrappedValue {
        query = ""
        focus.wrappedValue = false
      }
    }
    .font(.callout)
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(Color.primary.opacity(0.055), in: Capsule())
    .overlay { Capsule().strokeBorder(.quaternary).allowsHitTesting(false) }
    .help("\(title) (\(shortcut))")
  }
}

// AppKit's field editor consumes up and down before SwiftUI can handle them.
private struct SearchArrowEvents: NSViewRepresentable {
  let moveResult: (Bool) -> Bool

  func makeNSView(context: Context) -> EventView { EventView() }

  func updateNSView(_ view: EventView, context: Context) {
    view.moveResult = moveResult
  }

  final class EventView: NSView {
    var moveResult: ((Bool) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, let window = self.window, event.window === window,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, !editor.hasMarkedText(),
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              event.keyCode == kVK_UpArrow || event.keyCode == kVK_DownArrow else { return event }
        return self.moveResult?(event.keyCode == kVK_DownArrow) == true ? nil : event
      }
    }

    deinit {
      if let monitor { NSEvent.removeMonitor(monitor) }
    }
  }
}

struct RepositoryBrowserLink: View {
  let url: URL
  let title: String

  var body: some View {
    Link(destination: url) {
      Label(title, systemImage: "arrow.up.right.square")
        .labelStyle(.iconOnly)
        .frame(minWidth: 22, minHeight: 22)
    }
    .buttonStyle(.borderless)
    .fixedSize()
    .help(title + " · " + url.absoluteString)
  }
}
