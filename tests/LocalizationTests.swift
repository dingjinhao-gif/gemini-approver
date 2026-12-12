import Foundation

@main
struct LocalizationTests {
    static func main() {
        let en = AppLanguage.isEnglish
        let expected = ProcessInfo.processInfo.environment["GEMINI_TEST_LANGUAGE"]!
        precondition(AppLanguage.directory?.lastPathComponent == expected + ".lproj")
        precondition(L("全部停止") == (en ? "Stop all" : "全部停止"))
        precondition(L("当前对话匹配「%@」", "Allow").contains("Allow"))
        let id = "原始ID %lld / %@"
        precondition(L("仅中断任务%@", id).contains(id))
        for n in 0...2 {
            let word = n == 1 ? "command" : "commands"
            let text = L("中断所选的%lld项命令？", Int64(n))
            precondition(text == (en ? "Interrupt \(n) selected \(word)?" : "中断所选的\(n)项命令？"))
            let status = L("仍有%lld项命令在运行", Int64(n))
            precondition(status == (en ? "\(n) \(word) \(n == 1 ? "is" : "are") still running" : "仍有\(n)项命令在运行"))
            let summary = L("%lld项运行中 · %lld项排队", Int64(n), Int64(2 - n))
            precondition(summary == (en ? "\(n) running · \(2 - n) queued" : "\(n)项运行中 · \(2 - n)项排队"))
        }
        print("Localization OK · \(expected)")
    }
}
