import Cocoa

@main
struct AxtoolTests {
    static func main() throws {
        try testOptions()
        try testCoordinates()
        testMatchingPreservesReference()
        try testScanOutput()
        try testCommandParsing()
        try testSequencePreflight()
        try testUniqueMatchingAndWindows()
        try testTruncationAndOutput()
        print("8 组axtool回归测试通过")
    }

    static func expectUsage(_ action: () throws -> Void) throws {
        do {
            try action()
            preconditionFailure("expected a usage error")
        } catch ToolError.usage {
            return
        }
    }

    static func testOptions() throws {
        try expectUsage {
            let options = try Options(["--index", "-1"], values: ["--index"])
            _ = try options.nonnegativeInt("--index", default: 0)
        }
        try expectUsage {
            let options = try Options(["--index", "typo"], values: ["--index"])
            _ = try options.nonnegativeInt("--index", default: 0)
        }
        try expectUsage {
            _ = try Options(["--index"], values: ["--index"])
        }
        let options = try Options(["--match", "--exact", "--index", "1"],
                                  values: ["--match", "--index"], flags: ["--exact"])
        precondition(options.values["--match"] == "--exact")
        precondition(options.flags.isEmpty)
        let index = try options.nonnegativeInt("--index", default: 0)
        precondition(index == 1)
    }

    static func testCoordinates() throws {
        for x in ["NaN", "inf", "1e25"] {
            try expectUsage { _ = try parsePoint(x, "20") }
        }
        let parsed = try parsePoint("-20.5", "10.9")
        precondition(parsed.point == CGPoint(x: -20.5, y: 10.9))
        precondition(parsed.coordinates == [-20, 10])
    }

    static func testMatchingPreservesReference() {
        func button(_ title: String) -> ElementInfo {
            ElementInfo(role: "AXButton", desc: "", title: title, value: "",
                        position: CGPoint(x: 20, y: 20), size: CGSize(width: 25, height: 15))
        }
        let elements = [
            ScannedElement(reference: 1, info: button("First")),
            ScannedElement(reference: 2, info: button("Second")),
            ScannedElement(reference: 3, info: button("Second"))
        ]
        let selected = matchingElements(elements, text: "Second", exact: true)
        precondition(selected.map(\.reference) == [2, 3])
        precondition(matchingElements(elements, text: "Second", exact: false).map(\.reference) == [2, 3])
    }

    static func expectFailure(_ fragment: String, _ action: () throws -> Void) throws -> [String: any Sendable] {
        do {
            try action()
            preconditionFailure("expected failure containing \(fragment)")
        } catch ToolError.failure(let text, let details, _) {
            precondition(text.contains(fragment), text)
            return details
        }
    }

    static func testCommandParsing() throws {
        let valid: [(String, [String])] = [
            ("type", ["一段文字"]), ("key", ["return", "--cmd"]), ("clickxy", ["-1", "2"]),
            ("hover", ["0", "0"]), ("drag", ["1", "2", "3", "4"]),
            ("scan", ["--all", "--metadata", "--depth", "13"]), ("click", ["--match", "允许"])
        ]
        // 仅解析。测试不能打开任何应用、读取系统窗口或投递事件。
        for (command, args) in valid {
            try expectUsage { _ = try prepareCommand(command, args) }
            try expectUsage { _ = try prepareCommand(command, args + ["--pid", "-1"]) }
            try expectUsage { _ = try prepareCommand(command, args + ["--bundle", "app", "--pid", "3"]) }
            _ = try prepareCommand(command, args + ["--bundle", "example", "--window", "文档"])
            _ = try prepareCommand(command, args + ["--pid", "42"])
        }
        try expectUsage { _ = try prepareCommand("scan", ["--pid", "1", "--output", ""]) }
        try expectUsage { _ = try prepareCommand("click", ["--pid", "1", "--match", ""]) }
        try expectUsage { _ = try prepareCommand("click", ["--pid", "1", "--match", "X", "--exact", "--contains"]) }
        try expectUsage { _ = try prepareCommand("click", ["--pid", "1", "--match", "X", "--index", "-1"]) }
        try expectUsage { _ = try prepareCommand("drag", ["0", "0", "1", "inf", "--bundle", "example"]) }
    }

    static func testSequencePreflight() throws {
        func prepare(_ steps: [[String]]) throws {
            let json = String(decoding: try JSONEncoder().encode(steps), as: UTF8.self)
            _ = try prepareCommand("sequence", [json])
        }
        let valid = ["key", "return", "--bundle", "example"]
        try prepare(Array(repeating: valid, count: 50))
        try expectUsage { try prepare(Array(repeating: valid, count: 51)) }
        try expectUsage { try prepare([]) }
        try expectUsage { try prepare([[]]) }
        try expectUsage { try prepare([valid, ["sequence", "[]"]]) }
        try expectUsage { try prepare([valid, ["type", "第二步缺少目标"]]) }
        try expectUsage { try prepare([valid, ["unknown"]]) }
        try expectUsage { _ = try prepareCommand("sequence", ["invalid"]) }
    }

    static func button(_ title: String) -> ElementInfo {
        ElementInfo(role: "AXButton", desc: "", title: title, value: "", position: .zero, size: .zero)
    }

    static func testUniqueMatchingAndWindows() throws {
        func scan(_ name: String?) -> ScanResult<Int> {
            scanElements(windows: [1, 2], windowTitle: name, title: { "窗口\($0)" }) { ref in
                switch ref {
                case 1: return (nil, [11, 12])
                case 2: return (nil, [21])
                case 11: return (button("不允许"), [])
                default: return (button("允许"), [])
                }
            }
        }
        let args = ["--pid", "42", "--match", "允许"]
        let query = try ClickQuery(args)
        let unique = try query.select(scan("窗口1"))
        precondition(unique.element.reference == 12 && unique.element.windowReference == 1 && unique.count == 1)
        let details = try expectFailure("ambiguous") { _ = try query.select(scan(nil)) }
        precondition(details["matches"] as? Int == 2)
        let candidates = details["candidates"] as? [[String: Any]]
        precondition(candidates?.compactMap { $0["window"] as? String } == ["窗口1", "窗口2"])
        let indexed = try ClickQuery(args + ["--index", "1", "--exact"]).select(scan(nil))
        precondition(indexed.element.reference == 21 && indexed.element.windowReference == 2)
        _ = try expectFailure("no match") { _ = try query.select(scan("窗口3")) }
        _ = try expectFailure("index out of range") {
            _ = try ClickQuery(args + ["--index", "2"]).select(scan(nil))
        }
        let contains = try ClickQuery(args + ["--contains"])
        _ = try expectFailure("ambiguous") { _ = try contains.select(scan("窗口1")) }
    }

    static func testTruncationAndOutput() throws {
        func scan(depth: Int = defaultScanDepth, limit: Int = 4000) -> ScanResult<Int> {
            scanElements(windows: [0], depth: depth, windowTitle: nil, limit: limit, title: { _ in "测试" }) { ref in
                (ref == 13 ? button("允许") : nil, ref == 14 ? [] : [ref + 1])
            }
        }
        let query = try ClickQuery(["--bundle", "example", "--match", "允许"])
        let full = scan()
        let match = try query.select(full)
        precondition(query.depth == defaultScanDepth && match.element.reference == 13 && !full.truncated)
        precondition(!scan(depth: 14, limit: 15).truncated)
        for partial in [scan(depth: 13), scan(limit: 14)] {
            precondition(partial.truncated && partial.items.count == 1)
            _ = try expectFailure("incomplete") { _ = try query.select(partial) }
            _ = try expectFailure("incomplete") {
                _ = try selectedMatch(partial.items, index: 0, truncated: partial.truncated)
            }
            let pipe = Pipe()
            let data = try partial.output(path: nil, metadata: false, warnings: pipe.fileHandleForWriting)
            try pipe.fileHandleForWriting.close()
            let warnings = pipe.fileHandleForReading.readDataToEndOfFile()
            let status = try JSONSerialization.jsonObject(with: warnings) as? [String: Bool]
            precondition(status?["truncated"] == true)
            let decoded = try JSONSerialization.jsonObject(with: jsonLine(data)) as? [[String: Any]]
            precondition(decoded?.first?["window"] as? String == "测试")
            let meta = try partial.output(path: nil, metadata: true) as? [String: Any]
            precondition(meta?["truncated"] as? Bool == true && meta?["elements"] is [[String: Any]])
        }
        let wide = scanElements(windows: [0], windowTitle: nil, title: { _ in "" }) { ref in
            (ref == 0 ? nil : button("item"), ref == 0 ? Array(1...4000) : [])
        }
        precondition(wide.truncated && wide.items.count == 3999)
    }

    static func testScanOutput() throws {
        let value = "中\t文\r字\n符\u{0000}"
        let element = ElementInfo(role: "AXTextArea", desc: "", title: "", value: value,
                                  position: nil, size: .zero)
        let array = Array(repeating: element.json, count: 1_000)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("axtool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let output = temp.appendingPathComponent("scan.json")
        try writeScanFile(array, to: output)
        let data = try Data(contentsOf: output)
        precondition(data.count > 65_536)
        let decoded = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        precondition(decoded?.count == array.count)
        precondition(decoded?.first?["value"] as? String == value)
        precondition(decoded?.last?["value"] as? String == value)
    }
}
