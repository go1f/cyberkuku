import Foundation
import CoreVideo
import Vision
import PostureCore

@MainActor
enum DiagnosticsChecks {
    static func settings() {
        let suite = "cyberkuku.settings-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = MonitorSettings.load(defaults: defaults)
        precondition(!settings.mirrored && settings.sensitivity == .balanced && settings.companionDoubleClickOpensPreview)
        let presets: [(PostureSensitivity, Double, Double, Double)] = [
            (.high, 3, 2, 6), (.balanced, 5, 3, 8), (.relaxed, 10, 5, 10)
        ]
        settings.pipPlacement = FloatingWindowPlacement(displayID: "external",
            frame: CGRect(x: -800, y: 250, width: 440, height: 340),
            visibleFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900), contentWidth: 440)
        for (index, preset) in presets.enumerated() {
            let (sensitivity, delay, head, shoulder) = preset
            settings.sensitivity = sensitivity
            settings.mirrored = index.isMultiple(of: 2)
            settings.companionDoubleClickOpensPreview = !settings.mirrored
            settings.showsPreviewLandmarks = index != 1
            settings.save(defaults: defaults)
            let restored = MonitorSettings.load(defaults: defaults)
            precondition(restored == settings && restored.sensitivity == sensitivity)
            precondition(restored.tuning.sustainedSeconds == delay && restored.tuning.headEnterDegrees == head
                         && restored.tuning.shoulderEnterDegrees == shoulder)
        }
        print("PASS settings: sensitivity presets, preview and double-click preferences, PiP placement")
    }
    static func pipeline() {
        do {
            var source: CVPixelBuffer?
            let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
            precondition(CVPixelBufferCreate(kCFAllocatorDefault, 1280, 720, kCVPixelFormatType_32BGRA,
                                            attributes as CFDictionary, &source) == kCVReturnSuccess)
            guard let source else { fatalError("buffer") }
            CVPixelBufferLockBaseAddress(source, [])
            let bytes = CVPixelBufferGetBaseAddress(source)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(source)
            for y in 0..<720 { for x in 0..<1280 {
                let p = y * stride + x * 4
                bytes[p] = y < 360 ? 0 : 255; bytes[p+1] = 0; bytes[p+2] = y < 360 ? 255 : 0; bytes[p+3] = 255
            } }
            CVPixelBufferUnlockBaseAddress(source, [])
            let camera = CameraController()
            let resized = try camera.reducedBodyBuffer(source)
            precondition(CVPixelBufferGetWidth(resized) == 640 && CVPixelBufferGetHeight(resized) == 360)
            CVPixelBufferLockBaseAddress(resized, .readOnly)
            let reduced = CVPixelBufferGetBaseAddress(resized)!.assumingMemoryBound(to: UInt8.self)
            let reducedStride = CVPixelBufferGetBytesPerRow(resized)
            precondition(reduced[20 * reducedStride + 20 * 4 + 2] > 240)
            precondition(reduced[340 * reducedStride + 20 * 4] > 240)
            CVPixelBufferUnlockBaseAddress(resized, .readOnly)
            camera.shutdown()
            let blankAttributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
            var blank: CVPixelBuffer?
            precondition(CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_32BGRA,
                                            blankAttributes as CFDictionary, &blank) == kCVReturnSuccess)
            let image = blank!
            CVPixelBufferLockBaseAddress(image, [])
            memset(CVPixelBufferGetBaseAddress(image), 0, CVPixelBufferGetBytesPerRow(image) * 360)
            CVPixelBufferUnlockBaseAddress(image, [])
            var timings: [String: Double] = [:]
            for preference in ComputePreference.allCases {
                let requests: [VNRequest] = [VNDetectFaceRectanglesRequest(), VNDetectFaceLandmarksRequest(), VNDetectHumanHandPoseRequest()]
                VisionCompute.configure(requests, preference: preference)
                let begin = ProcessInfo.processInfo.systemUptime
                try VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform(requests)
                timings[preference.rawValue] = (ProcessInfo.processInfo.systemUptime - begin) * 1000
            }
            let report: [String: Any] = ["passed": true, "input": "synthetic color buffer + blank frames; no camera",
                "bodyBuffer": "640x360, BGRA orientation preserved", "computeCapabilities": VisionCompute.report(),
                "syntheticInferenceMilliseconds": timings]
            print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), encoding: .utf8)!)
            exit(0)
        } catch { fputs("Pipeline check failed: \(error)\n", stderr); exit(1) }
    }
    static func oralStore() {
        let signature = "synthetic-demo"
        func feed(_ store: OralSampleStore, _ times: [Double], valid: Bool = true, scenario: DemoScenario = .clear) {
            for time in times {
                var observation = DemoFrame.packet(scenario: scenario, timestamp: time).observation
                if !valid { observation.faceCount = 0; observation.faceConfidence = 0 }
                store.consume(observation, metrics: QualityGate.evaluate(observation))
            }
        }
        let continuous = OralSampleStore(persistent: false)
        continuous.begin(context: .upperMonitor, signature: signature, action: nil, label: "natural", at: 0)
        feed(continuous, (0...17).map { Double($0) / 6 })
        precondition(continuous.tick(at: 3))
        precondition(continuous.library(context: .upperMonitor, signature: signature)?.hasNeutralReference == true)
        let interrupted = OralSampleStore(persistent: false)
        interrupted.begin(context: .upperMonitor, signature: signature, action: nil, label: "natural", at: 0)
        feed(interrupted, (0...7).map { Double($0) / 6 })
        feed(interrupted, [1.3], valid: false)
        feed(interrupted, (0...8).map { 1.5 + Double($0) / 6 })
        precondition(interrupted.tick(at: 3))
        precondition(interrupted.libraries.isEmpty)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("cyberkuku-store-check-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let url = temporary.appendingPathComponent("oral-examples-v1.json")
            let store = OralSampleStore(persistent: true, archiveURL: url)
            store.begin(context: .upperMonitor, signature: signature, action: nil, label: "natural", at: 0)
            feed(store, (0...17).map { Double($0) / 6 }); precondition(store.tick(at: 3))
            let lipSample = DemoFrame.packet(scenario: .lipChange, timestamp: 4).observation.oral!.features
            let neutralSnapshot = store.preparedLibrary(context: .upperMonitor, signature: signature)
            precondition(neutralSnapshot?.reference != nil && neutralSnapshot?.match(lipSample) == nil)
            store.begin(context: .upperMonitor, signature: signature, action: .lowerLip, label: "synthetic lower lip", at: 4)
            feed(store, (0...17).map { 4 + Double($0) / 6 }, scenario: .lipChange)
            precondition(store.tick(at: 7))
            precondition(store.library(context: .upperMonitor, signature: signature)?.sampleCount(for: .lowerLip) ?? 0 >= 6)
            precondition(FileManager.default.fileExists(atPath: url.path))
            let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            precondition(permissions?.intValue == 0o600)
            let copy = OralSampleStore(persistent: true, archiveURL: url)
            precondition(copy.libraries == store.libraries)
            let recorded = store.preparedLibrary(context: .upperMonitor, signature: signature)?.match(lipSample)
            precondition(recorded?.action == .lowerLip)
            precondition(copy.preparedLibrary(context: .upperMonitor, signature: signature)?.match(lipSample) == recorded)
            precondition(copy.preparedLibrary(context: .upperMonitor, signature: "different-camera") == nil)
            copy.remove(context: .upperMonitor)
            precondition(copy.preparedLibrary(context: .upperMonitor, signature: signature) == nil)
            let blocker = temporary.appendingPathComponent("not-a-directory")
            try Data().write(to: blocker)
            let unavailable = OralSampleStore(persistent: true, archiveURL: blocker.appendingPathComponent("samples.json"))
            unavailable.begin(context: .upperMonitor, signature: signature, action: nil, label: "natural", at: 0)
            feed(unavailable, (0...17).map { Double($0) / 6 }); precondition(unavailable.tick(at: 3))
            precondition(unavailable.libraries.isEmpty && unavailable.message.hasPrefix("保存示范失败"))
            print("{\"passed\":true,\"input\":\"synthetic observations; no camera or personal data\",\"checks\":[\"continuous coverage\",\"interrupted segments rejected\",\"private persistence roundtrip\",\"storage failure rolls back\"]}")
            exit(0)
        } catch { fputs("Oral store check failed: \(error)\n", stderr); exit(1) }
    }
}
