import AfterglowCore
import Foundation
import Observation
import simd

/// Everything the scene needs each frame. The interface writes targets; the renderer eases toward them.
@MainActor @Observable
final class SceneState {
    /// Above the horizon: the chosen day. Below it, in the water: the day before.
    var today = SceneData.empty { didSet { dataVersion += 1 } }
    var yesterday = SceneData.empty { didSet { dataVersion += 1 } }
    private(set) var dataVersion = 0

    /// Visible time range in minutes after midnight.
    var viewStart: Double = 0
    var viewEnd: Double = 1440
    /// Minutes lit so far: 1440 for past days, the current minute for today, animated during replay.
    var litUntil: Double = 1440
    /// Slot to isolate, nil for all.
    var isolatedSlot: Int?
    /// Pointer in unit coordinates, origin top left; nil when outside the window.
    var pointer: CGPoint?
    var hoverMinute: Double?
    /// Selected range in minutes.
    var selection: ClosedRange<Double>?
    var reduceMotion = false
    /// Height of the horizon from the top, as a fraction of the window.
    static let horizon = 0.66
}

enum Palette {
    /// Linear Display P3 light for each slot; index 11 is "everything else".
    static let light: [SIMD3<Float>] = [
        [0.10, 0.95, 0.55], [0.42, 0.30, 1.00], [1.00, 0.22, 0.42], [0.08, 0.72, 0.95],
        [1.00, 0.55, 0.12], [0.85, 0.22, 0.90], [0.62, 0.95, 0.18], [0.14, 0.42, 1.00],
        [1.00, 0.38, 0.22], [0.10, 0.88, 0.80], [0.98, 0.78, 0.25], [0.36, 0.44, 0.58],
    ]
}
