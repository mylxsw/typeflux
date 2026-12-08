# 截图上传到图床（GUL-763）

> 状态：设计稿，待确认。配套可交互设计稿：`docs/design/screenshot-image-hosting.html`（浏览器直接打开；`?s=<id>` 打开某一屏，`?solo=<id>` 只显示一屏，`?light=1` 浅色，`?nonew=1` 隐藏「新」标记）。截图在 `docs/design/screenshot-image-hosting/`。
>
> 这一阶段只出设计，不改代码。

## 0. 一页结论

截图编辑器多一个**上传**按钮（U）。点了以后编辑器立刻关闭，图片在后台传到 S3 兼容的对象存储；成功后链接按设定的格式（URL / Markdown / HTML）写进系统剪贴板，同时作为一条**已上传图片**记录出现在剪贴板应用里。图床在 超级搜索 › 截图录屏 里管理，可以配**多个**，选一个做默认。

| 需求 | 方案 |
|---|---|
| 支持多个 S3 图床 | 设置里一个图床列表，每个图床一套 Endpoint / Bucket / 密钥 / 链接规则；一个默认。上传按钮是分体按钮：点图标传默认图床，点小箭头（或 ⇧U）选其它图床 |
| 上传后 URL 进剪贴板 | 写入系统剪贴板，格式可选 URL / Markdown / HTML；提示条里可以换格式再复制 |
| URL 出现在剪贴板应用 | 新的条目类型「已上传图片」：缩略图 + 链接 + 图床名；粘贴得到链接文本，右键换格式、复制原图、打开链接；归在「截图」标签里，不单独设标签 |

**建议分 2 个 PR**：U1 图床设置 + 上传 + 剪贴板写入（可以单独用）→ U2 剪贴板应用的「已上传图片」条目、筛选、换格式复制。

## 1. 截图编辑器（截图 `editor` `picker` `sensitive` `empty`）

- **位置**：保存右边，和贴图、保存一组。用分体按钮：左边 `icloud.and.arrow.up` 图标 = 上传到默认图床；右边小箭头 = 选择图床菜单。悬停提示「上传到『博客图床』 U · 选择图床 ⇧U」。
- **快捷键**：U 上传到默认图床，⇧U 打开选择菜单（U 目前没有被工具占用）。和其它单键一样，只在没有输入文字时生效。
- **选择图床菜单**：列出所有图床（服务商图标、名称、服务商 · Bucket；上次测试失败的标红），默认图床标「默认」；数字键 1–9 直接选；底部「复制格式：Markdown」点一下循环切换（改的是全局设置），「管理图床…」打开设置。在菜单里选图床**只用这一次**，不改默认图床。
- **敏感信息提醒**：上传后链接可能被任何人打开。如果敏感信息检测（`ScreenshotSensitiveInfoController`）还有**没打码**的命中，先弹一个确认：列出命中的类型和内容（手机号部分遮住），「全部打码并上传」直接把命中的地方按马赛克打码再上传，或者「仍然上传」。没有命中时不出现，也不影响复制和保存。
- **没配置图床**：按钮照常显示；点了弹出引导「还没有配置图床」，「添加图床…」直接打开设置里的添加表单。
- **长图编辑器**和**贴图浮窗**的工具条也加「上传」，行为一样。

## 2. 上传过程（截图 `uploading` `uploaded` `failed-pick`）

- 和复制、保存一样，点上传后**编辑器立刻关闭**，不打断手上的事。导出图片（含标注、打码）后交给后台上传。
- 进度显示在屏幕底部的提示条里（沿用 `ScreenshotToastController` 的位置，鼠标所在屏幕底部居中），比现在的提示条大一号：缩略图、「正在上传到『博客图床』」、服务商 · Bucket · 尺寸 · 进度 / 大小、进度条、取消。
- **成功**：
  - 剪贴板写入链接（按设置的格式），同时剪贴板应用记录一条「已上传图片」。
  - 提示条显示「已上传到『博客图床』，Markdown 已复制」、链接内容、格式切换（URL / Markdown / HTML，点了立刻重新写剪贴板）、「打开」。
  - 私有 Bucket（预签名链接）额外提示「链接 7 天后失效」。
  - 6 秒后自动收起；鼠标悬停时不收起。
- **失败**：
  - 提示条**不自动收起**，剪贴板**不改动**，图片保留在提示条里直到处理。
  - 把 S3 错误翻成人话：`403 AccessDenied` → 没有写入权限；`SignatureDoesNotMatch` → Secret 错或 Region 不对；`NoSuchBucket`；超时 / 网络断开；证书错误。
  - 动作：重试、换一个图床（弹出同样的选择菜单）、保存到本地、图床设置。
- 同时上传多张时，提示条按顺序叠放，最多 3 个。上传失败、取消都记日志（不含密钥和签名）。

## 3. 设置（截图 `settings` `settings-menu` `edit` `edit-ok` `edit-adv` `edit-fail`）

### 3.1 图床列表

放在 超级搜索 › 截图录屏 页，「截图」「录屏」两组下面，新的一组「图床」：

- 每行：服务商图标、名称、「默认」标记、预签名标记；下面一行 服务商 · Bucket · 域名（没配域名时显示 Endpoint）；右侧连接状态（最近一次测试 / 上传的结果）和最近使用时间；⋯ 菜单：设为默认、测试连接、编辑…、复制一份、删除…。
- 最下面「添加图床…」。第一个添加的图床自动成为默认；删除默认图床时，列表第一个接任。
- 另一组「上传后」：
  - 复制到剪贴板的格式：URL / Markdown `![](…)` / HTML `<img>`，默认 Markdown。
  - 上传的图片格式：PNG / JPEG（质量 85%），默认 PNG。
  - 同时保存到本地：默认关。

### 3.2 添加 / 编辑图床

一个 sheet。先选服务商，自动填 Endpoint、Region、Path-style、ACL 的默认值：

| 服务商 | Endpoint 模板 | Region | Path-style | 公开读 ACL |
|---|---|---|---|---|
| Cloudflare R2 | `https://<account-id>.r2.cloudflarestorage.com` | `auto` | 开 | 关（R2 不支持 ACL，用公开域名） |
| Amazon S3 | `https://s3.<region>.amazonaws.com` | `us-east-1` | 关 | 关（默认禁用 ACL） |
| 阿里云 OSS | `https://oss-cn-hangzhou.aliyuncs.com` | `cn-hangzhou` | 关 | 开 |
| 腾讯云 COS | `https://cos.ap-shanghai.myqcloud.com` | `ap-shanghai` | 关 | 开 |
| 七牛云 Kodo | `https://s3.cn-east-1.qiniucs.com` | `cn-east-1` | 关 | 关 |
| MinIO | 用户填写 | `us-east-1` | 开 | 关 |
| Backblaze B2 | `https://s3.us-west-004.backblazeb2.com` | `us-west-004` | 关 | 关 |
| S3 兼容 | 用户填写 | `us-east-1` | 开 | 关 |

字段：

- 名称、Endpoint、Region、Bucket、Access Key ID、Secret Access Key。**必填**：Bucket、两把密钥，以及「S3 兼容 / MinIO」的 Endpoint。
- 链接类型：**公开链接**（可选自定义域名，例如 R2 的自定义域名、CDN）或**预签名链接**（私有 Bucket，有效期 1 小时 / 1 天 / 7 天，S3 SigV4 上限 7 天）。
- 存储路径：模板，变量 `{yyyy} {MM} {dd} {time} {timestamp} {random} {filename} {ext}`，默认 `screenshots/{yyyy}/{MM}/{random}.{ext}`；`{random}` 是 6 位小写字母数字，避免链接被猜到。下面实时预览最终链接。
- 高级（默认折叠）：Path-style 访问、公开读 ACL、Cache-Control（默认 `public, max-age=31536000`）。
- **测试连接**：真的上传一个 1×1 PNG 到路径模板的目录、读回（公开链接用 GET 最终 URL，验证域名配置）、再删除，显示耗时或可读的错误原因。不强制，但没测过时保存按钮旁提示「保存前建议测试一次」。
- 设为默认图床（开关）。

### 3.3 密钥

- Secret Access Key 只存在钥匙串（参照 `Auth/KeychainTokenStore+Keychain.swift` 的写法，沿用 Typeflux 现有的钥匙串 service，account 是 `image-host-<图床 ID>`）；设置里只显示末 4 位；编辑时不回显，留空表示不改。
- 导出设置、云端数据同步（`Sync/CloudDataSync*`）都**不包含**密钥。复制一份图床时不复制密钥，需要重新粘贴（避免误以为两份是独立凭证）。
- 日志里只打 Endpoint、Bucket、状态码，不打密钥、签名和预签名 URL 的查询参数。

## 4. 剪贴板应用（截图 `clipboard` `clipboard-menu` `light-clipboard`）

- 每次上传成功，剪贴板历史里出现一条**已上传图片**（仍是图片条目，附带 `ClipboardUpload` 链接信息）：
  - 卡片头部：「已上传图片」、时间、右侧是图床的服务商图标（不是来源应用图标）。
  - 正文：本地缓存的缩略图（右下角图床名），下面是链接（去掉 `https://`）。
  - 底部：当前格式 · 尺寸 · 大小。
- **只记一条**：上传时写剪贴板的那次复制由 Typeflux 自己发起，用 `ClipboardCaptureSuppression` 跳过普通捕获，改由上传服务直接插入「已上传图片」条目，避免同时出现一条普通文本 / 链接记录。
- 粘贴（↩）：粘贴记录里保存的那种格式的链接文本；⌘↩ 粘贴原图（图片保存在 `clipboard-images/`，和普通图片记录一样受容量清理）。
- 右键：粘贴、复制为 URL / Markdown / HTML、复制图片、在浏览器中打开、固定、删除记录。删除记录**不删除远端文件**。
- 上传过的图片归在「截图」标签里（它本来就是截图），不另设标签；卡片上的图床图标和链接能把它和普通截图区分开。搜索也匹配链接和图床名，在「截图」里搜图床名或链接就能只看上传过的。
- 列表样式面板（非 Shelf）同样支持，行里显示缩略图 + 链接。

## 5. 数据与实现（确认设计后）

```swift
struct ImageHost: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var provider: ImageHostProvider          // r2, s3, oss, cos, qiniu, minio, b2, custom
    var endpoint: URL
    var region: String
    var bucket: String
    var accessKeyID: String                  // secret lives in Keychain under `id`
    var pathTemplate: String
    var link: Link                           // .public(customDomain: URL?) / .presigned(expiry: TimeInterval)
    var usesPathStyle: Bool
    var setsPublicReadACL: Bool
    var cacheControl: String?
}

struct ImageHostSettings: Codable { var hosts: [ImageHost]; var defaultHostID: UUID?
    var copyFormat: UploadLinkFormat; var imageFormat: UploadImageFormat; var keepsLocalCopy: Bool }

protocol ImageUploading { func upload(_ image: Data, contentType: String, to host: ImageHost,
                                      progress: @escaping (Double) -> Void) async throws -> UploadedImage }
```

- **上传**：自己实现最小的 S3 PutObject + SigV4 签名（`ImageHostSigner`，纯函数，带 AWS 官方测试向量的单测）和预签名 GET URL，不引入 AWS SDK。`URLSession` 上传任务取进度；单张截图走单次 PUT（最大 5 GB，足够），不做分片。
- **服务**：`ImageHostUploadService`（`DIContainer` 注入），串起：导出图片 → 生成路径 → 上传 → 拼链接 → 写剪贴板 → 插入剪贴板记录 → 提示条。`ScreenshotCoordinator` 新增 `.upload(hostID:)` 输出，和 `.copy`、`.save`、`.pin` 并列。
- **存储**：`SettingsStore` 新键 `screenshot.imageHosts.json`；密钥走 Keychain。属于新字段，按 Classic 数据契约（§4.4）评估是否需要同步加入共享清单。
- **剪贴板**：图片条目加可选的 `upload: ClipboardUpload`（url、格式、图床名、服务商、过期时间），SQLite 表加 `upload_json` 列（迁移）；Shelf 卡片和列表行的渲染、右键菜单、筛选。
- **本地化**：中、繁、英、日、韩同步。

| 步骤 | 改动 | 主要文件 |
|---|---|---|
| U1 图床 + 上传 | 模型与持久化、Keychain、SigV4 / 预签名、上传服务、错误翻译；设置里的列表 / 添加表单 / 测试连接；编辑器分体按钮、选择菜单、敏感信息确认、引导；上传提示条；长图编辑器和贴图浮窗入口；写剪贴板 | 新目录 `Screenshot/Upload/`，`ScreenshotEditorToolbar.swift`、`ScreenshotCoordinator.swift`、`ScreenshotToastController.swift`、`CaptureSettingsView.swift`、`SettingsStore.swift` |
| U2 剪贴板 | 上传信息 + 迁移、捕获抑制、卡片 / 行渲染、右键换格式复制、归入「截图」标签、搜索 | `Clipboard/ClipboardItem.swift`、`SQLiteClipboardHistoryStore.swift`、`ClipboardShelfCard.swift`、`ClipboardPanelRow.swift`、`ClipboardContentActions.swift` |

测试（每个 PR ≥ 90% 改动覆盖率）：SigV4 签名和预签名（官方测试向量）、路径模板展开和随机串、各服务商默认值、链接拼接（公开 / 自定义域名 / Path-style / 预签名）、S3 错误 XML → 可读原因、设置编解码和默认值回退（含删除默认图床）、上传服务全链路（注入假 `URLProtocol`：成功、403、超时、取消，失败时剪贴板不变）、敏感信息确认分支、剪贴板迁移和新条目的粘贴 / 换格式。

## 6. 这次不做

| 功能 | 原因 |
|---|---|
| 自动上传（截图后直接传） | 容易误传隐私内容；只做手动触发。以后可以作为「默认动作」的一个选项再讨论 |
| 远端文件管理（删除、相册） | 需要 List / Delete 权限，复杂度高；找回靠剪贴板里的「已上传」记录 |
| 非 S3 协议图床（SM.MS、GitHub、Imgur、自定义 HTTP 接口） | 各自是私有 API；S3 兼容已经覆盖主流对象存储。确有需要另开需求 |
| 图片压缩成 WebP / 缩放 | 第一版只有 PNG / JPEG 两档 |

## 7. 待确认

1. **按钮位置和快捷键**：分体按钮放在保存右边、U / ⇧U，是否可以？
2. **默认复制格式**：建议 Markdown（贴到文档、Issue 最常用）；也可以默认 URL。
3. **敏感信息确认**：未打码时拦一下，是否接受？还是只在提示条里提醒、不拦截？
4. **剪贴板记录**：上传后只记一条「已上传图片」（不再额外记普通链接），是否符合预期？
5. **非 S3 图床**：SM.MS / GitHub 等是否有需要，要不要排期？

## 实现备注

- 剪贴板右键「再上传到…」本期未实现：上传失败时提示条里已经可以换图床重试，历史条目的重新上传留到后续。
- 截图、录屏和图床的设置统一放在 超级搜索 › 截图录屏（`LauncherSettingsPane.capture`）：截图保存位置、录屏保存位置（默认与截图相同）、录屏默认的视频尺寸 / 帧率 / 倒计时 / 显示鼠标，以及图床。设置 › 通用 不再有截图分组。
