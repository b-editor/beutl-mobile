import CoreGraphics
import Testing
@testable import BeutlMobile

struct ProjectSwitchTransitionTests {
    // A 402 × 874 phone with a 16:9 player 378 wide, 12 from each side and 100 from the top.
    let size = CGSize(width: 402, height: 874)
    let player = CGRect(x: 12, y: 100, width: 378, height: 212.625)

    // MARK: Layout

    @Test func usesSideBySideLayoutOnRegularWidthAndFullPreviewQuality() {
        #expect(AgentProjectLayout.isSplit(.regular))
        #expect(!AgentProjectLayout.isSplit(.compact))
        #expect(!AgentProjectLayout.isSplit(nil))
        #expect(AgentProjectLayout.previewQuality(isSplit: true, mode: .agent) == .full)
        #expect(AgentProjectLayout.previewQuality(isSplit: true, mode: .preview) == .full)
        #expect(AgentProjectLayout.previewQuality(isSplit: false, mode: .preview) == .full)
        #expect(AgentProjectLayout.previewQuality(isSplit: false, mode: .agent) == .background)
    }

    // MARK: Progress from translation

    @Test func aLeftwardDragMovesTowardsThePreview() {
        #expect(ProjectSwitchTransition.progress(from: 0, translation: -201, width: 402) == 0.5)
        #expect(ProjectSwitchTransition.progress(from: 1, translation: 100.5, width: 402) == 0.75)
    }

    @Test func progressStaysBetweenTheEnds() {
        #expect(ProjectSwitchTransition.progress(from: 0, translation: 80, width: 402) == 0)
        #expect(ProjectSwitchTransition.progress(from: 1, translation: -80, width: 402) == 1)
        #expect(ProjectSwitchTransition.progress(from: 0.3, translation: -1000, width: 402) == 1)
    }

    @Test func noWidthKeepsTheBase() {
        #expect(ProjectSwitchTransition.progress(from: 0.4, translation: -50, width: 0) == 0.4)
    }

    // MARK: Settling

    @Test func aFlickGoesTheWayItWasFlung() {
        // Barely moved, but fast: 0.5 pt/ms.
        #expect(ProjectSwitchTransition.settledMode(progress: 0.1, velocity: -500) == .preview)
        #expect(ProjectSwitchTransition.settledMode(progress: 0.9, velocity: 500) == .agent)
    }

    @Test func aSlowReleaseSettlesOnTheNearerEnd() {
        // 0.3 pt/ms is under the flick threshold.
        #expect(ProjectSwitchTransition.settledMode(progress: 0.6, velocity: 300) == .preview)
        #expect(ProjectSwitchTransition.settledMode(progress: 0.4, velocity: -300) == .agent)
        #expect(ProjectSwitchTransition.settledMode(progress: 0.5, velocity: 0) == .agent)
        #expect(ProjectSwitchTransition.settledMode(progress: 0.51, velocity: 0) == .preview)
    }

    @Test func theThresholdItselfIsNotAFlick() {
        #expect(ProjectSwitchTransition.settledMode(progress: 0.2, velocity: -400) == .agent)
        #expect(ProjectSwitchTransition.settledMode(progress: 0.8, velocity: 400) == .preview)
    }

    // MARK: Values

    @Test func atZeroThePictureCoversTheScreenBlurredAndCentred() {
        let values = ProjectSwitchTransition.values(progress: 0, size: size, player: player)
        #expect(values.frames.count == 1)
        let frame = values.frames[0]
        // 874 / 212.625 is larger than 402 / 378: the height decides.
        #expect(abs(frame.scale - 874 / 212.625) < 1e-9)
        #expect(frame.offset == CGSize(width: 201 - player.midX, height: 437 - player.midY))
        #expect(frame.blur == 9)
        #expect(frame.saturation == 1.25)
        #expect(frame.cornerRadius == 0)
        #expect(values.scrimOpacity == 1)
        #expect(values.agentOffset == 0)
        #expect(values.agentOpacity == 1)
        #expect(values.previewOffset == 402)
        #expect(abs(values.previewOpacity - 0.4) < 1e-9)
        #expect(values.liveOpacity == 0)
    }

    @Test func halfwayEverythingIsHalfway() {
        let values = ProjectSwitchTransition.values(progress: 0.5, size: size, player: player)
        let frame = values.frames[0]
        #expect(abs(frame.scale - (874 / 212.625 + 1) / 2) < 1e-9)
        #expect(frame.offset == CGSize(width: (201 - player.midX) / 2, height: (437 - player.midY) / 2))
        #expect(frame.blur == 4.5)
        #expect(frame.saturation == 1.125)
        #expect(frame.cornerRadius == 7)
        #expect(values.scrimOpacity == 0.5)
        #expect(values.agentOffset == -201)
        #expect(abs(values.agentOpacity - 0.7) < 1e-9)
        #expect(values.previewOffset == 201)
        #expect(abs(values.previewOpacity - 0.7) < 1e-9)
        #expect(values.liveOpacity == 0)
    }

    @Test func atOneThePictureSitsSharpAtThePlayer() {
        let values = ProjectSwitchTransition.values(progress: 1, size: size, player: player)
        let frame = values.frames[0]
        #expect(frame.scale == 1)
        #expect(frame.offset == .zero)
        #expect(frame.blur == 0)
        #expect(frame.saturation == 1)
        #expect(frame.cornerRadius == ProjectSwitchTransition.playerCornerRadius)
        #expect(values.scrimOpacity == 0)
        #expect(values.agentOffset == -402)
        #expect(abs(values.agentOpacity - 0.4) < 1e-9)
        #expect(values.previewOffset == 0)
        #expect(values.previewOpacity == 1)
        #expect(values.liveOpacity == 1)
    }

    @Test func theLiveVideoFadesInPastNinetyPercent() {
        #expect(ProjectSwitchTransition.values(progress: 0.9, size: size, player: player).liveOpacity == 0)
        let late = ProjectSwitchTransition.values(progress: 0.95, size: size, player: player).liveOpacity
        #expect(abs(late - 0.5) < 1e-9)
    }

    @Test func reduceMotionCrossFadesWithoutSliding() {
        let values = ProjectSwitchTransition.values(progress: 0.5, size: size, player: player, reduceMotion: true)
        #expect(values.agentOffset == 0)
        #expect(values.previewOffset == 0)
        #expect(values.agentOpacity == 0.5)
        #expect(values.previewOpacity == 0.5)
        // The covering picture fades out as the one at the player fades in, neither moving.
        #expect(values.frames.count == 2)
        #expect(values.frames[0].blur == 9)
        #expect(values.frames[0].opacity == 0.5)
        #expect(values.frames[1].scale == 1)
        #expect(values.frames[1].offset == .zero)
        #expect(values.frames[1].opacity == 0.5)
    }

    // MARK: Starting a swipe

    @Test func aSwipeStartsOnlyHorizontallyTowardsTheOtherScreen() {
        #expect(ProjectSwipeGesture.begins(from: .agent, dx: -30, dy: 5))
        #expect(!ProjectSwipeGesture.begins(from: .agent, dx: 30, dy: 5))
        #expect(ProjectSwipeGesture.begins(from: .preview, dx: 30, dy: -5))
        #expect(!ProjectSwipeGesture.begins(from: .preview, dx: -30, dy: 5))
        // Mostly vertical: the conversation's scroll.
        #expect(!ProjectSwipeGesture.begins(from: .agent, dx: -20, dy: 20))
    }
}
