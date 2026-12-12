import Foundation

public enum MotionProperty: String, Codable, CaseIterable {
    case offsetX, offsetY, opacity
}

public enum MotionCurve: String, Codable, CaseIterable {
    case hold, linear, smooth
}

public struct MotionPoint: Codable, Equatable {
    /// Frame relative to the clip start, before any render range or split.
    public var frame: Int
    /// Position is a translation in units of canvas size. Opacity is 0...1.
    public var value: Double
    public var curve: MotionCurve
    public init(_ frame: Int, _ value: Double, curve: MotionCurve = .linear) {
        self.frame = frame; self.value = value; self.curve = curve
    }
}

public struct MotionChannel: Codable, Equatable {
    public var property: MotionProperty
    public var points: [MotionPoint]
    public init(_ property: MotionProperty, points: [MotionPoint]) {
        self.property = property; self.points = points
    }

    func validate(duration: Int) -> Bool {
        let range = property == .opacity ? 0.0...1.0 : -2.0...2.0
        return (1...32).contains(points.count) && points.allSatisfy {
            (0..<duration).contains($0.frame) && range.contains($0.value)
        } && zip(points, points.dropFirst()).allSatisfy { $0.0.frame < $0.1.frame }
    }

    public func sample(at frame: Double) -> Double? {
        guard let first = points.first else { return nil }
        if frame < Double(first.frame) { return first.value }
        for (a, b) in zip(points, points.dropFirst()) where frame < Double(b.frame) {
            var progress = (frame - Double(a.frame)) / Double(b.frame - a.frame)
            switch a.curve {
            case .hold: return a.value
            case .linear: break
            case .smooth: progress = progress * progress * (3 - 2 * progress)
            }
            return a.value + (b.value - a.value) * progress
        }
        return points.last?.value
    }

    func ffmpegExpression(at frame: String) -> String {
        guard let first = points.first, let last = points.last else { return property == .opacity ? "1" : "0" }
        let format: (Double) -> String = { String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), $0) }
        var result = format(last.value)
        for (a, b) in zip(points, points.dropFirst()).reversed() {
            let progression = "(\(frame)-\(a.frame))/\(b.frame - a.frame)"
            let curve: String
            switch a.curve {
            case .hold: curve = "0"
            case .linear: curve = "(\(progression))"
            case .smooth: curve = "pow(\(progression),2)*(3-2*(\(progression)))"
            }
            let interpolated = "\(format(a.value))+(\(format(b.value - a.value)))*(\(curve))"
            result = "if(lt(\(frame),\(b.frame)),\(interpolated),\(result))"
        }
        return "if(lt(\(frame),\(first.frame)),\(format(first.value)),\(result))"
    }
}
