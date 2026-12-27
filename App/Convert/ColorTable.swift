import CoreVideo
import Foundation
import simd

/// Turns HDR colours into ordinary ones, as a table that the encoder's filter reads. It follows ITU-R BT.2390: what's as bright as paper or
/// darker stays as it is, and what's brighter is rolled off up to a highlight of 1000 nits.
enum ColorTable {
    private static let nodes = 33, peak = 1000.0, white = 203.0

    /// Where the table is. It's made again when the system has cleared it away.
    static func file(for range: Conversion.Range) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "bloom-\(range == .hlg ? "hlg" : "pq")-1.cube")
        if !FileManager.default.fileExists(atPath: url.path) { try Data(text(for: range).utf8).write(to: url, options: .atomic) }
        return url
    }

    private static func text(for range: Conversion.Range) -> String {
        var lines = ["LUT_3D_SIZE \(nodes)"]
        let steps = (0 ..< nodes).map { Double($0) / Double(nodes - 1) }
        for blue in steps { for green in steps { for red in steps {
            let color = color(SIMD3(red, green, blue), range)
            lines.append((0 ..< 3).map { String(Int((color[$0] * 100_000).rounded())) + "e-5" }.joined(separator: " "))
        } } }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The same table for pictures that stay on the video hardware until here.
    static func grid(for range: Conversion.Range) -> Grid {
        let steps = (0 ..< nodes).map { Double($0) / Double(nodes - 1) }
        return Grid(nodes: nodes, colors: steps.flatMap { red in steps.flatMap { green in steps.map { blue in
            let color = color(SIMD3(red, green, blue), range)
            return SIMD3(Float(color.x), Float(color.y), Float(color.z))
        } } })
    }

    /// One colour as it's stored in HDR, in the ordinary signal.
    static func color(_ signal: SIMD3<Double>, _ range: Conversion.Range) -> SIMD3<Double> {
        var light: SIMD3<Double>
        if range == .hlg {
            let scene = signal.map { $0 <= 0.5 ? $0 * $0 / 3 : (exp(($0 - 0.55991073) / 0.17883277) + 0.28466892) / 12 }
            light = scene * peak * pow(max(dot(scene, SIMD3(0.2627, 0.678, 0.0593)), 1e-9), 0.2)
        } else { light = signal.map(nits) }
        // Brightness apart from colour (ICtCp), so that hues stay what they are.
        let cones = SIMD3(dot(light, SIMD3(1688, 2146, 262)), dot(light, SIMD3(683, 2951, 462)), dot(light, SIMD3(99, 309, 3688))) / 4096
        let stored = cones.map(quantized)
        let intensity = (stored.x + stored.y) / 2, rolled = rolledOff(intensity)
        let share = intensity > 0 && rolled > 0 ? min(rolled / intensity, intensity / rolled) : 1
        let tritan = dot(stored, SIMD3(6610, -13613, 7003)) / 4096 * share, protan = dot(stored, SIMD3(17933, -17390, -543)) / 4096 * share
        let back = SIMD3(rolled + 0.008609037 * tritan + 0.111029625 * protan, rolled - 0.008609037 * tritan - 0.111029625 * protan, rolled + 0.560031336 * tritan - 0.320627175 * protan).map(nits)
        light = SIMD3(dot(back, SIMD3(3.436606694, -2.506452118, 0.069845424)), dot(back, SIMD3(-0.791329556, 1.983600452, -0.192270896)), dot(back, SIMD3(-0.0259498997, -0.0989137147, 1.1248636144)))
        // The smaller set of colours that ordinary video has. What's outside loses colour until it fits.
        light = SIMD3(dot(light, SIMD3(1.660491, -0.587641, -0.07285)), dot(light, SIMD3(-0.12455, 1.1329, -0.008349)), dot(light, SIMD3(-0.018151, -0.100579, 1.11873))) / white
        let gray = min(max(dot(light, SIMD3(0.2126, 0.7152, 0.0722)), 0), 1)
        var kept = 1.0
        for part in [light.x, light.y, light.z] {
            if part > 1 { kept = min(kept, (1 - gray) / (part - gray)) }
            if part < 0 { kept = min(kept, gray / (gray - part)) }
        }
        return light.map { pow(min(max(gray + ($0 - gray) * kept, 0), 1), 1 / 2.4) }
    }

    private static func rolledOff(_ value: Double) -> Double {
        let top = quantized(peak), ceiling = quantized(white) / top, knee = 1.5 * ceiling - 0.5
        let value = min(value / top, 1)
        guard value > knee else { return value * top }
        let t = (value - knee) / (1 - knee), t2 = t * t, t3 = t2 * t
        return ((2 * t3 - 3 * t2 + 1) * knee + (t3 - 2 * t2 + t) * (1 - knee) + (3 * t2 - 2 * t3) * ceiling) * top
    }

    // SMPTE ST 2084, between nits and what's stored.
    private static let m1 = 2610.0 / 16384, m2 = 2523.0 / 32, c1 = 3424.0 / 4096, c2 = 2413.0 / 128, c3 = 2392.0 / 128
    private static func quantized(_ nits: Double) -> Double { let power = pow(max(nits, 0) / 10000, m1); return pow((c1 + c2 * power) / (1 + c3 * power), m2) }
    private static func nits(_ value: Double) -> Double { let power = pow(max(value, 0), 1 / m2); return 10000 * pow(max(power - c1, 0) / (c2 - c3 * power), 1 / m1) }
    private static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }
}

extension ColorTable {
    /// Every colour in between is worked out from the four around it. This runs for each pixel of a film, so it has no branches.
    struct Grid: Sendable {
        let nodes: Int
        /// How bright each is and its two colours, as ten bits store them, with half a step more for rounding.
        private let made: [SIMD4<Float>]

        /// - Parameter colors: Red changes slowest and blue fastest.
        init(nodes: Int, colors: [SIMD3<Float>]) {
            self.nodes = nodes
            made = colors.map { color in
                let light = 0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z
                return SIMD4(64.5 + 876 * light, 512.5 + 896 / 1.8556 * (color.z - light), 512.5 + 896 / 1.5748 * (color.x - light), 0)
            }
        }

        /// Reads a picture in BT.2020 with the colours of every pixel, and writes one in BT.709 that has them for every four, as videos do. Both have ten bits.
        func apply(_ from: CVPixelBuffer, to: CVPixelBuffer) {
            CVPixelBufferLockBaseAddress(from, .readOnly)
            CVPixelBufferLockBaseAddress(to, [])
            defer { CVPixelBufferUnlockBaseAddress(to, []); CVPixelBufferUnlockBaseAddress(from, .readOnly) }
            struct Plane: @unchecked Sendable {
                let start: UnsafeMutableRawPointer, row: Int
                init(_ buffer: CVPixelBuffer, _ plane: Int) { start = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!; row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) }
                func line(_ y: Int) -> UnsafeMutablePointer<UInt16> { (start + y * row).assumingMemoryBound(to: UInt16.self) }
            }
            let gray = Plane(from, 0), tint = Plane(from, 1), newGray = Plane(to, 0), newTint = Plane(to, 1)
            let wide = CVPixelBufferGetWidth(to), high = CVPixelBufferGetHeight(to), strips = 12
            made.withUnsafeBufferPointer { made in ways.withUnsafeBufferPointer { ways in
                nonisolated(unsafe) let made = made.baseAddress!, ways = ways.baseAddress!
                DispatchQueue.concurrentPerform(iterations: strips) { strip in
                    // The colours of two lines, which become one, and one pixel more at the start.
                    let tints = UnsafeMutablePointer<SIMD2<Float>>.allocate(capacity: wide + 2)
                    defer { tints.deallocate() }
                    for pair in high / 2 * strip / strips ..< high / 2 * (strip + 1) / strips {
                        tints.update(repeating: .zero, count: wide + 2)
                        for y in [pair * 2, pair * 2 + 1] { line(gray.line(y), tint.line(y), newGray.line(y), tints + 1, wide, made, ways) }
                        // They belong to the left one of each two pixels.
                        tints[0] = tints[1]
                        let line = newTint.line(pair)
                        var x = 0
                        while x < wide {
                            let sum = simd_int((tints[x] + 2 * tints[x &+ 1] + tints[x &+ 2]) * 0.125)
                            line[x] = UInt16(truncatingIfNeeded: sum.x &<< 6)
                            line[x &+ 1] = UInt16(truncatingIfNeeded: sum.y &<< 6)
                            x &+= 2
                        }
                    }
                }
            } }
        }

        /// Where the second and the third corner are, for each order that the three parts can have: whether there's more red than green,
        /// more green than blue and more red than blue. Two of them can't be.
        private typealias Way = (second: Int, third: Int)
        private var ways: [Way] {
            let r = nodes * nodes, g = nodes, b = 1
            return [(b, g + b), (0, 0), (g, g + b), (g, g + r), (b, r + b), (r, r + b), (0, 0), (r, r + g)]
        }

        @inline(__always) private func line(_ gray: UnsafePointer<UInt16>, _ tint: UnsafePointer<UInt16>, _ newGray: UnsafeMutablePointer<UInt16>, _ tints: UnsafeMutablePointer<SIMD2<Float>>, _ wide: Int, _ made: UnsafePointer<SIMD4<Float>>, _ ways: UnsafePointer<Way>) {
            let last = Float(nodes - 1), top = SIMD4<Float>(repeating: last - 1), steps = SIMD4<Int32>(Int32(nodes * nodes), Int32(nodes), 1, 0), all = nodes * nodes + nodes + 1
            // From what's stored to a place in the table, in one go: red, green and blue.
            let brightness = SIMD4<Float>(repeating: last / 876 / 64), blue = SIMD4<Float>(0, -0.164553, 1.8814, 0) * (last / 896 / 64), red = SIMD4<Float>(1.4746, -0.571353, 0, 0) * (last / 896 / 64)
            let zero = -(brightness * 4096 + (blue + red) * 32768)
            var x = 0
            while x < wide {
                let place = simd_clamp(zero + brightness * Float(gray[x]) + blue * Float(tint[2 &* x]) + red * Float(tint[2 &* x &+ 1]), SIMD4(repeating: 0), SIMD4(repeating: last))
                let base = simd_int(simd_min(place, top)), part = place - simd_float(base)
                let start = made + Int(simd_reduce_add(base &* steps))
                // The way from the darkest corner of the cube to the brightest goes along its edges, the longest part first.
                let most = max(part.x, max(part.y, part.z)), least = min(part.x, min(part.y, part.z)), middle = part.x + part.y + part.z - most - least
                let way = ways[(part.x > part.y ? 4 : 0) | (part.y > part.z ? 2 : 0) | (part.x > part.z ? 1 : 0)]
                var color = start[0] * (1 - most)
                color += start[way.second] * (most - middle)
                color += start[way.third] * (middle - least)
                color += start[all] * least
                let stored = simd_int(color)
                newGray[x] = UInt16(truncatingIfNeeded: stored.x &<< 6)
                tints[x] += SIMD2(color.y, color.z)
                x &+= 1
            }
        }
    }
}

private extension SIMD3<Double> {
    func map(_ work: (Double) -> Double) -> Self { Self(work(x), work(y), work(z)) }
}
