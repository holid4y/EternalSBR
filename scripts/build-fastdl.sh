#!/usr/bin/env bash
# Fills the FastDL folder with bz2 copies of everything clients may need to download:
# custom maps (not in stock-maps.list) and models/materials/sounds from tf/custom.
# Only new or changed files get compressed again. The folder is served over HTTPS
# (Cloudflare R2, see fastdl-r2.sh), and sv_downloadurl points there.
#
# eternal-content.json lists every file with its real size: the Eternal launcher downloads
# them all before joining a server tagged "eternalpack", into the game's download folder.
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
declare -A keep=() size=()
made=0

add() {   # add <file> <path relative to tf/>
    local src=$1 rel=$2 dst="$OUT/$2.bz2"
    keep["$rel.bz2"]=1
    size["$rel"]=$(stat -c %s "$src")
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
        # no .dx80.vtx/.sw.vtx: the game has no DirectX 8 or software mode any more
        done < <(find "$dir$sub" -type f ! -name '*.dep' ! -name '*.dx80.vtx' ! -name '*.sw.vtx' -print0)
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

{
    printf '{"version":1,"files":['
    sep=""
    for rel in "${!size[@]}"; do
        printf '%s{"path":"%s","size":%s}' "$sep" "$rel" "${size[$rel]}"
        sep=","
    done
    printf ']}\n'
} > "$OUT/eternal-content.json.tmp" && mv "$OUT/eternal-content.json.tmp" "$OUT/eternal-content.json"

echo "fastdl: ${#keep[@]} files, $made compressed now, $removed removed ($(du -sh "$OUT" | cut -f1))"
