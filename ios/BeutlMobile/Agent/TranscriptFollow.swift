import CoreGraphics

/// Keeps a conversation scrolled to its end while the user stays there.
///
/// SwiftUI's bottom anchor does not hold on its own: rows of a lazy stack are laid out with estimated heights, so when
/// history arrives above the newest turn (the subscription's latest turn comes first, the page of history after it) or
/// rows settle to their real heights, the offset it keeps no longer lands on the end. This follows the end itself: the
/// transcript scrolls back to the end whenever it moved away without the user's doing, and the user leaves or rejoins
/// the end only by scrolling.
struct TranscriptFollow: Equatable {
    /// How far from the end still counts as at the end, in points.
    static let tolerance: CGFloat = 24

    /// Whether the transcript follows its end. A thread opens on its end.
    private(set) var isFollowing = true
    /// Whether the user's finger, or the fling it left, moves the transcript.
    private(set) var isUserScrolling = false

    /// The user started or stopped scrolling.
    mutating func userScrolling(_ scrolling: Bool) {
        isUserScrolling = scrolling
    }

    /// The scroll view's geometry changed; returns whether to scroll to the end.
    ///
    /// - Parameter distanceFromEnd: how far the visible bottom is above the end of the content, insets included.
    mutating func geometryChanged(distanceFromEnd: CGFloat) -> Bool {
        if isUserScrolling {
            // Pulling past the end, as rubber banding does, is at the end too.
            isFollowing = distanceFromEnd <= Self.tolerance
            return false
        }
        // Content that grew, shrank or settled, or a composer that changed height, moved the end away: above the
        // visible bottom, or below it with the offset past the end, which the scroll view leaves until the next drag.
        return isFollowing && abs(distanceFromEnd) > Self.tolerance
    }

    /// How far the visible bottom of a scroll view is above the end of its content.
    static func distanceFromEnd(contentHeight: CGFloat, containerHeight: CGFloat, offset: CGFloat,
                                topInset: CGFloat, bottomInset: CGFloat) -> CGFloat
    {
        // Content shorter than the screen has no end to scroll to; where it rests is the anchor's business.
        guard contentHeight + topInset + bottomInset > containerHeight else { return 0 }
        // The largest offset puts the end of the content just above the bottom inset.
        return contentHeight + bottomInset - containerHeight - offset
    }
}
