import Foundation

// These are appearance labels selected by the user. They never certify a hidden tooth contact or bite force.
public enum OralPoseAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case jawTension, upperLip, lowerLip, mouthShift, tongueSide
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .jawTension: return "下颌紧张外观"
        case .upperLip: return "上唇动作外观"
        case .lowerLip: return "下唇动作外观"
        case .mouthShift: return "嘴角偏移"
        case .tongueSide: return "舌部动作外观"
        }
    }
    public var habitKind: HabitKind {
        switch self {
        case .jawTension: return .jawAppearance
        case .upperLip: return .upperLipAppearance
        case .lowerLip: return .lowerLipAppearance
        case .mouthShift: return .facialShift
        case .tongueSide: return .tongueAppearance
        }
    }
}
public struct OralPoseExample: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var action: OralPoseAction
    public var label: String
    public var samples: [FacialFeatures]
    public init(id: UUID = UUID(), action: OralPoseAction, label: String, samples: [FacialFeatures]) {
        self.id = id; self.action = action; self.label = String(label.prefix(60)); self.samples = samples
    }
}
public struct OralPoseMatch: Equatable, Sendable {
    public var exampleID: UUID
    public var action: OralPoseAction
    public var label: String
    public var distance: Double
    public var margin: Double
    // Distance and margin are geometry comparisons, not medical probabilities or measured accuracy.
}
public protocol OralPoseMatching: Sendable {
    func matchesFace(_ signature: String) -> Bool
    func match(_ features: FacialFeatures) -> OralPoseMatch?
}

public struct OralPoseExamples: Codable, Equatable, OralPoseMatching {
    public var schemaVersion = 1
    public var cameraSignature: String
    public var neutral: [FacialFeatures]
    public var examples: [OralPoseExample]
    public var maximumDistance: Double = 0.85
    public var minimumMargin: Double = 0.35
    public init(cameraSignature: String, neutral: [FacialFeatures] = [], examples: [OralPoseExample] = []) {
        self.cameraSignature = cameraSignature; self.neutral = neutral; self.examples = examples
    }
    public func matchesFace(_ signature: String) -> Bool {
        guard !cameraSignature.isEmpty, !signature.isEmpty else { return false }
        if cameraSignature == signature { return true }
        return cameraSignature.split(separator: "|").prefix(4) == signature.split(separator: "|").prefix(4)
    }
    public var hasNeutralReference: Bool { neutral.filter(\.isFinite).count >= 6 }
    public var reference: FacialReference? {
        let samples = neutral.filter(\.isFinite)
        guard samples.count >= 6 else { return nil }
        func median(_ values: [Double]) -> Double? {
            guard values.count >= 6 else { return nil }; let values = values.sorted()
            let half = values.count / 2
            return values.count % 2 == 0 ? (values[half - 1] + values[half]) / 2 : values[half]
        }
        return FacialReference(outerLipAspect: median(samples.map(\.outerLipAspect))!,
            mouthShift: median(samples.map(\.mouthShift))!, cornerSlope: median(samples.map(\.cornerSlope))!,
            eyelidDifference: median(samples.compactMap(\.eyelidDifference)),
            upperLipThickness: median(samples.compactMap(\.upperLipThickness)), lowerLipThickness: median(samples.compactMap(\.lowerLipThickness)),
            upperLipAsymmetry: median(samples.compactMap(\.upperLipAsymmetry)), lowerLipAsymmetry: median(samples.compactMap(\.lowerLipAsymmetry)),
            innerMouthAsymmetry: median(samples.compactMap(\.innerMouthAsymmetry)), mouthWidth: median(samples.compactMap(\.mouthWidth)),
            mouthOpening: median(samples.map(\.mouthOpening)))
    }

    public func sampleCount(for action: OralPoseAction) -> Int {
        examples.filter { $0.action == action }.flatMap(\.samples).filter(\.isFinite).count
    }
    public func match(_ features: FacialFeatures) -> OralPoseMatch? {
        PreparedOralExamples(self).match(features)
    }
    public static func distance(_ lhs: FacialFeatures, _ rhs: FacialFeatures) -> Double? {
        guard lhs.isFinite, rhs.isFinite else { return nil }
        // Fixed physical scales make one stretched feature unable to dominate every comparison.
        return distanceBetweenFinite(lhs, rhs)
    }

    fileprivate static func distanceBetweenFinite(_ lhs: FacialFeatures, _ rhs: FacialFeatures) -> Double {
        var sum = 0.0
        var count = 0
        func accumulate(_ a: Double?, _ b: Double?, scale: Double) {
            guard let a, let b else { return }
            let d = (a - b) / scale
            sum += d * d
            count += 1
        }
        accumulate(lhs.outerLipAspect, rhs.outerLipAspect, scale: 0.06)
        accumulate(lhs.mouthOpening, rhs.mouthOpening, scale: 0.05)
        accumulate(lhs.mouthShift, rhs.mouthShift, scale: 0.045)
        accumulate(lhs.cornerSlope, rhs.cornerSlope, scale: 0.06)
        accumulate(lhs.mouthWidth, rhs.mouthWidth, scale: 0.12)
        accumulate(lhs.upperLipThickness, rhs.upperLipThickness, scale: 0.035)
        accumulate(lhs.lowerLipThickness, rhs.lowerLipThickness, scale: 0.035)
        accumulate(lhs.upperLipAsymmetry, rhs.upperLipAsymmetry, scale: 0.04)
        accumulate(lhs.lowerLipAsymmetry, rhs.lowerLipAsymmetry, scale: 0.04)
        accumulate(lhs.innerMouthAsymmetry, rhs.innerMouthAsymmetry, scale: 0.05)
        return sqrt(sum / Double(count))
    }
}

// The store owns one prepared snapshot per viewing context. Thresholds apply at query time.
public struct PreparedOralExamples: OralPoseMatching {
    private let library: OralPoseExamples
    public let reference: FacialReference?
    public var maximumDistance: Double
    public var minimumMargin: Double

    public init(_ source: OralPoseExamples) {
        reference = source.reference
        maximumDistance = source.maximumDistance
        minimumMargin = source.minimumMargin
        let neutral = source.neutral.filter(\.isFinite)
        var library = source
        library.neutral = neutral
        if source.schemaVersion == 1, neutral.count >= 6 {
            library.examples = source.examples.compactMap { example in
                var usable = example
                usable.samples = example.samples.filter { sample in
                    sample.isFinite && neutral.allSatisfy {
                        OralPoseExamples.distanceBetweenFinite(sample, $0) >= 0.75
                    }
                }
                return usable.samples.count >= 6 ? usable : nil
            }
        } else {
            library.examples = []
        }
        self.library = library
    }

    public func matchesFace(_ signature: String) -> Bool { library.matchesFace(signature) }

    public func match(_ features: FacialFeatures) -> OralPoseMatch? {
        guard !library.examples.isEmpty, features.isFinite else { return nil }
        func nearest(_ samples: [FacialFeatures]) -> Double {
            samples.reduce(Double.infinity) { min($0, OralPoseExamples.distanceBetweenFinite(features, $1)) }
        }
        let maxDistance = maximumDistance.isFinite ? min(2, max(0.2, maximumDistance)) : 0.85
        let marginLimit = minimumMargin.isFinite ? min(2, max(0.1, minimumMargin)) : 0.35
        let candidates = library.examples.map { ($0, nearest($0.samples)) }
        guard let best = candidates.min(by: { $0.1 < $1.1 }), best.1 <= maxDistance else { return nil }
        var competing = nearest(library.neutral)
        for (example, distance) in candidates where example.action != best.0.action {
            competing = min(competing, distance)
        }
        let margin = competing - best.1
        guard margin >= marginLimit else { return nil }
        return OralPoseMatch(exampleID: best.0.id, action: best.0.action, label: best.0.label,
                             distance: best.1, margin: margin)
    }
}
