import CryptoKit
import Foundation
import os
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// One picked file the store owns: a private copy inside this run's folder.
struct HomeFileRecord: Equatable {
  let id: String
  let name: String
  let bytes: UInt64
  let storageName: String
}

/// The native side of picking. It never hands JavaScript a URI: each pick is
/// copied once into an exclusively created file in one per-run folder, and only
/// files recorded there are ever deleted. A picked item is identified by its id
/// afterwards; a retry reads the recorded copy, never the provider again.
///
/// File work runs on its own serial queue, so hashing 2 GiB never blocks the
/// main actor, copies never overlap and at most four read handles stay open.
final class HomeFilePickStore: @unchecked Sendable {
  private struct Identity: Equatable {
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let seconds: Int64
    let nanoseconds: Int64
  }

  private struct Record {
    let value: HomeFileRecord
    let identity: Identity
  }

  private struct State {
    var folder: URL?
    var folderDescriptor: Int32 = -1
    var records: [Record] = []
    var handles: [(id: String, descriptor: Int32)] = []
  }

  private let owner: String
  private let root: URL
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let io = DispatchQueue(label: "dev.appshare.send.read", qos: .utility)

  static let folderPrefix = "appshare-send-"
  /// One sweep per process, before any folder exists.
  private static let sweepOnce: Void = HomeFilePickStore.sweepAbandoned(
    root: FileManager.default.temporaryDirectory)

  init(owner: String, root: URL = FileManager.default.temporaryDirectory) {
    self.owner = owner
    self.root = root
  }

  var count: Int { state.withLock { $0.records.count } }
  func records() -> [HomeFileRecord] { state.withLock { $0.records.map(\.value) } }
  func contains(_ id: String) -> Bool { state.withLock { $0.records.contains { $0.value.id == id } } }

  /// Copies one picked source into this run's folder. The source handle is
  /// opened read-only without following links; its identity must hold before
  /// and after the copy, and the copy stops at 2 GiB even when the source
  /// claims no size.
  func adopt(source: URL, suggestedName: String?, cancel: () -> Bool) -> Result<HomeFileRecord, HomeFilesItemReason> {
    _ = Self.sweepOnce
    return io.sync {
      let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard input >= 0 else { return .failure(.unreadable) }
      defer { Darwin.close(input) }
      var before = stat()
      guard fstat(input, &before) == 0, before.st_size >= 0,
        (before.st_mode & S_IFMT) == S_IFREG
      else { return .failure(.unreadable) }
      guard UInt64(before.st_size) <= HomeFilesLimits.maxFileSize else { return .failure(.tooLarge) }
      let staged = state.withLock { $0.records.reduce(UInt64(0)) { $0 + $1.value.bytes } }
      guard staged + UInt64(before.st_size) <= HomeFilesLimits.maxBatchSize else {
        return .failure(.tooLarge)
      }
      let name = HomeFilesWire.clean(
        suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? source.lastPathComponent)
      guard ensureFolder() != nil else { return .failure(.unreadable) }
      let folderDescriptor = state.withLock { $0.folderDescriptor }
      guard folderDescriptor >= 0 else { return .failure(.unreadable) }
      let id = UUID().uuidString.lowercased()
      let storageName = id + ".bin"
      let target = openat(
        folderDescriptor, storageName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard target >= 0 else { return .failure(.unreadable) }
      var kept = false
      defer {
        Darwin.close(target)
        if !kept { _ = unlinkat(folderDescriptor, storageName, 0) }
      }
      var remaining = UInt64(before.st_size)
      var buffer = [UInt8](repeating: 0, count: HomeFilesLimits.chunkSize)
      while remaining > 0 {
        if cancel() { return .failure(.unreadable) }
        let want = Int(min(remaining, UInt64(buffer.count)))
        let got = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, want) }
        guard got > 0 else { return .failure(.changed) }
        var written = 0
        while written < got {
          let wrote = buffer.withUnsafeBytes {
            write(target, $0.baseAddress!.advanced(by: written), got - written)
          }
          guard wrote > 0 else { return .failure(.unreadable) }
          written += wrote
        }
        remaining -= UInt64(got)
      }
      // A short copy is a changed source; one extra byte means it grew.
      var probe: UInt8 = 0
      guard Darwin.read(input, &probe, 1) == 0 else { return .failure(.changed) }
      var after = stat()
      guard fstat(input, &after) == 0, Self.same(before, after) else { return .failure(.changed) }
      var out = stat()
      guard fstat(target, &out) == 0, out.st_size >= 0,
        UInt64(out.st_size) == UInt64(before.st_size)
      else { return .failure(.changed) }
      let identity = Identity(
        device: UInt64(out.st_dev), inode: UInt64(out.st_ino), size: UInt64(out.st_size),
        seconds: Int64(out.st_mtimespec.tv_sec), nanoseconds: Int64(out.st_mtimespec.tv_nsec))
      let record = Record(
        value: HomeFileRecord(
          id: id, name: name, bytes: UInt64(out.st_size), storageName: storageName),
        identity: identity)
      state.withLock { $0.records.append(record) }
      kept = true
      return .success(record.value)
    }
  }

  /// SHA-256 of the recorded copy, read in 64 KiB pieces. Identity is checked
  /// before and after the read: a same-size rewrite still fails on mtime.
  /// Nil when `cancel` asked to stop; the record stays for a later try.
  func hash(_ id: String, cancel: () -> Bool = { false }) -> Result<String, HomeFilesItemReason>? {
    io.sync {
      guard let descriptor = descriptorFor(id) else { return .failure(.unreadable) }
      guard identityHolds(id, descriptor: descriptor) else { return .failure(.changed) }
      let size = recordSize(id) ?? 0
      var hasher = SHA256()
      var offset: UInt64 = 0
      var buffer = [UInt8](repeating: 0, count: HomeFilesLimits.chunkSize)
      while offset < size {
        if cancel() { return nil }
        let want = Int(min(UInt64(buffer.count), size - offset))
        let got = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, want, off_t(offset)) }
        guard got > 0 else { return .failure(.unreadable) }
        hasher.update(data: Data(buffer[0..<got]))
        offset += UInt64(got)
      }
      var probe: UInt8 = 0
      guard pread(descriptor, &probe, 1, off_t(size)) == 0 else { return .failure(.changed) }
      guard identityHolds(id, descriptor: descriptor) else { return .failure(.changed) }
      return .success(hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
  }

  /// One chunk of the recorded copy, at an exact offset.
  func read(_ id: String, offset: UInt64, length: Int) -> Data? {
    io.sync {
      guard let descriptor = descriptorFor(id), let size = recordSize(id), offset < size,
        length > 0, length <= HomeFilesLimits.chunkSize, UInt64(length) <= size - offset,
        identityHolds(id, descriptor: descriptor)
      else { return nil }
      var buffer = [UInt8](repeating: 0, count: length)
      let got = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, length, off_t(offset)) }
      guard got == length else { return nil }
      return Data(buffer)
    }
  }

  /// True while the recorded copy is still the exact file that was adopted.
  func identityHolds(_ id: String) -> Bool {
    io.sync {
      guard let descriptor = descriptorFor(id) else { return false }
      return identityHolds(id, descriptor: descriptor)
    }
  }

  /// Deletes one recorded copy; nothing else is ever unlinked.
  func remove(_ id: String) {
    io.sync {
      closeHandle(id)
      guard let storageName = state.withLock({ state -> String? in
        guard let record = state.records.first(where: { $0.value.id == id }) else { return nil }
        state.records.removeAll { $0.value.id == id }
        return record.value.storageName
      }), state.withLock({ $0.folderDescriptor }) >= 0
      else { return }
      _ = unlinkat(state.withLock { $0.folderDescriptor }, storageName, 0)
    }
  }

  /// Deletes every recorded copy and the run folder. Unrecorded files are left.
  func close() {
    io.sync {
      let (descriptors, folderDescriptor, folder) = state.withLock {
        state -> ([Int32], Int32, URL?) in
        let descriptors = state.handles.map(\.descriptor)
        let folderDescriptor = state.folderDescriptor
        let folder = state.folder
        state.handles = []
        state.records = []
        state.folderDescriptor = -1
        state.folder = nil
        return (descriptors, folderDescriptor, folder)
      }
      for descriptor in descriptors { Darwin.close(descriptor) }
      guard folderDescriptor >= 0 else { return }
      if let entries = try? FileManager.default.contentsOfDirectory(atPath: folder?.path ?? "") {
        for entry in entries { _ = unlinkat(folderDescriptor, entry, 0) }
      }
      Darwin.close(folderDescriptor)
      if let folder { _ = rmdir(folder.path) }
    }
  }

  // MARK: - Queue-only helpers

  private func ensureFolder() -> URL? {
    if let folder = state.withLock({ $0.folder }) { return folder }
    let folder = root.appendingPathComponent(
      Self.folderPrefix + UUID().uuidString.lowercased(), isDirectory: true)
    guard mkdir(folder.path, 0o700) == 0 else { return nil }
    let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
      _ = rmdir(folder.path)
      return nil
    }
    state.withLock {
      $0.folder = folder
      $0.folderDescriptor = descriptor
    }
    return folder
  }

  private func recordSize(_ id: String) -> UInt64? {
    state.withLock { $0.records.first { $0.value.id == id }?.identity.size }
  }

  private func identityHolds(_ id: String, descriptor: Int32) -> Bool {
    guard let expected = state.withLock({ $0.records.first { $0.value.id == id }?.identity })
    else { return false }
    var value = stat()
    guard fstat(descriptor, &value) == 0, (value.st_mode & S_IFMT) == S_IFREG else { return false }
    return Identity(
      device: UInt64(value.st_dev), inode: UInt64(value.st_ino), size: UInt64(value.st_size),
      seconds: Int64(value.st_mtimespec.tv_sec),
      nanoseconds: Int64(value.st_mtimespec.tv_nsec)) == expected
  }

  /// Opens (or reuses) a read-only handle, keeping at most four open.
  private func descriptorFor(_ id: String) -> Int32? {
    if let handle = state.withLock({ $0.handles.first { $0.id == id } }) { return handle.descriptor }
    let (storage, folderDescriptor) = state.withLock { state in
      (state.records.first { $0.value.id == id }?.value.storageName, state.folderDescriptor)
    }
    guard let storage, folderDescriptor >= 0 else { return nil }
    let descriptor = openat(folderDescriptor, storage, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let evicted = state.withLock { state -> Int32? in
      let evicted = state.handles.count >= 4 ? state.handles.removeFirst().descriptor : nil
      state.handles.append((id, descriptor))
      return evicted
    }
    if let evicted { Darwin.close(evicted) }
    return descriptor
  }

  private func closeHandle(_ id: String) {
    let descriptor = state.withLock { state -> Int32? in
      guard let index = state.handles.firstIndex(where: { $0.id == id }) else { return nil }
      return state.handles.remove(at: index).descriptor
    }
    if let descriptor { Darwin.close(descriptor) }
  }

  private static func same(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
      && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
      && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
  }

  /// Removes only folders this class made, and only flat regular files in them.
  private static func sweepAbandoned(root: URL) {
    let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard rootDescriptor >= 0 else { return }
    defer { Darwin.close(rootDescriptor) }
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
    for entry in entries where entry.hasPrefix(folderPrefix) {
      let suffix = String(entry.dropFirst(folderPrefix.count))
      guard UUID(uuidString: suffix)?.uuidString.lowercased() == suffix else { continue }
      let descriptor = openat(rootDescriptor, entry, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard descriptor >= 0 else { continue }
      if let children = try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(entry).path) {
        for child in children {
          var value = stat()
          guard fstatat(descriptor, child, &value, AT_SYMLINK_NOFOLLOW) == 0,
            (value.st_mode & S_IFMT) == S_IFREG
          else { continue }
          _ = unlinkat(descriptor, child, 0)
        }
      }
      Darwin.close(descriptor)
      _ = unlinkat(rootDescriptor, entry, AT_REMOVEDIR)
    }
  }
}

/// The system pickers, presented by native code. Photos go through
/// `PHPickerViewController`, which needs no photo-library permission; files
/// through `UIDocumentPickerViewController`. Each selection is adopted into the
/// owner's store before the provider's temporary URL can vanish.
@MainActor
final class HomeFilesPicker: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
  enum Kind { case photos, files }

  struct Outcome {
    let added: Int
    let refused: Int
  }

  private final class Pending {
    let store: HomeFilePickStore
    let kind: Kind
    let generation: UUID
    let completion: (Outcome) -> Void
    let limit: Int
    var added = 0
    var refused = 0
    var expected = 0

    init(
      store: HomeFilePickStore, kind: Kind, generation: UUID, limit: Int,
      completion: @escaping (Outcome) -> Void
    ) {
      self.store = store
      self.kind = kind
      self.generation = generation
      self.limit = limit
      self.completion = completion
    }
  }

  private var pending: Pending?

  /// Returns false when a picker is already open.
  func present(
    kind: Kind, from presenter: UIViewController, store: HomeFilePickStore, remaining: Int,
    completion: @escaping (Outcome) -> Void
  ) -> Bool {
    guard pending == nil, remaining > 0 else { return false }
    let pending = Pending(
      store: store, kind: kind, generation: UUID(), limit: remaining, completion: completion)
    self.pending = pending
    switch kind {
    case .photos:
      var configuration = PHPickerConfiguration()
      configuration.filter = .any(of: [.images, .videos])
      configuration.selectionLimit = remaining
      // The current representation, never a re-encoded preview.
      configuration.preferredAssetRepresentationMode = .current
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      presenter.present(picker, animated: true)
    case .files:
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
      picker.allowsMultipleSelection = true
      picker.delegate = self
      presenter.present(picker, animated: true)
    }
    return true
  }

  /// A link or screen change orphans the picker: its results go nowhere.
  func cancel() {
    guard let pending else { return }
    self.pending = nil
    pending.completion(Outcome(added: pending.added, refused: pending.refused))
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let pending else { return }
    guard !results.isEmpty else { finish(pending); return }
    pending.expected = results.count
    for result in results {
      let provider = result.itemProvider
      let type = Self.photoType(provider)
      guard let type else {
        settled(pending, success: false)
        continue
      }
      let suggested = provider.suggestedName
      let store = pending.store
      provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [weak self] url, _ in
        var adopted: HomeFileRecord?
        if let url,
          case .success(let record) = store.adopt(
            source: url, suggestedName: suggested, cancel: { false })
        {
          adopted = record
        }
        DispatchQueue.main.async {
          guard let self else { return }
          if self.pending === pending {
            self.settled(pending, success: adopted != nil)
          } else if let adopted {
            store.remove(adopted.id)
          }
        }
      }
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let pending else { return }
    // The list is capped at 50: anything past the remaining room is not copied.
    let accepted = Array(urls.prefix(pending.limit))
    guard !accepted.isEmpty else { finish(pending); return }
    pending.expected = accepted.count
    for url in accepted {
      // The provider URL is opened while its security scope is held, but the
      // copy itself runs off the main thread: a slow cloud file must never
      // freeze the screen.
      let scoped = url.startAccessingSecurityScopedResource()
      let store = pending.store
      DispatchQueue.global(qos: .utility).async { [weak self] in
        let outcome: Bool
        if case .success = store.adopt(
          source: url, suggestedName: url.lastPathComponent, cancel: { false })
        {
          outcome = true
        } else {
          outcome = false
        }
        if scoped { url.stopAccessingSecurityScopedResource() }
        DispatchQueue.main.async { self?.settled(pending, success: outcome) }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let pending else { return }
    finish(pending)
  }

  private func settled(_ pending: Pending, success: Bool) {
    guard self.pending === pending else { return }
    if success { pending.added += 1 } else { pending.refused += 1 }
    if pending.expected > 0 && pending.added + pending.refused >= pending.expected {
      finish(pending)
    }
  }

  private func finish(_ pending: Pending) {
    guard self.pending === pending else { return }
    self.pending = nil
    pending.completion(Outcome(added: pending.added, refused: pending.refused))
  }

  private static func photoType(_ provider: NSItemProvider) -> UTType? {
    let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
    if let movie = types.first(where: { $0.conforms(to: .movie) }) { return movie }
    if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
    return types.first { $0.conforms(to: .data) }
  }

  /// The topmost presented controller of the active scene, where a system
  /// picker can be shown from a module function called by JavaScript.
  static func presenter() -> UIViewController? {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    var top = (scene?.keyWindow ?? scene?.windows.first { $0.isKeyWindow })?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }
}
