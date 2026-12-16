import CoreServices
import Foundation

final class RepositoryChangeMonitor {
  private let stream: FSEventStreamRef

  init?(directories: [String], onChange: @escaping @MainActor () -> Void) {
    let callback = ChangeCallback(onChange)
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
    guard let stream = FSEventStreamCreate(nil, { _, info, count, _, eventFlags, _ in
      guard let info else { return }
      let changes = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
          | kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
          | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified
          | kFSEventStreamEventFlagItemInodeMetaMod
      )
      guard (0..<count).contains(where: { eventFlags[$0] & changes != 0 }) else { return }
      let callback = Unmanaged<ChangeCallback>.fromOpaque(info).takeUnretainedValue()
      MainActor.assumeIsolated { callback.onChange() }
    }, &context, directories as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else {
      return nil
    }
    FSEventStreamSetDispatchQueue(stream, .main)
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

  private final class ChangeCallback {
    let onChange: @MainActor () -> Void

    init(_ onChange: @escaping @MainActor () -> Void) {
      self.onChange = onChange
    }
  }
}
