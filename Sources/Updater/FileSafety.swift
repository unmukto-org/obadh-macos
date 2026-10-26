import Foundation

/// Filesystem checks and operations whose job is to make sure a file is what it is
/// supposed to be by the time anything relies on it.
enum FileSafety {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case notRootControlled(String)
        case notARegularFile(String)
        case tooLarge(String, bytes: Int64, limit: Int64)
        case io(String)

        var description: String {
            switch self {
            case .notRootControlled(let path): "\(path) can be changed by someone other than root."
            case .notARegularFile(let path): "\(path) is not a regular file."
            case .tooLarge(let path, let bytes, let limit): "\(path) is \(bytes) bytes, over the \(limit) byte limit."
            case .io(let message): message
            }
        }
    }

    /// Whether only root can change `path`: the item and every directory above it are
    /// owned by root, writable by nobody else, and none of them is a symbolic link.
    ///
    /// This is the condition for running something as root from `path`, or for
    /// believing a setting at `path` was put there by an administrator. If any
    /// directory on the way were writable by a user, that user could swap what is
    /// below it.
    ///
    /// The path is checked exactly as given, and must already be canonical: absolute,
    /// with no `.`, `..` or empty component. It is never normalized, because
    /// `standardizingPath` drops a leading `/private` whenever the shorter path
    /// exists, which turns `/private/var/folders/…` (where root's temporary directory
    /// is) into `/var/folders/…`, through the `/var` link, and so refuses a path that
    /// is root's alone. Measured: every update failed that way until this was found
    /// by installing one.
    static func isRootControlled(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        if path != "/" {
            let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        }
        var current = path
        while true {
            var info = stat()
            guard lstat(current, &info) == 0 else { return false }
            guard (info.st_mode & S_IFMT) != S_IFLNK else {
                // `/var` and `/tmp` are links into `/private` on every Mac; nothing
                // checked here lives under them, so a link anywhere is refused.
                return false
            }
            guard info.st_uid == 0, info.st_mode & (S_IWGRP | S_IWOTH) == 0 else { return false }
            if current == "/" { return true }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// A new directory only this user can enter, for one piece of work. The caller
    /// removes it when done.
    static func makePrivateDirectory(prefix: String) throws(Failure) -> URL {
        try makeDirectory(prefix: prefix, in: FileManager.default.temporaryDirectory.path)
    }

    /// The same for root, in a place no user can reach.
    ///
    /// Not `TMPDIR`: a process started through the administrator prompt can inherit
    /// the user's environment, and a directory inside the user's temporary folder can
    /// be renamed out from under root by that user, even when root owns it. The
    /// folder comes from `confstr`, which answers for the real user ID, and is used
    /// only if every component of its real path is root's alone.
    static func makeRootPrivateDirectory(prefix: String) throws(Failure) -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0,
              let resolved = realpath(buffer, nil)
        else {
            throw .io("Root's temporary directory could not be found.")
        }
        let parent = String(cString: resolved)
        free(resolved)
        guard isRootControlled(parent) else { throw .notRootControlled(parent) }
        return try makeDirectory(prefix: prefix, in: parent)
    }

    private static func makeDirectory(prefix: String, in parent: String) throws(Failure) -> URL {
        let template = (parent as NSString).appendingPathComponent("\(prefix).XXXXXXXX")
        var buffer = Array(template.utf8CString)
        guard let created = mkdtemp(&buffer) else {
            throw .io("Could not create a working directory: \(String(cString: strerror(errno)))")
        }
        // mkdtemp creates it 0700, owned by whoever runs this.
        return URL(fileURLWithPath: String(cString: created), isDirectory: true)
    }

    /// Copies the regular file at `source` into `directory`, reading it through one
    /// descriptor opened without following a symbolic link.
    ///
    /// What is checked (a regular file, under the limit) is exactly what is copied:
    /// the size comes from the open descriptor, not from a second look at the path,
    /// so the file cannot be swapped between the check and the read. The copy is
    /// created exclusively, so nothing already there is written through.
    static func copyRegularFile(at source: URL, into directory: URL, named name: String, limit: Int64) throws(Failure) -> URL {
        // O_NONBLOCK: opening a FIFO without a writer would otherwise block here,
        // before fstat could refuse it. Reading a regular file is unaffected.
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else {
            throw errno == ELOOP ? .notARegularFile(source.path) : .io("Could not open \(source.path): \(String(cString: strerror(errno)))")
        }
        defer { close(input) }

        var info = stat()
        guard fstat(input, &info) == 0 else { throw .io("Could not read \(source.path).") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw .notARegularFile(source.path) }
        guard info.st_size <= limit else { throw .tooLarge(source.path, bytes: info.st_size, limit: limit) }

        let destination = directory.appendingPathComponent(name)
        let output = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw .io("Could not create \(destination.path): \(String(cString: strerror(errno)))") }
        defer { close(output) }

        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var copied: Int64 = 0
        while true {
            let read = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, $0.count) }
            if read == 0 { break }
            guard read > 0 else { throw .io("Reading \(source.path) failed.") }
            copied += Int64(read)
            // A file that grows while it is read is not the file that was checked.
            guard copied <= limit else { throw .tooLarge(source.path, bytes: copied, limit: limit) }
            var offset = 0
            while offset < read {
                let written = buffer.withUnsafeBytes { Darwin.write(output, $0.baseAddress! + offset, read - offset) }
                guard written > 0 else { throw .io("Writing \(destination.path) failed.") }
                offset += written
            }
        }
        guard fsync(output) == 0 else { throw .io("Could not flush \(destination.path).") }
        return destination
    }
}
