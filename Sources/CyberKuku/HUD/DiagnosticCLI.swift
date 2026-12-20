import AppKit
import ApplicationServices

@MainActor
enum HUDDiagnosticCLI {
    static func run(_ args: [String]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            switch args[1] {
            case "--hud-check":
                let passed = await HUDReplay.check()
                print("HUD replay, inference and store checks: \(passed) · AX \(AXIsProcessTrusted())")
                exit(passed ? 0 : 1)
            case "--hud-record":
                guard args.count > 2, let seconds = Int(args[2]), (1...900).contains(seconds) else { exit(64) }
                let session = HUDDiagnostics()
                session.start(titles:args.contains("--titles"), seconds:seconds) { success in
                    print(session.status)
                    exit(success ? 0 : 1)
                }
            case "--hud-replay":
                do {
                    let store = DiagnosticStore()
                    let url: URL?
                    if args.count > 2, !args[2].hasPrefix("--") { url = URL(fileURLWithPath:args[2]) }
                    else { url = try await store.latest() }
                    guard let url else { fputs("No HUD trace\n",stderr); exit(1) }
                    let report = HUDReplay(try await store.load(url))
                    FileHandle.standardOutput.write(try report.report(details:args.contains("--details")))
                    print("")
                    exit(0)
                } catch { fputs("Cannot read HUD trace\n",stderr); exit(1) }
            default: exit(64)
            }
        }
        app.run()
    }
}
