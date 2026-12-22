import AppKit
import SwiftUI
import QuartzCore

/// 纯抬头显示（Pure HUD）星轨承载窗控制器：
/// - 100% 鼠标穿透，绝不拦截任何点击；
/// - 支持「有机手绘」GPU CoreAnimation 极轻盈出场（0.58s 屏边滑入 + 0.965 微缩展开 + 淡入）
///   与舒缓回撤收拢（0.58s 屏边回撤 + 淡出），Reduce Motion 下零位移零缩放；
/// - 鼠标移近时 0.10s 迅速退透至 0.06，底层代码与文档一览无余。
@MainActor
final class OrbitCanvasController {
    static let softYieldAlpha: CGFloat = 0.06
    private static let revealDuration: TimeInterval = 0.58
    private static let dismissDuration: TimeInterval = 0.58
    private static let revealEdgeOffset: CGFloat = 14
    private static let revealInitialScale: CGFloat = 0.965
    private static let dismissEdgeOffset: CGFloat = 10
    private static let transformAnimationKey = "kuku.orbit.transform"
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
    private var lastFromLeft = false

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
        panel.title = "Mokuku · 刚才干嘛来着？"
        self.panel = panel
    }

    /// 展开或更新星轨画布；从隐藏状态首次显现时叠加 GPU 屏边滑入、绕中心微缩展开与透明度淡入（0.58s）。
    func show<V: View>(content: V, frame: CGRect, animated: Bool = true, signature: Int? = nil, fromLeft: Bool = false) {
        let normalizedFrame = frame.standardized
        guard normalizedFrame.width > 0, normalizedFrame.height > 0 else {
            hide(animated: false)
            return
        }

        let wasHidden = !panel.isVisible || isDismissing
        let needsContentUpdate = (hostingView == nil) || (signature == nil) || (signature != lastRenderSignature)
        isDismissing = false
        lastFromLeft = fromLeft
        animationGeneration &+= 1
        let gen = animationGeneration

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
                let revealTiming = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                applyAlphaImmediately(0)
                panel.orderFrontRegardless()

                if let layer = panel.contentView?.layer {
                    let edgeOffset: CGFloat = fromLeft ? -Self.revealEdgeOffset : Self.revealEdgeOffset
                    let startTransform = centeredTransform(
                        for: layer,
                        fallbackSize: normalizedFrame.size,
                        scale: Self.revealInitialScale,
                        offsetX: edgeOffset
                    )
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer.removeAnimation(forKey: Self.transformAnimationKey)
                    layer.transform = CATransform3DIdentity
                    CATransaction.commit()

                    let transformAnim = CABasicAnimation(keyPath: "transform")
                    transformAnim.fromValue = NSValue(caTransform3D: startTransform)
                    transformAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                    transformAnim.duration = Self.revealDuration
                    transformAnim.timingFunction = revealTiming
                    transformAnim.fillMode = .backwards
                    transformAnim.isRemovedOnCompletion = true
                    layer.add(transformAnim, forKey: Self.transformAnimationKey)
                }

                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = Self.revealDuration
                    context.timingFunction = revealTiming
                    panel.animator().alphaValue = targetAlpha
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.animationGeneration == gen, !self.isDismissing else { return }
                        self.resetLayerTransform()
                    }
                })
            } else {
                resetLayerTransform()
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

    /// 收拢隐藏星轨画布；同步执行 0.58s 屏边回撤位移与淡出，隐藏完成后立刻复原图层变换矩阵。
    func hide(animated: Bool = true) {
        isSoftYielded = false
        animationGeneration &+= 1
        let gen = animationGeneration

        guard panel.isVisible else {
            isDismissing = false
            resetLayerTransform()
            applyAlphaImmediately(1.0)
            return
        }

        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            isDismissing = false
            panel.orderOut(nil)
            resetLayerTransform()
            applyAlphaImmediately(1.0)
            return
        }

        isDismissing = true
        let dismissTiming = CAMediaTimingFunction(name: .easeInEaseOut)

        if let layer = panel.contentView?.layer {
            let currentTransform = layer.presentation()?.transform ?? layer.transform
            let retreatOffset: CGFloat = lastFromLeft ? -Self.dismissEdgeOffset : Self.dismissEdgeOffset
            let endTransform = CATransform3DMakeTranslation(retreatOffset, 0, 0)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: Self.transformAnimationKey)
            layer.transform = endTransform
            CATransaction.commit()

            let transformAnim = CABasicAnimation(keyPath: "transform")
            transformAnim.fromValue = NSValue(caTransform3D: currentTransform)
            transformAnim.toValue = NSValue(caTransform3D: endTransform)
            transformAnim.duration = Self.dismissDuration
            transformAnim.timingFunction = dismissTiming
            transformAnim.isRemovedOnCompletion = true
            layer.add(transformAnim, forKey: Self.transformAnimationKey)
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.dismissDuration
            context.timingFunction = dismissTiming
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationGeneration == gen, self.isDismissing else { return }
                self.isDismissing = false
                self.panel.orderOut(nil)
                self.resetLayerTransform()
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

    /// 保持 `layer.anchorPoint` 不变，使用平移组合矩阵绕图层中心缩放并叠加水平偏移：
    /// 行向量乘法 `v * T(-cx,-cy) * S(scale) * T(+cx+offsetX,+cy)`。
    private func centeredTransform(for layer: CALayer, fallbackSize: CGSize, scale: CGFloat, offsetX: CGFloat) -> CATransform3D {
        let bounds = layer.bounds.isEmpty ? CGRect(origin: .zero, size: fallbackSize) : layer.bounds
        let pivotX = bounds.origin.x + bounds.width * layer.anchorPoint.x
        let pivotY = bounds.origin.y + bounds.height * layer.anchorPoint.y
        let cx = bounds.midX - pivotX
        let cy = bounds.midY - pivotY
        let toOrigin = CATransform3DMakeTranslation(-cx, -cy, 0)
        let scaled = CATransform3DConcat(toOrigin, CATransform3DMakeScale(scale, scale, 1))
        return CATransform3DConcat(scaled, CATransform3DMakeTranslation(cx + offsetX, cy, 0))
    }

    private func resetLayerTransform() {
        guard let layer = panel.contentView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.transformAnimationKey)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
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
