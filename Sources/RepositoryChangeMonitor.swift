import AppKit
import CoreServices

final class RepositoryChangeMonitor {
  struct Change: Sendable {
    let path: String
    let includesDescendants: Bool
  }

  private static let deliveryQueue = DispatchQueue(label: "reposlet.repository-changes", qos: .utility)
  private let stream: FSEventStreamRef

  convenience init?(directories: [String], onChange: @escaping @MainActor @Sendable () -> Void) {
    self.init(directories: directories, onChanges: { _ in onChange() })
  }

  init?(directories: [String], onChanges: @escaping @MainActor @Sendable ([Change]) -> Void) {
    let callback = ChangeCallback(onChanges)
    defer { withExtendedLifetime(callback) {} }
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(callback).toOpaque(),
      retain: { info in
        guard let info else { return nil }
        return UnsafeRawPointer(Unmanaged<ChangeCallback>.fromOpaque(info).retain().toOpaque())
      },
      release: { info in
        if let info { Unmanaged<ChangeCallback>.fromOpaque(info).release() }
      },
      copyDescription: nil
    )
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
    guard let stream = FSEventStreamCreate(nil, { _, info, count, eventPaths, eventFlags, _ in
      guard let info else { return }
      let subtree = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
      let changed = subtree | FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
          | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified
          | kFSEventStreamEventFlagItemInodeMetaMod)
      let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
      let changes = (0..<count).compactMap { index -> Change? in
        let flags = eventFlags[index]
        guard flags & changed != 0 else { return nil }
        return Change(path: String(cString: paths[index]), includesDescendants: flags & subtree != 0)
      }
      guard !changes.isEmpty else { return }
      let callback = Unmanaged<ChangeCallback>.fromOpaque(info).takeUnretainedValue()
      MainRunLoop.enqueue { callback.onChanges(changes) }
    }, &context, directories as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else {
      return nil
    }
    FSEventStreamSetDispatchQueue(stream, Self.deliveryQueue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      return nil
    }
    self.stream = stream
  }

  deinit {
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }

  private final class ChangeCallback: Sendable {
    let onChanges: @MainActor @Sendable ([Change]) -> Void

    init(_ onChanges: @escaping @MainActor @Sendable ([Change]) -> Void) {
      self.onChanges = onChanges
    }
  }
}

enum MainRunLoop {
  static func enqueue(_ update: @escaping @MainActor @Sendable () -> Void) {
    // AppKit tracks an open menu in a separate run loop mode.
    let runLoop = CFRunLoopGetMain()
    let modes = [RunLoop.Mode.common.rawValue, RunLoop.Mode.eventTracking.rawValue] as CFArray
    CFRunLoopPerformBlock(runLoop, modes) { MainActor.assumeIsolated { update() } }
    CFRunLoopWakeUp(runLoop)
  }

  static func perform<T: Sendable>(_ update: @escaping @MainActor @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      enqueue { continuation.resume(returning: update()) }
    }
  }
}
