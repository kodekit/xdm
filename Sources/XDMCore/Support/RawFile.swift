import Foundation

/// Reading and writing without `FileHandle`, whose buffers macOS only gives back once a loop is over. For a long video that would be all of it.
enum RawFile {
    /// Hands a file on in pieces. The memory of each is used again for the next.
    static func read(_ url: URL, from start: Int = 0, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0, start == 0 || lseek(file, off_t(start), SEEK_SET) >= 0 else { throw XDMError.disk() }
        defer { close(file) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 << 10, alignment: 16)
        defer { buffer.deallocate() }
        while case let count = Foundation.read(file, buffer.baseAddress!, buffer.count), count != 0 {
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw XDMError.disk() }
            try body(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
    }

    /// The first bytes of a file, or fewer if it is shorter. None if there is no such file.
    static func head(_ url: URL, _ count: Int) -> [UInt8] {
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return [] }
        defer { close(file) }
        return [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let n = Foundation.read(file, buffer.baseAddress! + filled, count - filled)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return }
                filled += n
            }
        }
    }
}

/// A new file that is written from beginning to end.
final class PieceFile {
    private var file: Int32

    init(_ url: URL) throws {
        file = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw XDMError.disk() }
    }
    deinit { if file >= 0 { Foundation.close(file) } }

    func write(_ data: Data) throws {
        for region in data.regions { try region.withUnsafeBytes { try write($0) } }
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        var written = 0
        while written < bytes.count {
            let n = Foundation.write(file, bytes.baseAddress! + written, bytes.count - written)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw XDMError.disk() }
            written += n
        }
    }

    func close() throws {
        guard file >= 0 else { return }
        defer { file = -1 }
        guard Foundation.close(file) == 0 else { throw XDMError.disk() }
    }
}

extension XDMError {
    /// What the system said last about a file.
    static func disk(_ code: Int32 = errno) -> XDMError {
        code == ENOSPC ? XDMError(.disk, "The disk is full.") : XDMError(.disk, "The disk could not be used: \(String(cString: strerror(code)))")
    }
}
