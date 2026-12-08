#!/bin/bash

# "================================================================================"
# "EAW Linux ModTool v1.1.0"
# "Original by Alexey Skywalker - fork by Brian Zschau"
# "================================================================================"
#
# Defines BUILD_MOD. Sourced by EAWM_BUILD.sh (after file_arrays.sh and Utilities.sh).
# Needs TOOL_DIR and MODS_DIR to be set.

# BUILD_MOD <mod_root> <out_name> [parent_out_name]
#   mod_root         folder containing the mod's DATA folder
#   out_name         output folder name under Mods/ (also the meg prefix)
#   parent_out_name  for submods: the already built parent under Mods/
BUILD_MOD()
{
    local mod_root=$1 out_name=$2 parent=$3
    local work="$TOOL_DIR/TEMP/$out_name"
    local rc

    _BUILD_MOD_STEPS "$mod_root" "$out_name" "$parent" "$work"
    rc=$?
    rm -rf "$work" "$TOOL_DIR/_log"
    rmdir "$TOOL_DIR/TEMP" 2>/dev/null
    return $rc
}

_BUILD_MOD_STEPS()
{
    local mod_root=$1 out_name=$2 parent=$3 work=$4
    local mod_out="$MODS_DIR/$out_name"
    local parent_xml=""

    MEG_PREFIX=$out_name
    BUILT_MEGS=()
    F_DEST="$mod_out/DATA"

    echo "================================================================================"
    echo "BUILDING $out_name"
    echo "  source: $mod_root"
    echo "  output: $mod_out"
    [[ -n "$parent" ]] && echo "  submod of: $parent"
    echo "================================================================================"

    if [[ -z "$out_name" || -z "$MODS_DIR" ]]; then
        echo "ERROR: internal error, empty output name or Mods folder"
        return 1
    fi
    if [[ "$mod_root" == "$mod_out" || "$mod_root" == "$mod_out"/* ]]; then
        echo "ERROR: the source mod is the output folder itself ($mod_out); pass the Workshop copy instead"
        return 1
    fi

    if [[ -n "$parent" ]]; then
        parent_xml="$MODS_DIR/$parent/DATA/megafiles.xml"
        if [[ ! -f "$parent_xml" ]]; then
            echo "ERROR: parent mod $parent has not been built ($parent_xml missing)"
            return 1
        fi
    fi

    echo "Normalizing folder names"
    CAPITAL "$mod_root"
    local data="$mod_root/DATA"
    if [[ ! -d "$data" ]]; then
        echo "ERROR: no DATA folder in $mod_root"
        return 1
    fi
    NORMALIZE_MEGAFILES "$data"

    echo "Removing previous build of $out_name (if any)"
    rm -rf "$mod_out" "$work"
    mkdir -p "$F_DEST" "$work" || return 1

    SPACE_CHECK "$data/ART"

    local misc_size
    misc_size=$(du -sb --exclude="$data/ART/MODELS" --exclude="$data/ART/TEXTURES" "$data" 2>/dev/null | cut -f1)
    echo "Copying miscellaneous files (${misc_size:+$(numfmt --to=iec "$misc_size"), }this can take a few minutes)"
    rsync -a --info=progress2 --no-inc-recursive \
        --exclude='/ART/MODELS/' --exclude='/ART/TEXTURES/' --exclude='/megafiles.xml' \
        "$data/" "$F_DEST/" || { echo "ERROR: copying miscellaneous files failed"; return 1; }

    PROCESS_ART_FOLDER TEXTURES "$data/ART/TEXTURES" "$F_DEST/ART/TEXTURES" "$work" "dds tga" TEXTURES || return 1
    PROCESS_ART_FOLDER MODELS   "$data/ART/MODELS"   "$F_DEST/ART/MODELS"   "$work" "alo ala" ""       || return 1

    local base extra=""
    if [[ -n "$parent_xml" ]]; then
        base=$parent_xml
        extra="$data/megafiles.xml"
    elif [[ -f "$data/megafiles.xml" ]]; then
        base="$data/megafiles.xml"
    else
        base="$TOOL_DIR/basemegafiles.xml"
    fi
    echo "Writing megafiles.xml (base: $base)"
    WRITE_MEGAFILES "$base" "$extra" "$F_DEST/megafiles.xml" "${BUILT_MEGS[@]}" || return 1

    echo "ALL OPERATIONS FOR $out_name EXECUTED SUCCESSFULLY (${#BUILT_MEGS[@]} megs)"
}
