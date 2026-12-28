import UniformTypeIdentifiers
import AppKit
@testable import Typeflux

enum AskWorkspaceTestFixtures {
    static func cloudModels() -> [RegisteredModel] {
        func model(_ id: String, _ name: String, vision: Bool, multiplier: String, context: Int, output: Int) -> RegisteredModel {
            RegisteredModel(id: id, name: name, reference: "cloud:" + id, vision: vision, scenarios: ["ask"],
                            pricing: .init(multiplier: multiplier), contextWindowTokens: context,
                            maxOutputTokens: output, reasoning: true)
        }
        return [
            model("minimax-m3", "MiniMax M3", vision: true, multiplier: "1", context: 1_000_000, output: 128_000),
            model("claude-sonnet", "Claude Sonnet 5.5", vision: true, multiplier: "3", context: 1_000_000, output: 64000),
            model("gpt", "GPT-5.1", vision: true, multiplier: "2", context: 400_000, output: 128_000),
            model("gemini", "Gemini 3 Pro", vision: true, multiplier: "2", context: 1_000_000, output: 64000),
            model("deepseek", "DeepSeek V3.2", vision: false, multiplier: "0.5", context: 128_000, output: 32000)
        ]
    }

    /// Conversations across multiple date groups for workspace tests.
    static func history(now: Date = Date()) -> [AskConversation] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(byAdding: DateComponents(day: dayOffset, hour: hour, minute: minute), to: today) ?? now
        }
        let call = AskToolCall(id: "screen", type: "function",
                               function: .init(name: "computer", arguments: #"{"action":"screenshot"}"#))
        let main = AskConversation(id: "c1", title: "讲讲这一屏在做什么", revision: 3, updatedAt: at(0, 19, 5), messages: [
            .init(id: "q1", role: "user", text: "讲讲这一屏在做什么", image: screenshotDataURL(), createdAt: at(0, 19, 5)),
            .init(id: "a1", role: "assistant", text: "", toolCalls: [call], createdAt: at(0, 19, 5),
                  reasoning: "用户想知道当前屏幕在做什么。先截图查看屏幕内容，再按区域组织说明。", reasoningMilliseconds: 4200),
            .init(id: "t1", role: "tool", text: "截图已获取", toolCallId: "screen", isError: false, createdAt: at(0, 19, 5)),
            .init(id: "a2", role: "assistant", text: answer, createdAt: at(0, 19, 5), runId: "run")
        ], run: .init(id: "run", deviceId: "device", status: "completed", steps: 2, updatedAt: at(0, 19, 5),
                      tools: [], pending: []),
        modelRef: "cloud:minimax-m3",
        usage: .init(version: 1, since: at(0, 19, 5), historicalGap: false,
                     total: .init(inputTokens: 9842, outputTokens: 1105, totalTokens: 10947, microcredits: 840_000, calls: 2),
                     runs: ["run": .init(inputTokens: 9842, outputTokens: 1105, totalTokens: 10947, microcredits: 840_000, calls: 2)]),
        contextUsage: .init(modelRef: "cloud:minimax-m3", inputTokens: 9842, outputReserve: 4096, capacity: 1_000_000,
                            summarized: false),
        memory: AskMemory(global: "偏好简洁的中文回答。",
                          app: .init(id: "com.google.Chrome", name: "Chrome", excerpts: ["GUL-155 侧边的 AI 助手"])))
        func simple(_ id: String, _ title: String, _ date: Date) -> AskConversation {
            AskConversation(id: id, title: title, revision: 1, updatedAt: date, messages: [
                .init(id: id + "-q", role: "user", text: title, createdAt: date),
                .init(id: id + "-a", role: "assistant", text: "好的。", createdAt: date)
            ])
        }
        return [
            main,
            simple("c2", "讲讲这一屏在做什么", at(0, 19, 4)),
            simple("c3", "早上好呀。", at(0, 10, 45)),
            simple("c4", "Hello, can you hear me?", at(0, 1, 9)),
            simple("c5", "个人用户做游戏怎么去获取流量", at(-1, 20, 27)),
            simple("c6", "帮我优化一下这个帖子的文案", at(-1, 18, 34)),
            simple("c7", "解释 Swift 并发里的 actor 重入", at(-4, 9, 0))
        ]
    }

    static let answer = """
    这屏主要在做两件事：

    #### 1. 顶部 Chrome 浏览器（被压扁到只剩标签栏）

    - 打开了 Multica 的 GuluAI 收件箱：`multica.ai/gulu/inbox?issue=01a0fbcb-7cf8-7183-af22-58ce14155c81`
    - 顶部能看到一排 issue 条目，其中一个是「CreativeStudio › GUI-155 侧边的 AI 助手：空的输出应该是流式的」
    - 右侧栏被一个「快捷键说明面板」挡住了，所以内容看不清

    #### 2. 主体是一个新建的终端会话面板（Typeflux 的 Terminal）

    它弹出了「New terminal session（新建终端会话）」的帮助提示，里面列出了几组快捷键：

    | 快捷键 | 功能 |
    | --- | --- |
    | ⌘ ` | start a new agent conversation（新建 agent 对话） |
    | ⌥⌘ ` | start a new cloud agent conversation（新建云端 agent 对话） |
    | ⇧ ↑/↓ | cycle past commands and conversations（翻看历史命令 / 对话） |
    | ⌘ ⇧ R | open code review（打开代码审查） |
    """

    /// A small synthetic "screen" for the screenshot chip and message thumbnail.
    static func screenshotDataURL() -> String {
        let size = NSSize(width: 240, height: 150)
        let image = NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.11, green: 0.16, blue: 0.35, alpha: 1),
                                NSColor(srgbRed: 0.29, green: 0.12, blue: 0.42, alpha: 1),
                                NSColor(srgbRed: 0.72, green: 0.27, blue: 0.12, alpha: 1)])?.draw(in: rect, angle: -35)
            NSColor(white: 0.12, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 24, dy: 20), xRadius: 6, yRadius: 6).fill()
            NSColor(white: 1, alpha: 0.35).setFill()
            for row in 0 ..< 4 { NSRect(x: 40, y: 100 - row * 14, width: 120 - row * 15, height: 5).fill() }
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = AskAttachmentFixture.decodeImage(tiff) else { return "" }
        let png = AskAttachmentFixture.encode(bitmap, type: .png)
        return "data:image/png;base64," + png.base64EncodedString()
    }
}
