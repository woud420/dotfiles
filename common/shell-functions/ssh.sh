#!/bin/bash
# Local interactive shells only. The server's normal shell and argv stay intact.
if [[ $- == *i* && -z ${SSH_CONNECTION:-} && ( -n ${ZSH_VERSION:-} || -n ${BASH_VERSION:-} ) ]] &&
   { [[ ${REX_BLOCK:-} == block:* ]] ||
     [[ ${TERM_PROGRAM:-} == ghostty && $OSTYPE == darwin* ]] ||
     [[ -n ${KITTY_WINDOW_ID:-} && ${TERM:-} == xterm-kitty && ${JM_KITTY_DOCK:-} == 1 ]]; }; then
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

    _ssh_ghostty_title() {
        # Find our TTY even if focus moved. Only undo our own override.
        local device
        device=$(/usr/bin/tty) || return 1
        /usr/bin/osascript - "$device" "$@" <<'APPLESCRIPT'
on run args
    set device to item 1 of args
    set labelText to item 2 of args
    with timeout of 1 second
        tell application "Ghostty"
            repeat with win in windows
                repeat with paneTab in tabs of win
                    if device is in (get tty of terminals of paneTab) then
                        set oldTitle to name override of paneTab
                        if oldTitle is missing value then set oldTitle to ""
                        if (count args) is 2 then
                            set name override of paneTab to labelText
                            return oldTitle
                        else if oldTitle is labelText then
                            set name override of paneTab to item 3 of args
                        end if
                        return
                    end if
                end repeat
            end repeat
        end tell
    end timeout
    error "No matching Ghostty tab"
end run
APPLESCRIPT
    }

    _ssh_rex_label() {
        # Pass values as data. Prefix the saved name so Rex keeps numeric labels as strings.
        local restore=""
        [[ $# == 1 ]] || restore="previous=:${2}"
        command rex --autostart=false --timeout 2s do -b "$REX_BLOCK" -e '
            local args = rex.args
            for _, block in ipairs(rex.session.list_blocks({}).blocks) do
                if block.block_id == args.id then
                    if args.previous and block.label ~= args.title then return end
                    local label = args.previous and args.previous:sub(2) or args.title
                    rex.session.set_block_label({block_id = block.block_id, label = label})
                    if not args.previous then print(block.label) end
                    return
                end
            end
            error("No matching Rex block")
        ' "id=$REX_BLOCK" "title=$1" ${restore:+"$restore"}
    }

    # A subshell scopes the traps to this login in both Bash and Zsh.
    _ssh_with_label() (
        local encoded previous label="🏘️ [$REPLY]"
        trap 'exit 130' INT
        if [[ ${REX_BLOCK:-} == block:* ]]; then
            if (( ${#label} > 128 )); then label="${label:0:125}…]"; fi
            if previous=$(_ssh_rex_label "$label" 2>/dev/null); then
                trap '_ssh_rex_label "$label" "$previous" >/dev/null 2>&1' EXIT
            fi
        elif [[ ${TERM_PROGRAM:-} == ghostty ]]; then
            if previous=$(_ssh_ghostty_title "$label" 2>/dev/null); then
                trap '_ssh_ghostty_title "$label" "$previous" >/dev/null 2>&1' EXIT
            else
                # Bash 3.2 does not automatically reset the title at the prompt.
                trap 'printf "\033]2;\007"' EXIT
                printf '\033]2;%s\007' "$label"
            fi
        else
            encoded=$(printf '%s' "$REPLY" | /usr/bin/base64)
            trap 'printf "\033]133;D\007\033]1337;SetUserVar=jm_ssh_dock\007"' EXIT
            printf '\033]133;C\007\033]1337;SetUserVar=jm_ssh_dock=%s\007' "$encoded"
        fi
        command ssh "$@"
    )

    ssh() {
        if [[ -n ${ZSH_VERSION:-} ]]; then emulate -L zsh; fi
        local REPLY
        if [[ -t 0 && -t 1 && -t 2 ]] && _ssh_destination "$@"; then
            _ssh_with_label "$@"
        else
            command ssh "$@"
        fi
    }
fi
