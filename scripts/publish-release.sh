#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."
repo=dingjinhao-gif/gemini-approver
[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_EVENT_NAME:-} == push && ${GITHUB_REF_TYPE:-} == tag &&
   ${GITHUB_REPOSITORY:-} == "$repo" && ${GITHUB_REF_PROTECTED:-} == true ]] || exit 1
tag=$GITHUB_REF_NAME
bash scripts/check-release.sh "$tag"
version=$(cat VERSION)
out=$GEMINI_APPROVER_OUTPUT_DIR
image="GeminiApprover-$version.dmg"
work=$(mktemp -d "$RUNNER_TEMP/release-check.XXXXXX")
title="GeminiApprover $version"
flags=(--draft --verify-tag)
case "$GEMINI_APPROVER_RELEASE_MODE" in
    test)
        prerelease=true
        flags+=(--prerelease)
        title="$title — Test build / 测试版"
        echo '> **Test build / 临时签名测试版** · Ad hoc signature, no Apple notarization. 未经Apple公证。' > "$work/notes.md"
        ;;
    developer-id)
        prerelease=false
        xcrun stapler validate "$out/$image"
        echo '> Developer ID signed and notarized by Apple. 已使用Developer ID签名并通过Apple公证。' > "$work/notes.md"
        ;;
    *) echo "Unknown release mode" >&2; exit 1 ;;
esac
printf '\n' >> "$work/notes.md"
cat "docs/releases/$version.md" >> "$work/notes.md"
(cd "$out" && shasum -a 256 -c SHA256SUMS)
verify_commit() {
    local head_sha tag_sha
    head_sha=$(git rev-parse HEAD)
    tag_sha=$(gh api "repos/$repo/commits/refs/tags/$tag" --jq '.sha')
    [[ -n "$GITHUB_SHA" && "$head_sha" == "$GITHUB_SHA" && "$tag_sha" == "$GITHUB_SHA" ]] || {
        echo "本地提交或远端标签与触发工作流的提交不符，已停止发布。" >&2
        return 1
    }
}
release_id() {
    gh api --paginate "repos/$repo/releases?per_page=100" \
        --jq ".[] | select(.tag_name == \"$tag\") | .id"
}
verify_assets() {
    local destination=$1 expected_draft=$2 file id
    mkdir "$destination"
    verify_commit
    gh api "repos/$repo/releases/$release" > "$destination/release.json"
    jq -e --arg tag "$tag" --arg name "$title" --arg image "$image" --argjson draft "$expected_draft" \
        --argjson prerelease "$prerelease" --rawfile notes "$work/notes.md" \
        '.tag_name == $tag and .name == $name and .draft == $draft and .prerelease == $prerelease and
         ((.body | gsub("\r\n";"\n") | rtrimstr("\n")) == ($notes | gsub("\r\n";"\n") | rtrimstr("\n"))) and
         (([.assets[].name] | sort) == ([$image, "SHA256SUMS"] | sort))' "$destination/release.json" >/dev/null
    for file in "$image" SHA256SUMS; do
        id=$(jq -er --arg file "$file" '.assets[] | select(.name == $file) | .id' "$destination/release.json")
        gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" > "$destination/$file"
        cmp "$out/$file" "$destination/$file"
    done
    (cd "$destination" && shasum -a 256 -c SHA256SUMS)
}

verify_commit
existing=$(release_id)
if [[ -n "$existing" ]]; then
    echo "已有同名发布或草稿，保留现有内容。" >&2
    exit 1
fi
gh release create "$tag" --repo "$repo" "${flags[@]}" --title "$title" --notes-file "$work/notes.md" \
    "$out/$image" "$out/SHA256SUMS"
release=$(release_id)
[[ "$release" =~ ^[0-9]+$ ]]
verify_assets "$work/draft" true
if [[ "$GEMINI_APPROVER_RELEASE_MODE" == developer-id ]]; then
    verify_commit
    gh api --method PATCH "repos/$repo/releases/$release" -F draft=false --silent
    verify_assets "$work/public" false
fi
