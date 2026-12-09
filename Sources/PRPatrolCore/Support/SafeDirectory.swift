import Foundation

/// File access beneath a directory whose contents are untrusted. Every path is walked one
/// component at a time without following symlinks, so nothing in the tree can redirect a
/// read, write, or delete outside it.
public struct SafeDirectory: Sendable {
    public let url: URL

    public init(_ url: URL) {
        self.url = url
    }

    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    static func components(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.isEmpty, !path.contains("\0"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw Failure(message: "\"\(path)\" isn't a plain relative path.")
        }
        return parts
    }

    private func fail(_ what: String) -> Failure {
        Failure(message: "\(what) in \(url.path): \(String(cString: strerror(errno)))")
    }

    /// Opens the directory holding `path`. Nil if it doesn't exist as real directories.
    private func parent(of path: String, create: Bool) throws -> (descriptor: Int32, name: String)? {
        var parts = try Self.components(path)
        let name = parts.removeLast()
        var current = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw fail("Could not open the directory") }
        for part in parts {
            var next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, create {
                // Whatever is in the way (a file or a link) is removed, never followed.
                var info = stat()
                if fstatat(current, part, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT != S_IFDIR {
                    unlinkat(current, part, 0)
                }
                if mkdirat(current, part, 0o755) != 0, errno != EEXIST {
                    close(current)
                    throw fail("Could not create \(part)")
                }
                next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(current)
            guard next >= 0 else {
                if create { throw fail("Could not open \(part)") }
                return nil
            }
            current = next
        }
        return (current, name)
    }

    /// Replaces whatever is at `path` with a regular file. A file already there is replaced in one step, so a quit or
    /// crash part-way leaves the old one whole, never a missing or cut-short one.
    public func write(_ data: Data, to path: String, permissions: mode_t = 0o644) throws {
        guard let target = try parent(of: path, create: true) else { throw fail("Could not reach \(path)") }
        defer { close(target.descriptor) }
        let temporary = ".\(UUID().uuidString).tmp"
        let file = openat(target.descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard file >= 0 else { throw fail("Could not create \(path)") }
        do {
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            // Renaming over a link replaces the link; only a directory has to go first.
            var info = stat()
            if fstatat(target.descriptor, target.name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR {
                try removeTree(at: target.descriptor, name: target.name)
            }
            guard renameat(target.descriptor, temporary, target.descriptor, target.name) == 0 else {
                throw fail("Could not replace \(path)")
            }
        } catch {
            unlinkat(target.descriptor, temporary, 0)
            throw error
        }
    }

    /// Nil if there is nothing at `path`. Throws for links, non-files, and files over the limit.
    public func read(_ path: String, limit: Int) throws -> Data? {
        guard let target = try parent(of: path, create: false) else { return nil }
        defer { close(target.descriptor) }
        // O_NONBLOCK so that a FIFO planted here can't hang the open.
        let file = openat(target.descriptor, target.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            if errno == ENOENT { return nil }
            throw fail("Could not open \(path)")
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Failure(message: "\(path) isn't a regular file.")
        }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure(message: "\(path) is larger than \(limit) bytes.") }
        return data
    }

    /// Relative paths of the regular files at or under `path`. Links are neither listed nor followed.
    public func files(under path: String, limit: Int = 2000) throws -> [String] {
        guard let target = try parent(of: path, create: false) else { return [] }
        defer { close(target.descriptor) }
        var found: [String] = []
        func visit(_ directory: Int32, _ name: String, _ relative: String) throws {
            var info = stat()
            guard found.count < limit, fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
            if info.st_mode & S_IFMT == S_IFREG {
                found.append(relative)
            } else if info.st_mode & S_IFMT == S_IFDIR {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0, let stream = fdopendir(child) else { return }
                defer { closedir(stream) }
                for entry in Self.names(in: stream) {
                    try visit(child, entry, "\(relative)/\(entry)")
                }
            }
        }
        try visit(target.descriptor, target.name, path)
        return found.sorted()
    }

    private static func names(in stream: UnsafeMutablePointer<DIR>) -> [String] {
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    public func remove(_ path: String) throws {
        guard let target = try parent(of: path, create: false) else { return }
        defer { close(target.descriptor) }
        try removeTree(at: target.descriptor, name: target.name)
    }

    private func removeTree(at directory: Int32, name: String) throws {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw fail("Could not inspect \(name)")
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            guard unlinkat(directory, name, 0) == 0 else { throw fail("Could not remove \(name)") }
            return
        }
        let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0, let stream = fdopendir(child) else { throw fail("Could not open \(name)") }
        defer { closedir(stream) }
        for entryName in Self.names(in: stream) {
            try removeTree(at: child, name: entryName)
        }
        guard unlinkat(directory, name, AT_REMOVEDIR) == 0 else { throw fail("Could not remove \(name)") }
    }
}
