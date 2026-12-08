#!/bin/bash

# "================================================================================"
# "EAW Linux ModTool v1.1.0"
# "Original by Alexey Skywalker - fork by Brian Zschau"
# "================================================================================"

VERSION="v1.1.0"
TOOL_DIR="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)"
cd "$TOOL_DIR" || exit 1

source "$TOOL_DIR/file_arrays.sh"
source "$TOOL_DIR/Utilities.sh"
source "$TOOL_DIR/PROCESSOR.sh"

TOOL=("PROCESSOR.sh" "file_arrays.sh" "Utilities.sh" "yvaw-build.exe" "build.cfg" "basemegafiles.xml")
EAW_APPID=32470
GAME_SUBDIR="common/Star Wars Empire at War"

PAUSE()
{
    [[ -t 0 ]] && read -r -p "$1"
}

FAIL_EXIT()
{
    PAUSE "Press Enter to close this window..."
    exit 1
}

USAGE()
{
    cat <<EOF
EAW Linux ModTool $VERSION

Usage:
  bash EAWM_BUILD.sh                     pack the mod this EAW_LMT folder is placed in
  bash EAWM_BUILD.sh MOD [MOD ...]       pack one or more mods
  bash EAWM_BUILD.sh BASE:SUB1:SUB2      pack a mod and a stack of submods (bottom to top)
  bash EAWM_BUILD.sh "STEAMMOD=SUB2 STEAMMOD=SUB1 STEAMMOD=BASE"
                                         same, pasted straight from your Steam launch options

MOD is a Steam Workshop ID (e.g. 1125571106) or a path to a mod folder
(the folder containing DATA). Mods are packed in the order given and the
results are written to <EAW>/corruption/Mods/<ID>.

For a chain, each mod is packed on top of the ones before it: its
megafiles.xml loads the megs of every mod below it first, then its own, so
higher mods override lower ones. In Steam launch options the top-most mod is
written first, which is why pasted STEAMMOD= lists are read in reverse.

Options:
  -h, --help    show this help
EOF
}

INITIAL_CHECK()
{
    echo "CHECKING REQUIREMENTS:"
    if command -v wine &> /dev/null; then
        echo "Wine is installed: $(wine --version)"
    else
        echo "WARNING: Wine is not installed."
        echo "Please install it from the terminal using the package manager of your system:"
        echo "      Debian distros: sudo apt install wine"
        echo "      Arch distros: sudo pacman -S wine"
        echo "      Fedora distros: sudo dnf install wine"
        echo "IMPORTANT:"
        echo "      Flatpak version of wine won't work"
        echo "      After installing wine, run winecfg in a terminal and let it do its work"
        echo "Afterwards run: ls ~/.wine/drive_c/windows/mono/ , you should see mono-2.0 or similar."
        echo "Mono is REQUIRED to run this program"
        FAIL_EXIT
    fi

    local prefix="${WINEPREFIX:-$HOME/.wine}"
    local mono_dir mono_found=""
    for mono_dir in "$prefix/drive_c/windows/mono" /usr/share/wine/mono /usr/lib/wine/mono \
                    /usr/lib64/wine/mono /opt/wine*/share/wine/mono; do
        [[ -d "$mono_dir" ]] && [[ -n "$(ls -A "$mono_dir" 2>/dev/null)" ]] && { mono_found=$mono_dir; break; }
    done
    if [[ -n "$mono_found" ]]; then
        echo "Wine Mono found in $mono_found"
        # Distro-packaged Mono (Fedora's wine-mono) links its 32-bit runtime against
        # libgcc_s_dw2-1.dll but does not pull in the package that ships it.
        if [[ "$mono_found" != "$prefix"/* ]] \
           && grep -qa 'libgcc_s_dw2-1.dll' "$mono_found"/*/bin/libmono-2.0-x86.dll 2>/dev/null \
           && [[ ! -f /usr/i686-w64-mingw32/sys-root/mingw/bin/libgcc_s_dw2-1.dll ]]; then
            echo "WARNING: Wine Mono needs libgcc_s_dw2-1.dll, which is not installed."
            echo "         Packing will fail with 'Could not load Mono'. Install it with:"
            echo "             Fedora: sudo dnf install mingw32-libgcc mingw32-winpthreads"
        fi
    else
        echo "WARNING: Wine Mono not found (checked $prefix/drive_c/windows/mono and /usr/share/wine/mono)"
        echo "         Run winecfg once to install it. Packing will likely fail without it."
    fi

    if ! command -v rsync &> /dev/null; then
        echo "WARNING: rsync is not installed and is required."
        echo "Please install it from the terminal using the package manager of your system:"
        echo "      Debian distros: sudo apt install rsync"
        echo "      Arch distros: sudo pacman -S rsync"
        echo "      Fedora distros: sudo dnf install rsync"
        FAIL_EXIT
    fi
    echo "rsync is installed"

    echo "CHECKING TOOLS"
    local element
    for element in "${TOOL[@]}"; do
        if [[ ! -f "$TOOL_DIR/$element" ]]; then
            echo "WARNING: $element is not present, Aborting. Please place $element next to this script file."
            FAIL_EXIT
        fi
        echo "$element is present"
    done
    echo -e "CHECK COMPLETE. PROCEEDING \n"
}

# Collect every Steam library folder (steamapps) we can find.
FIND_LIBRARIES()
{
    local -a candidates=()
    local -A seen=()
    local root vdf line path lib

    [[ "$TOOL_DIR" == */steamapps/* ]] && candidates+=("${TOOL_DIR%%/steamapps/*}/steamapps")
    for root in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" \
                "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" \
                "$HOME/.var/app/com.valvesoftware.Steam/data/Steam"; do
        [[ -d "$root/steamapps" ]] || continue
        candidates+=("$root/steamapps")
        for vdf in "$root/steamapps/libraryfolders.vdf" "$root/config/libraryfolders.vdf"; do
            [[ -f "$vdf" ]] || continue
            while IFS= read -r line; do
                if [[ "$line" =~ \"path\"[[:space:]]+\"([^\"]+)\" ]]; then
                    path=${BASH_REMATCH[1]//\\\\/\\}
                    candidates+=("$path/steamapps")
                fi
            done < "$vdf"
        done
    done

    LIBRARIES=()
    for lib in "${candidates[@]}"; do
        [[ -d "$lib" ]] || continue
        lib=$(realpath "$lib")
        [[ -n "${seen[$lib]:-}" ]] && continue
        seen["$lib"]=1
        LIBRARIES+=("$lib")
    done
}

FIND_GAME()
{
    local lib
    GAME_STEAMAPPS=""
    for lib in "${LIBRARIES[@]}"; do
        if [[ -d "$lib/$GAME_SUBDIR/corruption" ]]; then
            GAME_STEAMAPPS=$lib
            MODS_DIR="$lib/$GAME_SUBDIR/corruption/Mods"
            return 0
        fi
    done
    return 1
}

# RESOLVE_MOD <id|path>  -> sets RESOLVED_ROOT and RESOLVED_NAME
RESOLVE_MOD()
{
    local arg=$1 lib
    RESOLVED_ROOT=""
    RESOLVED_NAME=""
    if [[ "$arg" =~ ^[0-9]+$ ]]; then
        for lib in "${LIBRARIES[@]}"; do
            if [[ -d "$lib/workshop/content/$EAW_APPID/$arg" ]]; then
                RESOLVED_ROOT="$lib/workshop/content/$EAW_APPID/$arg"
                break
            fi
        done
        if [[ -z "$RESOLVED_ROOT" && -d "$arg" ]]; then
            RESOLVED_ROOT=$(realpath "$arg")
        fi
    elif [[ -d "$arg" ]]; then
        RESOLVED_ROOT=$(realpath "$arg")
    fi
    if [[ -z "$RESOLVED_ROOT" ]]; then
        echo "ERROR: mod '$arg' not found (not a folder, and no Workshop item with that ID)"
        return 1
    fi
    if [[ -z "$(find "$RESOLVED_ROOT" -maxdepth 1 -type d -iname data | head -n 1)" ]]; then
        echo "ERROR: $RESOLVED_ROOT has no DATA folder"
        return 1
    fi
    RESOLVED_NAME=$(SANITIZE_NAME "$(basename "$RESOLVED_ROOT")")
}

declare -A STATUS=()
declare -A LAUNCH_OF=()
declare -a ORDER=()

# RUN_ONE <id|path> [parent_name] [parent_launch]
#   Builds one mod (on top of parent_name if given). Sets LAST_NAME and
#   LAST_LAUNCH (the full launch options for this mod and everything below it).
RUN_ONE()
{
    local arg=$1 parent=$2 parent_launch=$3
    LAST_NAME=""
    LAST_LAUNCH=""
    if ! RESOLVE_MOD "$arg"; then
        [[ -z "${STATUS[$arg]:-}" ]] && ORDER+=("$arg")
        STATUS["$arg"]="FAILED (not found)"
        return 1
    fi
    LAST_NAME=$RESOLVED_NAME
    LAST_LAUNCH="MODPATH=Mods/$LAST_NAME${parent_launch:+ $parent_launch}"
    if [[ "${STATUS[$LAST_NAME]:-}" == "OK" && "${LAUNCH_OF[$LAST_NAME]}" == "$LAST_LAUNCH" ]]; then
        echo "$LAST_NAME already built in this run with the same parents, skipping"
        return 0
    fi
    [[ -z "${STATUS[$LAST_NAME]:-}" ]] && ORDER+=("$LAST_NAME")
    if [[ -n "${STATUS[$LAST_NAME]:-}" ]]; then
        echo "WARNING: $LAST_NAME was already built in this run with different parents; rebuilding, the earlier build is replaced"
    fi
    unset 'LAUNCH_OF[$LAST_NAME]'
    if BUILD_MOD "$RESOLVED_ROOT" "$LAST_NAME" "$parent"; then
        STATUS["$LAST_NAME"]="OK"
        LAUNCH_OF["$LAST_NAME"]=$LAST_LAUNCH
        return 0
    fi
    STATUS["$LAST_NAME"]="FAILED"
    return 1
}

# RUN_CHAIN <base> [submod ...]
#   Builds base, then each submod on top of everything before it.
RUN_CHAIN()
{
    local parent="" launch="" i
    local -a chain=("$@")
    for (( i = 0; i < ${#chain[@]}; i++ )); do
        if ! RUN_ONE "${chain[$i]}" "$parent" "$launch"; then
            local j
            for (( j = i + 1; j < ${#chain[@]}; j++ )); do
                echo "Skipping ${chain[$j]} because a mod below it failed"
                [[ -z "${STATUS[${chain[$j]}]:-}" ]] && ORDER+=("${chain[$j]}")
                STATUS["${chain[$j]}"]="SKIPPED (a parent failed)"
            done
            return 1
        fi
        parent=$LAST_NAME
        launch=$LAST_LAUNCH
    done
}

# Turn pasted Steam launch options into chain jobs.
#   "STEAMMOD=A STEAMMOD=B STEAMMOD=C" (A on top, C at the bottom) -> job "C:B:A"
#   MODPATH=Mods/<ID> is accepted too (e.g. launch lines printed by this tool).
PARSE_ARGS()
{
    JOBS=()
    local -a group=() words=()
    local arg word id
    FLUSH_GROUP()
    {
        (( ${#group[@]} == 0 )) && return
        local k job=""
        for (( k = ${#group[@]} - 1; k >= 0; k-- )); do
            job+="${job:+:}${group[$k]}"
        done
        JOBS+=("$job")
        group=()
    }
    for arg in "$@"; do
        if [[ "$arg" =~ ^[[:space:]]*(STEAMMOD|MODPATH)= ]]; then
            read -r -a words <<< "$arg"
            for word in "${words[@]}"; do
                case "$word" in
                    STEAMMOD=*) group+=("${word#STEAMMOD=}") ;;
                    MODPATH=*)
                        id=${word#MODPATH=}; id=${id%/}; id=${id##*/}
                        group+=("$id") ;;
                    *) ;;   # ignore %command% and other launch options
                esac
            done
        else
            FLUSH_GROUP
            JOBS+=("$arg")
        fi
    done
    FLUSH_GROUP
}

# ---------------------------------------------------------------- main

for a in "$@"; do
    if [[ "$a" == "-h" || "$a" == "--help" ]]; then
        USAGE
        exit 0
    fi
done

LOG_FILE="$TOOL_DIR/EAWM_log.txt"
if [[ -z "$LOGGING_ACTIVE" ]]; then
    export LOGGING_ACTIVE=1
    exec > >(tee "$LOG_FILE") 2>&1
fi

echo "================================================================================"
echo "EAW Linux ModTool $VERSION"
echo "Original by Alexey Skywalker - fork by Brian Zschau"
echo "================================================================================"
INITIAL_CHECK

FIND_LIBRARIES
if ! FIND_GAME; then
    echo "ERROR: could not find Star Wars Empire at War in any Steam library:"
    printf '   %s\n' "${LIBRARIES[@]}"
    FAIL_EXIT
fi
echo "Game found in: $GAME_STEAMAPPS"
echo "Output folder: $MODS_DIR"
mkdir -p "$MODS_DIR"

PARSE_ARGS "$@"
if (( ${#JOBS[@]} == 0 )); then
    # Classic mode: this tool sits next to the mod's DATA folder
    JOBS=("$(dirname "$TOOL_DIR")")
fi

for job in "${JOBS[@]}"; do
    if [[ "$job" == *:* && ! -d "$job" ]]; then
        IFS=':' read -r -a chain <<< "$job"
        echo "Mod chain (bottom to top): ${chain[*]}"
        RUN_CHAIN "${chain[@]}"
    else
        RUN_CHAIN "$job"
    fi
done

echo -e "\n"
echo "================================================================================"
echo "SUMMARY"
failed=0
for name in "${ORDER[@]}"; do
    printf '  %-20s %s\n' "$name" "${STATUS[$name]}"
    [[ "${STATUS[$name]}" != "OK" ]] && failed=1
done
if (( ${#LAUNCH_OF[@]} > 0 )); then
    echo ""
    echo "Launch options (use the line of the top-most mod you want to play):"
    for name in "${ORDER[@]}"; do
        [[ -n "${LAUNCH_OF[$name]:-}" ]] && printf '  %-20s %s\n' "$name:" "${LAUNCH_OF[$name]}"
    done
    echo "If you want a separate launcher for the mod, add this before MODPATH:"
    echo "  STEAM_COMPAT_DATA_PATH=\"$GAME_STEAMAPPS/compatdata/$EAW_APPID\" %command%"
fi
(( failed )) && echo "" && echo "Some mods FAILED, check $LOG_FILE for details."
echo "================================================================================"
PAUSE "Press Enter to finish the program..."
exit $failed
