import Foundation

/// Media that a session can open and reopen for playback or as an external track.
/// Keep a copy to reuse the same resource in another player or track descriptor.
public struct MPVMediaSource: Hashable, Sendable {

    private final class DataReader: MPVSeekableStream {

        let data: Data
        var byteCount: Int64 {
            Int64(data.count)
        }

        init(_ data: Data) {
            self.data = data
        }

        func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
            data.copyStreamBytes(at: Int(offset), into: buffer)
        }
    }

    package static let streamScheme = "mpvui"
    /// The address reported in snapshots. For app-supplied bytes, only a session holding this source can resolve it.
    public let url: URL
    package let open: (@Sendable () throws -> any MPVSeekableStream)?

    /// Creates a source backed by a regular file or network URL.
    public init(url: URL) {
        self.url = url
        open = nil
    }

    /// Supplies a fresh reader for each native open. The filename helps identify the container.
    /// Opens can run concurrently on native threads. Return promptly and put interruptible work in the reader.
    /// The factory and its readers must not call the owning session synchronously.
    public init(filename: String = "media", open: @escaping @Sendable () throws -> any MPVSeekableStream) {
        self.open = open
        url = Self.streamURL(filename: filename)
    }

    /// Creates a source from immutable container or subtitle bytes. A filename extension can help format detection.
    public init(data: Data, filename: String = "media") {
        self.init(filename: filename) { DataReader(data) }
    }

    /// Compares playback addresses. Each new reader factory has its own identity.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url
    }

    static func streamURL(filename: String) -> URL {
        let name = ["", ".", ".."].contains(filename) ? "media" : filename
        return URL(string: "\(streamScheme)://stream/\(UUID().uuidString)")!.appending(component: name, directoryHint: .notDirectory)
    }

    /// Hashes the resource's stable playback address.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }
}

extension Data {

    // Stream offsets are relative to the start of the data, even for nonzero-based slices.
    func copyStreamBytes(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) -> Int {
        let start = startIndex + offset
        let length = Swift.min(count - offset, buffer.count)
        return copyBytes(to: buffer, from: start ..< start + length)
    }
}

/// Thrown by a reader when nothing comes at one offset, although earlier ones may still work.
/// The player learns that this open has failed, and mpv can go on without an index it couldn't get.
/// The reader should refuse everything after that offset as well, or mpv could leave out a part in the middle.
public struct MPVStreamGap: Error {

    public init() {}
}

/// One open reader for a finite media resource. mpv serializes offset reads for this instance.
/// Callbacks execute on native threads and must not synchronously call the owning session.
public protocol MPVSeekableStream: AnyObject, Sendable {

    /// The resource length in bytes, fixed for this open reader.
    /// A reader that isn't seekable can return `Int64.max` when it doesn't know the length.
    var byteCount: Int64 { get }

    /// Whether offsets can jump. Without this, every read continues where the last one ended, and a read of zero bytes is the end.
    var isSeekable: Bool { get }

    /// Reads at an absolute byte offset. The nonempty buffer fits within the remaining resource.
    /// Return a positive byte count up to its capacity. Short reads are supported. Throw to fail this open and report the error to the
    /// player.
    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int

    /// Interrupts a pending read and returns promptly. May run concurrently with a read.
    func cancel()

    /// Playback is on its way somewhere else. A read that has been waiting since before `uptime`, in seconds since the system
    /// started, only delays that, and can end by throwing ``MPVStreamPause`` until another offset is read.
    func abandonRead(before uptime: TimeInterval)
}

/// Thrown by a stream that has nothing more to give for now without being broken. Playback takes it for the end of the media
/// unless it's about to continue at another place.
public struct MPVStreamPause: Error {

    public init() {}
}

public extension MPVSeekableStream {

    /// Most resources can be read from any place.
    var isSeekable: Bool { true }

    /// Readers whose operations finish promptly can use the default implementation.
    func cancel() {}

    /// Readers whose operations finish promptly can use the default implementation.
    func abandonRead(before _: TimeInterval) {}
}
