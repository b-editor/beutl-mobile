import CoreGraphics
import Testing
@testable import BeutlMobile

struct TranscriptFollowTests {
    /// Feeds distances from the end in order; whether each sends the transcript back to its end.
    private func scrolls(_ follow: inout TranscriptFollow, _ distances: [CGFloat]) -> [Bool] {
        distances.map { follow.geometryChanged(distanceFromEnd: $0) }
    }

    @Test func goesBackToTheEndWhenHistoryComesInAbove() {
        var follow = TranscriptFollow()
        // The page of history lands above the latest turn, and the anchor keeps an offset short of the new end.
        let result = scrolls(&follow, [0, 140, 0])
        #expect(result == [false, true, false])
    }

    @Test func goesBackToTheEndWhenRowsSettleShorterThanEstimated() {
        var follow = TranscriptFollow()
        // The offset is left past the end, as on the device: the last reply mid-screen.
        let result = scrolls(&follow, [-380])
        #expect(result == [true])
    }

    @Test func toleratesASmallGap() {
        var follow = TranscriptFollow()
        let result = scrolls(&follow, [TranscriptFollow.tolerance, -TranscriptFollow.tolerance])
        #expect(result == [false, false])
    }

    @Test func leavesAUserWhoScrolledUpWhereTheyAre() {
        var follow = TranscriptFollow()
        follow.userScrolling(true)
        let dragged = scrolls(&follow, [200, 600])
        follow.userScrolling(false)
        // Live events and earlier pages change the content; the reading position stays.
        let changed = scrolls(&follow, [900, 300])
        #expect(dragged == [false, false])
        #expect(changed == [false, false])
        #expect(!follow.isFollowing)
    }

    @Test func followsAgainWhenTheUserScrollsBackToTheEnd() {
        var follow = TranscriptFollow()
        follow.userScrolling(true)
        // Up, then a fling that overshoots the end and settles on it.
        _ = scrolls(&follow, [600, -30, 0])
        follow.userScrolling(false)
        let result = scrolls(&follow, [200])
        #expect(follow.isFollowing)
        #expect(result == [true])
    }

    @Test func measuresTheDistanceAboveTheBottomInset() {
        // 2000 pt of content in an 874 pt screen under a 100 pt composer: the end rests at offset 1226.
        let distance = { (offset: CGFloat) in
            TranscriptFollow.distanceFromEnd(
                contentHeight: 2000, containerHeight: 874, offset: offset, topInset: 120, bottomInset: 100)
        }
        #expect(distance(1226) == 0)
        #expect(distance(1000) == 226)
        #expect(distance(1500) == -274)
        // Content shorter than the screen has no end to scroll to.
        #expect(TranscriptFollow.distanceFromEnd(
            contentHeight: 300, containerHeight: 874, offset: -120, topInset: 120, bottomInset: 100) == 0)
    }
}
