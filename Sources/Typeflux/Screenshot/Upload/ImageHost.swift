import Foundation

/// An S3-compatible object storage service a screenshot can be uploaded to.
enum ImageHostProvider: String, Codable, CaseIterable, Sendable {
    // The raw values are stored in settings; r2, s3 and b2 are the services' own short names.
    // swiftlint:disable:next identifier_name
    case r2, s3, oss, cos, qiniu, minio, b2, custom

    /// The values a new host of this provider starts with.
    struct Preset: Equatable, Sendable {
        var endpoint: String
        var region: String
        var usesPathStyle: Bool
        var setsPublicReadACL: Bool
    }

    var preset: Preset {
        switch self {
        case .r2:
            Preset(endpoint: "https://<account-id>.r2.cloudflarestorage.com", region: "auto",
                   usesPathStyle: true, setsPublicReadACL: false)
        case .s3:
            Preset(endpoint: "https://s3.us-east-1.amazonaws.com", region: "us-east-1",
                   usesPathStyle: false, setsPublicReadACL: false)
        case .oss:
            Preset(endpoint: "https://oss-cn-hangzhou.aliyuncs.com", region: "cn-hangzhou",
                   usesPathStyle: false, setsPublicReadACL: true)
        case .cos:
            Preset(endpoint: "https://cos.ap-shanghai.myqcloud.com", region: "ap-shanghai",
                   usesPathStyle: false, setsPublicReadACL: true)
        case .qiniu:
            Preset(endpoint: "https://s3.cn-east-1.qiniucs.com", region: "cn-east-1",
                   usesPathStyle: false, setsPublicReadACL: false)
        case .minio:
            Preset(endpoint: "http://127.0.0.1:9000", region: "us-east-1",
                   usesPathStyle: true, setsPublicReadACL: false)
        case .b2:
            Preset(endpoint: "https://s3.us-west-004.backblazeb2.com", region: "us-west-004",
                   usesPathStyle: false, setsPublicReadACL: false)
        case .custom:
            Preset(endpoint: "", region: "us-east-1", usesPathStyle: true, setsPublicReadACL: false)
        }
    }

    var displayName: String {
        switch self {
        case .r2: "Cloudflare R2"
        case .s3: "Amazon S3"
        case .minio: "MinIO"
        case .b2: "Backblaze B2"
        case .oss, .cos, .qiniu, .custom: L("imageHost.provider.\(rawValue)")
        }
    }

    /// The two or three letters on the provider's badge.
    var badge: String {
        switch self {
        case .r2: "R2"
        case .s3: "S3"
        case .oss: "OSS"
        case .cos: "COS"
        case .qiniu: "七牛"
        case .minio: "Mi"
        case .b2: "B2"
        case .custom: "S3"
        }
    }

    /// The badge colour as 0xRRGGBB.
    var tint: UInt32 {
        switch self {
        case .r2: 0xF38020
        case .s3: 0xE7A33E
        case .oss: 0xFF6A00
        case .cos: 0x1E6FFF
        case .qiniu: 0x08A1E8
        case .minio: 0xC72C48
        case .b2: 0xD9272E
        case .custom: 0x6B7280
        }
    }
}

/// How the link to an uploaded image is written onto the clipboard.
enum UploadLinkFormat: String, Codable, CaseIterable, Sendable {
    case url, markdown, html

    func text(for url: String, alt: String = "") -> String {
        switch self {
        case .url: url
        case .markdown: "![\(alt.replacingOccurrences(of: "]", with: ""))](\(url))"
        case .html: "<img src=\"\(Self.attribute(url))\" alt=\"\(Self.attribute(alt))\">"
        }
    }

    var title: String { L("imageHost.format.\(rawValue)") }

    /// The next format, for a control that cycles through them.
    var next: UploadLinkFormat {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    private static func attribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// The encoding of the uploaded file.
enum UploadImageFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg

    var fileExtension: String { self == .png ? "png" : "jpg" }
    var contentType: String { self == .png ? "image/png" : "image/jpeg" }
}

/// One configured image host. The secret access key is not part of it: it lives in the Keychain.
struct ImageHost: Codable, Identifiable, Equatable, Sendable {
    enum LinkKind: String, Codable, CaseIterable, Sendable {
        /// A plain link to a publicly readable bucket, optionally on a custom domain.
        case `public`
        /// A signed link to a private bucket that stops working after `presignExpiry`.
        case presigned
    }

    /// The outcome of the last test or upload, shown next to the host in Settings.
    struct Check: Codable, Equatable, Sendable {
        var succeeded: Bool
        var date: Date
    }

    static let defaultPathTemplate = "screenshots/{yyyy}/{MM}/{random}.{ext}"
    static let defaultCacheControl = "public, max-age=31536000"
    /// SigV4 presigned links are valid for at most seven days.
    static let presignExpiryChoices: [TimeInterval] = [3600, 86400, 604_800]

    var id = UUID()
    var name: String
    var provider: ImageHostProvider
    var endpoint: String
    var region: String
    var bucket: String
    var accessKeyID: String
    var linkKind: LinkKind = .public
    var customDomain = ""
    var presignExpiry: TimeInterval = 604_800
    var pathTemplate = ImageHost.defaultPathTemplate
    var usesPathStyle: Bool
    var setsPublicReadACL: Bool
    var cacheControl = ImageHost.defaultCacheControl
    var lastCheck: Check?
    var lastUsed: Date?

    init(id: UUID = UUID(), name: String, provider: ImageHostProvider, endpoint: String? = nil, region: String? = nil,
         bucket: String, accessKeyID: String, linkKind: LinkKind = .public, customDomain: String = "",
         presignExpiry: TimeInterval = 604_800, pathTemplate: String = ImageHost.defaultPathTemplate,
         usesPathStyle: Bool? = nil, setsPublicReadACL: Bool? = nil, cacheControl: String = ImageHost.defaultCacheControl) {
        let preset = provider.preset
        self.id = id
        self.name = name
        self.provider = provider
        self.endpoint = endpoint ?? preset.endpoint
        self.region = region ?? preset.region
        self.bucket = bucket
        self.accessKeyID = accessKeyID
        self.linkKind = linkKind
        self.customDomain = customDomain
        self.presignExpiry = presignExpiry
        self.pathTemplate = pathTemplate
        self.usesPathStyle = usesPathStyle ?? preset.usesPathStyle
        self.setsPublicReadACL = setsPublicReadACL ?? preset.setsPublicReadACL
        self.cacheControl = cacheControl
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let provider = (try? container.decode(ImageHostProvider.self, forKey: .provider)) ?? .custom
        let preset = provider.preset
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.provider = provider
        endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? preset.endpoint
        region = try container.decodeIfPresent(String.self, forKey: .region) ?? preset.region
        bucket = try container.decodeIfPresent(String.self, forKey: .bucket) ?? ""
        accessKeyID = try container.decodeIfPresent(String.self, forKey: .accessKeyID) ?? ""
        linkKind = (try? container.decode(LinkKind.self, forKey: .linkKind)) ?? .public
        customDomain = try container.decodeIfPresent(String.self, forKey: .customDomain) ?? ""
        presignExpiry = try container.decodeIfPresent(TimeInterval.self, forKey: .presignExpiry) ?? 604_800
        pathTemplate = try container.decodeIfPresent(String.self, forKey: .pathTemplate) ?? Self.defaultPathTemplate
        usesPathStyle = try container.decodeIfPresent(Bool.self, forKey: .usesPathStyle) ?? preset.usesPathStyle
        setsPublicReadACL = try container.decodeIfPresent(Bool.self, forKey: .setsPublicReadACL)
            ?? preset.setsPublicReadACL
        cacheControl = try container.decodeIfPresent(String.self, forKey: .cacheControl) ?? Self.defaultCacheControl
        lastCheck = try container.decodeIfPresent(Check.self, forKey: .lastCheck)
        lastUsed = try container.decodeIfPresent(Date.self, forKey: .lastUsed)
    }

    /// The name shown in menus; falls back to the provider when the user left it empty.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.displayName : trimmed
    }

    /// "Cloudflare R2 · blog-assets".
    var summary: String { "\(provider.displayName) · \(bucket)" }

    /// The address shown under the name: the custom domain when links use one, otherwise the endpoint.
    var addressSummary: String {
        let domain = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        return linkKind == .public && !domain.isEmpty ? domain : endpoint
    }
}

/// Everything Settings → Screenshot → Image hosts stores, except the secrets.
struct ImageHostSettings: Codable, Equatable, Sendable {
    var hosts: [ImageHost] = []
    var defaultHostID: UUID?
    var copyFormat: UploadLinkFormat = .markdown
    var imageFormat: UploadImageFormat = .png
    var keepsLocalCopy = false

    init(hosts: [ImageHost] = [], defaultHostID: UUID? = nil, copyFormat: UploadLinkFormat = .markdown,
         imageFormat: UploadImageFormat = .png, keepsLocalCopy: Bool = false) {
        self.hosts = hosts
        self.defaultHostID = defaultHostID
        self.copyFormat = copyFormat
        self.imageFormat = imageFormat
        self.keepsLocalCopy = keepsLocalCopy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // One unreadable host must not lose the others.
        hosts = (try? container.decode([FailableHost].self, forKey: .hosts))?.compactMap(\.host) ?? []
        defaultHostID = try? container.decodeIfPresent(UUID.self, forKey: .defaultHostID)
        copyFormat = (try? container.decode(UploadLinkFormat.self, forKey: .copyFormat)) ?? .markdown
        imageFormat = (try? container.decode(UploadImageFormat.self, forKey: .imageFormat)) ?? .png
        keepsLocalCopy = (try? container.decode(Bool.self, forKey: .keepsLocalCopy)) ?? false
    }

    private struct FailableHost: Decodable {
        let host: ImageHost?
        init(from decoder: Decoder) throws { host = try? ImageHost(from: decoder) }
    }

    /// The host uploads go to when none is picked: the chosen default, else the first one.
    var defaultHost: ImageHost? {
        hosts.first { $0.id == defaultHostID } ?? hosts.first
    }

    func host(_ id: UUID?) -> ImageHost? {
        guard let id else { return defaultHost }
        return hosts.first { $0.id == id }
    }

    /// Adds or replaces a host. The first host, or one marked `makeDefault`, becomes the default.
    mutating func save(_ host: ImageHost, makeDefault: Bool = false) {
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        if makeDefault || defaultHost == nil || !hosts.contains(where: { $0.id == defaultHostID }) {
            defaultHostID = makeDefault ? host.id : (defaultHostID.flatMap { id in hosts.first { $0.id == id }?.id }
                ?? hosts.first?.id)
        }
    }

    /// Removes a host; when it was the default, the first remaining host takes over.
    mutating func remove(_ id: UUID) {
        hosts.removeAll { $0.id == id }
        if defaultHostID == id || !hosts.contains(where: { $0.id == defaultHostID }) {
            defaultHostID = hosts.first?.id
        }
    }

    mutating func record(_ check: ImageHost.Check, for id: UUID, used: Bool) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].lastCheck = check
        if used, check.succeeded { hosts[index].lastUsed = check.date }
    }
}
