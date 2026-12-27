import CoreMedia
import Foundation
import VideoToolbox

/// Makes the pictures of a film smaller without them ever leaving the video hardware: it decodes, shrinks and encodes them there,
/// several at a time. mpv did the same work with a copy to the processor and back for every picture, which took most of the time.
final class PictureLine: @unchecked Sendable {
    /// How many are looked at ahead, to know in which order they're shown. No film mixes them up further than sixteen.
    private static let ahead = 20
    /// How many are worked on at once. More only take memory.
    private static let limit = 10

    private let format: CMVideoFormatDescription
    private let conversion: Conversion
    private let start: Int64
    private let table: ColorTable.Grid?
    private let colors: [CFString: Any]
    private let deliver: (CMSampleBuffer) -> Void

    private let lock = NSCondition()
    /// Pictures that wait for the ones after them to be read.
    private var waiting: [(number: Int, part: FilmPart)] = []
    /// When every picture that isn't done yet is shown, earliest first.
    private var order: [(time: Int64, number: Int)] = []
    /// The ones the decoder has, and the ones that are ready for the encoder.
    private var given = Set<Int>(), ready: [Int: CVPixelBuffer] = [:]
    private var working = 0, count = 0
    /// When the pictures that the encoder has are shown. It gives them back in the same order.
    private var sent: [Int64] = []
    private var problem: FilmError?
    private var isEncoding = false
    /// The first picture of all. It needs no other, so it shows whether the decoder still works.
    private var first: CMSampleBuffer?, answer: OSStatus?

    private var decoder: VTDecompressionSession?
    private var scaler: VTPixelTransferSession?
    private var encoder: VTCompressionSession?
    /// The sizes it goes through, the last one being what's wanted.
    private var sizes: [CVPixelBufferPool] = [], full: CVPixelBufferPool?
    private let shrinking = DispatchQueue(label: "pictures, shrinking", qos: .utility)
    private let encoding = DispatchQueue(label: "pictures, encoding", qos: .utility)

    /// - Parameters:
    ///   - start: Earlier ones are only decoded, because others need them.
    ///   - table: The colours for a film in HDR that isn't kept in HDR.
    ///   - deliver: Gets the finished pictures, in the order they're shown.
    init(_ format: CMVideoFormatDescription, _ conversion: Conversion, start: Int64, table: ColorTable.Grid?, deliver: @escaping (CMSampleBuffer) -> Void) throws {
        (self.format, self.conversion, self.start, self.table, self.deliver) = (format, conversion, start, table, deliver)
        colors = Self.colors(conversion, format)
        let kind = conversion.isDeep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let wanted = [kCVPixelBufferPixelFormatTypeKey: kind, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as [CFString: Any]
        try Self.check(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: Self.hardware(kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder), imageBufferAttributes: wanted as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder), "decoder")
        if conversion.isScaled || table != nil {
            try Self.check(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &scaler), "scaler")
            // Beyond half the size the scaler leaves out pixels, and what's fine gets soft or flickers.
            var size = CMVideoFormatDescriptionGetDimensions(format)
            while size.width > conversion.width * 2 {
                size = .init(width: size.width / 4 * 2, height: size.height / 4 * 2)
                sizes.append(try Self.pool(Int(size.width), Int(size.height), kind))
            }
            sizes.append(try Self.pool(conversion.width, conversion.height, table != nil ? kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange : kind))
        }
        if table != nil { full = try Self.pool(conversion.width, conversion.height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) }
    }

    deinit { close() }

    private func close() {
        decoder.map(VTDecompressionSessionInvalidate)
        encoder.map(VTCompressionSessionInvalidate)
        scaler.map(VTPixelTransferSessionInvalidate)
    }

    // MARK: Putting them in

    /// Takes the next picture in the order they're stored. It waits while there's enough to do.
    func add(_ part: FilmPart) throws {
        lock.lock()
        let number = count
        count += 1
        waiting.append((number, part))
        if part.time >= start { order.insert((part.time, number), at: order.lastIndex { $0.time <= part.time }.map { $0 + 1 } ?? 0) }
        lock.unlock()
        if waiting.count > Self.ahead { try decode(waiting.removeFirst()) }
    }

    /// Returns once every picture has been delivered.
    func finish() throws {
        while !waiting.isEmpty { try decode(waiting.removeFirst()) }
        decoder.map { _ = VTDecompressionSessionWaitForAsynchronousFrames($0) }
        lock.lock()
        while problem == nil, !order.isEmpty || working > 0 { if !encodeNext() { lock.wait() } }
        let encoder = encoder, problem = problem
        lock.unlock()
        if let problem { throw cause(problem) }
        encoding.sync {}
        if let encoder { try Self.check(VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid), "encoder") }
        lock.lock()
        defer { lock.unlock() }
        if let problem = self.problem { throw problem }
        guard sent.isEmpty else { throw Self.leftOut }
    }

    func stop() { fail(.stopped) }

    private func fail(_ error: FilmError) {
        lock.lock()
        if problem == nil { problem = error }
        lock.broadcast()
        lock.unlock()
    }

    // MARK: Decoding

    private func decode(_ one: (number: Int, part: FilmPart)) throws {
        lock.lock()
        // The one that's shown next always gets through, or this would wait for good.
        while problem == nil, working >= Self.limit, let next = order.first, given.contains(next.number) { lock.wait() }
        if let problem { lock.unlock(); throw cause(problem) }
        let isShown = one.part.time >= start
        if isShown { given.insert(one.number); working += 1 }
        lock.unlock()

        var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = one.part.data.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw FilmError.unsupported("There's no memory left.") }
        one.part.data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: one.part.time, timescale: Int32(FilmPart.second)), decodeTimeStamp: .invalid)
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard let sample, let decoder else { throw FilmError.unsupported("There's no memory left.") }
        if first == nil { first = sample }
        let flags: VTDecodeFrameFlags = isShown ? [._EnableAsynchronousDecompression] : [._EnableAsynchronousDecompression, ._DoNotOutputFrame]
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: flags, infoFlagsOut: nil) { [weak self] status, _, picture, _, _ in
            // Others need the ones that aren't shown.
            guard isShown || status != noErr else { return }
            self?.decoded(one.number, picture, status)
        }
        if status != noErr { decoded(one.number, nil, status) }
    }

    private func decoded(_ number: Int, _ picture: CVPixelBuffer?, _ status: OSStatus) {
        // Nothing that's shown after it has been encoded yet. mpv goes on from before it, and can get something out of damaged ones too.
        guard let picture, status == noErr else { return fail(Self.isGone(status) ? .takenAway : Self.isDamage(status) ? .damaged : .unsupported("The decoder returned error \(status).")) }
        shrinking.async { [self] in
            do {
                let made = try shrunk(picture)
                lock.lock()
                ready[number] = made
                lock.broadcast()
                _ = encodeNext()
                lock.unlock()
            } catch { fail(error as? FilmError ?? .unsupported("\(error)")) }
        }
    }

    /// A picture can also stay away because the system has just taken the hardware. That passes, and damage is remembered with the film.
    private func cause(_ problem: FilmError) -> FilmError {
        guard problem == .damaged, let decoder, let first else { return problem }
        // Without a flag it only returns once it's done.
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: first, flags: [], infoFlagsOut: nil) { [weak self] status, _, picture, _, _ in
            self?.lock.withLock { self?.answer = picture == nil && status == noErr ? kVTVideoDecoderMalfunctionErr : status }
        }
        let answer: OSStatus? = status != noErr ? status : lock.withLock { self.answer }
        if answer == noErr { return .damaged }
        return answer.map(Self.isGone) == true ? .takenAway : .unsupported("The decoder doesn't work anymore.")
    }

    // MARK: Making them smaller

    private func shrunk(_ picture: CVPixelBuffer) throws -> CVPixelBuffer {
        // The scaler and the encoder change the colours when they're told of different ones before and after, so it's always the same.
        color(picture)
        guard let scaler else { return picture }
        var made = picture
        for size in sizes {
            let next = try Self.buffer(size)
            CVBufferPropagateAttachments(made, next)
            try Self.check(VTPixelTransferSessionTransferImage(scaler, from: made, to: next), "scaler")
            color(next)
            made = next
        }
        guard let table, let full else { return made }
        let plain = try Self.buffer(full)
        table.apply(made, to: plain)
        color(plain)
        return plain
    }

    private func color(_ picture: CVPixelBuffer) {
        for key in [kCVImageBufferCGColorSpaceKey, kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] { CVBufferRemoveAttachment(picture, key) }
        CVBufferSetAttachments(picture, colors as CFDictionary, .shouldPropagate)
    }

    // MARK: Encoding

    /// Gives the next picture to the encoder if it's there. The lock is held.
    private func encodeNext() -> Bool {
        guard !isEncoding, problem == nil, let next = order.first, let picture = ready[next.number] else { return false }
        isEncoding = true
        order.removeFirst()
        ready[next.number] = nil
        given.remove(next.number)
        encoding.async { [self] in
            do { try encode(picture, next.time) } catch { fail(error as? FilmError ?? .unsupported("\(error)")) }
            lock.lock()
            isEncoding = false
            // The encoder may keep it until it has seen the next ones, and has its own limit.
            working -= 1
            _ = encodeNext()
            lock.broadcast()
            lock.unlock()
        }
        return true
    }

    private func encode(_ picture: CVPixelBuffer, _ time: Int64) throws {
        if encoder == nil { encoder = try makeEncoder(like: picture) }
        lock.withLock { sent.append(time) }
        let status = VTCompressionSessionEncodeFrame(encoder!, imageBuffer: picture, presentationTimeStamp: CMTime(value: time, timescale: Int32(FilmPart.second)), duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sample in
            self?.encoded(sample, time, status)
        }
        try Self.check(status, "encoder")
    }

    /// The encoder can leave out a picture without calling it an error. Nothing after that may get into the file.
    private func encoded(_ sample: CMSampleBuffer?, _ time: Int64, _ status: OSStatus) {
        lock.lock()
        defer { lock.unlock() }
        guard problem == nil else { return }
        guard status == noErr, let sample, CMSampleBufferGetDataBuffer(sample) != nil, sent.first == time else {
            problem = status == noErr ? Self.leftOut : Self.isGone(status) ? .takenAway : .unsupported("The encoder returned error \(status).")
            return lock.broadcast()
        }
        sent.removeFirst()
        deliver(sample)
    }

    private static let leftOut = FilmError.unsupported("The encoder left out a picture.")

    /// The same settings that mpv gave it.
    private func makeEncoder(like picture: CVPixelBuffer) throws -> VTCompressionSession {
        var session: VTCompressionSession?
        try Self.check(VTCompressionSessionCreate(allocator: nil, width: Int32(conversion.width), height: Int32(conversion.height), codecType: kCMVideoCodecType_HEVC, encoderSpecification: Self.hardware(kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder),
                                                  imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session), "encoder")
        guard let session else { throw FilmError.unsupported("There's no encoder.") }
        var options: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: conversion.isDeep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: conversion.videoBits,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: conversion.keyDistance,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_RealTime: false,
        ]
        for (name, key) in [(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimariesKey), (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunctionKey), (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrixKey)] { options[name] = colors[key] }
        if conversion.range != .standard {
            // How bright the film gets, for screens that can't show all of it.
            options[kVTCompressionPropertyKey_MasteringDisplayColorVolume] = CVBufferCopyAttachment(picture, kCVImageBufferMasteringDisplayColorVolumeKey, nil)
            options[kVTCompressionPropertyKey_ContentLightLevelInfo] = CVBufferCopyAttachment(picture, kCVImageBufferContentLightLevelInfoKey, nil)
        }
        for (name, value) in options {
            let status = VTSessionSetProperty(session, key: name, value: value as CFTypeRef)
            // Only the first two decide what comes out.
            if status != noErr, [kVTCompressionPropertyKey_ProfileLevel, kVTCompressionPropertyKey_AverageBitRate].contains(name) { throw FilmError.unsupported("The encoder can't make this.") }
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    /// What the new file says about its colours. Only what the film itself says, because a guess of the system can be wrong.
    private static func colors(_ conversion: Conversion, _ format: CMVideoFormatDescription) -> [CFString: Any] {
        if conversion.range != .standard {
            return [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_2020,
                    kCVImageBufferTransferFunctionKey: conversion.range == .hlg ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ]
        }
        if conversion.dropped != nil { return [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] }
        var all: [CFString: Any] = [:]
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] { all[key] = CMFormatDescriptionGetExtension(format, extensionKey: key) }
        // Players go by the size when nothing is said, and the size changes.
        let size = CMVideoFormatDescriptionGetDimensions(format)
        if all[kCVImageBufferYCbCrMatrixKey] == nil { all[kCVImageBufferYCbCrMatrixKey] = size.width >= 1280 || size.height > 576 ? kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4 }
        return all
    }

    // MARK: Small things

    /// In a simulator there's no video hardware, and the system does it all by itself, only slowly.
    private static func hardware(_ key: CFString) -> CFDictionary? {
        #if targetEnvironment(simulator)
        nil
        #else
        [key: true] as CFDictionary
        #endif
    }

    private static func pool(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as [CFString: Any] as CFDictionary, &pool)
        guard let pool else { throw FilmError.unsupported("There's no memory left.") }
        return pool
    }

    private static func buffer(_ pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw FilmError.unsupported("There's no memory left.") }
        return buffer
    }

    /// The system can take the hardware from an app that isn't on the screen. It also says that it doesn't work, but that's the film, and mpv has a decoder of its own.
    private static func isGone(_ status: OSStatus) -> Bool { [kVTInvalidSessionErr, kVTVideoDecoderRemovedErr, kVTVideoDecoderNotAvailableNowErr, kVTVideoEncoderNotAvailableNowErr].contains(status) }

    /// It's this picture and will be the same each time, or it was left out without a reason.
    private static func isDamage(_ status: OSStatus) -> Bool { [noErr, kVTVideoDecoderBadDataErr, kVTVideoDecoderMalfunctionErr].contains(status) }

    private static func check(_ status: OSStatus, _ what: String) throws {
        guard status != noErr else { return }
        throw isGone(status) ? FilmError.takenAway : .unsupported("The \(what) returned error \(status).")
    }
}
