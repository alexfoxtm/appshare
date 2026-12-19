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
/// Copies run on their own serial queue, so a slow download never holds the
/// queue reads and deletes use, and the main actor never waits for either:
/// `close` marks the store closed and cleans up off the main thread.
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
    var closed = false
  }

  private let owner: String
  private let root: URL
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let io = DispatchQueue(label: "dev.appshare.send.read", qos: .utility)
  private let copyQueue = DispatchQueue(label: "dev.appshare.send.copy", qos: .utility)
  /// Read-ahead hashing runs here, apart from `io`, so a send in flight never
  /// waits behind it.
  private let hashQueue = DispatchQueue(label: "dev.appshare.send.hash", qos: .utility)
  /// Copies in flight; `close` waits for them off the main thread.
  private let copying = DispatchGroup()
  /// Probe hook: a pause after each hash chunk, so a test can make one file
  /// slow to prepare. Zero in the app.
  private let hashPause = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
  /// Folders this process owns right now; a sweep never touches them.
  private static let liveFolders = OSAllocatedUnfairLock<Set<String>>(initialState: [])
  private static let sweepQueue = DispatchQueue(
    label: "dev.appshare.send.sweep", qos: .utility)

  static let folderPrefix = "appshare-send-"

  init(owner: String, root: URL = FileManager.default.temporaryDirectory) {
    self.owner = owner
    self.root = root
    // Copies left by a crash go at the next start, off the main thread,
    // whether or not anything is picked this time.
    Self.sweepQueue.async { Self.sweepAbandoned(root: root) }
  }

  var count: Int { state.withLock { $0.records.count } }
  func records() -> [HomeFileRecord] { state.withLock { $0.records.map(\.value) } }
  func contains(_ id: String) -> Bool { state.withLock { $0.records.contains { $0.value.id == id } } }

  /// Copies one picked source into this run's folder. The source handle is
  /// opened read-only without following links; its identity must hold before
  /// and after the copy, and the copy stops at 2 GiB even when the source
  /// claims no size. A closed store copies nothing.
  func adopt(
    source: URL, suggestedName: String?, cancel: () -> Bool
  ) -> Result<HomeFileRecord, HomeFilesItemReason> {
    copying.enter()
    defer { copying.leave() }
    return copyQueue.sync {
      adoptOnQueue(source: source, suggestedName: suggestedName, cancel: cancel)
    }
  }

  private func adoptOnQueue(
    source: URL, suggestedName: String?, cancel: () -> Bool
  ) -> Result<HomeFileRecord, HomeFilesItemReason> {
    if isClosed { return .failure(.unreadable) }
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
    let name = HomeFilesWire.clean(Self.withExtension(
      suggestedName.flatMap { $0.isEmpty ? nil : $0 } ?? source.lastPathComponent, source: source))
    guard let folderDescriptor = openFolder() else { return .failure(.unreadable) }
    defer { Darwin.close(folderDescriptor) }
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
      if cancel() || isClosed { return .failure(.unreadable) }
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
    // The store may have closed while the copy ran: then the copy is not kept.
    let stored = state.withLock { state -> Bool in
      guard !state.closed else { return false }
      state.records.append(record)
      return true
    }
    guard stored else { return .failure(.unreadable) }
    kept = true
    return .success(record.value)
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
        pauseHash()
      }
      var probe: UInt8 = 0
      guard pread(descriptor, &probe, 1, off_t(size)) == 0 else { return .failure(.changed) }
      guard identityHolds(id, descriptor: descriptor) else { return .failure(.changed) }
      return .success(hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
  }

  /// Probe hook: makes a hash slow, as a large file on a phone is.
  func setHashPause(_ value: TimeInterval) {
    hashPause.withLock { $0 = value }
  }

  private func pauseHash() {
    let value = hashPause.withLock { $0 }
    if value > 0 { Thread.sleep(forTimeInterval: value) }
  }

  /// SHA-256 for a file that is not being sent, read ahead on its own queue
  /// through its own descriptor: a send in flight never waits for it, and a
  /// remove or close can never close the file under it. Nil when `cancel`
  /// asked to stop.
  func prepareHash(
    _ id: String, cancel: () -> Bool = { false }
  ) -> Result<String, HomeFilesItemReason>? {
    hashQueue.sync {
      guard
        let expected = state.withLock({ state in
          state.records.first { $0.value.id == id }?.identity
        }), let descriptor = privateDescriptor(id)
      else { return .failure(.unreadable) }
      defer { Darwin.close(descriptor) }
      guard identity(of: descriptor) == expected else { return .failure(.changed) }
      var hasher = SHA256()
      var offset: UInt64 = 0
      var buffer = [UInt8](repeating: 0, count: HomeFilesLimits.chunkSize)
      while offset < expected.size {
        if cancel() || isClosed { return nil }
        let want = Int(min(UInt64(buffer.count), expected.size - offset))
        let got = buffer.withUnsafeMutableBytes {
          pread(descriptor, $0.baseAddress, want, off_t(offset))
        }
        guard got > 0 else { return .failure(.unreadable) }
        hasher.update(data: Data(buffer[0..<got]))
        offset += UInt64(got)
        pauseHash()
      }
      var probe: UInt8 = 0
      guard pread(descriptor, &probe, 1, off_t(expected.size)) == 0 else { return .failure(.changed) }
      guard identity(of: descriptor) == expected,
        state.withLock({ state in
          state.records.contains { $0.value.id == id && $0.identity == expected }
        })
      else { return .failure(.changed) }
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

  /// Drops one recorded copy at once; its unlink runs off the caller's thread.
  func remove(_ id: String) {
    var handle: Int32?
    let job = state.withLock { state -> (folder: Int32, storage: String)? in
      guard let index = state.records.firstIndex(where: { $0.value.id == id }) else { return nil }
      let record = state.records.remove(at: index)
      if let handleIndex = state.handles.firstIndex(where: { $0.id == id }) {
        handle = state.handles.remove(at: handleIndex).descriptor
      }
      guard state.folderDescriptor >= 0 else { return nil }
      let folder = dup(state.folderDescriptor)
      guard folder >= 0 else { return nil }
      return (folder, record.value.storageName)
    }
    if let handle { Darwin.close(handle) }
    guard let job else { return }
    io.async {
      _ = unlinkat(job.folder, job.storage, 0)
      Darwin.close(job.folder)
    }
  }

  /// Deletes every recorded copy and the run folder. Unrecorded files are left.
  /// Returns at once: the cleanup, and the wait for a copy still running, run
  /// on the io queue.
  func close() {
    let taken = state.withLock { state -> (Int32, [Int32], [String], URL?)? in
      guard !state.closed else { return nil }
      state.closed = true
      let taken = (
        state.folderDescriptor, state.handles.map(\.descriptor),
        state.records.map(\.value.storageName), state.folder)
      state.handles = []
      state.records = []
      state.folderDescriptor = -1
      state.folder = nil
      return taken
    }
    guard let (folderDescriptor, handles, storageNames, folder) = taken else { return }
    io.async { [copying] in
      // A copy sees the closed flag and ends; it may still be mid-chunk.
      copying.wait()
      for descriptor in handles { Darwin.close(descriptor) }
      guard folderDescriptor >= 0 else { return }
      for storageName in storageNames { _ = unlinkat(folderDescriptor, storageName, 0) }
      if let folder,
        let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
      {
        for entry in entries { _ = unlinkat(folderDescriptor, entry, 0) }
      }
      Darwin.close(folderDescriptor)
      if let folder {
        _ = rmdir(folder.path)
        Self.liveFolders.withLock { $0.remove(folder.path) }
      }
    }
  }

  var isClosed: Bool { state.withLock { $0.closed } }

  // MARK: - Queue-only helpers

  /// A descriptor this call owns, so a concurrent remove or close can never
  /// close it mid-read.
  private func privateDescriptor(_ id: String) -> Int32? {
    state.withLock { state -> Int32? in
      guard !state.closed, state.folderDescriptor >= 0,
        let storage = state.records.first(where: { $0.value.id == id })?.value.storageName
      else { return nil }
      return openat(state.folderDescriptor, storage, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
  }

  private func identity(of descriptor: Int32) -> Identity? {
    var value = stat()
    guard fstat(descriptor, &value) == 0, (value.st_mode & S_IFMT) == S_IFREG else { return nil }
    return Identity(
      device: UInt64(value.st_dev), inode: UInt64(value.st_ino), size: UInt64(value.st_size),
      seconds: Int64(value.st_mtimespec.tv_sec), nanoseconds: Int64(value.st_mtimespec.tv_nsec))
  }

  /// A private descriptor of the run folder (or nil once closed). The caller
  /// owns it, so a concurrent close can never invalidate it.
  private func openFolder() -> Int32? {
    state.withLock { state -> Int32? in
      guard !state.closed else { return nil }
      if state.folder == nil || state.folderDescriptor < 0 {
        let folder = root.appendingPathComponent(
          Self.folderPrefix + UUID().uuidString.lowercased(), isDirectory: true)
        // Registered before it exists: the sweep can then never take it.
        Self.liveFolders.withLock { $0.insert(folder.path) }
        guard mkdir(folder.path, 0o700) == 0 else {
          Self.liveFolders.withLock { $0.remove(folder.path) }
          return nil
        }
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
          _ = rmdir(folder.path)
          Self.liveFolders.withLock { $0.remove(folder.path) }
          return nil
        }
        state.folder = folder
        state.folderDescriptor = descriptor
      }
      let copy = dup(state.folderDescriptor)
      guard copy >= 0 else { return nil }
      return copy
    }
  }

  private func recordSize(_ id: String) -> UInt64? {
    state.withLock { $0.records.first { $0.value.id == id }?.identity.size }
  }

  private func identityHolds(_ id: String, descriptor: Int32) -> Bool {
    guard let expected = state.withLock({ $0.records.first { $0.value.id == id }?.identity })
    else { return false }
    return identity(of: descriptor) == expected
  }

  /// Opens (or reuses) a read-only handle, keeping at most four open.
  private func descriptorFor(_ id: String) -> Int32? {
    state.withLock { state -> Int32? in
      if let handle = state.handles.first(where: { $0.id == id }) { return handle.descriptor }
      guard !state.closed, let storage = state.records.first(where: { $0.value.id == id })?
        .value.storageName, state.folderDescriptor >= 0
      else { return nil }
      let descriptor = openat(
        state.folderDescriptor, storage, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard descriptor >= 0 else { return nil }
      let evicted = state.handles.count >= 4 ? state.handles.removeFirst().descriptor : nil
      state.handles.append((id, descriptor))
      if let evicted { Darwin.close(evicted) }
      return descriptor
    }
  }

  private static func same(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
      && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
      && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
  }

  /// Photos' `suggestedName` ("IMG_0001") usually has no extension while the
  /// provider's URL ("IMG_0001.HEIC") does; without one the type is lost and
  /// the saved file does not open.
  private static func withExtension(_ name: String, source: URL) -> String {
    guard (name as NSString).pathExtension.isEmpty else { return name }
    let sourceExtension = source.pathExtension
    guard !sourceExtension.isEmpty else { return name }
    var base = name
    while base.hasSuffix(".") { base.removeLast() }
    return base.isEmpty ? source.lastPathComponent : base + "." + sourceExtension
  }

  /// Removes only folders this class made, only flat regular files in them,
  /// and never a folder a live store owns.
  private static func sweepAbandoned(root: URL) {
    let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard rootDescriptor >= 0 else { return }
    defer { Darwin.close(rootDescriptor) }
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
      return
    }
    for entry in entries where entry.hasPrefix(folderPrefix) {
      let suffix = String(entry.dropFirst(folderPrefix.count))
      guard UUID(uuidString: suffix)?.uuidString.lowercased() == suffix else { continue }
      let path = root.appendingPathComponent(entry).path
      if liveFolders.withLock({ $0.contains(path) }) { continue }
      let descriptor = openat(rootDescriptor, entry, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard descriptor >= 0 else { continue }
      if let children = try? FileManager.default.contentsOfDirectory(atPath: path) {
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

/// One picker selection split against the room left under the 50-file cap.
/// The document picker ignores its selection limit, so the excess is counted
/// as refused and shown to the person, never dropped silently.
struct HomeFilesPickFit: Equatable {
  let accepted: Int
  let trimmed: Int

  static func of(count: Int, limit: Int) -> HomeFilesPickFit {
    let accepted = min(max(0, count), max(0, limit))
    return HomeFilesPickFit(accepted: accepted, trimmed: max(0, count - accepted))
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
    let owner: String
    let store: HomeFilePickStore
    let kind: Kind
    let generation: UUID
    let completion: (Outcome) -> Void
    let limit: Int
    var added = 0
    var refused = 0
    var expected = 0
    /// Reads in progress, so a closed screen can cancel them.
    var coordinators: [CoordinatorRef] = []

    init(
      owner: String, store: HomeFilePickStore, kind: Kind, generation: UUID, limit: Int,
      completion: @escaping (Outcome) -> Void
    ) {
      self.owner = owner
      self.store = store
      self.kind = kind
      self.generation = generation
      self.limit = limit
      self.completion = completion
    }
  }

  /// One coordinated read, cancellable from the screen that started it.
  final class CoordinatorRef: @unchecked Sendable {
    private let lock = NSLock()
    private var coordinator: NSFileCoordinator?

    func set(_ value: NSFileCoordinator?) { lock.withLock { coordinator = value } }
    func cancel() { lock.withLock { coordinator?.cancel() } }
  }

  private var pending: Pending?

  /// Returns false when a picker is already open.
  func present(
    owner: String, kind: Kind, from presenter: UIViewController, store: HomeFilePickStore,
    remaining: Int, completion: @escaping (Outcome) -> Void
  ) -> Bool {
    guard pending == nil, remaining > 0 else { return false }
    let pending = Pending(
      owner: owner, store: store, kind: kind, generation: UUID(), limit: remaining,
      completion: completion)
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

  /// A link or screen change orphans the picker: its results go nowhere, and
  /// a read still waiting for a cloud file is cancelled. Items the selection
  /// promised but never settled count as refused, so the outcome is honest.
  func cancel() {
    guard let pending else { return }
    self.pending = nil
    for coordinator in pending.coordinators { coordinator.cancel() }
    let unsettled = max(0, pending.expected - pending.added - pending.refused)
    pending.completion(Outcome(added: pending.added, refused: pending.refused + unsettled))
  }

  /// The screen that owns the picker closed: cancel only its own.
  func cancel(owner: String) {
    guard let pending, pending.owner == owner else { return }
    cancel()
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
    // The list is capped at 50: the room left is the limit, and anything past
    // it counts as refused so the screen can say why it did not appear.
    let fit = HomeFilesPickFit.of(count: urls.count, limit: pending.limit)
    let accepted = Array(urls.prefix(fit.accepted))
    pending.refused += fit.trimmed
    pending.expected = urls.count
    guard !accepted.isEmpty else { finish(pending); return }
    for url in accepted {
      // The provider URL is read while its security scope is held, and the
      // copy itself runs off the main thread inside a file coordination: a
      // slow cloud file must neither freeze the screen nor be refused because
      // only its placeholder is downloaded yet.
      let scoped = url.startAccessingSecurityScopedResource()
      let store = pending.store
      let reference = CoordinatorRef()
      pending.coordinators.append(reference)
      DispatchQueue.global(qos: .utility).async { [weak self] in
        // The coordinator belongs to this background read; the screen only
        // holds a reference to cancel it.
        let coordinator = NSFileCoordinator()
        reference.set(coordinator)
        var outcome = false
        var coordinationError: NSError?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) {
          readURL in
          if case .success = store.adopt(
            source: readURL, suggestedName: url.lastPathComponent, cancel: { store.isClosed })
          {
            outcome = true
          }
        }
        reference.set(nil)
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
