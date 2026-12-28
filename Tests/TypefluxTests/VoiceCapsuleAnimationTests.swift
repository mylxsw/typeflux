import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
struct VoiceCapsuleAnimationTests {
    @Test @MainActor
    func animationRequiresPresentationAndRespectsReducedMotion() {
        for phase: VoiceCapsulePhase in [.listening(handsFree: false), .listening(handsFree: true), .processing, .failure] {
            for presented in [false, true] {
                for reducedMotion in [false, true] {
                    #expect(VoiceCapsuleOrb.animates(phase: phase, isPresented: presented, reduceMotion: reducedMotion)
                        == (presented && !reducedMotion && phase != .failure))
                }
            }
        }
        var environment = EnvironmentValues()
        #expect(environment.overlayAnimationsActive)
        environment.overlayAnimationsActive = false
        #expect(!environment.overlayAnimationsActive)
    }
}
