import Foundation

// 每个进程只检查一组语言偏好，让Foundation按正式App的规则选择资源。
@main
enum BundleLanguageTests {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "-AppleLanguages", ["en", "zh-Hans"].contains(args[3]) else {
            exit(2)
        }
        let language = args[3]
        let english = language == "en"
        func fail(_ detail: String) -> Never {
            let message = "AppleLanguages \(args[2]) → \(language) 检查失败 · \(detail)\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
        func expect(_ actual: String, _ expected: String) {
            if actual != expected { fail("期望「\(expected)」，实际「\(actual)」") }
        }

        let app = Bundle.main
        guard app.bundleURL.pathExtension == "app", let resources = app.resourceURL else {
            fail("未从App包运行")
        }
        // Foundation可能分别以/var和/private/var表示同一临时目录。
        let directory = resources.appendingPathComponent(language + ".lproj").resolvingSymlinksInPath()
        expect(app.preferredLocalizations.first ?? "", language)
        expect(AppLanguage.bundle?.bundleURL.resolvingSymlinksInPath().path ?? "", directory.path)
        guard let guide = AppLanguage.guideURL,
              guide.resolvingSymlinksInPath().path == directory.appendingPathComponent("BRIDGE.md").path,
              let content = try? String(contentsOf: guide, encoding: .utf8), !content.isEmpty else {
            fail("无法读取对应语言的包内协议")
        }

        expect(L("自动审批"), english ? "Auto-approval" : "自动审批")
        expect(L("开始审批"), english ? "Start approval" : "开始审批")
        expect(L("命令中继"), english ? "Command relay" : "命令中继")
        expect(L("全部停止"), english ? "Stop all" : "全部停止")
        expect(L("等待审批结果"), english ? "Check the last click" : "等待审批结果")
        expect(L("请审阅积压命令"), english ? "Review pending requests" : "请审阅积压命令")
        for n in 0...2 {
            let noun = n == 1 ? "command" : "commands"
            let verb = n == 1 ? "is" : "are"
            expect(L("仍有%lld项命令在运行", Int64(n)),
                   english ? "\(n) \(noun) \(verb) still running" : "仍有\(n)项命令在运行")
            expect(L("中断所选的%lld项命令？", Int64(n)),
                   english ? "Interrupt \(n) selected \(noun)?" : "中断所选的\(n)项命令？")
        }
        let match = L("当前对话匹配「%@」", english ? "允许" : "Allow")
        expect(L("%@ · 后台%lld项待查看", match, Int64(1001)),
               english ? "Found “允许” in the current chat · 1,001 pending in background"
                       : "当前对话匹配「Allow」 · 后台1,001项待查看")
    }
}
