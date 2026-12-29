import Testing
@testable import Typeflux

@Suite("Component gallery entry points", .serialized, .exclusiveUIState)
@MainActor
struct ComponentGalleryEntryTests {
    @Test func testBuildsExposeTheGallery() {
        // `swift test` builds debug, and `make run` passes -DDEBUG, so developer builds always offer it.
        #expect(ComponentGalleryAccess.isDebugBuild)
    }
}
