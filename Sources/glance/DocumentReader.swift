import Foundation

/// Identifies one saved state of a file. Size and inode are included because
/// two quick saves can share a timestamp.
struct FileRevision: Equatable {
    var seconds: Int
    var nanoseconds: Int
    var size: Int64
    var inode: UInt64

    init(_ s: stat) {
        seconds = s.st_mtimespec.tv_sec
        nanoseconds = s.st_mtimespec.tv_nsec
        size = Int64(s.st_size)
        inode = UInt64(s.st_ino)
    }
}

enum DocumentError: Error, Equatable {
    case missing, notPermitted, notAFile, notText, tooLarge, changing
    case other(String)

    var message: String {
        switch self {
        case .missing:       return "The file no longer exists or was moved."
        case .notPermitted:  return "You don’t have permission to read this file."
        case .notAFile:      return "This isn’t a regular file."
        case .notText:       return "The file isn’t valid UTF-8 text."
        case .tooLarge:      return "The file is too large to display."
        case .changing:      return "The file is still being written."
        case .other(let m):  return m
        }
    }

    fileprivate init(errno code: Int32) {
        switch code {
        case ENOENT, ENOTDIR: self = .missing
        case EACCES, EPERM:   self = .notPermitted
        default:              self = .other(String(cString: strerror(code)))
        }
    }
}

struct FileContents: Equatable {
    var text: String
    var revision: FileRevision
}

/// File access as a value so tests can inject failures.
struct DocumentReader {
    var revision: (URL) throws -> FileRevision
    var read: (URL) throws -> FileContents

    static let maxBytes: Int64 = 100 * 1024 * 1024

    static let disk = DocumentReader(
        revision: { url in
            var s = stat()
            guard stat(url.path, &s) == 0 else { throw DocumentError(errno: errno) }
            return FileRevision(s)
        },
        read: { url in
            // O_NONBLOCK so opening a FIFO can't hang.
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw DocumentError(errno: errno) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw DocumentError(errno: errno) }
            guard before.st_mode & S_IFMT == S_IFREG else { throw DocumentError.notAFile }
            guard before.st_size <= maxBytes else { throw DocumentError.tooLarge }
            let data: Data
            do { data = try handle.readToEnd() ?? Data() }
            catch { throw DocumentError.other(error.localizedDescription) }
            var after = stat()
            guard fstat(fd, &after) == 0 else { throw DocumentError(errno: errno) }
            // Written to while we were reading: neither the old nor new version.
            guard FileRevision(before) == FileRevision(after) else { throw DocumentError.changing }
            return FileContents(text: try decode(data), revision: FileRevision(before))
        }
    )

    static func decode(_ data: Data) throws -> String {
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        guard let text = String(data: Data(body), encoding: .utf8) else { throw DocumentError.notText }
        return text
    }
}
