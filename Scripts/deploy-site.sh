#!/bin/zsh
# Builds the Granular website and uploads it to the R2 bucket danielm-apps under granular/,
# served at https://apps.danielm.cc/granular/ by the apps-site Worker (GitHub/apps-site-worker).
# HTML is no-cache, hashed files under _next/static/ cache for a year, other files for an hour.
# Files the previous deploy uploaded that this build lacks are deleted; DMGs and appcast.xml are left alone.
set -euo pipefail
setopt extended_glob

ROOT="${0:A:h:h}"
SLUG=granular
OUT="$ROOT/Website/dist/client"

rm -rf "$ROOT/Website/dist"
pnpm --dir "$ROOT/Website" install --frozen-lockfile
pnpm --dir "$ROOT/Website" build:site

BUCKET="${R2_BUCKET:-danielm-apps}"
export CLOUDFLARE_ACCOUNT_ID="${CLOUDFLARE_ACCOUNT_ID:-e5d7ab72e31340bd1a88e2a605d5f6a5}"
if [[ -n "${WRANGLER:-}" ]]; then wrangler=("$WRANGLER")
elif command -v wrangler >/dev/null; then wrangler=(wrangler)
else wrangler=(npx --yes wrangler@4); fi

# The list of files this script uploaded last time, so files a new build drops get deleted.
# Only keys in that list are ever deleted: DMGs and appcast.xml under the same prefix are never touched.
MANIFEST_KEY="$SLUG/.site-files"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

content_type() {
    case "${1:e:l}" in
        html) print "text/html; charset=utf-8" ;;
        css) print "text/css; charset=utf-8" ;;
        js|mjs) print "text/javascript; charset=utf-8" ;;
        json) print "application/json; charset=utf-8" ;;
        rsc) print "text/x-component; charset=utf-8" ;;
        txt) print "text/plain; charset=utf-8" ;;
        xml) print "application/xml; charset=utf-8" ;;
        svg) print "image/svg+xml" ;;
        png) print "image/png" ;;
        jpg|jpeg) print "image/jpeg" ;;
        webp) print "image/webp" ;;
        avif) print "image/avif" ;;
        gif) print "image/gif" ;;
        ico) print "image/x-icon" ;;
        woff2) print "font/woff2" ;;
        mp4) print "video/mp4" ;;
        webm) print "video/webm" ;;
        *) print "application/octet-stream" ;;
    esac
}

cache_control() {
    case "$1" in
        *.html|*.rsc) print "no-cache" ;;                                # revalidate every visit
        _next/static/*|assets/*) print "public, max-age=31536000, immutable" ;;  # hashed names
        *) print "public, max-age=3600" ;;                               # unhashed images, CSS
    esac
}

# Every file in the build except dotfiles and dot-folders (.nojekyll, .vite/).
cd "$OUT"
files=(**/*(.N))
(( ${#files} )) || { echo "Nothing built in $OUT." >&2; exit 66; }
[[ -f index.html ]] || { echo "$OUT has no index.html." >&2; exit 66; }
print -l -- $files | sort > "$WORK/new"

print -r -- "Uploading ${#files} files to $BUCKET/$SLUG/"
# Upload in parallel; xargs gets file, content type and cache control as three NUL-separated arguments.
export BUCKET SLUG WRANGLER_CMD="${wrangler[*]}"
for f in $files; do
    print -rN -- "$f" "$(content_type "$f")" "$(cache_control "$f")"
done | xargs -0 -n 3 -P 8 sh -c '
    out=$($WRANGLER_CMD r2 object put "$BUCKET/$SLUG/$1" --remote --file "$1" \
        --content-type "$2" --cache-control "$3" 2>&1) \
        || { printf "%s\nUpload failed: %s\n" "$out" "$1" >&2; exit 255; }
    echo "  $1"' _

# Delete what the previous deploy uploaded and this build no longer has.
if "${wrangler[@]}" r2 object get "$BUCKET/$MANIFEST_KEY" --remote --pipe > "$WORK/old" 2>/dev/null; then
    sort "$WORK/old" -o "$WORK/old"
    comm -23 "$WORK/old" "$WORK/new" | while IFS= read -r stale; do
        case "$stale" in (""|*.dmg|appcast.xml|.site-files) continue ;; esac
        print -r -- "Deleting $SLUG/$stale"
        "${wrangler[@]}" r2 object delete "$BUCKET/$SLUG/$stale" --remote >/dev/null
    done
fi
"${wrangler[@]}" r2 object put "$BUCKET/$MANIFEST_KEY" --remote --file "$WORK/new" \
    --content-type "text/plain; charset=utf-8" --cache-control "no-cache" >/dev/null

print -r -- "Deployed https://apps.danielm.cc/$SLUG/"
