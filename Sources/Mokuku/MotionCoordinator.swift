import AppKit
import QuartzCore

/// 统一原生高刷动效驱动器（macOS 14+）：
/// - 高刷动画阶段优先使用宿主 `NSView.displayLink(target:selector:)` / `NSScreen.displayLink(target:selector:)`，
///   在 ProMotion 屏幕自动对齐 60Hz/120Hz VSync，彻底消除 Timer 漂移与微抖动；
/// - 离屏或无头自检环境（`window == nil` 或 `!isVisible`）平滑回退到 `tolerance = 0` 的 60Hz `Timer`；
/// - 静息呼吸阶段自动切回 15Hz 省电 `Timer`（`tolerance = 0.012`）；
/// - 停用时彻底释放 DisplayLink 与 Timer，实现零空转功耗。
@MainActor
final class MotionCoordinator {
    private enum Mode: Equatable {
        case stopped
        case lowPowerTimer
        case highRefreshTimer
        case highRefreshDisplayLink
    }

    private static let highRefreshInterval: TimeInterval = 1.0 / 60.0
    private static let lowPowerInterval: TimeInterval = 1.0 / 15.0
    private static let lowPowerTolerance: TimeInterval = 0.012

    /// 弱引用代理，打破 `CADisplayLink` 对 target 的强引用，确保 `deinit` 可安全自动清理。
    private final class DisplayLinkProxy: NSObject {
        weak var owner: MotionCoordinator?

        init(owner: MotionCoordinator) {
            self.owner = owner
        }

        @objc func handleDisplayLink(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                guard let owner else {
                    link.invalidate()
                    return
                }
                owner.handleDisplayLinkTick(link)
            }
        }
    }

    private let onTick: @MainActor (Double) -> Void
    private weak var hostView: NSView?
    private weak var displayLinkHostView: NSView?
    private var displayLink: CADisplayLink?
    private var displayLinkMaxFPS: Int = 0
    private var fallbackTimer: Timer?
    private var mode: Mode = .stopped
    private var active = false
    private var wantsHighRefresh = false

    var isRunning: Bool { displayLink != nil || fallbackTimer != nil }
    var isUsingDisplayLink: Bool { displayLink != nil }

    init(onTick: @escaping @MainActor (Double) -> Void) {
        self.onTick = onTick
    }

    deinit {
        displayLink?.invalidate()
        fallbackTimer?.invalidate()
    }

    /// 绑定宿主视图；若当前正在运行，会立即按最新窗口可见状态重新匹配时钟源。
    func attach(to view: NSView?) {
        hostView = view
        if active {
            setActive(true, highRefresh: wantsHighRefresh)
        }
    }

    /// 切换启停与高刷/节电模式；重复传入相同状态时保持幂等，不重建运行中的时钟源。
    func setActive(_ active: Bool, highRefresh: Bool) {
        guard active else {
            stop()
            return
        }

        self.active = true
        self.wantsHighRefresh = highRefresh

        if highRefresh {
            if let view = hostView, let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor {
                startDisplayLink(for: view, window: window)
            } else {
                startFallbackTimer(interval: Self.highRefreshInterval, tolerance: 0, targetMode: .highRefreshTimer)
            }
        } else {
            startFallbackTimer(interval: Self.lowPowerInterval, tolerance: Self.lowPowerTolerance, targetMode: .lowPowerTimer)
        }
    }

    /// 彻底停止并释放 DisplayLink 与 fallbackTimer。
    func stop() {
        active = false
        wantsHighRefresh = false
        invalidateTimers()
        mode = .stopped
    }

    private func startDisplayLink(for view: NSView, window: NSWindow) {
        let screen = window.screen ?? NSScreen.main
        let maxFPS = screen?.maximumFramesPerSecond ?? 0

        if mode == .highRefreshDisplayLink, let existing = displayLink, displayLinkHostView === view {
            if maxFPS != displayLinkMaxFPS {
                applyPreferredFrameRate(to: existing, maxFPS: maxFPS)
                displayLinkMaxFPS = maxFPS
            }
            return
        }

        // 若窗口虽标记可见但无可用显示器，则回退 60Hz 零漂移 Timer，避免 VSync 永不触发。
        guard screen != nil else {
            startFallbackTimer(interval: Self.highRefreshInterval, tolerance: 0, targetMode: .highRefreshTimer)
            return
        }

        invalidateTimers()
        let proxy = DisplayLinkProxy(owner: self)
        let link: CADisplayLink
        if window.screen != nil {
            link = view.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleDisplayLink(_:)))
        } else if let fallbackScreen = screen {
            link = fallbackScreen.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleDisplayLink(_:)))
        } else {
            startFallbackTimer(interval: Self.highRefreshInterval, tolerance: 0, targetMode: .highRefreshTimer)
            return
        }

        applyPreferredFrameRate(to: link, maxFPS: maxFPS)
        link.add(to: .main, forMode: .common)
        displayLink = link
        displayLinkHostView = view
        displayLinkMaxFPS = maxFPS
        mode = .highRefreshDisplayLink
    }

    private func applyPreferredFrameRate(to link: CADisplayLink, maxFPS: Int) {
        let ceiling = Float(maxFPS)
        if ceiling >= 60 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: ceiling, preferred: ceiling)
        } else {
            link.preferredFrameRateRange = .default
        }
    }

    private func startFallbackTimer(interval: TimeInterval, tolerance: TimeInterval, targetMode: Mode) {
        if mode == targetMode, fallbackTimer != nil, displayLink == nil {
            return
        }

        invalidateTimers()
        let nextTimer = Timer(timeInterval: interval, repeats: true) { [weak self] fired in
            MainActor.assumeIsolated {
                guard let self, self.fallbackTimer === fired, self.active else {
                    fired.invalidate()
                    return
                }
                self.onTick(ProcessInfo.processInfo.systemUptime)
            }
        }
        nextTimer.tolerance = tolerance
        fallbackTimer = nextTimer
        mode = targetMode
        RunLoop.main.add(nextTimer, forMode: .common)
    }

    private func invalidateTimers() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkHostView = nil
        displayLinkMaxFPS = 0
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard link === displayLink, active else {
            link.invalidate()
            return
        }
        if hostView?.window == nil || hostView?.window?.isVisible == false {
            setActive(active, highRefresh: wantsHighRefresh)
        }
        onTick(ProcessInfo.processInfo.systemUptime)
    }

    /// 确定性离线自检：覆盖 start/stop、highRefresh 切换、离屏回退、重复调用幂等及 deinit 自动清理。
    static func check() -> Bool {
        let coordinator = MotionCoordinator { _ in }
        guard !coordinator.isRunning, !coordinator.isUsingDisplayLink else { return false }

        // 1. 未绑定视图时的离屏高刷回退（60Hz, tolerance = 0）
        coordinator.setActive(true, highRefresh: true)
        guard coordinator.isRunning, !coordinator.isUsingDisplayLink else { return false }
        guard let highTimer = coordinator.fallbackTimer,
              abs(highTimer.timeInterval - Self.highRefreshInterval) < 0.0005,
              highTimer.tolerance == 0 else { return false }

        // 2. 重复调用幂等：不应重建已运行的 Timer
        coordinator.setActive(true, highRefresh: true)
        guard coordinator.fallbackTimer === highTimer else { return false }

        // 3. 绑定无窗口视图与未显示的离屏窗口，均应平滑保持回退 Timer
        let unattachedView = NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        coordinator.attach(to: unattachedView)
        guard coordinator.isRunning, !coordinator.isUsingDisplayLink, coordinator.fallbackTimer === highTimer else { return false }

        let offscreenPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        offscreenPanel.isReleasedWhenClosed = false
        let hostedView = NSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        offscreenPanel.contentView = hostedView
        coordinator.attach(to: hostedView)
        coordinator.setActive(true, highRefresh: true)
        guard !offscreenPanel.isVisible, coordinator.isRunning, !coordinator.isUsingDisplayLink else { return false }

        // 4. 切换至低功耗 15Hz 模式并验证幂等
        coordinator.setActive(true, highRefresh: false)
        guard coordinator.isRunning, !coordinator.isUsingDisplayLink else { return false }
        guard let lowTimer = coordinator.fallbackTimer,
              lowTimer !== highTimer,
              abs(lowTimer.timeInterval - Self.lowPowerInterval) < 0.001,
              abs(lowTimer.tolerance - Self.lowPowerTolerance) < 0.0005 else { return false }
        coordinator.setActive(true, highRefresh: false)
        guard coordinator.fallbackTimer === lowTimer else { return false }

        // 5. 切回高刷模式并验证停止幂等
        coordinator.setActive(true, highRefresh: true)
        guard coordinator.isRunning, !coordinator.isUsingDisplayLink,
              coordinator.fallbackTimer?.tolerance == 0 else { return false }

        coordinator.setActive(false, highRefresh: false)
        guard !coordinator.isRunning, !coordinator.isUsingDisplayLink, coordinator.fallbackTimer == nil else { return false }
        coordinator.setActive(false, highRefresh: true)
        coordinator.stop()
        coordinator.stop()
        guard !coordinator.isRunning, !coordinator.isUsingDisplayLink else { return false }

        // 6. 未显式 stop() 离开作用域时，deinit 应无环引用且安全释放资源
        weak var weakCoordinator: MotionCoordinator?
        do {
            let transient = MotionCoordinator { _ in }
            transient.attach(to: hostedView)
            transient.setActive(true, highRefresh: true)
            guard transient.isRunning else { return false }
            weakCoordinator = transient
        }
        guard weakCoordinator == nil else { return false }

        return true
    }
}
