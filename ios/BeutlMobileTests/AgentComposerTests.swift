import CoreGraphics
import Testing
@testable import BeutlMobile

/// The composer's form from the measured text, the capsule field's width, and what the model control says.
struct AgentComposerTests {
    private static let line: CGFloat = 22

    @Test func emptyTextIsACapsule() {
        #expect(AgentComposerForm.form(text: "", textHeight: Self.line, lineHeight: Self.line) == .capsule)
    }

    @Test func oneMeasuredLineIsACapsule() {
        #expect(AgentComposerForm.form(text: "Cut the intro", textHeight: Self.line, lineHeight: Self.line) == .capsule)
    }

    @Test func wrappedTextIsACard() {
        #expect(AgentComposerForm.form(text: "A long request", textHeight: Self.line * 2, lineHeight: Self.line) == .card)
    }

    @Test func typedNewlinesMakeACardWhateverTheMeasure() {
        #expect(AgentComposerForm.form(text: "One\nTwo", textHeight: Self.line, lineHeight: Self.line) == .card)
        #expect(AgentComposerForm.form(text: "Trailing\n", textHeight: 0, lineHeight: 0) == .card)
    }

    @Test func notYetMeasuredTextIsACapsule() {
        #expect(AgentComposerForm.form(text: "Hello", textHeight: 0, lineHeight: 0) == .capsule)
    }

    @Test func lineCountRoundsTheMeasuredHeight() {
        #expect(AgentComposerForm.lineCount(height: 21.5, lineHeight: Self.line) == 1)
        #expect(AgentComposerForm.lineCount(height: 44.3, lineHeight: Self.line) == 2)
        #expect(AgentComposerForm.lineCount(height: 66, lineHeight: Self.line) == 3)
        #expect(AgentComposerForm.lineCount(height: 10, lineHeight: 0) == 1)
    }

    @Test func capsuleFieldTakesWhatTheButtonsLeave() {
        let width = AgentComposerLayout.capsuleFieldWidth(
            width: 369, addWidth: 44, modelWidth: 54, dictateWidth: 44, sendWidth: 44)
        let expected: CGFloat = 369 - 4 - 44 - 4 - 54 - 44 - 44
        #expect(width == expected)
        let withoutModel = AgentComposerLayout.capsuleFieldWidth(
            width: 369, addWidth: 44, modelWidth: 0, dictateWidth: 44, sendWidth: 44)
        let expectedWithoutModel: CGFloat = 369 - 4 - 44 - 4 - 4 - 44 - 44
        #expect(withoutModel == expectedWithoutModel)
        #expect(AgentComposerLayout.capsuleFieldWidth(
            width: 100, addWidth: 44, modelWidth: 54, dictateWidth: 44, sendWidth: 44) == 0)
    }

    @Test func modelLabelNamesTheModelAndItsEffort() throws {
        let label = try #require(AgentModelLabel(name: "Claude Opus 5.5", effort: "medium"))
        #expect(label.name == "Claude Opus 5.5")
        #expect(label.effort == AgentEffort.label("medium"))
        #expect(label.accessibilityValue == "Claude Opus 5.5, \(AgentEffort.label("medium"))")
    }

    @Test func modelLabelWithoutEffortShowsTheNameAlone() throws {
        let label = try #require(AgentModelLabel(name: "Claude Haiku 5.5", effort: nil))
        #expect(label.effort == nil)
        #expect(label.accessibilityValue == "Claude Haiku 5.5")
    }

    @Test func noModelNoLabel() {
        #expect(AgentModelLabel(name: nil, effort: "high") == nil)
        #expect(AgentModelLabel(name: "  ", effort: nil) == nil)
    }

    @Test func providersHaveTheirOwnMarks() {
        #expect(AgentProviderMark.symbol("claude") != AgentProviderMark.symbol("codex"))
        #expect(AgentProviderMark.symbol("Claude-Code") == AgentProviderMark.symbol("claude"))
        #expect(AgentProviderMark.symbol(nil) == AgentProviderMark.symbol("unknown"))
    }
}
