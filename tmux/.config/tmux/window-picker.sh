#!/bin/sh
# Window picker: run inside a tmux popup, lists every window at the bottom
# (full Claude session title, or the directory name) with a live capture of
# the selected window's active pane on top.
#
# Windows whose agent needs you come first: blocked, errored, finished,
# working, then the rest, in window order within each group. Each shows a
# state icon and, dimmed, what it waits for and for how long. The list opens
# from the state the Claude hooks keep (~/.claude/hooks/agent-state.sh);
# `claude agents --json` corrects it in the background and the list reloads
# only if something changed.
#
# Opens in a vim-style normal mode: j/k, g/G, C-d/C-u, q. / or i starts a
# search and Esc returns to normal mode, keeping the filter. x asks y/n before
# killing the selected window. Enter switches to it.
#
# Usage: window-picker.sh                        (from display-popup)
#        window-picker.sh list         (fzf reload)
#        window-picker.sh key <target> (fzf modal key handling)

normal_keys='j,k,g,G,q,x,/,i'
prompt='  '
confirm_prompt='? '
agent_state="$HOME/.claude/hooks/agent-state.sh"

# target <TAB> display line, sorted by agent state. Claude windows show their
# title plus a dim directory.
list_windows() {
    tmux list-windows -a -F "#{session_name}:#{window_index}	#{?#{==:#{pane_current_command},claude},#{s/^[^ ]+ //:pane_title},#{window_name}}	#{@agent_wstate}	#{@agent_wreason}	#{@agent_wsince}	#{b:pane_current_path}	#{==:#{pane_current_command},claude}" |
        awk -F'\t' -v now="$(date +%s)" '
        function age(s,   d) {
            d = now - s; if (d < 0) d = 0
            if (d < 60) return d "s"
            if (d < 3600) return int(d / 60) "m"
            if (d < 86400) return int(d / 3600) "h"
            return int(d / 86400) "d"
        }
        {
            n = NR; tgt[n] = $1; claude[n] = $7; title[n] = $2; dir[n] = $6
            st = $3
            rank[n] = (st == "blocked") ? 0 : (st == "error") ? 1 : (st == "done") ? 2 : (st == "working") ? 3 : 4
            if (st == "blocked")      icon[n] = "\033[38;2;237;135;150m◌\033[0m"
            else if (st == "error")   icon[n] = "\033[38;2;237;135;150m✗\033[0m"
            else if (st == "done")    icon[n] = "\033[38;2;166;218;149m◉\033[0m"
            else if (st == "working") icon[n] = "\033[38;2;238;212;159m⧖\033[0m"
            else                      icon[n] = " "
            # reason and age are ASCII apart from the one-column "·"
            if (st != "" && $5 != "") { a = age($5); info[n] = $4 " · " a; w = length($4) + 3 + length(a) }
            else if (st != "")        { info[n] = $4; w = length($4) }
            else                      { info[n] = ""; w = 0 }
            iw[n] = w; if (w > maxw) maxw = w
            if (length($1) > maxt) maxt = length($1)
        }
        END {
            for (i = 1; i <= n; i++) {
                pad = ""; for (j = iw[i]; j < maxw; j++) pad = pad " "
                col = (maxw > 0) ? "\033[38;2;110;115;141m" info[i] "\033[0m" pad "  " : ""
                if (claude[i] == "1") name = "\033[1m" title[i] "\033[0m  \033[90m" dir[i] "\033[0m"
                else name = "\033[37m" title[i] "\033[0m"
                printf "%d\t%d\t%s\t%s \033[90m%-" maxt "s\033[0m  %s%s\n", rank[i], i, tgt[i], icon[i], tgt[i], col, name
            }
        }' | sort -t '	' -k1,1n -k2,2n | cut -f3-
}

# Prints the fzf actions for x/y/n/Esc. The prompt doubles as mode state: it
# is hidden in normal mode, so the confirm prompt marks a pending kill.
key_action() {
    target=$1
    back_to_normal="change-prompt($prompt)+change-header()+unbind(y,n)+rebind($normal_keys)"
    case $FZF_KEY in
        x)
            printf 'change-prompt(%s)+change-header(\033[31m  kill window %s? y/n\033[0m)+unbind(%s)+rebind(y,n)' \
                "$confirm_prompt" "$target" "$normal_keys"
            ;;
        y)
            printf "execute-silent(tmux kill-window -t '%s')+reload('%s' list)+%s" \
                "$target" "$0" "$back_to_normal"
            ;;
        n)
            printf '%s' "$back_to_normal"
            ;;
        esc)
            if [ "$FZF_PROMPT" = "$confirm_prompt" ]; then
                printf '%s' "$back_to_normal"
            elif [ "$FZF_INPUT_STATE" = hidden ]; then
                printf 'abort'
            else
                printf 'hide-input+rebind(%s)' "$normal_keys"
            fi
            ;;
    esac
}

# Reconciles agent state and, if anything changed, asks the running fzf to
# reload through its --listen socket, keeping the cursor on the same window
# (one-off tracking by target, --id-nth=1).
reconcile_and_reload() {
    sock=$1
    [ "$("$agent_state" reconcile)" = changed ] || return 0
    i=0
    while [ ! -S "$sock" ] && [ $i -lt 40 ]; do sleep 0.05; i=$((i + 1)); done
    curl -s --max-time 2 --unix-socket "$sock" -X POST http://localhost \
        --data-binary "track-current+reload('$0' list)"
}

case $1 in
    list) list_windows; exit 0 ;;
    key) key_action "$2"; exit 0 ;;
esac

IFS='	' read -r client current <<EOF
$(tmux display -p '#{client_name}	#{session_name}:#{window_index}')
EOF

list=$(list_windows)
pos=$(printf '%s\n' "$list" | awk -F'\t' -v cur="$current" '$1 == cur { print NR; exit }')

work=$(mktemp -d "${TMPDIR:-/tmp}/window-picker.XXXXXX")
sock=$work/fzf.sock
reconcile_and_reload "$sock" </dev/null >/dev/null 2>&1 &
bg=$!

choice=$(printf '%s\n' "$list" | fzf --ansi --no-sort --layout=default \
    --delimiter='\t' --with-nth=2 --id-nth=1 --listen="$sock" \
    --no-input --prompt "$prompt" \
    --bind "start:unbind(y,n),load:pos(${pos:-1})+unbind(load)" \
    --bind 'j:down,k:up,g:last,G:first,q:abort' \
    --bind 'ctrl-d:half-page-down,ctrl-u:half-page-up' \
    --bind "/:show-input+unbind($normal_keys),i:show-input+unbind($normal_keys)" \
    --bind "x:transform:'$0' key {1}" \
    --bind "y:transform:'$0' key {1}" \
    --bind "n:transform:'$0' key {1}" \
    --bind "esc:transform:'$0' key {1}" \
    --preview "tmux capture-pane -ep -t {1} | sed -e :a -e '/^\n*\$/{\$d;N;ba' -e '}'" \
    --preview-window 'up,65%,follow,border-bottom' \
    --pointer '▌' --gutter ' ' --info inline-right --no-scrollbar \
    --color 'bg:#24273A,bg+:#363a4f,gutter:#24273A,fg:#cad3f5,fg+:#cad3f5' \
    --color 'hl:#a6da95,hl+:#a6da95,pointer:#a6da95,prompt:#8aadf4' \
    --color 'info:#6e738d,border:#494d64,preview-bg:#24273A')
target=${choice%%	*}

kill "$bg" 2>/dev/null
rm -rf "$work"
[ -n "$target" ] && tmux switch-client -c "$client" -t "$target"
exit 0
