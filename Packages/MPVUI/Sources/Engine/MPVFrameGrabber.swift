import CMPV
import CoreGraphics
import Foundation
import Synchronization

/// Takes small still pictures out of a video without playing it, for looking through a file whose server has no previews.
///
/// It opens the file a second time, decodes nothing but the picture nearest to each place, and draws it at a small size. Pictures
/// in HDR are brought down to SDR. Calls are answered one at a time, in order.
public final class MPVFrameGrabber: @unchecked Sendable {

    private let queue = DispatchQueue(label: "mpvui.frame-grabber", qos: .userInitiated)
    private let signal = DispatchSemaphore(value: 0)
    private let source: MPVMediaSource
    private let streams = MPVStreamRegistry()
    private let headers: String?
    private let width: Int
    private var handle: OpaquePointer?
    private var renderer: OpaquePointer?
    private var picture: CGImage?
    private var tone: ToneMap?
    private var aspect: CGFloat = 16 / 9
    private let isStopped = Atomic(false)

    /// - Parameters:
    ///   - headers: Sent along with every request, one "Name: value".
    ///   - width: How wide the pictures are, in pixels.
    public convenience init(url: URL, headers: String? = nil, width: Int = 480) { self.init(source: .init(url: url), headers: headers, width: width) }

    /// Takes pictures out of whatever a source reads, so that the player's own copy of a file can serve both.
    public init(source: MPVMediaSource, headers: String? = nil, width: Int = 480) {
        self.source = source
        self.headers = headers
        self.width = width
    }

    deinit {
        // Closing waits for the connection, which mustn't hold up whoever let go of this.
        nonisolated(unsafe) let handle = handle, renderer = renderer
        queue.async { [signal, streams] in Self.destroy(handle, renderer); _ = (signal, streams) }
    }

    /// Opens the file and returns the picture's width over its height. Nil when it can't be read or has no picture.
    public func open() async -> CGFloat? { await run { self.openNow() ? self.aspect : nil } }

    /// Gives up on whatever it's waiting for. It can't be used after this.
    public func stop() { isStopped.store(true, ordering: .relaxed); signal.signal(); rest() }

    /// The picture at the nearest place before a time that can be shown without decoding what comes before it.
    public func frame(at seconds: Double) async -> CGImage? {
        await run {
            guard self.handle != nil || self.openNow() else { return nil }
            self.picture = nil
            guard self.command(["seek", String(seconds), "absolute+keyframes"]) >= 0, self.wait(for: MPV_EVENT_PLAYBACK_RESTART, seconds: 12) else { return nil }
            return self.picture
        }
    }

    /// Lets go of the decoder and the connection. The next picture opens the file again.
    public func rest() { queue.async { self.close() } }

    // MARK: On the queue

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
    }

    private func openNow() -> Bool {
        if handle != nil { return true }
        guard !isStopped.load(ordering: .relaxed) else { return false }
        guard let new = mpv_create() else { return false }
        handle = new
        var options = [
            "vo": "libmpv", "ao": "null", "aid": "no", "sid": "no", "pause": "yes", "keep-open": "yes", "osd-level": "0", "config": "no",
            "hwdec": "videotoolbox-copy", "hwdec-extra-frames": "0", "vd-lavc-threads": "2", "vd-lavc-skiploopfilter": "all", "hr-seek": "no",
            // Only what the picture needs is read. A film's worth of cache belongs to the player.
            "cache": "yes", "cache-secs": "0", "cache-pause": "no", "demuxer-readahead-secs": "0", "demuxer-max-bytes": "12MiB", "demuxer-max-back-bytes": "0",
            "sub-auto": "no", "audio-file-auto": "no", "cover-art-auto": "no", "ytdl": "no", "load-scripts": "no", "tls-verify": "yes",
        ]
        for script in ["console", "stats-overlay", "select", "positioning", "commands", "auto-profiles", "context-menu"] { options["load-" + script] = "no" }
        if let headers { options["http-header-fields"] = headers }
        // Builds without scripts don't know the options about them.
        for (name, value) in options { mpv_set_option_string(new, name, value) }
        let context = Unmanaged.passUnretained(signal).toOpaque()
        let wake: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
            guard let context else { return }
            Unmanaged<DispatchSemaphore>.fromOpaque(context).takeUnretainedValue().signal()
        }
        mpv_set_wakeup_callback(new, wake, context)
        guard streams.install(on: new) >= 0, mpv_initialize(new) >= 0 else { close(); return false }
        let url = streams.bind(source, as: .primary) { _ in }

        let created = "sw".withCString { name in
            var parameters = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: name)), mpv_render_param()]
            return mpv_render_context_create(&renderer, new, &parameters)
        }
        guard created >= 0 else { close(); return false }
        mpv_render_context_set_update_callback(renderer, wake, context)

        guard command(["loadfile", url.isFileURL ? url.path : url.absoluteString]) >= 0, wait(for: MPV_EVENT_PLAYBACK_RESTART, seconds: 20) else { close(); return false }
        return true
    }

    private func close() {
        Self.destroy(handle, renderer)
        handle = nil
        renderer = nil
        picture = nil
        tone = nil
    }

    private static func destroy(_ handle: OpaquePointer?, _ renderer: OpaquePointer?) {
        if let renderer {
            mpv_render_context_set_update_callback(renderer, nil, nil)
            mpv_render_context_free(renderer)
        }
        if let handle {
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
        }
    }

    /// Draws whatever the decoder hands over until something happens. The decoder waits for each picture to be drawn.
    private func wait(for wanted: mpv_event_id, seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            _ = signal.wait(timeout: .now() + 0.1)
            if isStopped.load(ordering: .relaxed) { return false }
            if mpv_render_context_update(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 { picture = draw() }
            while let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
                if event.event_id == wanted {
                    if mpv_render_context_update(renderer) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 { picture = draw() }
                    return true
                }
                if event.event_id == MPV_EVENT_END_FILE || event.event_id == MPV_EVENT_SHUTDOWN { return false }
            }
        }
        return false
    }

    private func draw() -> CGImage? {
        if let across = Double(text("video-out-params/dw") ?? ""), let down = Double(text("video-out-params/dh") ?? ""), across > 0, down > 0 { aspect = across / down }
        if tone == nil { tone = ToneMap(transfer: text("video-params/gamma") ?? "", isWide: text("video-params/primaries") == "bt.2020") }
        let height = max(2, Int((CGFloat(width) / aspect).rounded()))
        var size = [Int32(width), Int32(height)], stride = width * 4
        let pixels = UnsafeMutableRawPointer.allocate(byteCount: stride * height, alignment: 64)
        let status = "rgb0".withCString { format in
            size.withUnsafeMutableBufferPointer { size in
                withUnsafeMutablePointer(to: &stride) { stride in
                    var parameters = [
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: size.baseAddress), mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: format)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: stride), mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: pixels), mpv_render_param(),
                    ]
                    return mpv_render_context_render(renderer, &parameters)
                }
            }
        }
        guard status >= 0 else { pixels.deallocate(); return nil }
        tone?.apply(to: pixels.assumingMemoryBound(to: UInt8.self), count: width * height)
        let data = Data(bytesNoCopy: pixels, count: stride * height, deallocator: .custom { pointer, _ in pointer.deallocate() })
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func text(_ name: String) -> String? {
        guard let value = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    private func command(_ words: [String]) -> Int32 {
        let copies = words.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        var arguments = copies.map { UnsafePointer<CChar>($0) } + [nil]
        return mpv_command(handle, &arguments)
    }
}

/// Brings the pixels of an HDR picture down to what an ordinary one can hold.
struct ToneMap {

    private var light: [Float]
    private let isWide: Bool
    private static let encoded: [UInt8] = (0 ... 4096).map { step in
        let value = Float(step) / 4096
        return UInt8((value <= 0.0031308 ? value * 12.92 : 1.055 * powf(value, 1 / 2.4) - 0.055) * 255 + 0.5)
    }

    /// Nil for a picture that's fine as it is.
    init(transfer: String, isWide: Bool) {
        self.isWide = isWide
        // How bright each of the 256 steps is, where 1 is the white of a page.
        switch transfer {
        case "pq":
            light = (0 ... 255).map { step in
                let e = powf(Float(step) / 255, 1 / 78.84375)
                return powf(max(0, e - 0.8359375) / (18.8515625 - 18.6875 * e), 1 / 0.1593017578125) * 10000 / 203
            }
        case "hlg":
            light = (0 ... 255).map { step in
                let e = Float(step) / 255
                let scene = e <= 0.5 ? e * e / 3 : (expf((e - 0.55991073) / 0.17883277) + 0.28466892) / 12
                return powf(scene, 1.2) * 1000 / 203
            }
        default: light = []
        }
    }

    func apply(to pixels: UnsafeMutablePointer<UInt8>, count: Int) {
        guard !light.isEmpty else { return }
        for index in 0 ..< count {
            let pixel = pixels + index * 4
            var r = light[Int(pixel[0])], g = light[Int(pixel[1])], b = light[Int(pixel[2])]
            if isWide {
                let (r0, g0, b0) = (r, g, b)
                r = max(0, 1.6605 * r0 - 0.5876 * g0 - 0.0728 * b0)
                g = max(0, -0.1246 * r0 + 1.1329 * g0 - 0.0083 * b0)
                b = max(0, -0.0182 * r0 - 0.1006 * g0 + 1.1187 * b0)
            }
            // The brightest part is rolled off and the others follow, so that colours stay what they are.
            let peak = max(r, max(g, b))
            guard peak > 0 else { pixel[0] = 0; pixel[1] = 0; pixel[2] = 0; continue }
            let scale = min(1, peak * (1 + peak / 16) / (1 + peak * 0.8)) / peak
            pixel[0] = Self.encoded[Int(min(1, r * scale) * 4096)]
            pixel[1] = Self.encoded[Int(min(1, g * scale) * 4096)]
            pixel[2] = Self.encoded[Int(min(1, b * scale) * 4096)]
        }
    }
}
