import Foundation

/// Tells the server what this app can play. mpv plays nearly everything, so the server should only
/// transcode when a bitrate or resolution limit asks for it.
struct DeviceProfile: Encodable, Sendable {
    struct DirectPlay: Encodable, Sendable { var type: String; var container: String?; var videoCodec: String?; var audioCodec: String? }
    struct Transcoding: Encodable, Sendable {
        var container: String
        var type: String
        var videoCodec: String?
        var audioCodec: String
        var `protocol`: String
        var context = "Streaming"
        var maxAudioChannels: String?
        var minSegments: Int?
        var breakOnNonKeyFrames: Bool?
        var enableSubtitlesInManifest: Bool?
    }
    struct Condition: Encodable, Sendable { var condition: String; var property: String; var value: String; var isRequired: Bool }
    struct Codec: Encodable, Sendable { var type: String; var conditions: [Condition]; var codec: String? }
    struct Subtitle: Encodable, Sendable { var format: String; var method: String }

    var name = "Bloom"
    var maxStreamingBitrate: Int
    var maxStaticBitrate: Int
    var musicStreamingTranscodingBitrate: Int
    var directPlayProfiles: [DirectPlay]
    var transcodingProfiles: [Transcoding]
    var containerProfiles: [Codec] = []
    var codecProfiles: [Codec]
    var subtitleProfiles: [Subtitle]

    /// - Parameter maxHeight: the tallest video to accept, or 0 for any.
    /// - Parameter startsClockAgain: Jellyfin 10.8 restarts the timestamps of MP4 segments after a seek, so it's asked for TS only.
    static func mpv(bitrate: Int, maxHeight: Int = 0, channels: Int = 0, startsClockAgain: Bool = false) -> DeviceProfile {
        let limit = bitrate > 0 ? bitrate : 1_000_000_000
        let channelText = "\(channels > 0 ? channels : 8)"
        var codecs: [Codec] = []
        if maxHeight > 0 {
            let width = maxHeight * 16 / 9
            codecs.append(Codec(type: "Video", conditions: [
                Condition(condition: "LessThanEqual", property: "Width", value: "\(width)", isRequired: false),
            ], codec: nil))
        }
        let text = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "mov_text", "text", "ttml", "smi", "sub"]
        let images = ["pgssub", "pgs", "dvdsub", "dvbsub", "xsub", "vobsub", "idx"]
        return DeviceProfile(
            maxStreamingBitrate: limit, maxStaticBitrate: limit, musicStreamingTranscodingBitrate: min(limit, 320_000),
            directPlayProfiles: [DirectPlay(type: "Video"), DirectPlay(type: "Audio"), DirectPlay(type: "Photo")],
            transcodingProfiles: (startsClockAgain ? [] : [
                Transcoding(container: "mp4", type: "Video", videoCodec: "hevc,h264", audioCodec: "aac,ac3,eac3,opus,flac",
                            protocol: "hls", maxAudioChannels: channelText, minSegments: 1, breakOnNonKeyFrames: false),
            ]) + [
                Transcoding(container: "ts", type: "Video", videoCodec: "h264", audioCodec: "aac,ac3,mp3",
                            protocol: "hls", maxAudioChannels: channelText, minSegments: 1, breakOnNonKeyFrames: false),
                Transcoding(container: "mp3", type: "Audio", audioCodec: "mp3", protocol: "http", maxAudioChannels: "2"),
            ],
            codecProfiles: codecs,
            subtitleProfiles: (text + images).flatMap { [Subtitle(format: $0, method: "Embed"), Subtitle(format: $0, method: "External")] }
        )
    }

    /// What AirPlay receivers accept from an HLS stream.
    static func airPlay(bitrate: Int, startsClockAgain: Bool = false) -> DeviceProfile {
        let limit = bitrate > 0 ? bitrate : 60_000_000
        return DeviceProfile(
            maxStreamingBitrate: limit, maxStaticBitrate: limit, musicStreamingTranscodingBitrate: 320_000,
            directPlayProfiles: [
                DirectPlay(type: "Video", container: "mp4,m4v,mov", videoCodec: "h264,hevc", audioCodec: "aac,ac3,eac3,alac"),
                DirectPlay(type: "Audio", container: "mp3,aac,m4a,flac,alac,wav"),
            ],
            transcodingProfiles: [
                Transcoding(container: startsClockAgain ? "ts" : "mp4", type: "Video", videoCodec: startsClockAgain ? "h264" : "hevc,h264", audioCodec: "aac,ac3,eac3", protocol: "hls",
                            maxAudioChannels: "6", minSegments: 2, breakOnNonKeyFrames: true, enableSubtitlesInManifest: true),
                Transcoding(container: "mp3", type: "Audio", audioCodec: "mp3", protocol: "http", maxAudioChannels: "2"),
            ],
            codecProfiles: [
                Codec(type: "Video", conditions: [
                    Condition(condition: "NotEquals", property: "IsAnamorphic", value: "true", isRequired: false),
                    Condition(condition: "LessThanEqual", property: "VideoLevel", value: "52", isRequired: false),
                ], codec: "h264"),
            ],
            subtitleProfiles: [Subtitle(format: "vtt", method: "Hls")]
        )
    }
}

struct PlaybackInfoRequest: Encodable, Sendable {
    var userId: String
    var maxStreamingBitrate: Int
    var startTimeTicks: Int64
    var audioStreamIndex: Int?
    var subtitleStreamIndex: Int?
    var maxAudioChannels: Int?
    var mediaSourceId: String?
    var liveStreamId: String?
    var deviceProfile: DeviceProfile
    var enableDirectPlay = true
    var enableDirectStream = true
    var enableTranscoding = true
    var allowVideoStreamCopy = true
    var allowAudioStreamCopy = true
    var autoOpenLiveStream = true
    var alwaysBurnInSubtitleWhenTranscoding: Bool?
}
