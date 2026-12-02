import SwiftUI
import UIKit

/// Right-edge entry only. Leave the system's left-edge back gesture untouched.
/// Overlay this clear marker over the chat, and disable it while another sheet,
/// fullscreen view or write/stop confirmation makes the underlying chat unavailable.
struct SideChatEdgeGesture: UIViewRepresentable {
    var enabled: Bool
    var onProgress: (CGFloat) -> Void = { _ in }
    var onEnded: (Bool) -> Void

    func makeCoordinator() -> SideChatEdgeCoordinator {
        SideChatEdgeCoordinator(enabled: enabled, onProgress: onProgress, onEnded: onEnded)
    }
    func makeUIView(context: Context) -> SideChatEdgeMarker {
        let view = SideChatEdgeMarker()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ uiView: SideChatEdgeMarker, context: Context) {
        context.coordinator.configure(enabled: enabled, onProgress: onProgress, onEnded: onEnded)
        context.coordinator.mount(uiView)
    }
    static func dismantleUIView(_ uiView: SideChatEdgeMarker, coordinator: SideChatEdgeCoordinator) {
        coordinator.detach()
        uiView.coordinator = nil
    }
}

/// The marker itself never intercepts touches. Its recognizer belongs to the window
/// so that iPhone landscape safe-area insets do not move the physical screen edge.
final class SideChatEdgeMarker: UIView {
    weak var coordinator: SideChatEdgeCoordinator?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        coordinator?.mount(self)
    }
}

@MainActor
final class SideChatEdgeCoordinator: NSObject, UIGestureRecognizerDelegate {
    private(set) var recognizer: UIScreenEdgePanGestureRecognizer?
    private weak var marker: SideChatEdgeMarker?
    private weak var attachedWindow: UIWindow?
    private var enabled: Bool
    private var onProgress: (CGFloat) -> Void
    private var onEnded: (Bool) -> Void
    private var configuring = false
    private var began = false

    init(enabled: Bool, onProgress: @escaping (CGFloat) -> Void = { _ in }, onEnded: @escaping (Bool) -> Void) {
        self.enabled = enabled; self.onProgress = onProgress; self.onEnded = onEnded
    }
    func configure(enabled: Bool, onProgress: @escaping (CGFloat) -> Void, onEnded: @escaping (Bool) -> Void) {
        let wasTracking = began
        self.enabled = enabled; self.onProgress = onProgress; self.onEnded = onEnded
        configuring = true
        recognizer?.isEnabled = enabled
        configuring = false
        if !enabled {
            began = false
            if wasTracking {
                // Avoid mutating SwiftUI state synchronously from updateUIView.
                DispatchQueue.main.async { onProgress(0); onEnded(false) }
            }
        }
    }
    func mount(_ marker: SideChatEdgeMarker) {
        guard attachedWindow !== marker.window || self.marker !== marker else { return }
        detach()
        self.marker = marker
        guard let window = marker.window else { return }
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
        edge.edges = .right
        edge.delegate = self
        edge.maximumNumberOfTouches = 1
        edge.cancelsTouchesInView = true
        edge.isEnabled = enabled
        window.addGestureRecognizer(edge)
        attachedWindow = window; recognizer = edge
    }
    func detach() {
        if let recognizer { attachedWindow?.removeGestureRecognizer(recognizer) }
        recognizer?.delegate = nil
        recognizer = nil; attachedWindow = nil; marker = nil; began = false
    }

    private func eligibleWindow() -> UIWindow? {
        guard enabled, let marker, let window = attachedWindow,
              marker.window === window, !window.isHidden, window.isKeyWindow,
              window.windowScene.map({ $0.activationState == .foregroundActive }) ?? true else { return nil }
        var ancestor: UIView? = marker
        while let view = ancestor, view !== window {
            if view.isHidden || view.alpha < 0.01 { return nil }
            ancestor = view.superview
        }
        // A caller-provided enabled flag is the primary scope guard. This additional
        // public UIKit check also blocks gestures behind presented system controllers.
        if let root = window.rootViewController, Self.hasPresentedController(root) { return nil }
        return window
    }
    private static func hasPresentedController(_ controller: UIViewController) -> Bool {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed { return true }
        return controller.children.contains(where: hasPresentedController)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === recognizer, let window = eligibleWindow(), let marker else { return false }
        let visible = marker.convert(marker.bounds, to: window).intersection(window.bounds)
        let location = touch.location(in: window)
        // Allow the physical edge outside a landscape safe area, but only beside
        // this chat's vertical extent. Never claim gestures elsewhere in the window.
        return !visible.isNull && visible.height > 0 &&
            visible.maxX >= window.bounds.maxX - window.safeAreaInsets.right - 2 &&
            location.y >= visible.minY && location.y <= visible.maxY &&
            location.x >= window.bounds.maxX - 24
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let edge = gestureRecognizer as? UIScreenEdgePanGestureRecognizer,
              gestureRecognizer === recognizer, let window = eligibleWindow() else { return false }
        return SideChatSwipePolicy.shouldBegin(velocity: edge.velocity(in: window), translation: edge.translation(in: window))
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // At the physical right edge, this deliberate navigation gesture takes
        // precedence over an embedded table/code scroll. Everywhere else our
        // shouldReceive filter rejects the touch, so the scroll can start normally.
        gestureRecognizer === recognizer && otherGestureRecognizer is UIPanGestureRecognizer && eligibleWindow() != nil
    }

    @objc private func handle(_ edge: UIScreenEdgePanGestureRecognizer) {
        guard !configuring else { return }
        guard let window = attachedWindow else { return }
        let translation = edge.translation(in: window)
        switch edge.state {
        case .began:
            began = true
            onProgress(0)
        case .changed:
            guard began else { return }
            onProgress(SideChatSwipePolicy.progress(translation: translation, width: window.bounds.width))
        case .ended:
            guard began else { return }
            began = false
            let completed = eligibleWindow() != nil && SideChatSwipePolicy.shouldComplete(
                translation: translation, velocity: edge.velocity(in: window), width: window.bounds.width)
            onProgress(0); onEnded(completed)
        case .cancelled, .failed:
            guard began else { return }
            began = false; onProgress(0); onEnded(false)
        default: break
        }
    }
}

/// Independently testable direction/threshold policy; coordinates are physical points.
/// A short accidental movement, outward movement or mostly vertical scroll cannot commit.
enum SideChatSwipePolicy {
    static func shouldBegin(velocity: CGPoint, translation: CGPoint) -> Bool {
        let motion = abs(velocity.x) + abs(velocity.y) > 1 ? velocity : translation
        return motion.x < 0 && abs(motion.x) > abs(motion.y) * 1.25
    }
    static func progress(translation: CGPoint, width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0, translation.x.isFinite else { return 0 }
        return min(1, max(0, -translation.x / width))
    }
    static func shouldComplete(translation: CGPoint, velocity: CGPoint, width: CGFloat) -> Bool {
        guard width.isFinite, width > 0, translation.x.isFinite, translation.y.isFinite,
              velocity.x.isFinite, velocity.y.isFinite else { return false }
        let distance = -translation.x
        guard distance > 0, abs(translation.y) <= max(32, distance * 0.75) else { return false }
        if velocity.x > 400 { return false } // An intentional flick back toward the edge cancels.
        let threshold = max(48, min(112, width * 0.22))
        return distance >= threshold || (distance >= 28 && velocity.x < -550 && abs(velocity.x) > abs(velocity.y) * 1.25)
    }
}
