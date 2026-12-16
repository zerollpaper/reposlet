import SwiftUI

enum SettingsPage {
  case general, exclusions, sync
}

struct SettingsView: View {
  @ObservedObject var model: Model
  @State var draft: JobSettings

  var body: some View {
    VStack(spacing: 0) {
      ViewerPicker(title: L("Settings"), selection: $model.settingsPage, items: [
        (.general, L("General")), (.exclusions, L("Search & Exclusions")), (.sync, L("Finder Tag Sync"))
      ])
      .fixedSize()
      .padding(.vertical, 12)

      Group {
        switch model.settingsPage {
        case .general:
          Form {
            Section {
              Picker(L("Language"), selection: $model.language) {
                Text(L("System Setting")).tag("")
                Text("English").tag("en")
                Text("日本語").tag("ja")
              }
            } footer: {
              Text(L("Applies to the app and future sync logs."))
            }
          }
          .formStyle(.grouped)
        case .exclusions:
          SearchFoldersTab(model: model)
            .disabled(model.busy || model.syncing)
            .padding(20)
        case .sync:
          if model.settings.exists {
            ScheduleSettings(model: model, draft: $draft)
              .padding(20)
          } else {
            ContentUnavailableView(L("No scheduled sync (run install.sh)"), systemImage: "clock.badge.exclamationmark")
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

      if let message = model.message, model.settingsPage != .general {
        Divider()
        HStack {
          if model.busy { ProgressView().controlSize(.small) }
          Text(message).font(.callout).lineLimit(3).help(message)
          Spacer()
          Button { model.message = nil } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .accessibilityLabel(L("Dismiss message"))
        }
        .padding(12)
      }
    }
    .frame(width: 550, height: 490)
    .onChange(of: model.settings) { _, new in draft = new }
  }
}

private struct SearchFoldersTab: View {
  @ObservedObject var model: Model

  var body: some View {
    let hiddenFoldersLabel = L("Exclude folders whose names start with “.”")
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(L("Search folders (%d)", model.searchFolders.count)).font(.headline)
        Spacer()
        Button(L("Add Folder…")) { model.chooseSearchFolders() }
          .accessibilityLabel(L("Add search folders"))
      }
      List(model.searchFolders, id: \.self) { path in
        PathRow(path: path, symbol: "folder",
                onRemove: { model.removeSearchFolder(path) }, removeHint: L("Remove from search folders"))
      }
      .listStyle(.inset(alternatesRowBackgrounds: true))
      .overlay {
        if model.searchFolders.isEmpty {
          Text(L("Add a folder to start searching."))
            .font(.callout).foregroundStyle(.secondary).allowsHitTesting(false)
        }
      }
      .frame(minHeight: 72)

      Divider()

      HStack {
        Text(L("Excluded folders (%d)", model.excludes.count)).font(.headline)
        Spacer()
        Button(L("Add Folder…")) { model.chooseExclusions() }.disabled(model.busy)
          .accessibilityLabel(L("Add excluded folders"))
      }
      List(model.excludes, id: \.self) { path in
        PathRow(path: path, symbol: "folder.badge.minus", tint: .secondary, onRemove: { model.removeExclusion(path) })
      }
      .listStyle(.inset(alternatesRowBackgrounds: true))
      .frame(minHeight: 72)
      Toggle(hiddenFoldersLabel,
             isOn: Binding(get: { model.excludesHiddenFolders }, set: { model.setExcludesHiddenFolders($0) }))
        .toggleStyle(.switch)
        .accessibilityLabel(hiddenFoldersLabel)
      HStack(alignment: .top) {
        Text(L("Excluding a folder removes the “Git” tag from it and from everything inside."))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button(L("Show excludes.txt")) { revealInFinder(excludesURL.path) }.controlSize(.small)
      }
    }
  }
}

private struct ScheduleSettings: View {
  @ObservedObject var model: Model
  @Binding var draft: JobSettings

  /// 時・分を DatePicker で扱うための橋渡し
  var time: Binding<Date> {
    Binding(
      get: { Calendar.current.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date() },
      set: { date in
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        draft.hour = c.hour ?? 0
        draft.minute = c.minute ?? 0
      })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(L("Sync automatically")).font(.headline)
      Picker(L("Sync automatically"), selection: $draft.mode) {
        ForEach(ScheduleMode.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden()

      Group {
        switch draft.mode {
        case .daily:
          DatePicker(L("Time"), selection: time, displayedComponents: .hourAndMinute)
        case .interval:
          Picker(L("Interval"), selection: $draft.intervalHours) {
            ForEach(intervalChoices, id: \.self) { Text(JobSettings.intervalTitle($0)).tag($0) }
          }
          DatePicker(L("Starting at"), selection: time, displayedComponents: .hourAndMinute)
        case .off:
          Text(L("Reposlet does not sync automatically. You can always click Sync Now."))
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 260, alignment: .leading)

      if draft.mode != .off {
        Label(draft.summary, systemImage: "clock").font(.callout).foregroundStyle(.secondary)
      }
      Toggle(L("Also sync at login"), isOn: $draft.runAtLoad).toggleStyle(.switch)
      Text(L("If the Mac is asleep at a scheduled time, it syncs when the Mac wakes up. If you turn on “Also sync at login” and save, it also syncs right away."))
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button(L("Revert")) { draft = model.settings }
          .disabled(draft == model.settings)
        Button(L("Save")) {
          model.applySchedule(draft)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(draft == model.settings)
      }
    }
    .disabled(model.syncing || model.busy)
  }
}
