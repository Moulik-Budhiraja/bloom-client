import Foundation

/// The sizes a video can be made smaller to before it's kept on this device.
enum DownloadSize: Int, Codable, CaseIterable, Sendable {
    case uhd = 2160, qhd = 1440, fhd = 1080, hd = 720, sd = 480

    var name: String { self == .uhd ? "4K" : "\(rawValue)p" }
    /// What the picture has to fit in. Wide films use its whole width.
    fileprivate var box: (width: Int, height: Int) {
        switch self {
        case .uhd: (3840, 2160)
        case .qhd: (2560, 1440)
        case .fhd: (1920, 1080)
        case .hd: (1280, 720)
        case .sd: (854, 480)
        }
    }

    /// On anything smaller HDR takes more space than it's worth.
    fileprivate var isWorthHDR: Bool { rawValue >= DownloadSize.qhd.rawValue }

    /// Bits a second that look good for a picture in HDR that fills the box, at up to 30 pictures a second.
    fileprivate var bits: Double {
        switch self {
        case .uhd: 18_000_000
        case .qhd: 10_000_000
        case .fhd: 6_000_000
        case .hd: 3_000_000
        case .sd: 1_500_000
        }
    }
}

/// How one version of a video becomes a smaller one.
struct Conversion: Equatable, Sendable {
    enum Range: Equatable, Sendable { case standard, pq, hlg }

    let size: DownloadSize
    let width: Int, height: Int
    /// Whether the picture has to be made smaller, or only takes less space.
    let isScaled: Bool
    let range: Range
    /// The HDR that's turned into ordinary colours on the way.
    let dropped: Range?
    let isDeep: Bool, isInterlaced: Bool
    let videoBits: Int, soundBits: Int
    let pictures: Double
    /// The sound that's kept.
    let audio: MediaStream?
    let isSurround: Bool
    /// What the picture is called when it keeps its own size, such as a DVD's 576p.
    private let own: String?
    /// MPEG transport and program streams can change resolution and seek between key frames.
    private let isMPEGStream: Bool
    private let isH264: Bool

    /// Nothing when it can't be done, or wouldn't save anything worth the wait. `keepsHDR` is for the ones made when every size had it.
    init?(_ size: DownloadSize, of source: MediaSource, keepsHDR: Bool = false) {
        guard let video = source.video, let wide = video.width, let high = video.height, wide > 0, high > 0, source.isRemote != true, source.isInfiniteStream != true else { return nil }
        // Its colours only make sense to a Dolby decoder.
        if video.dvProfile == 5 { return nil }
        let box = size.box, scale = min(1, Double(box.width) / Double(wide), Double(box.height) / Double(high))
        // A picture that's a little smaller than a size still counts as one of that size. The one below has to fit it comfortably.
        if scale == 1, let smaller = size.next, wide <= smaller.box.width * 21 / 20, high <= smaller.box.height * 21 / 20 { return nil }
        self.size = size
        isH264 = ["h264", "h.264", "avc", "avc1", "avc3"].contains(video.codec?.lowercased() ?? "")
        isMPEGStream = [".ts", ".m2ts", ".mts", ".m2t", ".mpegts", ".mpeg", ".mpg", ".vob", ".vro"].contains(source.fileExtension.lowercased())
        isScaled = scale < 0.97
        width = isScaled ? Int((Double(wide) * scale / 2).rounded()) * 2 : wide
        height = isScaled ? Int((Double(high) * scale / 2).rounded()) * 2 : high
        own = isScaled ? nil : video.resolution
        let original: Range = switch video.rangeLabel { case nil: .standard; case "HLG": .hlg; default: video.colorTransfer == "arib-std-b67" ? .hlg : .pq }
        dropped = original != .standard && !size.isWorthHDR && !keepsHDR ? original : nil
        range = dropped == nil ? original : .standard
        // Skies stay smooth without HDR too, as long as they keep their ten bits.
        isDeep = original != .standard || (video.bitDepth ?? 8) > 8
        isInterlaced = video.isInterlaced == true
        let rate = video.averageFrameRate ?? video.realFrameRate ?? 24
        pictures = rate.isFinite && rate > 1 && rate < 240 ? rate : 24
        let share = Double(width * height) / Double(box.width * box.height)
        videoBits = Int(size.bits * max(0.4, min(1, share)) * (pictures > 31 ? 1.4 : 1) / (range == .standard ? 1.2 : 1))
        let tracks = source.audio.filter { $0.isExternal != true }
        audio = tracks.first { $0.index == source.defaultAudioStreamIndex } ?? tracks.first { $0.isDefault == true } ?? tracks.first
        isSurround = (audio?.channels ?? 2) > 5
        soundBits = audio == nil ? 0 : isSurround ? 384_000 : 160_000
        if let original = source.size, original > 0, bytes(for: Double(source.runTimeTicks ?? 0) / ticksPerSecond) > original * 9 / 10 { return nil }
    }

    /// What it will take, with the few percent that go to the container.
    func bytes(for seconds: Double) -> Int64 { Int64((Double(videoBits) * 1.03 + Double(soundBits) * 1.3) * seconds / 8) }

    var label: String { own ?? size.name }
    var name: String { range == .standard ? label : label + " HDR" }

    /// How mpv's encoder is told. Going on from a place needs the times to stay those of the original. `table` has the colours for what isn't kept in HDR.
    func options(track: Int?, from start: Double, table: URL? = nil) -> [String: String] {
        var filters: [String] = []
        if isInterlaced { filters.append("bwdif=mode=send_frame:deint=interlaced") }
        let scale = "scale=\(width):\(height):flags=bilinear"
        if dropped != nil, let table {
            filters += [scale + ":in_color_matrix=bt2020:out_range=pc", "format=gbrp10", "lut3d='\(table.path)'"]
            filters.append("scale=in_primaries=bt709:in_transfer=bt709:out_primaries=bt709:out_transfer=bt709:out_color_matrix=bt709:out_range=tv")
        } else if isScaled || isMPEGStream {
            // The encoder needs one size throughout, even when a recording starts at the chosen size.
            filters.append(scale)
        }
        filters.append("format=\(isDeep ? "p010" : "nv12")")
        var video = "b=\(videoBits),g=\(keyDistance),bf=0,allow_sw=1"
        if isDeep { video += ",profile=main10" }
        if range != .standard { video += ",color_primaries=bt2020,color_trc=\(range == .hlg ? "arib-std-b67" : "smpte2084"),colorspace=bt2020nc" }
        if dropped != nil { video += ",color_primaries=bt709,color_trc=bt709,colorspace=bt709" }
        var options = [
            "of": "mpegts", "ofopts": "mpegts_copyts=1,output_ts_offset=\(Int(TransportFile.offset)),mpegts_flags=+initial_discontinuity", "orawts": "yes",
            "start": String(start), "vid": "1", "aid": track.map(String.init) ?? "no",
            "vf": "lavfi=[\(filters.joined(separator: ","))]:o=[threads=6]",
            "ovc": "hevc_videotoolbox", "ovcopts": video,
            "oac": "aac", "oacopts": "b=\(soundBits)", "audio-channels": isSurround ? "5.1,stereo" : "stereo", "audio-samplerate": "48000",
        ]
        // Some H.264 streams omit the reorder depth. Let the decoder hold enough pictures
        // from the start, or it can discard an earlier one that arrives after a later one.
        if isH264 { options["vd-lavc-o"] = "strict=1" }
        // Decode from an earlier key frame, but only write from the cut. Otherwise both tracks
        // can skip ahead to the next key frame in the original.
        if start > 0, isMPEGStream { options["hr-seek-demuxer-offset"] = "15" }
        return options
    }

    /// A picture that can be shown by itself comes every four seconds.
    var keyDistance: Int { Int((pictures * 4).rounded()) }

    /// The same for the sound alone, when the video hardware makes the pictures. `origin` is where the original's times begin.
    func soundOptions(from start: Double, origin: Double) -> [String: String] {
        var options = options(track: 1, from: 0)
        for name in ["start", "vf", "ovc", "ovcopts", "vd-lavc-o"] { options[name] = nil }
        options["vid"] = "no"
        options["ofopts"] = "mpegts_copyts=1,output_ts_offset=\(TransportFile.offset - origin),mpegts_flags=+initial_discontinuity"
        // It comes with its own times, and begins a little early for the decoder to get going.
        options["rebase-start-time"] = "no"
        options["cache"] = "no"
        options["af"] = "lavfi=[atrim=start=\(start + origin)]"
        return options
    }

    /// Which of the original's sounds it is, counting from one like mpv.
    func track(in source: MediaSource) -> Int? {
        guard let audio else { return nil }
        return source.audio.filter { $0.isExternal != true }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }.firstIndex { $0.index == audio.index }.map { $0 + 1 }
    }

    /// What the player is told about the file. Subtitles keep the server's numbers and are files of their own.
    func result(of source: MediaSource, bytes: Int64, subtitles: [Int: String]) -> MediaSource {
        var made = source
        made.container = "ts"
        made.size = bytes
        made.bitrate = videoBits + soundBits
        made.eTag = nil
        var picture = source.video ?? MediaStream(type: "Video")
        picture.codec = "hevc"
        picture.profile = isDeep ? "Main 10" : "Main"
        (picture.width, picture.height, picture.bitRate, picture.isInterlaced) = (width, height, videoBits, false)
        (picture.dvProfile, picture.videoDoViTitle) = (nil, nil)
        if range != .standard { (picture.videoRange, picture.videoRangeType, picture.colorTransfer) = ("HDR", range == .hlg ? "HLG" : "HDR10", range == .hlg ? "arib-std-b67" : "smpte2084") }
        if dropped != nil { (picture.videoRange, picture.videoRangeType, picture.colorTransfer) = ("SDR", "SDR", "bt709") }
        var streams = [picture]
        if var sound = audio {
            (sound.codec, sound.profile, sound.audioSpatialFormat, sound.bitRate, sound.channels) = ("aac", nil, nil, soundBits, isSurround ? 6 : 2)
            (sound.title, sound.displayTitle, sound.channelLayout) = (nil, nil, nil)
            streams.append(sound)
            made.defaultAudioStreamIndex = sound.index
        }
        for var text in source.subtitles where text.index.map({ subtitles[$0] != nil }) == true {
            (text.isExternal, text.deliveryMethod, text.deliveryUrl) = (true, "External", nil)
            streams.append(text)
        }
        made.mediaStreams = streams
        if let index = made.defaultSubtitleStreamIndex, subtitles[index] == nil { made.defaultSubtitleStreamIndex = nil }
        return made
    }
}

private extension DownloadSize {
    var next: DownloadSize? { Self.allCases.first { $0.rawValue < rawValue } }
}

/// The sizes to choose from before something is downloaded.
struct SizeChoice: Identifiable, Equatable, Sendable {
    struct Option: Identifiable, Equatable, Sendable {
        /// None is the original.
        var size: DownloadSize?
        var name: String
        var bytes: Int64
        var isEstimate: Bool
        var fits = true
        var id: String { name }
        var amount: String { bytes > 0 ? isEstimate ? "About " + Format.aboutBytes(bytes) : Format.bytes(bytes) : "" }
    }

    let id = UUID()
    var title: String
    var items: [Item]
    var free: Int64?
    var options: [Option]

    /// Nothing when there's only the original to download.
    init?(_ items: [Item], free: Int64?) {
        let videos = items.filter(\.isVideo).compactMap { item in (item.mediaSources?.first { $0.id == item.id } ?? item.mediaSources?.first).map { (item: item, source: $0) } }
        guard !videos.isEmpty else { return nil }
        let original = videos.reduce(Int64(0)) { $0 + ($1.source.size ?? 0) }
        let others = items.filter { !$0.isVideo }.reduce(Int64(0)) { $0 + ($1.mediaSources?.first?.size ?? 0) }
        let labels = Set(videos.map { [$0.source.video?.resolution, $0.source.video?.rangeLabel].compactMap { $0 }.joined(separator: " ") })
        let label = labels.count == 1 ? labels.first! : ""
        options = [Option(name: label.isEmpty ? "Original" : "Original, " + label, bytes: original + others, isEstimate: videos.count + (others > 0 ? 1 : 0) < items.count)]
        for size in DownloadSize.allCases {
            let made = videos.map { (video: $0, conversion: Conversion(size, of: $0.source)) }
            guard made.contains(where: { $0.conversion != nil }) else { continue }
            let bytes = made.reduce(others) { sum, one in sum + (one.conversion?.bytes(for: one.video.item.runtime) ?? one.video.source.size ?? 0) }
            // Several can be a mix. They're in HDR only if all of them are.
            let isHDR = made.allSatisfy { $0.conversion.map { $0.range != .standard } ?? ($0.video.source.video?.rangeLabel != nil) }
            let names = Set(made.compactMap(\.conversion?.label)), name = names.count == 1 ? names.first! : size.name
            options.append(Option(size: size, name: isHDR ? name + " HDR" : name, bytes: bytes, isEstimate: true))
        }
        guard options.count > 1 else { return nil }
        if let free, free > 0 { for index in options.indices { options[index].fits = options[index].bytes < free } }
        self.items = items
        self.free = free
        title = Downloads.name(items)
    }
}
