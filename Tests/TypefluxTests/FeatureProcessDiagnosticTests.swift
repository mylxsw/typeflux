import Testing
@testable import Typeflux

struct FeatureProcessDiagnosticTests {
    @Test func diagnosticsDistinguishesStandbyFailureAndIdleReclamation() {
        #expect(FeatureProcessState.resolve(role: .chat, enabled: true, live: false, ready: false,
                                            retiring: false, lastStop: nil) == .standby)
        #expect(FeatureProcessState.resolve(role: .chat, enabled: true, live: false, ready: false,
                                            retiring: false, lastStop: .failed) == .failed)
        #expect(FeatureProcessState.resolve(role: .chat, enabled: true, live: false, ready: false,
                                            retiring: false, lastStop: .reclaimed) == .reclaimed)
    }

    @Test func liveDiagnosticTransitionsUseActualProcessAndRetirementState() {
        #expect(FeatureProcessState.resolve(role: .voice, enabled: true, live: true, ready: false,
                                            retiring: false, lastStop: nil) == .starting)
        #expect(FeatureProcessState.resolve(role: .voice, enabled: true, live: true, ready: true,
                                            retiring: false, lastStop: nil) == .running)
        #expect(FeatureProcessState.resolve(role: .voice, enabled: false, live: true, ready: true,
                                            retiring: false, lastStop: nil) == .retiring)
        #expect(FeatureProcessState.resolve(role: .voice, enabled: false, live: false, ready: false,
                                            retiring: true, lastStop: .standby) == .disabled)
        #expect(FeatureProcessState.resolve(role: .background, enabled: false, live: true, ready: true,
                                            retiring: false, lastStop: nil) == .shared)
    }
}
