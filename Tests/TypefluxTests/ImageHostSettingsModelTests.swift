@testable import Typeflux
import XCTest

@MainActor
final class ImageHostSettingsModelTests: XCTestCase {
    private var secrets = InMemoryImageHostSecrets()

    private func makeModel(_ transport: FakeImageHostTransport = FakeImageHostTransport())
        -> (ImageHostSettingsModel, ImageHostSettingsStore) {
        secrets = InMemoryImageHostSecrets()
        let store = ImageHostSettingsStore(defaults: ImageHostFixtures.defaults(), secrets: secrets)
        return (ImageHostSettingsModel(store: store, client: ImageHostClient(transport: transport)), store)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0 ..< 400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func testAddingAHostValidatesAndSavesTheSecretSeparately() throws {
        let (model, store) = makeModel()
        model.add(.minio)
        var draft = try XCTUnwrap(model.draft)
        XCTAssertTrue(draft.isNew)
        XCTAssertTrue(draft.makeDefault, "the first host becomes the default")
        XCTAssertEqual(Set(draft.problems), [.bucket, .accessKeyID, .secret])
        XCTAssertFalse(model.saveDraft())

        draft.host.bucket = " shots "
        draft.host.accessKeyID = "minioadmin "
        draft.host.endpoint = "http://127.0.0.1:9000/"
        draft.host.pathTemplate = " "
        draft.secret = "s3cret"
        model.draft = draft
        XCTAssertTrue(model.saveDraft())
        XCTAssertNil(model.draft)
        let saved = try XCTUnwrap(model.settings.hosts.first)
        XCTAssertEqual(saved.bucket, "shots")
        XCTAssertEqual(saved.accessKeyID, "minioadmin")
        XCTAssertEqual(saved.endpoint, "http://127.0.0.1:9000")
        XCTAssertEqual(saved.pathTemplate, ImageHost.defaultPathTemplate)
        XCTAssertEqual(model.settings.defaultHostID, saved.id)
        XCTAssertEqual(store.secret(for: saved.id), "s3cret")
    }

    func testEditingKeepsTheStoredSecretWhenLeftEmpty() throws {
        let (model, store) = makeModel()
        let host = ImageHostFixtures.minio()
        store.update { $0.save(host) }
        store.setSecret("abcd1234", for: host.id)
        model.reload()
        model.edit(host.id)
        var draft = try XCTUnwrap(model.draft)
        XCTAssertFalse(draft.isNew)
        XCTAssertEqual(draft.storedSecretSuffix, "1234")
        XCTAssertTrue(draft.canSave)
        draft.host.name = "Renamed"
        model.draft = draft
        XCTAssertTrue(model.saveDraft())
        XCTAssertEqual(model.settings.hosts.map(\.name), ["Renamed"])
        XCTAssertEqual(store.secret(for: host.id), "abcd1234")
        model.edit(UUID())
        XCTAssertNil(model.draft)
    }

    func testProviderChangeFillsDefaultsButKeepsTypedValues() {
        var draft = ImageHostDraft(host: ImageHost(name: "Cloudflare R2", provider: .r2, bucket: "", accessKeyID: ""),
                                   isNew: true, makeDefault: false)
        draft.apply(.oss)
        XCTAssertEqual(draft.host.provider, .oss)
        XCTAssertEqual(draft.host.endpoint, ImageHostProvider.oss.preset.endpoint)
        XCTAssertEqual(draft.host.region, "cn-hangzhou")
        XCTAssertTrue(draft.host.setsPublicReadACL)
        XCTAssertFalse(draft.host.usesPathStyle)
        XCTAssertEqual(draft.host.name, ImageHostProvider.oss.displayName)
        draft.host.endpoint = "https://custom.example.com"
        draft.host.name = "Mine"
        draft.apply(.minio)
        XCTAssertEqual(draft.host.endpoint, "https://custom.example.com")
        XCTAssertEqual(draft.host.name, "Mine")
        XCTAssertTrue(draft.host.usesPathStyle)
        draft.host.endpoint = "not a url"
        XCTAssertTrue(draft.problems.contains(.endpoint))
        XCTAssertTrue(draft.showsEndpointError)
        draft.host.endpoint = ""
        XCTAssertFalse(draft.showsEndpointError, "an empty field is only required, not wrong")

        draft.apply(.r2)
        XCTAssertEqual(draft.host.endpoint, ImageHostProvider.r2.preset.endpoint)
        XCTAssertTrue(draft.problems.contains(.endpoint), "the <account-id> template is not a valid endpoint")
        XCTAssertFalse(draft.canSave)
        XCTAssertFalse(draft.showsEndpointError, "the untouched template is not flagged")
        draft.host.endpoint = "https://abc123.r2.cloudflarestorage.com"
        XCTAssertFalse(draft.problems.contains(.endpoint))
        XCTAssertFalse(draft.showsEndpointError)
    }

    func testDuplicateDefaultAndDelete() throws {
        let (model, store) = makeModel()
        let host = ImageHostFixtures.minio(name: "A")
        store.update { $0.save(host) }
        store.setSecret("secret", for: host.id)
        model.reload()
        model.duplicate(host.id)
        let copy = try XCTUnwrap(model.draft)
        XCTAssertNotEqual(copy.host.id, host.id)
        XCTAssertEqual(copy.secret, "secret")
        XCTAssertFalse(copy.makeDefault)
        XCTAssertTrue(model.saveDraft())
        XCTAssertEqual(model.settings.hosts.count, 2)
        let copyID = model.settings.hosts[1].id
        model.setDefault(copyID)
        XCTAssertEqual(model.settings.defaultHostID, copyID)

        model.confirmDelete(copyID)
        XCTAssertEqual(model.pendingDeletion?.id, copyID)
        model.delete(copyID)
        XCTAssertNil(model.pendingDeletion)
        XCTAssertEqual(model.settings.defaultHostID, host.id)
        XCTAssertNil(store.secret(for: copyID))
        model.duplicate(UUID())
        XCTAssertNil(model.draft)
    }

    func testUploadOptions() {
        let (model, store) = makeModel()
        model.setCopyFormat(.html)
        model.setImageFormat(.jpeg)
        model.setKeepsLocalCopy(true)
        XCTAssertEqual(store.settings.copyFormat, .html)
        XCTAssertEqual(model.settings.imageFormat, .jpeg)
        XCTAssertTrue(model.settings.keepsLocalCopy)
    }

    func testDraftConnectionTest() async throws {
        let transport = FakeImageHostTransport()
        let (model, _) = makeModel(transport)
        model.add(.minio)
        model.draft?.host.bucket = "shots"
        model.draft?.host.accessKeyID = "minioadmin"
        model.draft?.secret = "secret"
        model.testDraft()
        XCTAssertEqual(model.draftTest, .testing)
        await settle { model.draftTest != .testing }
        guard case .succeeded = model.draftTest else { return XCTFail("\(model.draftTest)") }
        XCTAssertEqual(transport.requests.map(\.request.httpMethod), ["PUT", "GET", "DELETE"])
        XCTAssertTrue(model.saveDraft())
        XCTAssertEqual(model.settings.hosts.first?.lastCheck?.succeeded, true)
        XCTAssertEqual(model.draftTest, .idle)
    }

    func testRowTestsRecordTheResult() async throws {
        let transport = FakeImageHostTransport { _ in (403, Data("<Code>AccessDenied</Code>".utf8)) }
        let (model, store) = makeModel(transport)
        let host = ImageHostFixtures.minio()
        store.update { $0.save(host) }
        model.reload()
        model.test(host.id)
        XCTAssertEqual(model.rowTests[host.id], .failed(ImageHostError.missingSecret.message))
        store.setSecret("secret", for: host.id)
        model.test(host.id)
        XCTAssertEqual(model.rowTests[host.id], .testing)
        await settle { model.rowTests[host.id] != .testing }
        XCTAssertEqual(model.rowTests[host.id], .failed(ImageHostError.accessDenied.message))
        XCTAssertEqual(model.settings.hosts.first?.lastCheck?.succeeded, false)
        model.test(UUID())
        model.cancelDraft()
    }
}
