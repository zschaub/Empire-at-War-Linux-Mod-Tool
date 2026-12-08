#!/bin/bash

# "================================================================================"
# "EAW Linux ModTool v1.1.0"
# "Original by Alexey Skywalker - fork by Brian Zschau"
# "================================================================================"
#
# Helper functions. Sourced by EAWM_BUILD.sh (after file_arrays.sh).
# Globals used here (set by the caller):
#   TOOL_DIR    absolute path of the EAW_LMT folder
#   MEG_PREFIX  unique prefix for this mod's megs (the output mod name)
#   F_DEST      absolute path of the output Mods/<name>/DATA folder
#   BUILT_MEGS  array, filled with the names of the megs produced for this mod

MIN_PACK_FILES=250          # below this many packable files a folder is copied loose
MAX_FILES=1200              # max files per meg
MAX_SIZE=1500000000         # max bytes per meg

LOWERCASE()
{
    echo "${1,,}"
}

SANITIZE_NAME()
{
    echo "${1//[^A-Za-z0-9_-]/_}"
}

# Uppercase every folder inside a mod, in place (skips the tool's own folder).
CAPITAL()
{
    local root=$1 dir base parent newname
    find "$root" -mindepth 1 -depth -type d -print0 | while IFS= read -r -d '' dir; do
        if [[ "$dir" == "$TOOL_DIR" || "$dir" == "$TOOL_DIR"/* ]]; then
            continue
        fi
        base=$(basename "$dir")
        parent=$(dirname "$dir")
        newname="${base^^}"
        if [[ "$base" != "$newname" ]]; then
            if [[ -e "$parent/$newname" ]]; then
                # Two folders differing only by case: merge them
                rsync -a "$dir/" "$parent/$newname/" && rm -rf "$dir"
                echo "merged '$dir' -> '$parent/$newname'"
            else
                mv -v "$dir" "$parent/$newname"
            fi
        fi
    done
}

# Rename DATA/MegaFiles.xml (any case) to megafiles.xml, if present.
NORMALIZE_MEGAFILES()
{
    local data=$1 found
    found=$(find "$data" -maxdepth 1 -type f -iname "megafiles.xml" | head -n 1)
    if [[ -n "$found" && "$(basename "$found")" != "megafiles.xml" ]]; then
        mv -v "$found" "$data/megafiles.xml"
    fi
}

# Warn when there is probably not enough free disk space for the build.
SPACE_CHECK()
{
    local art=$1 need avail_dest avail_tmp
    [[ -d "$art" ]] || return 0
    need=$(du -sb "$art" 2>/dev/null | cut -f1)
    avail_dest=$(df --output=avail -B1 "$F_DEST" 2>/dev/null | tail -n 1)
    avail_tmp=$(df --output=avail -B1 "$TOOL_DIR" 2>/dev/null | tail -n 1)
    [[ -n "$need" && -n "$avail_dest" && -n "$avail_tmp" ]] || return 0
    echo "ART folder size: $(numfmt --to=iec "$need"), free at destination: $(numfmt --to=iec "$avail_dest")"
    if (( avail_dest < need + 2 * MAX_SIZE )); then
        echo "WARNING: free space at the destination may not be enough for this mod."
    fi
    if (( avail_tmp < 2 * MAX_SIZE )); then
        echo "WARNING: free space next to the tool (TEMP folder) may not be enough."
    fi
}

# Copy a list of relative paths from SRC to DEST, keeping the folder structure.
COPY_REL_FILES()
{
    local src=$1 dest=$2
    shift 2
    (( $# == 0 )) && return 0
    mkdir -p "$dest"
    printf '%s\0' "$@" | rsync -a --from0 --files-from=- "$src/" "$dest/"
}

# Sort the files of one ART folder into loose files and packed megs.
#   $1 KIND        TEXTURES or MODELS (folder name under DATA/ART)
#   $2 SRC         source folder
#   $3 LOOSE       destination for files that stay loose
#   $4 WORK        temp folder used for packing
#   $5 EXTS        space separated, lowercase extensions that get packed
#   $6 VANILLA     optional name of an array of vanilla file names to keep loose
PROCESS_ART_FOLDER()
{
    local kind=$1 src=$2 loose=$3 work=$4 exts=" $5 " vanilla_name=$6
    if [[ ! -d "$src" ]]; then
        echo "No ART/$kind folder, skipping"
        return 0
    fi
    echo "Processing ART/$kind"

    local -A vanilla=()
    if [[ -n "$vanilla_name" ]]; then
        local -n vlist=$vanilla_name
        local v
        for v in "${vlist[@]}"; do
            vanilla["${v,,}"]=1
        done
    fi

    # Every file, recursively, with its size: "<size> <relative path>"
    local -a entries=() pack=() pack_sizes=() loose_files=()
    mapfile -d '' -t entries < <(cd "$src" && find . -type f -printf '%s %P\0' | sort -z -k2 -V)

    local entry size rel name lname ext n_vanilla=0 n_icons=0 n_other=0
    for entry in "${entries[@]}"; do
        size=${entry%% *}
        rel=${entry#* }
        name=${rel##*/}
        lname=${name,,}
        ext=${lname##*.}
        if [[ "$kind" == "TEXTURES" && "${rel^^}" == ICONS/* ]]; then
            loose_files+=("$rel"); n_icons=$((n_icons + 1))
        elif [[ -n "${vanilla[$lname]:-}" ]]; then
            loose_files+=("$rel"); n_vanilla=$((n_vanilla + 1))
        elif [[ "$exts" != *" $ext "* ]]; then
            loose_files+=("$rel"); n_other=$((n_other + 1))
        else
            pack+=("$rel"); pack_sizes+=("$size")
        fi
    done

    echo "$kind: ${#entries[@]} files total, ${#pack[@]} packable," \
         "kept loose: $n_vanilla vanilla-named, $n_icons icons, $n_other other types"

    if (( ${#pack[@]} < MIN_PACK_FILES )); then
        echo "Low number of packable files, copying ART/$kind loose instead"
        loose_files+=("${pack[@]}")
        pack=()
    fi

    COPY_REL_FILES "$src" "$loose" "${loose_files[@]}" || { echo "ERROR: copying loose $kind files failed"; return 1; }
    (( ${#pack[@]} == 0 )) && return 0

    # Split into chunks limited by file count and size, pack each chunk
    local i idx=1 count=0 total=0
    local -a chunk=()
    for i in "${!pack[@]}"; do
        size=${pack_sizes[$i]}
        if (( count > 0 && (count + 1 > MAX_FILES || total + size > MAX_SIZE) )); then
            PACK_CHUNK "$kind" "$src" "$work" "$idx" "$total" "${chunk[@]}" || return 1
            idx=$((idx + 1)); chunk=(); count=0; total=0
        fi
        chunk+=("${pack[$i]}")
        count=$((count + 1))
        total=$((total + size))
    done
    PACK_CHUNK "$kind" "$src" "$work" "$idx" "$total" "${chunk[@]}" || return 1
}

# Pack one chunk of files into a meg and move it to F_DEST.
PACK_CHUNK()
{
    local kind=$1 src=$2 work=$3 idx=$4 total=$5
    shift 5
    local folder="$work/${kind}_$idx"
    local cap=${kind,,}; cap=${cap^}          # Textures / Models
    local out="${MEG_PREFIX}_${cap}_${idx}.meg"

    echo "Preparing $out ($# files, $(numfmt --to=iec "$total"))"
    rm -rf "$folder"
    COPY_REL_FILES "$src" "$folder/DATA/ART/$kind" "$@" || { echo "ERROR: copying files for $out failed"; return 1; }
    sed "s/@ID@/$MEG_PREFIX/g" "$TOOL_DIR/build.cfg" > "$folder/build.cfg"

    Pack_func "$folder" || return 1

    local meg
    meg=$(find "$folder" -type f -iname "*_${kind}.meg" | head -n 1)
    if [[ -z "$meg" ]]; then
        echo "ERROR: yvaw-build did not produce a $kind meg in $folder"
        return 1
    fi
    mv "$meg" "$F_DEST/$out" || return 1
    BUILT_MEGS+=("$out")
    rm -rf "$folder"
    echo "Created $out"
}

Pack_func()
{
    local folder=$1
    local rel=${folder#"$TOOL_DIR"/}           # yvaw-build gets a path relative to the tool folder
    echo "Running yvaw-build.exe for $rel"
    # Distro-packaged Wine Mono (e.g. Fedora) needs the 32-bit MinGW runtime DLLs,
    # which live outside Wine's search path; add them through WINEPATH.
    local mingw32_bin=/usr/i686-w64-mingw32/sys-root/mingw/bin winepath=${WINEPATH:-}
    if [[ -d "$mingw32_bin" ]]; then
        winepath="Z:${mingw32_bin//\//\\}${winepath:+;$winepath}"
    fi
    ( cd "$TOOL_DIR" && WINEPATH="$winepath" wine cmd /c ".\\yvaw-build.exe cook" "$rel" "$rel" )
    local rc=$?
    if (( rc != 0 )); then
        echo "ERROR: yvaw-build.exe failed (exit code $rc) for $rel"
        return 1
    fi
}

# Write megafiles.xml for the mod.
#   $1 BASE   xml to start from (keeps all its entries)
#   $2 EXTRA  optional xml whose extra <File> entries get added (submod's own list)
#   $3 OUT    output file
#   $@        meg file names to add last (in DATA)
WRITE_MEGAFILES()
{
    local base=$1 extra=$2 out=$3
    shift 3
    local re='<File>[[:space:]]*([^<]*[^<[:space:]])[[:space:]]*</File>'
    local -A seen=()
    local -a add=()
    local line entry key

    if ! grep -q '</Mega_Files>' "$base"; then
        echo "ERROR: $base has no </Mega_Files> tag"
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ $re ]]; then
            key=${BASH_REMATCH[1],,}; key=${key//\//\\}
            seen["$key"]=1
        fi
    done < "$base"

    ADD_ENTRY()
    {
        local key=${1,,}; key=${key//\//\\}
        if [[ -z "${seen[$key]:-}" ]]; then
            seen["$key"]=1
            add+=("$1")
        fi
    }

    if [[ -n "$extra" && -f "$extra" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ "$line" =~ $re ]] && ADD_ENTRY "${BASH_REMATCH[1]}"
        done < "$extra"
    fi
    for entry in "$@"; do
        ADD_ENTRY "Data\\$entry"
    done

    local eol=""
    grep -q $'\r' "$base" && eol=$'\r'
    local new_lines tmp
    new_lines=$(mktemp)
    tmp=$(mktemp)
    for entry in "${add[@]}"; do
        printf '  <File>%s</File>%s\n' "$entry" "$eol"
    done > "$new_lines"

    awk '
        FILENAME == ARGV[1] { lines[++n] = $0; next }
        /<\/Mega_Files>/ && !done { for (i = 1; i <= n; i++) print lines[i]; done = 1 }
        { print }
    ' "$new_lines" "$base" > "$tmp"
    rm -f "$new_lines"
    if ! grep -q '</Mega_Files>' "$tmp"; then
        echo "ERROR: generated megafiles.xml is missing </Mega_Files>, not writing $out"
        rm -f "$tmp"
        return 1
    fi
    mv "$tmp" "$out" || return 1
    echo "megafiles.xml created with ${#add[@]} new entries."
}
