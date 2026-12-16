import Combine
import Darwin
import SwiftTerm
import SwiftUI

@MainActor
final class RepositoryTerminals: ObservableObject {
  private struct Group {
    // A shell's working directory can outlive a rename of its original path.
    let directory: SearchDirectoryID?
    var sessions: [RepositoryTerminalSession] = []
    var selectedIndex = 0
  }

  @Published private var groups: [String: Group] = [:]
  let repositoryChanges = PassthroughSubject<String, Never>()
  private var monitors: [String: RepositoryChangeMonitor] = [:]
  private var monitorTasks: [String: Task<Void, Never>] = [:]

  func sessions(at path: String) -> [RepositoryTerminalSession] { groups[path]?.sessions ?? [] }

  func selected(at path: String) -> RepositoryTerminalSession? {
    groups[path].map { $0.sessions[$0.selectedIndex] }
  }

  func isDirectoryChanged(at path: String) -> Bool {
    guard let group = groups[path] else { return false }
    guard let directory = group.directory else { return true }
    return directory != SearchDirectoryID(path: path)
  }

  func open(at path: String) -> RepositoryTerminalSession? {
    guard !isDirectoryChanged(at: path) else { return nil }
    guard var group = groups[path] else { return add(at: path) }
    let current = group.sessions[group.selectedIndex]
    guard current.finished else { return current }
    current.stop()
    let replacement = makeSession(at: path, number: current.number)
    group.sessions[group.selectedIndex] = replacement
    groups[path] = group
    return replacement
  }

  func add(at path: String) -> RepositoryTerminalSession? {
    guard !isDirectoryChanged(at: path), let directory = SearchDirectoryID(path: path) else { return nil }
    var group = groups[path] ?? Group(directory: directory)
    let number = (group.sessions.map(\.number).max() ?? 0) + 1
    let session = makeSession(at: path, number: number)
    group.selectedIndex = group.sessions.count
    group.sessions.append(session)
    groups[path] = group
    monitorRepository(at: path)
    return session
  }

  func select(_ session: RepositoryTerminalSession) {
    guard var group = groups[session.path],
          let index = group.sessions.firstIndex(where: { $0.id == session.id }) else { return }
    group.selectedIndex = index
    groups[session.path] = group
  }

  func closeSelected(at path: String) -> RepositoryTerminalSession? {
    guard var group = groups[path] else { return nil }
    group.sessions.remove(at: group.selectedIndex).stop()
    if group.sessions.isEmpty {
      groups[path] = nil
      monitorTasks.removeValue(forKey: path)?.cancel()
      monitors[path] = nil
    } else {
      group.selectedIndex = min(group.selectedIndex, group.sessions.count - 1)
      groups[path] = group
    }
    repositoryChanges.send(path)
    return selected(at: path)
  }

  func closeAll() {
    for task in monitorTasks.values { task.cancel() }
    monitorTasks.removeAll()
    monitors.removeAll()
    for group in groups.values {
      for session in group.sessions { session.stop() }
    }
    groups.removeAll()
  }

  private func makeSession(at path: String, number: Int) -> RepositoryTerminalSession {
    RepositoryTerminalSession(path: path, number: number) { [weak self] in
      self?.repositoryChanges.send(path)
    }
  }

  private func monitorRepository(at path: String) {
    guard monitors[path] == nil, monitorTasks[path] == nil else { return }
    monitorTasks[path] = Task { @MainActor [weak self] in
      let git = RepositoryGit(path: path)
      let directories = await Task.detached(priority: .utility) { git.changeMonitorDirectories() }.value
      guard let self, !Task.isCancelled else { return }
      self.monitorTasks[path] = nil
      self.monitors[path] = RepositoryChangeMonitor(directories: directories) { [weak self] in
        self?.repositoryChanges.send(path)
      }
      self.repositoryChanges.send(path)
    }
  }
}

@MainActor
final class RepositoryTerminalSession: ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
  let id = UUID()
  let path: String
  let number: Int
  let view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 180))

  @Published private(set) var finished = false
  private let repositoryChanged: () -> Void
  private var started = false
  private var closed = false
  private lazy var ioDelegate = RepositoryTerminalIO(view: view)

  init(path: String, number: Int, repositoryChanged: @escaping () -> Void) {
    self.path = path
    self.number = number
    self.repositoryChanged = repositoryChanged
    view.processDelegate = self
    view.configureNativeColors()
    // The delegate's default clipboard policy leaves access to Copy and Paste.
    view.terminalDelegate = ioDelegate
  }

  func start() {
    guard !started, !closed else { return }
    started = true
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    let configuredShell = environment["SHELL"] ?? ""
    let shell = configuredShell.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: configuredShell)
      ? configuredShell : "/bin/zsh"
    environment["PWD"] = nil
    environment["SHELL"] = shell
    environment["TERM"] = "xterm-256color"
    environment["COLORTERM"] = "truecolor"
    // Check the directory in the child before starting the interactive shell.
    view.startProcess(executable: "/bin/sh",
                      args: ["-c", "cd -P \"$1\" || exit 1; exec \"$2\" -l", "reposlet-terminal", path, shell],
                      environment: environment.map { "\($0.key)=\($0.value)" })
  }

  func focus() {
    view.window?.makeFirstResponder(view)
  }

  func stop() {
    guard !closed else { return }
    closed = true
    view.processDelegate = nil
    view.terminalDelegate = nil
    // Interactive shells can ignore SIGTERM. Hang up the PTY's shell session.
    let shellPID = view.process.shellPid
    if shellPID > 0, getpgid(shellPID) == shellPID {
      _ = kill(shellPID, SIGHUP)
    }
    view.terminate()
    view.updateUiClosed()
  }

  func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
  func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  func processTerminated(source: TerminalView, exitCode: Int32?) {
    finished = true
    repositoryChanged()
  }

  func processFailedToStart(source: TerminalView, error: LocalProcessError) {
    finished = true
    repositoryChanged()
  }
}

@MainActor
private final class RepositoryTerminalIO: TerminalViewDelegate {
  private let view: LocalProcessTerminalView

  init(view: LocalProcessTerminalView) {
    self.view = view
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    view.send(source: source, data: data)
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
  }

  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

struct RepositoryTerminalPane: View {
  let path: String
  let sessions: [RepositoryTerminalSession]
  let session: RepositoryTerminalSession?
  let directoryChanged: Bool
  let focusRequest: UUID?
  let select: (RepositoryTerminalSession) -> Void
  let add: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "terminal")
          .accessibilityHidden(true)
        Text(shortPath(path))
          .lineLimit(1)
          .truncationMode(.middle)
          .help(path)
        if let session, sessions.count > 1 {
          Menu {
            ForEach(sessions) { item in
              Button { select(item) } label: {
                if item.id == session.id {
                  Label(L("Terminal %d", item.number), systemImage: "checkmark")
                } else {
                  Text(L("Terminal %d", item.number))
                }
              }
            }
          } label: {
            Text(L("Terminal %d", session.number))
          }
          .menuStyle(.borderlessButton)
          .accessibilityLabel(L("Terminal sessions"))
          .accessibilityValue(L("Terminal %d", session.number))
        }
        if let session {
          TerminalSessionStatus(session: session)
        }
        Spacer(minLength: 4)
        if session != nil, !directoryChanged {
          Button(action: add) {
            Label(L("Add Terminal"), systemImage: "plus").labelStyle(.iconOnly)
          }
          .help(L("Add Terminal"))
        }
        let closeTitle = session == nil ? L("Close Terminal Pane") : L("Close Terminal")
        Button(action: close) {
          Label(closeTitle, systemImage: "xmark").labelStyle(.iconOnly)
        }
        .help(closeTitle)
      }
      .buttonStyle(.borderless)
      .font(.caption)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(.bar)

      Divider()

      if directoryChanged {
        Text(L("This repository folder has changed. Close its previous terminals to open a new one."))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let session {
        RepositoryTerminalSurface(session: session, focusRequest: focusRequest)
          .accessibilityLabel(L("Terminal"))
      } else {
        Button(action: add) { Label(L("Open Terminal"), systemImage: "plus") }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(height: 220)
  }

}

private struct TerminalSessionStatus: View {
  @ObservedObject var session: RepositoryTerminalSession

  var body: some View {
    if session.finished {
      Text(L("Shell exited")).foregroundStyle(.secondary)
    }
  }
}

private struct RepositoryTerminalSurface: NSViewRepresentable {
  let session: RepositoryTerminalSession
  let focusRequest: UUID?

  final class Coordinator {
    var focusRequest: UUID?
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ host: NSView, context: Context) {
    let terminal = session.view
    let changedTerminal = host.subviews.first !== terminal
    if changedTerminal {
      host.subviews.first?.removeFromSuperview()
      terminal.removeFromSuperview()
      terminal.frame = host.bounds
      terminal.autoresizingMask = [.width, .height]
      host.addSubview(terminal)
    }

    let coordinator = context.coordinator
    let shouldFocus = focusRequest != nil && focusRequest != coordinator.focusRequest
    coordinator.focusRequest = focusRequest
    guard changedTerminal || shouldFocus else { return }

    Task { @MainActor [weak host] in
      guard host?.subviews.first === terminal else { return }
      session.start()
      if shouldFocus, coordinator.focusRequest == focusRequest { session.focus() }
    }
  }

  static func dismantleNSView(_ host: NSView, coordinator: Coordinator) {
    host.subviews.first?.removeFromSuperview()
  }
}
