#!/bin/bash
# 只使用临时目录、本地替身和虚构附件，不接触GitHub、证书、应用或钥匙串。
set -euo pipefail
cd -P "$(dirname "$0")/.."
version=$(cat VERSION)
bash scripts/check-release.sh "v$version"
if bash scripts/check-release.sh "v$version-extra" 2>/dev/null; then
    echo "标签与VERSION不一致时预检仍然通过" >&2
    exit 1
fi

# jq由发布机器提供，纯本地编译不要求另装它。
if ! command -v jq >/dev/null; then
    echo "本机未安装jq，跳过离线发布演练，CI将执行此项。"
    test "${GITHUB_ACTIONS:-}" != true
    exit
fi
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/gemini-release.XXXXXX")
trap 'python3 -B -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$sandbox"' EXIT
image="GeminiApprover-$version.dmg"
echo "fixture" > "$sandbox/$image"
(cd "$sandbox" && shasum -a 256 "$image" > SHA256SUMS)

git() { test "$*" = 'rev-parse HEAD' && echo 'sample-sha'; }
xcrun() { test "$1 $2" = 'stapler validate'; }
gh() {
    touch "$remote/called"
    case "$*" in
        "api repos/dingjinhao-gif/gemini-approver/commits/refs/tags/$GITHUB_REF_NAME --jq .sha")
            if [[ -e "$remote/moved" ]]; then echo changed-sha; else echo sample-sha; fi ;;
        "api --paginate "*)
            if [[ -f "$remote/release" ]]; then echo 123; fi ;;
        "release create "*)
            [[ ! -e "$remote/release" ]] || return 1
            local draft=false verify_tag=false
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --notes-file) cp "$2" "$remote/body" ;;
                    --title) printf '%s' "$2" > "$remote/title" ;;
                    --draft) draft=true ;;
                    --verify-tag) verify_tag=true ;;
                    --prerelease) touch "$remote/prerelease" ;;
                esac
                shift
            done
            [[ "$draft" == true && "$verify_tag" == true ]] || return 1
            echo true > "$remote/release" ;;
        "api repos/"*"/releases/123")
            local pre=false
            if [[ -e "$remote/prerelease" ]]; then pre=true; fi
            jq -n --argjson pre "$pre" --arg tag "$GITHUB_REF_NAME" --rawfile name "$remote/title" --arg image "$image" \
                --rawfile body "$remote/body" --argjson draft "$(cat "$remote/release")" \
                '{tag_name:$tag, name:$name, body:$body, draft:$draft, prerelease:$pre, assets:[{name:$image,id:1},{name:"SHA256SUMS",id:2}]}' ;;
        "api -H "*"/assets/1")
            if [[ -e "$remote/corrupt" ]]; then echo damaged; else cat "$sandbox/$image"; fi ;;
        "api -H "*"/assets/2")
            cat "$sandbox/SHA256SUMS"
            if [[ "$scenario" == moved_after_download ]]; then touch "$remote/moved"; fi ;;
        "api --method PATCH "*"-F draft=false --silent") echo false > "$remote/release" ;;
        *) echo "未预期的模拟请求" >&2; return 1 ;;
    esac
}

for scenario in fork pull_request unprotected moved moved_after_download test developer-id corrupt duplicate; do
    remote="$sandbox/$scenario"
    mkdir -p "$remote"
    if [[ "$scenario" == corrupt ]]; then touch "$remote/corrupt"; fi
    if [[ "$scenario" == duplicate ]]; then echo old > "$remote/release"; fi
    if [[ "$scenario" == moved ]]; then touch "$remote/moved"; fi
    status=0
    (
        set -euo pipefail
        GITHUB_ACTIONS=true
        GITHUB_REPOSITORY=dingjinhao-gif/gemini-approver
        GITHUB_EVENT_NAME=push
        GITHUB_REF_TYPE=tag
        GITHUB_REF_PROTECTED=true
        GITHUB_REF_NAME=v$version
        GITHUB_SHA=sample-sha
        GEMINI_APPROVER_OUTPUT_DIR=$sandbox
        RUNNER_TEMP=$remote
        GEMINI_APPROVER_RELEASE_MODE=developer-id
        case "$scenario" in
            fork) GITHUB_REPOSITORY=example/fork ;;
            pull_request) GITHUB_EVENT_NAME=pull_request ;;
            unprotected) GITHUB_REF_PROTECTED=false ;;
            test) GEMINI_APPROVER_RELEASE_MODE=test ;;
        esac
        source scripts/publish-release.sh
    ) > "$remote/log" 2>&1 &
    wait "$!" || status=$?
    case "$scenario" in
        fork|pull_request|unprotected) [[ $status != 0 && ! -e "$remote/called" ]] ;;
        moved) [[ $status != 0 && -e "$remote/called" && ! -e "$remote/release" ]] ;;
        moved_after_download) [[ $status != 0 && -e "$remote/moved" && $(cat "$remote/release") == true ]] ;;
        test) [[ $status == 0 && -f "$remote/prerelease" && $(cat "$remote/release") == true ]] ;;
        developer-id) [[ $status == 0 && $(cat "$remote/release") == false ]] ;;
        corrupt) [[ $status != 0 && $(cat "$remote/release") == true ]] ;;
        duplicate) [[ $status != 0 && $(cat "$remote/release") == old ]] ;;
    esac || { cat "$remote/log" >&2; echo "发布演练失败：$scenario" >&2; exit 1; }
done

# 独立PATH只提供通用工具和替身。即使替身缺失，也无法调用系统签名或公证命令。
fixture="$sandbox/sign"
mkdir -p "$fixture/scripts" "$fixture/bin"
cp scripts/sign-release.sh "$fixture/scripts/"
cp VERSION "$fixture/"
for command in bash cat dirname grep mktemp plutil python3; do
    ln -s "$(command -v "$command")" "$fixture/bin/$command"
done
echo 'test "$1" = "v$(cat VERSION)"' > "$fixture/scripts/check-release.sh"
cat > "$fixture/build-dmg.sh" <<'BUILD'
#!/bin/bash
set -eu
[[ "$1" == --no-install && -z "${APPLE_APP_PASSWORD:-}${APPLE_ID:-}${APPLE_CERTIFICATE_P12_BASE64:-}${APPLE_CERTIFICATE_PASSWORD:-}" ]]
[[ ! -e "${GEMINI_APPROVER_KEYCHAIN%/*}/certificate.p12" ]]
echo fixture > "$GEMINI_APPROVER_OUTPUT_DIR/GeminiApprover-$(cat VERSION).dmg"
BUILD
cat > "$fixture/bin/mock" <<'MOCK'
#!/bin/bash
set -eu
cd "$RUNNER_TEMP"
[[ -z "${APPLE_APP_PASSWORD:-}${APPLE_ID:-}${APPLE_CERTIFICATE_P12_BASE64:-}${APPLE_CERTIFICATE_PASSWORD:-}" ]]
case "${0##*/} $1" in
    'openssl rand') echo mock-password ;;
    'security list-keychains')
        [[ "$2 $3" == '-d user' ]]
        if [[ $# == 3 ]]; then cat list; exit; fi
        [[ "$4" == -s ]]
        shift 4
        { for path in "$@"; do printf '    "%s"\n' "$path"; done; } > list
        if [[ -e deleted && "$SCENARIO" == restore_failure ]]; then exit 1; fi ;;
    'security create-keychain') : > "$GEMINI_APPROVER_KEYCHAIN" ;;
    'security set-keychain-settings') [[ "$2 $3 $4" == "-lut 3600 $GEMINI_APPROVER_KEYCHAIN" ]] ;;
    'security unlock-keychain'|'security import'|'security set-key-partition-list') ;;
    'security find-identity')
        [[ "$*" == "find-identity -v -p codesigning $GEMINI_APPROVER_KEYCHAIN" ]]
        grep -Fq "\"$GEMINI_APPROVER_KEYCHAIN\"" list
        if [[ "$SCENARIO" == wrong_identity ]]; then echo '0 valid identities found'
        else printf '  1) ABCD "%s"\n' "$GEMINI_APPROVER_SIGN_IDENTITY"; fi ;;
    'security delete-keychain') [[ "$2" == "$GEMINI_APPROVER_KEYCHAIN" ]]; : > deleted ;;
    'codesign --verify') [[ "$2" == --strict && -s "$3" ]] ;;
    'xcrun notarytool')
        case "$2" in
            submit) [[ "$*" == *' --no-wait' ]]; printf '{"id":"%s"}\n' "$SUBMISSION" ;;
            wait)
                [[ "$3" == "$SUBMISSION" && "$*" == *' --timeout 35m' ]]
                case "$SCENARIO" in
                    timeout) exit 2 ;;
                    wait_failure) echo '{"status":"Accepted"}'; exit 2 ;;
                    rejected) echo '{"status":"Invalid"}' ;;
                    *) echo '{"status":"Accepted"}' ;;
                esac ;;
            *) exit 1 ;;
        esac ;;
    'xcrun stapler')
        case "$2" in
            staple) : > stapled ;;
            validate) [[ -e stapled ]]; : > validated ;;
            *) exit 1 ;;
        esac ;;
    *) exit 1 ;;
esac
MOCK
chmod +x "$fixture/build-dmg.sh" "$fixture/bin/mock"
for command in openssl security codesign xcrun; do ln -s mock "$fixture/bin/$command"; done
submission=00000000-0000-4000-8000-000000000000
for scenario in self-hosted success wrong_identity rejected timeout wait_failure restore_failure; do
    runner="$fixture/$scenario"
    mkdir "$runner"
    printf '    "%s"\n' '/fake/login keychain-db' '/fake/second.keychain-db' > "$runner/original"
    cp "$runner/original" "$runner/list"
    host=github-hosted
    if [[ "$scenario" == self-hosted ]]; then host=self-hosted; fi
    status=0
    env -i PATH="$fixture/bin" RUNNER_TEMP="$runner" RUNNER_ENVIRONMENT="$host" RUNNER_OS=macOS \
        GITHUB_ACTIONS=true GITHUB_REF_PROTECTED=true GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=tag \
        GITHUB_REPOSITORY=dingjinhao-gif/gemini-approver GITHUB_REF_NAME="v$version" \
        GEMINI_APPROVER_OUTPUT_DIR="$runner" GEMINI_APPROVER_RELEASE_MODE=developer-id \
        GEMINI_APPROVER_SIGN_IDENTITY='Developer ID Application: Fixture (TEAM)' \
        APPLE_TEAM_ID=TEAM APPLE_ID=mock@example.invalid APPLE_APP_PASSWORD=mock-app-secret \
        APPLE_CERTIFICATE_P12_BASE64=Zml4dHVyZQ== APPLE_CERTIFICATE_PASSWORD=mock-p12-secret \
        SCENARIO="$scenario" SUBMISSION="$submission" \
        /bin/bash "$fixture/scripts/sign-release.sh" > "$runner/log" 2>&1 || status=$?
    cmp "$runner/original" "$runner/list"
    [[ -z "$(find "$runner" -name 'approver-sign.*' -print)" ]]
    if grep -Eq 'mock-.*secret|mock@example.invalid' "$runner/log"; then exit 1; fi
    if [[ "$scenario" != self-hosted ]]; then [[ -f "$runner/deleted" ]]; fi
    case "$scenario" in
        self-hosted) [[ $status != 0 && ! -f "$runner/deleted" ]] ;;
        wrong_identity) [[ $status != 0 && ! -f "$runner/$image" ]] ;;
        success) [[ $status == 0 && -f "$runner/validated" ]] ;;
        restore_failure) [[ $status != 0 && -f "$runner/validated" ]] ;;
        wait_failure) [[ $status != 0 && ! -f "$runner/stapled" ]] && grep -Fq Accepted "$runner/log" ;;
        rejected|timeout)
            [[ $status != 0 && ! -f "$runner/stapled" ]] && grep -Fq "$submission" "$runner/log" &&
                if [[ "$scenario" == rejected ]]; then grep -Fq Invalid "$runner/log"
                else grep -Fq Unknown "$runner/log"; fi ;;
    esac || { cat "$runner/log" >&2; echo "签名演练失败：$scenario" >&2; exit 1; }
done
echo "离线发布演练通过"
