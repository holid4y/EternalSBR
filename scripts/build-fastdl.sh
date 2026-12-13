#!/usr/bin/env bash
# Fills the FastDL folder with bz2 copies of everything clients may need to download:
# custom maps (not in stock-maps.list) and models/materials/sounds from tf/custom.
# Only new or changed files get compressed again. The folder is served over HTTPS
# (Tailscale Funnel on /fastdl), and sv_downloadurl points there.
#
#   build-fastdl.sh            update
#   build-fastdl.sh --clean    also delete files that no longer exist in the game
set -euo pipefail

ROOT=/srv/tf2
TF="$ROOT/server/tf"
OUT="${FASTDL_DIR:-$ROOT/fastdl}"
STOCK="$ROOT/stock-maps.list"
clean=0; [[ ${1:-} == --clean ]] && clean=1

mkdir -p "$OUT"
declare -A keep=()
made=0

add() {   # add <file> <path relative to tf/>
    local src=$1 rel=$2 dst="$OUT/$2.bz2"
    keep["$rel.bz2"]=1
    if [[ ! -f $dst || $src -nt $dst ]]; then
        mkdir -p "$(dirname "$dst")"
        nice -n 15 bzip2 -9 -c "$src" > "$dst.tmp" && mv "$dst.tmp" "$dst"
        made=$((made + 1))
    fi
}

for bsp in "$TF"/maps/*.bsp; do
    name=$(basename "$bsp" .bsp)
    grep -qxF "$name" "$STOCK" && continue
    add "$bsp" "maps/$name.bsp"
done

for dir in "$TF"/custom/*/; do
    for sub in models materials sound particles; do
        [[ -d $dir$sub ]] || continue
        while IFS= read -r -d '' f; do
            add "$f" "${f#"$dir"}"
        done < <(find "$dir$sub" -type f ! -name '*.dep' -print0)
    done
done

removed=0
if (( clean )); then
    while IFS= read -r -d '' f; do
        rel=${f#"$OUT/"}
        [[ -n ${keep[$rel]:-} ]] || { rm -f "$f"; removed=$((removed + 1)); }
    done < <(find "$OUT" -type f -name '*.bz2' -print0)
    find "$OUT" -type d -empty -delete
fi

echo "fastdl: ${#keep[@]} files, $made compressed now, $removed removed ($(du -sh "$OUT" | cut -f1))"
