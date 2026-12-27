import CoreMedia
import Foundation

/// A film taken apart into its pictures and one of its sounds, in the order they're in the file. Nothing is decoded here.
protocol FilmFile: AnyObject {
    var format: CMVideoFormatDescription { get }
    /// How far the first picture or sound is from zero. Players count from there.
    var origin: Int64 { get }
    /// What has to come before the first sound for mpv to read it as a file of its own. Nothing without sound.
    var soundHead: Data? { get }
    /// Goes to the last picture before a time that can be shown without the ones before it.
    func move(to time: Int64) throws
    /// Nothing at the end.
    func next() throws -> FilmPart?
}

/// One picture as it's stored, or some sound that mpv can read after the head.
struct FilmPart {
    /// All times are in 90000ths of a second, as a transport stream counts them.
    static let second: Int64 = 90000
    /// Eleven days. A file that says more is damaged, and mpv finds its way through those.
    static let latest: Int64 = 1_000_000 * second
    var isPicture: Bool
    var time: Int64
    var isKey = false
    var data: Data
}

enum Film {
    /// Reads the start of a file and finds out what it is.
    static func open(_ source: FilmSource, sound: Int?) throws -> any FilmFile {
        try source.open()
        guard source.size > 64 else { throw FilmError.unsupported("There's nothing in it.") }
        let start = try source.read(12)
        source.move(to: 0)
        if start.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return try MatroskaFile(source, sound: sound) }
        if start.dropFirst(4).starts(with: Data("ftyp".utf8)) { return try MP4File(source, sound: sound) }
        throw FilmError.unsupported("It's neither Matroska nor MP4.")
    }

    /// What the decoder has to know. Only what every device since 2018 decodes in hardware, and what the picture is made of has to be simple.
    /// - Parameter colors: What the file says about them. What the pictures say themselves comes first, as in every player.
    static func format(isHEVC: Bool, setup: Data, width: Int, height: Int, colors: FilmColors = .init()) throws -> CMVideoFormatDescription {
        guard setup.count > 6, setup[setup.startIndex] == 1, (16 ... 16384).contains(width), (16 ... 16384).contains(height) else { throw FilmError.unsupported("The picture's setup is missing.") }
        var all = colors.extensions.merging(try own(isHEVC: isHEVC, setup)) { $1 }
        // mpv knows what to do with these.
        guard all[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool != true else { throw FilmError.unsupported("Its colours use the whole range.") }
        guard all[kCMFormatDescriptionExtension_FieldCount] as? Int ?? 1 == 1 else { throw FilmError.unsupported("Its pictures come in halves.") }
        if let shape = all[kCMFormatDescriptionExtension_PixelAspectRatio] as? [CFString: Int], shape[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] != shape[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] { throw FilmError.unsupported("Its pictures aren't shown as they are.") }
        all[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = [isHEVC ? "hvcC" : "avcC": setup] as CFDictionary
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, width: Int32(width), height: Int32(height), extensions: all as CFDictionary, formatDescriptionOut: &format)
        guard let format else { throw FilmError.unsupported("The picture's setup makes no sense.") }
        return format
    }

    /// What the pictures say about themselves. The decoder would otherwise guess their colours.
    private static func own(isHEVC: Bool, _ setup: Data) throws -> [CFString: Any] {
        var sets: [Data] = [], at = isHEVC ? 23 : 6
        func add(_ count: Int) { for _ in 0 ..< count { let size = Int(setup.number(at, 2)); sets.append(Data(setup.part(at + 2, size))); at += 2 + size } }
        if isHEVC {
            for _ in 0 ..< setup.number(22, 1) {
                let kind = setup.number(at, 1) & 0x3F, count = Int(setup.number(at + 1, 2)), before = sets.count
                at += 3
                add(count)
                // The three that a decoder can't do without.
                if !(32 ... 34).contains(kind) { sets.removeSubrange(before...) }
            }
        } else {
            add(Int(setup.number(5, 1) & 0x1F))
            let count = Int(setup.number(at, 1))
            at += 1
            add(count)
        }
        sets.removeAll(where: \.isEmpty)
        guard sets.count > 1 else { throw FilmError.unsupported("The picture's setup is missing.") }
        let starts = sets.map { set in UnsafeMutablePointer<UInt8>.allocate(capacity: set.count) }
        defer { starts.forEach { $0.deallocate() } }
        for (start, set) in zip(starts, sets) { set.copyBytes(to: start, count: set.count) }
        let pointers = starts.map { UnsafePointer($0) }, sizes = sets.map(\.count)
        var format: CMFormatDescription?
        if isHEVC { CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format) }
        else { CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format) }
        guard let format else { throw FilmError.unsupported("The picture's setup makes no sense.") }
        var all = CMFormatDescriptionGetExtensions(format) as? [CFString: Any] ?? [:]
        all[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = nil
        return all
    }
}

/// What a file says about the colours of its pictures, with the numbers every kind of file has for them.
struct FilmColors {
    var primaries = 2, transfer = 2, matrix = 2, isFull = false
    /// How bright the screen was that it was made on, and how bright it gets, as they're stored in a video.
    var screen: Data?, light: Data?

    var extensions: [CFString: Any] {
        var all: [CFString: Any] = [:]
        // Two means that it isn't known.
        if primaries != 2 { all[kCMFormatDescriptionExtension_ColorPrimaries] = CVColorPrimariesGetStringForIntegerCodePoint(Int32(clamping: primaries))?.takeUnretainedValue() }
        if transfer != 2 { all[kCMFormatDescriptionExtension_TransferFunction] = CVTransferFunctionGetStringForIntegerCodePoint(Int32(clamping: transfer))?.takeUnretainedValue() }
        if matrix != 2 { all[kCMFormatDescriptionExtension_YCbCrMatrix] = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(clamping: matrix))?.takeUnretainedValue() }
        if isFull { all[kCMFormatDescriptionExtension_FullRangeVideo] = true }
        if let screen { all[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = screen }
        if let light { all[kCMFormatDescriptionExtension_ContentLightLevelInfo] = light }
        return all
    }
}

/// Numbers in a file, with the highest byte first.
extension Data {
    func number(_ at: Int, _ count: Int) -> Int64 {
        guard at >= 0, count <= 8, at + count <= self.count else { return 0 }
        return self[(startIndex + at) ..< (startIndex + at + count)].reduce(0) { $0 << 8 | Int64($1) }
    }

    func part(_ at: Int, _ count: Int) -> Data {
        let from = Swift.min(Swift.max(at, 0), self.count), to = Swift.min(from + Swift.max(count, 0), self.count)
        return self[(startIndex + from) ..< (startIndex + to)]
    }
}
