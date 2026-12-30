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

_ssh_restore() {
    case "$1" in
        kitty) printf '\033]133;D\007\033]1337;SetUserVar=jm_ssh_dock\007' ;;
        title) _ssh_title "$2" "$3" >/dev/null 2>&1 || : ;;
        osc) printf '\033]2;\007' ;;
    esac
}

# A job number can be reused. Key the label by the shell's job PID instead.
_ssh_job_pid() {
    local spec=${1:-%+} pid marker job
    [[ $spec == %* || $spec == [0-9]* ]] || return 1
    pid=$(builtin jobs -p "$spec" 2>/dev/null) || {
        # Zsh can leave just the previous job after an out-of-order fg.
        [[ -n ${ZSH_VERSION:-} && $# == 0 ]] || return 1
        # A twice-stopped job may have neither marker. Only infer a
        # target when there is exactly one job left.
        pid=$(builtin jobs -p %- 2>/dev/null) || pid=$(builtin jobs -p)
        [[ -n $pid && $pid != *$'\n'* ]] || return 1
    }
    if [[ -n ${ZSH_VERSION:-} ]]; then
        # Zsh prints "[n] [+|-] pid status command" even with -p.
        read -r job marker pid _ <<< "$pid"
        _ssh_spec="%${job:1:${#job}-2}"
        if [[ $marker != + && $marker != - ]]; then pid=$marker; fi
    fi
    [[ -n $pid && $pid != *[!0-9]* ]] || return 1
    REPLY=$pid
}

_ssh_remember_stop() {
    local pid REPLY _ssh_spec
    [[ -n ${_ssh_track_jobs:-} ]] && _ssh_job_pid || return 0
    pid=$REPLY
    # A high exit code can also be a normal exit. Never relabel another job.
    if [[ -n $2 ]]; then
        [[ $pid == "$2" ]] || return 0
    elif [[ " $3 " == *[[:space:]]"$pid"[[:space:]]* ]]; then
        return 0
    fi
    _ssh_job_hosts[$pid]=$1
}

# On suspend Zsh moves the rest of the function into a child. Restore the
# title from the original shell as soon as it gets the prompt back.
_ssh_after_stop() {
    add-zsh-hook -d precmd _ssh_after_stop
    if [[ ${1:-} != completed ]]; then
        _ssh_remember_stop "${_ssh_pending_title[@]:3}"
    fi
    _ssh_restore "${_ssh_pending_title[@]}"
    unset _ssh_pending_title
}

# SSH must be the foreground job itself for OpenSSH's ~^Z to work.
_ssh_with_label() {
    local encoded previous label="🏘️ [$1]" host="$1" rc=0 restore="" saved_int="" watch_prompt=no
    local resume_pid="$2" prior="" REPLY _ssh_spec
    shift 2
    if [[ $_ssh_label_target == kitty ]]; then
        encoded=$(printf '%s' "$host" | /usr/bin/base64)
        restore=kitty
    else
        # Bash can promote any pre-existing job while SSH is running.
        if [[ -n ${BASH_VERSION:-} && -z $resume_pid && -n ${_ssh_track_jobs:-} ]]; then
            prior=$(builtin jobs -p)
        fi
        if [[ $_ssh_label_target == rex && ${#label} -gt 128 ]]; then label="${label:0:125}…]"; fi
        if previous=$(_ssh_title "$label" 2>/dev/null); then
            restore=title
        elif [[ $_ssh_label_target == ghostty ]]; then
            restore=osc
            printf '\033]2;%s\007' "$label"
        fi
    fi

    # An interrupt must not skip restoration or change the caller's traps.
    if [[ -n ${ZSH_VERSION:-} ]]; then
        setopt localtraps
        if [[ $_ssh_label_target != kitty && $ZSH_SUBSHELL == 0 ]]; then
            autoload -Uz add-zsh-hook
            _ssh_pending_title=("$restore" "$label" "$previous" "$host" "$resume_pid" "$prior")
            add-zsh-hook precmd _ssh_after_stop
            watch_prompt=yes
        fi
    else
        saved_int=$(trap -p INT)
    fi
    trap 'rc=130' INT
    if [[ -n $resume_pid ]]; then
        unset "_ssh_job_hosts[$resume_pid]"
        builtin fg "$@" || rc=$?
        # In Zsh a repeated stop returns directly from fg in the parent.
        if [[ -n ${ZSH_VERSION:-} ]] && _ssh_job_pid "$@" && [[ $REPLY == "$resume_pid" ]]; then
            _ssh_job_hosts[$resume_pid]=$host
        fi
    else
        (
            if [[ $restore == kitty ]]; then
                printf '\033]133;C\007\033]1337;SetUserVar=jm_ssh_dock=%s\007' "$encoded"
            fi
            # Zsh can resolve a bare exec to this function again.
            exec /usr/bin/env ssh "$@"
        ) || rc=$?
    fi
    if [[ -z ${ZSH_VERSION:-} ]]; then
        trap - INT
        if [[ -n $saved_int ]]; then eval "$saved_int"; fi
    fi
    if [[ $watch_prompt == yes ]]; then
        if (( ZSH_SUBSHELL == 0 )); then _ssh_after_stop completed; fi
    else
        if [[ $_ssh_label_target != kitty && -n ${BASH_VERSION:-} ]] && ((rc > 128)); then
            _ssh_remember_stop "$host" "$resume_pid" "$prior"
        fi
        _ssh_restore "$restore" "$label" "$previous"
    fi
    return "$rc"
}

ssh() {
    if [[ -n ${ZSH_VERSION:-} ]]; then emulate -L zsh; fi
    local REPLY
    if [[ -t 0 && -t 1 && -t 2 ]] && _ssh_destination "$@"; then
        _ssh_with_label "$REPLY" "" "$@"
    else
        command ssh "$@"
    fi
}

if [[ $_ssh_label_target != kitty ]] && ! typeset -f fg >/dev/null && ! alias fg >/dev/null 2>&1; then
    _ssh_track_jobs=yes
    # Bash 3.2 indexed arrays are sparse. Zsh needs an associative array.
    if [[ -n ${ZSH_VERSION:-} ]]; then typeset -gA _ssh_job_hosts; fi
    function fg() {
        if [[ -n ${ZSH_VERSION:-} ]]; then emulate -L zsh; fi
        local pid host REPLY _ssh_spec=""
        if (( $# <= 1 )) && _ssh_job_pid "$@" && [[ -n ${_ssh_job_hosts[$REPLY]:-} ]]; then
            pid=$REPLY
            if [[ -n $_ssh_spec ]]; then set -- "$_ssh_spec"; fi
            host=${_ssh_job_hosts[$pid]}
            _ssh_with_label "$host" "$pid" "$@"
        else
            builtin fg "$@"
        fi
    }
fi
