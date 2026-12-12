# If not started
if [[ -z "$HELP50" ]]; then
    return
fi

# Directory with helpers
HELPERS="/opt/cs50/lib/help50"

# Library
. /opt/cs50/lib/cli

# Ignore duplicates (but not commands that begin with spaces)
export HISTCONTROL="ignoredups"

# Commands whose errors help50 ignores, by name: when one of these exits non-zero, help50 neither
# consults helpers nor offers further help, just as though the command had succeeded (e.g., check50
# reports its results itself, so its errors aren't ones to explain). To ignore another command, add
# its name here or, without rebuilding the image (e.g., in cs50/codespace, or via a Codespaces
# secret), list it in HELP50_IGNORE in the environment, space-separated, e.g., "submit50 style50"
_HELP50_IGNORED=(check50)

# Whether a command line, as typed, is a single command whose errors are ignored (e.g., check50 or
# /usr/local/bin/check50, with any arguments). A line of several commands (a && b, a | b, a; b) is
# never ignored, since the error could be any of theirs
function _help50_ignored() {
    local argv="$1" command name operators='[;|]|&&'
    if [[ "$argv" =~ $operators ]]; then
        return 1
    fi
    read -r command _ <<< "$argv"
    local -a extra
    read -ra extra <<< "${HELP50_IGNORE:-}"
    for name in "${_HELP50_IGNORED[@]}" "${extra[@]}"; do
        if [[ "$command" == "$name" || "${command##*/}" == "$name" ]]; then
            return 0
        fi
    done
    return 1
}

function _help50() {

    # Get exit status of last command
    local status=$?

    # Get last command line, independent of user's actual history
    histfile=$(mktemp)
    HISTFILE=$histfile history -a
    local argv=$(HISTFILE=$histfile history 1 | cut -c 8-) # Could technically contain multiple commands, separated by ; or &&
    rm --force $histfile

    # If run via `help50 COMMAND`, it's COMMAND that ran, so that's what helpers should see
    if [[ "$argv" =~ ^help50[[:space:]]+([^[:space:]].*)$ ]]; then
        local wrapped="${BASH_REMATCH[1]}"
        if ! [[ "$wrapped" =~ ^(disable|enable|is-enabled|start|status|stop|-h|--help)([[:space:]]|$) ]]; then
            argv="$wrapped"
        fi
    fi
    local argv0=$(echo "$argv" | awk '{print $1}') # Assume for simplicity it's just a single command

    # Remove any of these aliases
    for name in n no y yes; do
        unalias $name 2> /dev/null
    done

    # If last command was ./*
    # touch foo.c && make foo && touch foo.c && ./foo
    if [[ "$argv" =~ ^\./(.*)$ ]]; then
        local src="${BASH_REMATCH[1]}.c"
        local dst="${BASH_REMATCH[1]}"
        if [[ -f "$src" && $(file --brief --mime-type "$src") == "text/x-c" ]]; then
            if [[ -x "$dst" && $(file --brief --mime-type "$dst") == "application/x-pie-executable" ]]; then
                if [[ "$src" -nt "$dst" ]]; then
                    _helpful "It looks like \`$src\` has changed. Did you mean to run \`make $dst\` again?"
                fi
            fi
        fi
    fi

    # If last command erred (and is not ctl-c or ctl-z)
    # https://tldp.org/LDP/abs/html/exitcodes.html
    if [[ $status -ne 0 && $status -ne 130 && $status -ne 148 ]] && ! _help50_ignored "$argv"; then

        # Read typescript from disk, bounded: at most the first 64K (where the command line is
        # echoed) and the last 1M (where errors tend to be), so that a program that printed a
        # great deal before failing doesn't stall the prompt while the whole file is read
        local typescript
        if [[ $(stat -c %s "$HELP50" 2> /dev/null || echo 0) -gt $((65536 + 1048576)) ]]; then
            typescript=$(head -c 65536 "$HELP50"; echo; echo "[... output omitted ...]"; tail -c 1048576 "$HELP50")
        else
            typescript=$(cat "$HELP50")
        fi

        # Remove script's own output (if this is user's first command)
        typescript=$(echo "$typescript" | sed '1{/^Script started on .*/d}')

        # Cap typescript, else `read` below is slow. Keep the first few lines, where the
        # command line itself is echoed (found below), plus the last 1K lines, where
        # errors tend to be (tracebacks, `make: *** Error`, segfaults); a long-running
        # program that prints a lot and then crashes would otherwise lose its error.
        typescript=$(echo "$typescript" | cut -b 1-1048576)
        local total=$(echo "$typescript" | wc -l)
        if [[ $total -gt 1088 ]]; then
            typescript=$(echo "$typescript" | head -n 64; echo "[... $((total - 1088)) lines omitted ...]"; echo "$typescript" | tail -n 1024)
        fi

        # Remove ANSI characters
        typescript=$(echo "$typescript" | ansi2txt)

        # Remove control characters
        # https://superuser.com/a/237154
        typescript=$(echo "$typescript" | col -bp)

        # Remove everything through the command line itself, as echoed by the terminal.
        # It's usually the first line, but tab completion, history browsing, etc. echo
        # more before it (e.g., a listing of completions, then a redrawn prompt), which
        # would otherwise be mistaken for the command's output. So look for the first
        # line that ends with the command (per history), joining any line continuations
        # (and dropping their PS2 prompts) along the way; if not found, fall back to
        # removing just the first (logical) line.
        local command="${argv%"${argv##*[![:space:]]}"}" # Right-trimmed
        local after_first="" after_command="" logical="" first="" found=""
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -n "$found" ]] && after_command+="$line"$'\n'
            [[ -n "$first" ]] && after_first+="$line"$'\n'
            [[ -n "$found" ]] && continue
            [[ -n "$logical" ]] && line="${line#"$PS2"}"
            if [[ "$line" =~ \\$ ]]; then
                logical+="${line%\\}"
                continue
            fi
            logical+="$line"
            first=1
            local trimmed="${logical%"${logical##*[![:space:]]}"}"
            if [[ -n "$command" && "$trimmed" == *"$command" ]]; then
                found=1
            fi
            logical=""
        done <<< "$typescript"
        if [[ -n "$found" ]]; then
            typescript="$after_command"
        else
            typescript="$after_first"
        fi

        # Try to get help, giving each helper a few seconds at most, lest a slow or stuck helper stall
        # the prompt. Note that timeout runs the helper in its own process group, so ctl-c at the
        # terminal no longer reaches the helper (it did before); the timeout itself is the bound.
        # Not --foreground, which would restore ctl-c but stop timeout from killing the helper's
        # children, so an orphaned child holding stdout open could stall the prompt indefinitely.
        for helper in $HELPERS/*; do
            if [[ -f $helper && -x $helper ]]; then
                local help=$(timeout -k 1 5 $helper $argv <<< "$typescript")
                if [[ -n "$help" ]]; then
                    break
                fi
            fi
        done
        if [[ -n "$help" ]]; then # If helpful
            _helpful "$help"
        elif [[ $status -ne 0 ]]; then # If helpless

            # Pass the output (capped, e.g., since ddb50 rejects > 10,000 characters, keeping the end,
            # where errors tend to be) and the command line itself, so that whatever explains the
            # output can see what was run
            _helpless "$(echo "$typescript" | tail -c 8192)" "$argv"
        fi
    else
        _helped
    fi

    # Truncate typescript
    truncate -s 0 $HELP50
}

function _rhetorical() {
    _alert "That was a rhetorical question. <3"
}

# Run `help50 COMMAND` in this very shell, as though COMMAND had been typed directly, so that
# aliases (e.g., rm -i), functions, and builtins like cd behave exactly as they would have;
# /opt/cs50/bin/help50 handles the rest (and COMMAND too, outside of a help50 session)
function help50() {
    case "$1" in
        disable|enable|is-enabled|start|status|stop|""|-h|--help)
            command help50 "$@"
            ;;
        *)
            eval "$(printf '%q ' "$@")"
            ;;
    esac
}

# Default helpers, overridable (e.g., by cs50/codespace) by defining them before this file is sourced:
#   _helped              last command succeeded
#   _helpful ADVICE      a helper had advice for the failed command
#   _helpless OUTPUT CMD no helper had advice; OUTPUT is the failed command's (cleaned, capped)
#                        output, possibly empty, and CMD its command line
if ! type _helped >/dev/null 2>&1; then
    function _helped() { :; } # Silent
fi
if ! type _helpful >/dev/null 2>&1; then
    function _helpful() {

        # Intercept accidental invocation of `yes` and `n`, which are actual programs
        for name in n no y yes; do
            alias $name=_rhetorical
        done

        # Output help
        local output=$(_ansi "$1")
        _alert "$output"
    }
fi
if ! type _helpless >/dev/null 2>&1; then
    function _helpless() { :; } # Silent
fi

export PROMPT_COMMAND=_help50
