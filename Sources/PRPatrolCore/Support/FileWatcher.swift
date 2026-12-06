import Foundation

/// Reports changes to one file, whether it is rewritten in place or replaced by a rename.
final class FileWatcher: @unchecked Sendable {
    private let file: URL
    private let onChange: @Sendable () -> Void
    // Guards every mutable property below.
    private let queue = DispatchQueue(label: "dev.prpatrol.filewatcher")
    private var directorySource: (any DispatchSourceFileSystemObject)?
    private var fileSource: (any DispatchSourceFileSystemObject)?
    private var pending: DispatchWorkItem?

    init(file: URL, onChange: @escaping @Sendable () -> Void) {
        self.file = file
        self.onChange = onChange
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    func start() {
        queue.sync {
            directorySource = makeSource(for: file.deletingLastPathComponent())
            fileSource = makeSource(for: file)
        }
    }

    func stop() {
        queue.sync {
            pending?.cancel()
            directorySource?.cancel()
            fileSource?.cancel()
            directorySource = nil
            fileSource = nil
        }
    }

    private func makeSource(for url: URL) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self] in self?.schedule() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    // Debounced so that a truncate-then-write save is read once, after it finishes.
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, directorySource != nil else { return }
            // A rename leaves the old descriptor on the old inode.
            fileSource?.cancel()
            fileSource = makeSource(for: file)
            onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
    }
}
