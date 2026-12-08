import Foundation

public enum PressureCurve {
    /// Evaluates normalized pressure (0.0...1.0) from raw hardware pressure (0...pressureMax).
    public static func evaluate(raw: Int, maxRaw: Int, settings: PressureSettings) -> Double {
        guard maxRaw > 0, raw > 0 else { return 0.0 }
        let normalized = max(0.0, min(1.0, Double(raw) / Double(maxRaw)))
        return evaluate(normalized: normalized, settings: settings)
    }

    public static func evaluate(normalized: Double, settings: PressureSettings) -> Double {
        let lo = max(0.0, min(0.5, settings.threshold))
        let hi = max(lo + 0.05, min(1.0, settings.maxClamp))
        if normalized <= lo {
            return 0.0
        }
        if normalized >= hi {
            return 1.0
        }
        let remapped = (normalized - lo) / (hi - lo)
        let gamma = max(0.25, min(3.5, settings.gamma))
        return max(0.0, min(1.0, pow(remapped, gamma)))
    }
}
