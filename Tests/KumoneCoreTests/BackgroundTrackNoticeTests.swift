import Foundation
import Testing
@testable import KumoneCore

@Suite struct BackgroundTrackNoticeTests {
    @Test(arguments: [false, true])
    func initialAndRepeatedSelectionsStayQuiet(userInitiated: Bool) throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":8}"#.utf8))
        #expect(PlaybackTrackChange(previousID: nil, track: track, userInitiated: userInitiated) == nil)
        #expect(PlaybackTrackChange(previousID: track.id, track: track, userInitiated: userInitiated) == nil)
    }

    @Test(arguments: [false, true])
    func selectionOriginIsPreservedThroughVisibilityAndModeFiltering(userInitiated: Bool) throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":8}"#.utf8))
        let change = try #require(PlaybackTrackChange(previousID: 7, track: track, userInitiated: userInitiated))
        for mode in BackgroundTrackNotice.allCases {
            #expect(!mode.shouldPresent(change, applicationIsActive: true, floatingPlayerIsPresented: false))
            #expect(!mode.shouldPresent(change, applicationIsActive: false, floatingPlayerIsPresented: true))
        }
        #expect(!BackgroundTrackNotice.off.shouldPresent(change, applicationIsActive: false, floatingPlayerIsPresented: false))
        #expect(BackgroundTrackNotice.everyChange.shouldPresent(change, applicationIsActive: false, floatingPlayerIsPresented: false))
        #expect(BackgroundTrackNotice.manualOnly.shouldPresent(change, applicationIsActive: false,
                                                              floatingPlayerIsPresented: false) == userInitiated)
    }
}
