import AppKit
import SwiftUI
import QuartzCore

/// 纯抬头显示（Pure HUD）星轨承载窗控制器：
/// - 100% 鼠标穿透，绝不拦截任何点击；
/// - 支持「情绪渐进」的柔和淡入（0.65s）与舒缓收拢淡出（0.75s），拒绝突兀闪现；
/// - 鼠标移近时 0.10s 迅速退透至 0.06，底层代码与文档一览无余。
@MainActor
final class OrbitCanvasController {
    static let softYieldAlpha: CGFloat = 0.06
    private static let revealFadeDuration: TimeInterval = 0.65
    private static let dismissFadeDuration: TimeInterval = 0.75
    private static let softYieldFadeOutDuration: TimeInterval = 0.10
    private static let softYieldRestoreDuration: TimeInterval = 0.28

    let panel: PassivePanel

    var isVisible: Bool { panel.isVisible && !isDismissing }
    var frame: CGRect { panel.frame }
    private(set) var isSoftYielded = false

    private var hostingView: NSView?
    private var isDismissing = false
    private var animationGeneration = 0
    private var lastRenderSignature: Int?

    init() {
        let panel = PassivePanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none
        panel.title = "Kuku-HUD 星轨画布"
        self.panel = panel
    }

    /// 展开或更新星轨画布；从隐藏状态首次显现时采用 0.65s 情绪渐进缓入（GPU 图层淡入，零逐帧重绘）。
    func show<V: View>(content: V, frame: CGRect, animated: Bool = true, signature: Int? = nil) {
        let normalizedFrame = frame.standardized
        guard normalizedFrame.width > 0, normalizedFrame.height > 0 else {
            hide(animated: false)
            return
        }

        let wasHidden = !panel.isVisible || isDismissing
        let needsContentUpdate = (hostingView == nil) || (signature == nil) || (signature != lastRenderSignature)
        isDismissing = false
        animationGeneration &+= 1

        if hostingView == nil {
            if panel.frame != normalizedFrame {
                panel.setFrame(normalizedFrame, display: false)
            }
            installOrUpdateHost(content)
            lastRenderSignature = signature
        } else {
            if needsContentUpdate {
                installOrUpdateHost(content)
                lastRenderSignature = signature
            }
            if panel.frame != normalizedFrame {
                panel.setFrame(normalizedFrame, display: false)
            }
        }

        panel.ignoresMouseEvents = true
        let targetAlpha: CGFloat = isSoftYielded ? Self.softYieldAlpha : 1.0

        if wasHidden {
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                applyAlphaImmediately(0)
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.revealFadeDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = targetAlpha
                }
            } else {
                applyAlphaImmediately(targetAlpha)
                panel.orderFrontRegardless()
            }
        }
    }

    /// 鼠标移近星轨时迅速退透至 0.06（0.10s），移开后 0.28s 优雅浮回 1.0。
    func setSoftYield(_ yielded: Bool) {
        guard yielded != isSoftYielded else { return }
        isSoftYielded = yielded
        guard panel.isVisible, !isDismissing else { return }

        let targetAlpha: CGFloat = yielded ? Self.softYieldAlpha : 1.0
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            applyAlphaImmediately(targetAlpha)
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = yielded ? Self.softYieldFadeOutDuration : Self.softYieldRestoreDuration
            context.timingFunction = CAMediaTimingFunction(name: yielded ? .easeOut : .easeInEaseOut)
            panel.animator().alphaValue = targetAlpha
        }
    }

    /// 收拢隐藏星轨画布；支持 0.75s 舒缓淡出交给小灰猫对话框接棒。
    func hide(animated: Bool = true) {
        isSoftYielded = false
        animationGeneration &+= 1
        let gen = animationGeneration

        guard panel.isVisible else {
            isDismissing = false
            applyAlphaImmediately(1.0)
            return
        }

        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isDismissing = false
            panel.orderOut(nil)
            applyAlphaImmediately(1.0)
            return
        }

        isDismissing = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.dismissFadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationGeneration == gen, self.isDismissing else { return }
                self.isDismissing = false
                self.panel.orderOut(nil)
                self.applyAlphaImmediately(1.0)
            }
        })
    }

    func shutdown() {
        hide(animated: false)
        panel.contentView = nil
        hostingView = nil
        lastRenderSignature = nil
    }

    private func installOrUpdateHost<V: View>(_ content: V) {
        if let existing = hostingView as? NSHostingView<V> {
            existing.rootView = content
            return
        }
        let host = NSHostingView(rootView: content)
        host.wantsLayer = true
        host.layerContentsRedrawPolicy = .onSetNeedsDisplay
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = host
        hostingView = host
    }

    private func applyAlphaImmediately(_ value: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            panel.animator().alphaValue = value
        }
        panel.alphaValue = value
    }
}
