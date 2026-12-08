#!/bin/sh
# tmux-resurrect post-save-layout hook: point each Claude pane's saved
# command at the conversation running in it.
#
# Usage: resurrect-claude.sh <resurrect-file>
#
# `claude agents --json` lists live sessions by pid; the pid's tty is a
# pane's tty. Each Claude pane's command field becomes
#   claude --resume <sessionId> [--model V] [--permission-mode V] [--add-dir V]...
# with only those flags carried over from its command line. A Claude pane
# with no live session gets an empty command, so restore leaves a shell.
#
# Restore runs these through @resurrect-processes
# '"~claude --resume->claude --resume *"', which pastes the arguments into a
# sed replacement: values are single-quoted for the shell where needed and
# "/" and "&" are backslash-escaped for that sed.
#
# The file is replaced atomically and left untouched on any failure. Once
# rewritten, the agents list also corrects the attention state
# (agent-state.sh reconcile) unless AGENT_STATE_NO_RECONCILE is set.

file=$1
[ -f "$file" ] || exit 0
PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
export PATH
tab='	'
us=$(printf '\037')
work=$(mktemp -d "${TMPDIR:-/tmp}/resurrect-claude.XXXXXX") || exit 0
trap 'rm -rf "$work"' EXIT

claude agents --json > "$work/agents.json" 2>/dev/null || exit 0
agents=$(jq -r 'if type == "array" then .[] | select(.pid != null and .sessionId != null) | "\(.pid)\t\(.sessionId)" else error end' \
    "$work/agents.json" 2>/dev/null) || exit 0

# Arguments to carry over from a claude command line, ready for the save file.
carry_flags() {
    set -f
    # shellcheck disable=SC2086
    set -- $1
    set +f
    shift
    out=
    while [ $# -gt 0 ]; do
        arg=$1; shift
        case $arg in
        --model|--permission-mode|--add-dir)
            [ $# -gt 0 ] || break
            flag=$arg val=$1; shift ;;
        --model=*|--permission-mode=*|--add-dir=*)
            flag=${arg%%=*} val=${arg#*=} ;;
        *) continue ;;
        esac
        case $val in ''|-*) continue ;; esac
        case $flag in
        --add-dir) case $val in *[!A-Za-z0-9._~/+@:,=-]*) continue ;; esac ;;
        *) case $val in *[!A-Za-z0-9._:/\[\]-]*) continue ;; esac ;;
        esac
        # zsh would glob [..] and expand ~ differently: quote those values
        case $val in *[\[\]~]*) val="'$val'" ;; esac
        val=$(printf '%s' "$val" | sed 's,/,\\/,g')
        out="$out $flag $val"
    done
    printf '%s' "$out"
}

map=
if [ -n "$agents" ]; then
    pids=$(printf '%s\n' "$agents" | awk -F'\t' '$1 ~ /^[0-9]+$/ { printf "%s%s", s, $1; s = "," }')
    [ -n "$pids" ] || exit 0
    panes=$(tmux list-panes -a -F "#{session_name}$tab#{window_index}$tab#{pane_index}$tab#{pane_tty}") || exit 0
    # pid <TAB> /dev/tty <TAB> args
    procs=$(ps -o pid=,tty=,args= -p "$pids" | awk '{ pid = $1; tty = $2; $1 = ""; $2 = ""; sub(/^  /, ""); print pid "\t/dev/" tty "\t" $0 }')
    while IFS=$tab read -r pid sid; do
        line=$(printf '%s\n' "$procs" | awk -F'\t' -v p="$pid" '$1 == p')
        [ -n "$line" ] || continue
        tty=$(printf '%s' "$line" | cut -f2)
        args=$(printf '%s' "$line" | cut -f3-)
        key=$(printf '%s\n' "$panes" | awk -F'\t' -v t="$tty" '$4 == t { print $1 "\t" $2 "\t" $3; exit }')
        [ -n "$key" ] || continue
        case $sid in *[!A-Za-z0-9-]*) continue ;; esac
        map="$map$key${us}claude --resume $sid$(carry_flags "$args")
"
    done <<EOF
$agents
EOF
fi

printf '%s' "$map" > "$work/map"
awk -F'\t' -v OFS='\t' -v us="$us" -v mapfile="$work/map" '
    BEGIN {
        while ((getline l < mapfile) > 0) {
            split(l, kv, us); cmd[kv[1]] = kv[2]
        }
    }
    $1 == "pane" && NF >= 11 {
        k = $2 "\t" $3 "\t" $6
        if (k in cmd) $11 = ":" cmd[k]
        else if ($10 == "claude" || $11 ~ /^:([^ ]*\/)?claude( |$)/) $11 = ":"
    }
    { print }
' "$file" > "$work/out" || exit 0
[ -s "$work/out" ] || exit 0
tmp="$file.claude.$$"
cp "$work/out" "$tmp" && mv -f "$tmp" "$file" || rm -f "$tmp"

if [ -z "$AGENT_STATE_NO_RECONCILE" ] && [ -n "$TMUX" ]; then
    "$HOME/.claude/hooks/agent-state.sh" reconcile "$work/agents.json" >/dev/null 2>&1
fi
exit 0
