#!/bin/bash
# 从构建目录或只读镜像安装已经签名的App，必须显式指定安装目录。
set -euo pipefail

if [[ $# != 2 || -z "$2" || ! -d "$1" ]]; then
    echo "用法：bash install-app.sh <GeminiApprover.app路径> <安装目录>" >&2
    exit 2
fi
mkdir -p "$2"
install_dir=$(cd -P "$2" && pwd)
/usr/bin/lockf -k "$install_dir/.GeminiApprover.install.lock" /bin/bash -s -- "$1" "$install_dir/GeminiApprover.app" <<'INSTALL'
set -euo pipefail
source_app=$1
target_app=$2
install_stage=$(mktemp -d "$(dirname "$target_app")/.gemini-approver-install.XXXXXX")
trap 'rm -rf -- "$install_stage"' EXIT
trap 'exit 1' HUP INT TERM
ditto "$source_app" "$install_stage/new.app"
codesign --verify --deep --strict "$install_stage/new.app"

# 只交换已核对的同款App。旧版本在新副本准备好之前始终留在原处。
swift - "$install_stage/new.app" "$target_app" <<'SWIFT'
import AppKit
import Darwin

func abortInstall(_ message: String) -> Never {
    fputs("安装失败：\(message)\n", stderr)
    exit(EXIT_FAILURE)
}

let identifier = "com.dingjinhao.gemini-approver"
func version(of path: String) -> String {
    guard let bundle = Bundle(path: path),
          bundle.bundleIdentifier == identifier,
          bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "GeminiApprover",
          let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
          version.range(of: #"^\d+(\.\d+){0,2}$"#, options: .regularExpression) != nil else {
        abortInstall("无法确认是GeminiApprover，保留原路径 \(path)")
    }
    return version
}

let source = CommandLine.arguments[1]
let target = CommandLine.arguments[2]
let current = version(of: source)
if renamex_np(source, target, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST else { abortInstall(String(cString: strerror(errno))) }
    var old = stat()
    guard lstat(target, &old) == 0, old.st_mode & S_IFMT == S_IFDIR else {
        abortInstall("目标不是普通应用目录，已保留 \(target)")
    }
    let previous = version(of: target)
    guard previous.compare(current, options: .numeric) != .orderedDescending else {
        abortInstall("已安装版本\(previous)高于待装版本\(current)，已保留原版本。")
    }
    let targetURL = URL(fileURLWithPath: target).resolvingSymlinksInPath()
    if NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: {
        $0.bundleURL?.resolvingSymlinksInPath().path == targetURL.path
    }) {
        abortInstall("请先退出正在运行的GeminiApprover，再安装新版。")
    }
    let verify = Process()
    verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    verify.arguments = ["--verify", "--deep", "--strict", target]
    try verify.run()
    verify.waitUntilExit()
    guard verify.terminationStatus == 0 else { abortInstall("原应用签名无效，已保留原目录。") }
    var checked = stat()
    guard lstat(target, &checked) == 0, checked.st_ino == old.st_ino, checked.st_dev == old.st_dev else {
        abortInstall("检查期间目标已变化，请重试。")
    }
    guard renamex_np(source, target, UInt32(RENAME_SWAP)) == 0 else {
        abortInstall(String(cString: strerror(errno)))
    }
}
SWIFT
echo "已安装 $target_app"
INSTALL
