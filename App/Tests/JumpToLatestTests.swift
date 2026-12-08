import CoreGraphics
import Testing

@testable import Multica

@MainActor
@Suite("Jump to latest")
struct JumpToLatestTests {
    /// The button's height and the spacing above the composer: how far showing
    /// or hiding it can move the scroll position, in either direction.
    let buttonSpace: CGFloat = 48

    @Test func showingOrHidingTheButtonNeverFlipsItBack() {
        for distance in stride(from: CGFloat(-100), through: 500, by: 1) {
            for shift in stride(from: -buttonSpace, through: buttonSpace, by: 4) {
                if IssueDetailView.showsJumpToLatest(distance: distance, showing: false) {
                    #expect(IssueDetailView.showsJumpToLatest(distance: distance + shift, showing: true))
                }
                if !IssueDetailView.showsJumpToLatest(distance: distance, showing: true) {
                    #expect(!IssueDetailView.showsJumpToLatest(distance: distance + shift, showing: false))
                }
            }
        }
    }

    @Test func showsAwayFromTheEndAndHidesNearIt() {
        #expect(IssueDetailView.showsJumpToLatest(distance: 600, showing: false))
        #expect(!IssueDetailView.showsJumpToLatest(distance: 40, showing: true))
        #expect(!IssueDetailView.showsJumpToLatest(distance: 0, showing: false))
    }
}
