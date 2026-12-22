import Foundation

/// Unpacks zip and rar files with the system's libarchive, which comes without a Swift interface.
enum Archive {
    struct Unreadable: Error {}

    static func unpack(_ file: URL, into folder: URL) throws {
        guard let reader = archive_read_new() else { throw Unreadable() }
        defer { _ = archive_read_free(reader) }
        _ = archive_read_support_filter_all(reader)
        _ = archive_read_support_format_all(reader)
        guard archive_read_open_filename(reader, file.path, 1 << 16) == 0 else { throw Unreadable() }
        let root = folder.standardizedFileURL.path + "/"
        var entry: OpaquePointer?
        // 0 is an entry and -20 one with a warning.
        while [0, -20].contains(archive_read_next_header(reader, &entry)), let entry {
            guard let name = (archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)).map({ String(cString: $0) }), !name.hasSuffix("/") else { continue }
            let target = folder.appending(path: name).standardizedFileURL
            guard target.path.hasPrefix(root) else { continue }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: target.path, contents: nil), let output = try? FileHandle(forWritingTo: target) else { continue }
            defer { try? output.close() }
            _ = archive_read_data_into_fd(reader, output.fileDescriptor)
        }
    }
}

@_silgen_name("archive_read_new") private func archive_read_new() -> OpaquePointer?
@_silgen_name("archive_read_free") private func archive_read_free(_: OpaquePointer) -> Int32
@_silgen_name("archive_read_support_filter_all") private func archive_read_support_filter_all(_: OpaquePointer) -> Int32
@_silgen_name("archive_read_support_format_all") private func archive_read_support_format_all(_: OpaquePointer) -> Int32
@_silgen_name("archive_read_open_filename") private func archive_read_open_filename(_: OpaquePointer, _: UnsafePointer<CChar>, _: Int) -> Int32
@_silgen_name("archive_read_next_header") private func archive_read_next_header(_: OpaquePointer, _: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("archive_entry_pathname") private func archive_entry_pathname(_: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_entry_pathname_utf8") private func archive_entry_pathname_utf8(_: OpaquePointer) -> UnsafePointer<CChar>?
@_silgen_name("archive_read_data_into_fd") private func archive_read_data_into_fd(_: OpaquePointer, _: Int32) -> Int32
