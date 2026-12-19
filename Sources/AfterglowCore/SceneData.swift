import Foundation

/// Which light slot each app owns, stable across days.
public struct SlotMap: Sendable {
    /// Bundle IDs for slots 0...10, most used first over the whole history.
    public let ranked: [String]
    private let slotIndex: [String: Int]

    public init(history: UsageHistory) {
        var secondsByApp: [String: TimeInterval] = [:]
        for session in history.sessions {
            secondsByApp[session.bundleID, default: 0] += max(0, session.seconds)
        }
        let ordered = secondsByApp
            .filter { $0.value > 0 }
            .sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return a.key < b.key
            }
        let top = Array(ordered.prefix(Slots.other))
        ranked = top.map(\.key)
        var index: [String: Int] = [:]
        for (position, entry) in top.enumerated() {
            index[entry.key] = position
        }
        slotIndex = index
    }

    public func slot(for bundleID: String) -> Int {
        slotIndex[bundleID] ?? Slots.other
    }
}

/// What the shader samples. Row-major: values[slot * Slots.bins + minute].
/// x = presence 0...1 (how much of the moment this slot holds), y = height 0...1: how deep into an
/// unbroken stretch this moment is, so light climbs the longer you stay and drops when you leave.
public struct SceneData: Sendable {
    public var values: [SIMD2<Float>]
    public static let empty = SceneData(values: Array(repeating: .zero, count: Slots.count * Slots.bins))
    public init(values: [SIMD2<Float>]) { self.values = values }

    /// An app left open is a low, faint glow: there, but plainly not a stretch.
    static let leftOpenPresence = 0.28
    static let leftOpenHeight = 0.10

    public init(day: DayTimeline, slots: SlotMap) {
        let bins = Slots.bins

        // When each session's stretch began, keyed by the session itself.
        var stretchStart: [Session: Double] = [:]
        var stretchesByApp: [String: [Stretch]] = [:]
        for stretch in day.stretches {
            stretchesByApp[stretch.bundleID, default: []].append(stretch)
        }
        var sessionsByApp: [String: [Session]] = [:]
        for session in day.sessions {
            sessionsByApp[session.bundleID, default: []].append(session)
        }
        for (bundleID, appSessions) in sessionsByApp {
            guard let appStretches = stretchesByApp[bundleID] else { continue }
            var stretchIndex = 0
            for session in appSessions {
                while stretchIndex < appStretches.count && appStretches[stretchIndex].end < session.end {
                    stretchIndex += 1
                }
                if stretchIndex < appStretches.count {
                    stretchStart[session] = day.minute(of: appStretches[stretchIndex].start)
                }
            }
        }

        let presenceSigma = 2.5
        let heightSigma = 5.0
        let presenceDenominator = SceneData.kernelDenominators(sigma: presenceSigma)
        let heightDenominator = SceneData.kernelDenominators(sigma: heightSigma)

        var result = Array(repeating: SIMD2<Float>.zero, count: Slots.count * bins)

        for slot in 0..<Slots.count {
            var rawPresence = Array(repeating: 0.0, count: bins)
            var rawHeight = Array(repeating: 0.0, count: bins)
            var maxOverlap = Array(repeating: 0.0, count: bins)

            for session in day.sessions where slots.slot(for: session.bundleID) == slot {
                let startMinute = max(0, day.minute(of: session.start))
                let endMinute = min(Double(bins), day.minute(of: session.end))
                guard endMinute > startMinute else { continue }
                let began = stretchStart[session] ?? startMinute
                let firstBin = Int(startMinute.rounded(.down))
                let lastBin = min(bins - 1, Int(endMinute.rounded(.up)) - 1)
                guard firstBin <= lastBin else { continue }
                for bin in firstBin...lastBin {
                    let overlap = min(endMinute, Double(bin + 1)) - max(startMinute, Double(bin))
                    guard overlap > 0 else { continue }
                    rawPresence[bin] += overlap
                    if overlap > maxOverlap[bin] {
                        maxOverlap[bin] = overlap
                        rawHeight[bin] = SceneData.depth(minutes: min(endMinute, Double(bin + 1)) - began)
                    }
                }
            }
            for session in day.leftOpen where slots.slot(for: session.bundleID) == slot {
                let startMinute = max(0, day.minute(of: session.start))
                let endMinute = min(Double(bins), day.minute(of: session.end))
                guard endMinute > startMinute else { continue }
                for bin in Int(startMinute)..<min(bins, Int(endMinute.rounded(.up))) {
                    let overlap = min(endMinute, Double(bin + 1)) - max(startMinute, Double(bin))
                    guard overlap > 0 else { continue }
                    rawPresence[bin] += overlap * SceneData.leftOpenPresence
                    if maxOverlap[bin] == 0 { rawHeight[bin] = SceneData.leftOpenHeight }
                }
            }
            for bin in 0..<bins {
                rawPresence[bin] = min(1, max(0, rawPresence[bin]))
            }

            let smoothedPresence = SceneData.blur(rawPresence, sigma: presenceSigma, denominators: presenceDenominator)
            var weighted = Array(repeating: 0.0, count: bins)
            for bin in 0..<bins {
                weighted[bin] = rawHeight[bin] * rawPresence[bin]
            }
            let smoothedWeighted = SceneData.blur(weighted, sigma: heightSigma, denominators: heightDenominator)
            let smoothedHeightPresence = SceneData.blur(rawPresence, sigma: heightSigma, denominators: heightDenominator)

            let offset = slot * bins
            for bin in 0..<bins {
                let presence = min(1, max(0, smoothedPresence[bin]))
                let height = min(1, max(0, smoothedWeighted[bin] / max(smoothedHeightPresence[bin], 1e-4)))
                result[offset + bin] = SIMD2<Float>(Float(presence), Float(height))
            }
        }

        values = result
    }

    private static func depth(minutes: Double) -> Double {
        let clamped = min(max(minutes, 0), 90)
        return min(1, 0.16 + 0.84 * pow(clamped / 90, 0.6))
    }

    private static func kernel(sigma: Double) -> (weights: [Double], radius: Int) {
        let radius = max(1, Int((sigma * 4).rounded(.up)))
        var weights = [Double](repeating: 0, count: radius * 2 + 1)
        for k in -radius...radius {
            weights[k + radius] = exp(-0.5 * Double(k * k) / (sigma * sigma))
        }
        return (weights, radius)
    }

    /// Sum of in-range kernel weights for each bin, so the ends are not darkened.
    private static func kernelDenominators(sigma: Double) -> [Double] {
        let (weights, radius) = kernel(sigma: sigma)
        var denominators = [Double](repeating: 0, count: Slots.bins)
        for bin in 0..<Slots.bins {
            var sum = 0.0
            let lower = max(-radius, -bin)
            let upper = min(radius, Slots.bins - 1 - bin)
            for k in lower...upper {
                sum += weights[k + radius]
            }
            denominators[bin] = sum
        }
        return denominators
    }

    private static func blur(_ input: [Double], sigma: Double, denominators: [Double]) -> [Double] {
        let (weights, radius) = kernel(sigma: sigma)
        var output = [Double](repeating: 0, count: Slots.bins)
        for bin in 0..<Slots.bins {
            let lower = max(-radius, -bin)
            let upper = min(radius, Slots.bins - 1 - bin)
            var sum = 0.0
            for k in lower...upper {
                sum += input[bin + k] * weights[k + radius]
            }
            output[bin] = sum / denominators[bin]
        }
        return output
    }
}
