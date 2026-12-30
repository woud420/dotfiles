#!/bin/bash
# Only wrap local, interactive SSH in terminals that can display a label.
if [[ $- != *i* || -n ${SSH_CONNECTION:-} || ( -z ${ZSH_VERSION:-} && -z ${BASH_VERSION:-} ) ]]; then
    return 0
fi

if [[ ${REX_BLOCK:-} == block:* ]]; then
    _ssh_label_target=rex
elif [[ ${TERM_PROGRAM:-} == ghostty && $OSTYPE == darwin* ]]; then
    _ssh_label_target=ghostty
elif [[ -n ${KITTY_WINDOW_ID:-} && ${TERM:-} == xterm-kitty && ${JM_KITTY_DOCK:-} == 1 ]]; then
    _ssh_label_target=kitty
else
    return 0
fi

_ssh_destination() {
    local OPTIND=1 OPTARG opt target='' option
    # Parse a copy of argv. Never run ssh -G or evaluate ssh_config a second time.
    while (( $# )); do
        OPTIND=1
        while getopts ':46AaCfGgKkMNnqsTtVvXxYyZB:b:c:D:E:e:F:I:i:J:L:l:m:O:o:P:p:Q:R:S:W:w:' opt; do
            case "$opt" in
                [fGNnOQsTVWZ]|':'|'?') return 1 ;;
                o)
                    option=${OPTARG//[[:space:]=]/}
                    case $(printf '%s' "$option" | LC_ALL=C /usr/bin/tr '[:upper:]' '[:lower:]') in
                        remotecommand*|sessiontypenone|sessiontypesubsystem|requestttyno|stdinnullyes|forkafterauthenticationyes) return 1 ;;
                    esac
                    ;;
            esac
        done
        shift $((OPTIND - 1))
        (( $# )) || break
        [[ -z $target && -n $1 ]] || return 1
        target=$1
        shift
    done
    REPLY=${target##*@}
    if [[ $target == ssh://* ]]; then
        REPLY=${REPLY#ssh://}
        REPLY=${REPLY%%/*}
        if [[ $REPLY != \[* ]]; then REPLY=${REPLY%%:*}; fi
    fi
    if [[ $REPLY == \[*\]* ]]; then
        REPLY=${REPLY#\[}
        REPLY=${REPLY%%\]*}
    fi
    [[ -n $REPLY && $REPLY != -* && $REPLY != *[[:space:][:cntrl:]]* ]]
}

# Both adapters return the old title on entry and restore it on exit.
_ssh_title() {
    local dir="$HOME/.config/shell-functions/ssh" device restore=""
    case $_ssh_label_target in
        ghostty)
            device=$(/usr/bin/tty) || return 1
            /usr/bin/osascript "$dir/ghostty.applescript" "$device" "$@"
            ;;
        rex)
            # Rex infers numeric arguments. Keep labels like "007" as strings.
            [[ $# == 1 ]] || restore="previous=:${2}"
            command rex --autostart=false --timeout 2s 'do' -b "$REX_BLOCK" \
                "$dir/rex.lua" "id=$REX_BLOCK" "title=$1" ${restore:+"$restore"}
            ;;
    esac
}

# A subshell scopes the traps to this login in both Bash and Zsh.
_ssh_with_label() (
    local encoded previous label="🏘️ [$1]" host="$1"
    shift
    trap 'exit 130' INT
    if [[ $_ssh_label_target == kitty ]]; then
        encoded=$(printf '%s' "$host" | /usr/bin/base64)
        trap 'printf "\033]133;D\007\033]1337;SetUserVar=jm_ssh_dock\007"' EXIT
        printf '\033]133;C\007\033]1337;SetUserVar=jm_ssh_dock=%s\007' "$encoded"
    else
        if [[ $_ssh_label_target == rex && ${#label} -gt 128 ]]; then label="${label:0:125}…]"; fi
        if previous=$(_ssh_title "$label" 2>/dev/null); then
            trap '_ssh_title "$label" "$previous" >/dev/null 2>&1' EXIT
        elif [[ $_ssh_label_target == ghostty ]]; then
            # Normal title fallback when macOS Automation is unavailable.
            trap 'printf "\033]2;\007"' EXIT
            printf '\033]2;%s\007' "$label"
        fi
    fi
    command ssh "$@"
)

ssh() {
    if [[ -n ${ZSH_VERSION:-} ]]; then emulate -L zsh; fi
    local REPLY
    if [[ -t 0 && -t 1 && -t 2 ]] && _ssh_destination "$@"; then
        _ssh_with_label "$REPLY" "$@"
    else
        command ssh "$@"
    fi
}
