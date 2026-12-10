import Cocoa

@main
struct AxtoolTests {
    static func main() throws {
        try testOptions()
        try testCoordinates()
        testMatchingPreservesReference()
        try testScanOutput()
        print("axtool tests passed")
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
