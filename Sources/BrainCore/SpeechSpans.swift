import Foundation

/// Speech found by voice activity detection, as sample ranges of the original audio. `join` builds the audio the
/// engine sees (speech only, a short gap between spans) and `originalTime` maps a time in that audio back, so word
/// timings and file timestamps still point at the right moment of the recording.
public struct SpeechSpans: Sendable, Equatable {
    public let ranges: [Range<Int>]
    public static let gapSamples = 3_200   // 0.2 s of silence between spans, so words at a cut do not run together

    public init(_ ranges: [Range<Int>]) { self.ranges = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound } }

    public var speechSamples: Int { ranges.reduce(0) { $0 + $1.count } }

    public func join(_ samples: [Float]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(speechSamples + ranges.count * Self.gapSamples)
        for (i, r) in ranges.enumerated() {
            if i > 0 { out += [Float](repeating: 0, count: Self.gapSamples) }
            let lo = max(0, r.lowerBound), hi = min(samples.count, r.upperBound)
            if lo < hi { out += samples[lo..<hi] }
        }
        return out
    }

    /// Seconds in the joined audio → seconds in the original audio.
    public func originalTime(_ t: Double, sampleRate: Double = 16_000) -> Double {
        var s = Int(t * sampleRate), offset = 0
        for (i, r) in ranges.enumerated() {
            if i > 0 { if s < offset + Self.gapSamples { return Double(r.lowerBound) / sampleRate }; offset += Self.gapSamples }
            if s < offset + r.count { return Double(r.lowerBound + (s - offset)) / sampleRate }
            offset += r.count
        }
        s = ranges.last?.upperBound ?? s
        return Double(s) / sampleRate
    }
}
