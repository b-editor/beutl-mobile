import CoreGraphics
import Testing
@testable import BeutlMobile

struct ProjectStageLayoutTests {
    // A 402 × 874 phone with the stage 12 pt from each side.
    let width: CGFloat = 378
    let screenHeight: CGFloat = 874

    // MARK: Layout

    @Test func splitsWhenBothPanesFit() {
        // An iPad in landscape beside the sidebar, and a phone held sideways.
        #expect(AgentProjectLayout.isSplit(width: 814))
        #expect(AgentProjectLayout.isSplit(width: 756))
        // A phone held upright, and an iPad in portrait beside the sidebar, put the stage over the conversation.
        #expect(!AgentProjectLayout.isSplit(width: 402))
        #expect(!AgentProjectLayout.isSplit(width: 454))
        #expect(AgentProjectLayout.isSplit(width: AgentProjectLayout.minSplitWidth))
        // The stage shows the picture sharp, so the stream runs at full quality.
        #expect(AgentProjectLayout.previewQuality == .full)
    }

    // MARK: Open stage

    @Test func aWideSceneTakesTheFullWidthAtItsAspectRatio() {
        let height = ProjectStageLayout.regularHeight(width: width, screenHeight: screenHeight, aspectRatio: 16.0 / 9.0)
        #expect(abs(height - 212.625) < 0.001)
    }

    @Test func aTallSceneStopsAtAShareOfTheScreen() {
        let height = ProjectStageLayout.regularHeight(width: width, screenHeight: screenHeight, aspectRatio: 9.0 / 16.0)
        #expect(abs(height - screenHeight * ProjectStageLayout.maxShare) < 0.001)
    }

    @Test func aVeryWideSceneKeepsTheMinimumHeight() {
        let height = ProjectStageLayout.regularHeight(width: width, screenHeight: screenHeight, aspectRatio: 4)
        #expect(height == ProjectStageLayout.minRegularHeight)
    }

    @Test func anUnknownAspectRatioIsSixteenByNine() {
        let unknown = ProjectStageLayout.regularHeight(width: width, screenHeight: screenHeight, aspectRatio: 0)
        let wide = ProjectStageLayout.regularHeight(width: width, screenHeight: screenHeight, aspectRatio: 16.0 / 9.0)
        #expect(unknown == wide)
        #expect(ProjectStageLayout.regularHeight(width: 0, screenHeight: screenHeight, aspectRatio: 1)
            == ProjectStageLayout.minRegularHeight)
    }

    @Test func theFoldedStageIsABar() {
        #expect(ProjectStageLayout.height(.mini, width: width, screenHeight: screenHeight, aspectRatio: 16.0 / 9.0)
            == ProjectStageLayout.miniHeight)
    }

    // MARK: Picture

    @Test func theOpenPictureFillsTheStage() {
        let frame = ProjectStageLayout.pictureFrame(.regular, stageWidth: width, stageHeight: 212, aspectRatio: 1)
        #expect(frame == CGRect(x: 0, y: 0, width: width, height: 212))
    }

    @Test func theFoldedPictureIsABoxAtTheLeadingEdge() {
        let wide = ProjectStageLayout.pictureFrame(.mini, stageWidth: width, stageHeight: 64, aspectRatio: 16.0 / 9.0)
        #expect(wide == CGRect(x: 8, y: 8, width: 85, height: 48))
        // A tall scene sits in a square box; an extra-wide one in a 16:9 box.
        let tall = ProjectStageLayout.pictureFrame(.mini, stageWidth: width, stageHeight: 64, aspectRatio: 9.0 / 16.0)
        #expect(tall.width == 48)
        let cinema = ProjectStageLayout.pictureFrame(.mini, stageWidth: width, stageHeight: 64, aspectRatio: 2.4)
        #expect(cinema.width == 85)
    }

    // MARK: Dragging

    @Test func pushingUpFoldsAndPullingDownOpens() {
        #expect(ProjectStageLayout.size(after: -60, velocity: 0, from: .regular) == .mini)
        #expect(ProjectStageLayout.size(after: 60, velocity: 0, from: .mini) == .regular)
    }

    @Test func aFlickCountsWithoutDistance() {
        #expect(ProjectStageLayout.size(after: -10, velocity: -800, from: .regular) == .mini)
        #expect(ProjectStageLayout.size(after: 10, velocity: 800, from: .mini) == .regular)
    }

    @Test func aSidewaysDragKeepsTheSize() {
        // 100 pt sideways and 40 pt up: more sideways than up, so it never moved the stage.
        #expect(ProjectStageLayout.size(
            after: CGSize(width: 100, height: -40), velocity: CGSize(width: 900, height: -600), from: .regular)
            == .regular)
        #expect(ProjectStageLayout.size(
            after: CGSize(width: 10, height: -60), velocity: .zero, from: .regular) == .mini)
        #expect(ProjectStageLayout.size(
            after: CGSize(width: -5, height: 60), velocity: .zero, from: .mini) == .regular)
    }

    @Test func aShortSlowDragKeepsTheSize() {
        #expect(ProjectStageLayout.size(after: -20, velocity: -100, from: .regular) == .regular)
        #expect(ProjectStageLayout.size(after: 20, velocity: 100, from: .mini) == .mini)
        // Pulling an open stage further down leaves it open.
        #expect(ProjectStageLayout.size(after: 80, velocity: 0, from: .regular) == .regular)
    }
}
