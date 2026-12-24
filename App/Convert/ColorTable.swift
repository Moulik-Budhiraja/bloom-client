import Foundation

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

private extension SIMD3<Double> {
    func map(_ work: (Double) -> Double) -> Self { Self(work(x), work(y), work(z)) }
}
