import Foundation

// Compile with the PostureCore sources. Define BASELINE when measuring v1.2.11.
// stdout is deterministic for diffing. stderr contains steady-state timings.
@main
enum OralMatchingBenchmark {
    static func feature(pose: Int, sample: Int) -> FacialFeatures {
        let offset = Double(sample) * 0.0004
        return FacialFeatures(outerLipAspect: 0.18 + Double(pose) * 0.08 + offset,
                              mouthOpening: 0.04 + offset, mouthShift: Double(pose) * 0.04,
                              cornerSlope: offset, mouthWidth: 0.7,
                              upperLipThickness: 0.04, lowerLipThickness: 0.05)
    }

    static func main() {
        let actions = OralPoseAction.allCases
        let examples = (1...20).map { pose in
            OralPoseExample(action: actions[(pose - 1) % actions.count], label: String(pose),
                            samples: (0..<18).map { feature(pose: pose, sample: $0) })
        }
        let library = OralPoseExamples(cameraSignature: "bench",
                                       neutral: (0..<18).map { feature(pose: 0, sample: $0) },
                                       examples: examples)
        #if BASELINE
        let matcher = library
        #else
        let matcher = PreparedOralExamples(library)
        #endif
        var milliseconds: [Double] = []
        for frame in 0..<160 {
            let probe = feature(pose: frame % 21, sample: frame % 23)
            let start = ProcessInfo.processInfo.systemUptime
            let reference = matcher.reference
            let match = matcher.match(probe)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if frame >= 10 { milliseconds.append(elapsed * 1_000) }
            print(frame, reference?.outerLipAspect ?? -1, match?.label ?? "-",
                  match?.distance ?? -1, match?.margin ?? -1)
        }
        milliseconds.sort()
        let median = milliseconds[milliseconds.count / 2]
        let p95 = milliseconds[milliseconds.count * 95 / 100]
        fputs("median \(median) ms, p95 \(p95) ms\n", stderr)
    }
}
