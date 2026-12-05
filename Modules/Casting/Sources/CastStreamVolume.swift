import Foundation

enum CastStreamVolume {
    static func clamped(_ volume: Float) -> Float {
        if volume.isNaN { return 0 }
        return min(1, max(0, volume))
    }
}
