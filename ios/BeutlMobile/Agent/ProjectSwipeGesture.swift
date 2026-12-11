import SwiftUI
import UIKit

/// The one-finger horizontal swipe between a project's agent and its preview.
///
/// A UIKit pan, so that it can step aside for what else takes a horizontal drag:
/// - it begins only when the drag is mostly horizontal and goes towards the other screen (leftwards on the agent,
///   rightwards on the preview), so vertical scrolling and a back swipe on the agent never start it;
/// - it ignores drags that start within ``edgeInset`` of the window's left edge, which belong to the system's back
///   swipe and the iPad sidebar;
/// - the navigation bar's full-width back swipe waits for it to fail, so a rightward drag on the preview goes back to
///   the agent, not out of the project;
/// - it never takes touches that land in a text field or text view (the composer), a slider (the scrubber), or a
///   scroll view that scrolls horizontally (code blocks, tables and the timeline overview);
/// - it takes one finger only, so the timeline overview's pinch is left alone.
struct ProjectSwipeGesture: UIGestureRecognizerRepresentable {
    /// The screen the swipe starts from, which decides the direction it goes.
    var from: ProjectMode
    var isEnabled = true
    var onBegan: () -> Void
    /// The finger's horizontal translation since the swipe began.
    var onChanged: (CGFloat) -> Void
    /// The final translation and the finger's horizontal velocity in points per second.
    var onEnded: (CGFloat, CGFloat) -> Void

    /// The strip along the window's left edge left to the system's back swipe.
    static let edgeInset: CGFloat = 28

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.from = from
        // Not `isEnabled`: the back swipes wait for this recognizer, so it stays in play and declines instead.
        context.coordinator.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began: onBegan()
        case .changed: onChanged(translation)
        case .ended: onEnded(translation, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: onEnded(translation, 0)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var from: ProjectMode = .agent
        var isEnabled = true
        /// The navigation controller whose back swipes wait for this recognizer.
        private weak var linkedNavigation: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            let dx = abs(velocity.x) > 1 ? velocity.x : translation.x
            let dy = abs(velocity.x) > 1 ? velocity.y : translation.y
            guard ProjectSwipeGesture.begins(from: from, dx: dx, dy: dy) else { return false }
            // Where the finger went down, in the window.
            if let window = pan.view?.window {
                let start = pan.location(in: window).x - pan.translation(in: window).x
                if start < ProjectSwipeGesture.edgeInset { return false }
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            linkBackSwipes(to: gestureRecognizer)
            var view = touch.view
            while let current = view, current !== gestureRecognizer.view {
                if current is UITextView || current is UITextField || current is UISlider { return false }
                if let scroll = current as? UIScrollView,
                   scroll.contentSize.width > scroll.bounds.width - scroll.adjustedContentInset.left
                       - scroll.adjustedContentInset.right + 0.5 {
                    return false
                }
                view = current.superview
            }
            return true
        }

        /// Makes the navigation controller's back swipes, the edge one and iOS 26's full-width one, wait for this
        /// recognizer to fail. It fails at once for a drag it does not take: one away from the other screen, or one
        /// that starts at the edge.
        private func linkBackSwipes(to recognizer: UIGestureRecognizer) {
            guard let navigation = navigationController(of: recognizer.view), navigation !== linkedNavigation
            else { return }
            linkedNavigation = navigation
            navigation.interactiveContentPopGestureRecognizer?.require(toFail: recognizer)
            navigation.interactivePopGestureRecognizer?.require(toFail: recognizer)
        }

        private func navigationController(of view: UIView?) -> UINavigationController? {
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UIViewController, let navigation = controller.navigationController {
                    return navigation
                }
                responder = current.next
            }
            return nil
        }
    }

    /// Whether a drag of `dx` by `dy` starts the swipe from `from`: mostly horizontal, and towards the other screen.
    nonisolated static func begins(from: ProjectMode, dx: CGFloat, dy: CGFloat) -> Bool {
        guard abs(dx) > abs(dy) * 1.2 else { return false }
        return from == .agent ? dx < 0 : dx > 0
    }
}
