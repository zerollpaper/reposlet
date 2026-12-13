import SwiftUI

extension View {
  func viewerPane() -> some View {
    let outline = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return background(Color(nsColor: .textBackgroundColor))
      .clipShape(outline)
      .overlay { outline.strokeBorder(.primary.opacity(0.075)).allowsHitTesting(false) }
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

struct ViewerSearchField: View {
  let title: String
  let shortcut: String
  @Binding var query: String
  var focus: FocusState<Bool>.Binding
  var onSubmit: () -> Void

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(title, text: $query)
        .textFieldStyle(.plain)
        .focused(focus)
        .onSubmit(onSubmit)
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
