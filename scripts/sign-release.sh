#!/bin/bash
# 仅供源仓库受保护标签的release环境调用。
set -euo pipefail
cd -P "$(dirname "$0")/.."
[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_EVENT_NAME:-} == push && ${GITHUB_REF_TYPE:-} == tag &&
   ${GITHUB_REPOSITORY:-} == dingjinhao-gif/gemini-approver && ${GITHUB_REF_PROTECTED:-} == true &&
   ${RUNNER_ENVIRONMENT:-} == github-hosted && ${RUNNER_OS:-} == macOS &&
   ${GEMINI_APPROVER_RELEASE_MODE:-} == developer-id ]] || exit 1
: "${APPLE_CERTIFICATE_P12_BASE64:?}" "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_ID:?}" "${APPLE_APP_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
export -n APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_ID APPLE_APP_PASSWORD
bash scripts/check-release.sh "$GITHUB_REF_NAME"
[[ "$GEMINI_APPROVER_SIGN_IDENTITY" == "Developer ID Application: "*"($APPLE_TEAM_ID)" ]] || exit 1
umask 077
# codesign仍会从搜索列表中查找中间证书。逐行保留原路径和顺序，避免拆开含空格的路径。
original=$(security list-keychains -d user)
restore=(list-keychains -d user -s)
quoted_path='^[[:space:]]*"([^"]+)"[[:space:]]*$'
while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    [[ "$line" =~ $quoted_path ]] || { echo "无法解析原钥匙串列表，已停止签名。" >&2; exit 1; }
    restore+=("${BASH_REMATCH[1]}")
done <<< "$original"
work=$(mktemp -d "$RUNNER_TEMP/approver-sign.XXXXXX")
export GEMINI_APPROVER_KEYCHAIN="$work/signing.keychain-db"
cleanup() {
    local result=$? restored
    trap - EXIT
    trap '' HUP INT TERM
    unset APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_APP_PASSWORD APPLE_ID password auth
    if [[ -e "$GEMINI_APPROVER_KEYCHAIN" ]]; then
        security delete-keychain "$GEMINI_APPROVER_KEYCHAIN" || result=1
    fi
    security "${restore[@]}" || result=1
    restored=$(security list-keychains -d user) || result=1
    if [[ "$restored" != "$original" ]]; then
        echo "未能恢复原钥匙串列表。" >&2
        result=1
    fi
    python3 -B -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$work" || result=1
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
password=$(openssl rand -hex 32)
printf '%s' "$APPLE_CERTIFICATE_P12_BASE64" | /usr/bin/base64 -D > "$work/certificate.p12"
security create-keychain -p "$password" "$GEMINI_APPROVER_KEYCHAIN"
security set-keychain-settings -lut 3600 "$GEMINI_APPROVER_KEYCHAIN"
security unlock-keychain -p "$password" "$GEMINI_APPROVER_KEYCHAIN"
security "${restore[@]}" "$GEMINI_APPROVER_KEYCHAIN"
security import "$work/certificate.p12" -k "$GEMINI_APPROVER_KEYCHAIN" \
    -T /usr/bin/codesign -P "$APPLE_CERTIFICATE_PASSWORD"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$GEMINI_APPROVER_KEYCHAIN" >/dev/null
unset APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD password
/bin/unlink "$work/certificate.p12"
identities=$(security find-identity -v -p codesigning "$GEMINI_APPROVER_KEYCHAIN")
grep -Fq "\"$GEMINI_APPROVER_SIGN_IDENTITY\"" <<< "$identities" || {
    echo "临时钥匙串中没有匹配的有效Developer ID签名身份。" >&2
    exit 1
}
(umask 022; ./build-dmg.sh --no-install)
image="$GEMINI_APPROVER_OUTPUT_DIR/GeminiApprover-$(cat VERSION).dmg"
codesign --verify --strict "$image"
auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --output-format plist)
unset APPLE_APP_PASSWORD APPLE_ID
# 先保留提交ID，即使后续等待超时，也能从Apple查询进度。
code=0
xcrun notarytool submit "$image" "${auth[@]}" --no-wait > "$work/submission.plist" || code=$?
submission=$(plutil -extract id raw "$work/submission.plist" 2>/dev/null || true)
if [[ ! "$submission" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
    echo "未取得有效的Apple公证提交ID，提交命令退出码为$code。" >&2
    exit 1
fi
echo "Apple公证提交ID为$submission"
[[ "$code" == 0 ]] || exit 1
xcrun notarytool wait "$submission" "${auth[@]}" --timeout 35m > "$work/notary.plist" || code=$?
unset auth
status=$(plutil -extract status raw "$work/notary.plist" 2>/dev/null || true)
case "$status" in
    Accepted|Invalid|Rejected|'In Progress') ;;
    *) status=Unknown ;;
esac
echo "Apple公证状态为$status，等待命令退出码为$code。"
[[ "$code" == 0 && "$status" == Accepted ]] || exit 1
xcrun stapler staple "$image"
xcrun stapler validate "$image"
