#!/usr/bin/env bash
# Monthly (WSL): pull the build kit's new fixes, sync LineageOS 24.0 (the month's
# security merge), and build. Runs 2-sync.sh and 3-build.sh; their options still apply.
# Android 17 needs about 15 GB of RAM for Soong analysis: run it with JOBS=4.
#
#   scripts/5-monthly.sh
#
# UPSTREAM_REMOTE (default "upstream") is gvwifi-los23/lineage-gvwifi; its UPSTREAM_BRANCH
# (default lineage-24.0) is merged into this branch when it has new commits.
# The kernel can't be built in a 24.0 tree (no GCC): it's copied from the 23.2 tree at
# KERNEL_TOP (default ~/android/lineage, built with `3-build.sh kernel` on the main branch).
# A merge conflict stops the script before anything else runs.
set -euo pipefail
source ~/.profile

TOP=${TOP:-$HOME/android/lineage-24}   # own tree; ~/android/lineage stays 23.2 (the kernel is built there)
PROJ=$(cd "$(dirname "$0")/.." && pwd)
UPSTREAM_REMOTE=${UPSTREAM_REMOTE:-upstream}
UPSTREAM_BRANCH=${UPSTREAM_BRANCH:-lineage-24.0}
KERNEL_TOP=${KERNEL_TOP:-$HOME/android/lineage}
LAST="$HOME/gvwifi-dist/.last-security-patch-24.0"

# 1. The kit itself: this fork, then the original maintainer's new work.
cd "$PROJ"
git pull --ff-only
if git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
    git fetch -q "$UPSTREAM_REMOTE"
    new=$(git log --oneline "HEAD..$UPSTREAM_REMOTE/$UPSTREAM_BRANCH")
    if [ -n "$new" ]; then
        echo "New upstream kit commits:"; echo "$new"
        git merge --no-edit "$UPSTREAM_REMOTE/$UPSTREAM_BRANCH" || { echo "!! merge conflict: resolve it, then re-run"; exit 1; }
    fi
fi

# 2. Report (don't follow) new commits on the pinned gvwifi trees: a bump needs review.
tr '\n' ' ' < local_manifests/gvwifi.xml | grep -oE 'name="gvwifi/[^"]+"[^/]*revision="[0-9a-f]{40}"' |
while read -r line; do
    name=$(echo "$line" | sed -E 's/name="([^"]+)".*/\1/')
    pin=$(echo "$line" | sed -E 's/.*revision="([0-9a-f]+)".*/\1/')
    head=$(git ls-remote "https://github.com/$name" refs/heads/lineage-23.2 | cut -c1-40) || true
    [ -n "$head" ] || { echo "note: could not reach $name"; continue; }
    [ "$head" = "$pin" ] || echo "note: $name has new commits (pinned ${pin:0:8}, head ${head:0:8})"
done

# 3. Put patched files back to stock so repo sync can move the projects.
#    Same restore as apply-patches.sh; it re-applies everything during the build.
if [ -d "$TOP/.repo" ]; then
    (cd "$PROJ/patches" && find . -name '*.patch' -printf '%h\n' | sed 's#^\./##' | sort -u) |
    while read -r proj; do
        repo="$TOP/$proj"
        [ -d "$repo" ] || continue
        for f in $(grep -hE '^(\+\+\+|---) [ab]/' "$PROJ/patches/$proj"/*.patch | sed -E 's#^(\+\+\+|---) [ab]/##' | sort -u); do
            if git -C "$repo" cat-file -e "HEAD:$f" 2>/dev/null; then
                git -C "$repo" show "HEAD:$f" > "$repo/$f"
            else
                rm -f "$repo/$f"
            fi
        done
    done
fi

# 4. Sync, then rebuild the keyboard only if its patches changed since the last APK.
"$PROJ/scripts/2-sync.sh"
HB="$PROJ/tools/HeliBoard"
if [ ! -f "$HB/out/HeliBoard.apk" ] || [ -n "$(find "$HB/patches" "$HB/build.sh" -newer "$HB/out/HeliBoard.apk")" ]; then
    "$HB/build.sh"
fi

# 5. Prebuilt kernel: take the 23.2 tree's kernel and dt.img when they're newer than ours,
#    and warn when the kernel patches here changed after that kernel was built.
PK="$PROJ/prebuilt-kernel"
K23="$KERNEL_TOP/out/target/product/gvwifi"
for f in kernel dt.img; do
    if [ -f "$K23/$f" ] && { [ ! -f "$PK/$f" ] || [ "$K23/$f" -nt "$PK/$f" ]; }; then
        cp "$K23/$f" "$PK/$f" && echo "prebuilt-kernel/$f: copied from $K23"
    fi
done
for f in kernel dt.img; do
    [ -f "$PK/$f" ] || { echo "!! prebuilt-kernel/$f missing: run scripts/3-build.sh kernel in the 23.2 kit (main branch) first"; exit 1; }
done
if [ -n "$(find "$PROJ/patches/kernel" -name '*.patch' -newer "$PK/kernel" 2>/dev/null)" ]; then
    echo "!! kernel patches changed after prebuilt-kernel/kernel was copied in. Building with the old kernel;"
    echo "   if the change is real, rebuild it in the 23.2 kit (scripts/3-build.sh kernel) and re-run this."
fi

# 6. Build, then say whether this month actually moved the security patch.
"$PROJ/scripts/3-build.sh"
prop="$TOP/out/target/product/gvwifi/system/build.prop"
spl=$(grep -m1 '^ro.build.version.security_patch=' "$prop" | cut -d= -f2)
prev=$(cat "$LAST" 2>/dev/null || echo none)
echo "Security patch: $spl (last build: $prev)"
[ "$spl" = "$prev" ] && echo "!! Same as last build: LineageOS may not have merged this month's patch yet."
echo "$spl" > "$LAST"
