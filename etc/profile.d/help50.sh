# Install the prompt hook only inside a help50 session
if [[ -z "$HELP50" ]]; then
    return
fi

HELPERS="/opt/cs50/lib/help50"
. /opt/cs50/lib/cli

# Skip consecutive duplicates but keep commands that start with spaces
export HISTCONTROL="ignoredups"

# check50 explains its own failures. Add space-separated names via HELP50_IGNORE.
_HELP50_IGNORED=(check50)

# Match the first word or its basename. If the line contains `;`, `|`, or `&&`,
# another command may have failed, so skip the ignore list.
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

    # Capture the exit status before running any other commands
    local status=$?

    # Write pending history to a temporary file and read the latest entry from memory
    histfile=$(mktemp)
    HISTFILE=$histfile history -a
    local argv=$(HISTFILE=$histfile history 1 | cut -c 8-)
    rm --force $histfile

    # Strip the help50 prefix only when it wraps another command
    if [[ "$argv" =~ ^help50[[:space:]]+([^[:space:]].*)$ ]]; then
        local wrapped="${BASH_REMATCH[1]}"
        if ! [[ "$wrapped" =~ ^(disable|enable|is-enabled|start|status|stop|-h|--help)([[:space:]]|$) ]]; then
            argv="$wrapped"
        fi
    fi
    local argv0=$(echo "$argv" | awk '{print $1}')

    # Clear the temporary reply aliases set by _helpful
    for name in n no y yes; do
        unalias $name 2> /dev/null
    done

    # Suggest rebuilding ./foo if foo.c is newer, even if ./foo succeeded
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

    # Check failures except Ctrl+C, Ctrl+Z, and ignored commands
    if [[ $status -ne 0 && $status -ne 130 && $status -ne 148 ]] && ! _help50_ignored "$argv"; then

        # Read only the start and end of large transcripts to keep the prompt responsive
        local typescript
        if [[ $(stat -c %s "$HELP50" 2> /dev/null || echo 0) -gt $((65536 + 1048576)) ]]; then
            typescript=$(head -c 65536 "$HELP50"; echo; echo "[... output omitted ...]"; tail -c 1048576 "$HELP50")
        else
            typescript=$(cat "$HELP50")
        fi

        # Strip the initial header from `script`
        typescript=$(echo "$typescript" | sed '1{/^Script started on .*/d}')

        # Limit line length and count to keep the read loop fast. Keep both
        # ends for the echoed command and any final errors.
        typescript=$(echo "$typescript" | cut -b 1-1048576)
        local total=$(echo "$typescript" | wc -l)
        if [[ $total -gt 1088 ]]; then
            typescript=$(echo "$typescript" | head -n 64; echo "[... $((total - 1088)) lines omitted ...]"; echo "$typescript" | tail -n 1024)
        fi

        # Strip ANSI escapes and resolve backspaces before matching the command
        typescript=$(echo "$typescript" | ansi2txt)
        typescript=$(echo "$typescript" | col -bp)

        # Completion and history browsing can redraw the prompt. Skip through the
        # first logical line ending in the command, joining continuations without PS2.
        # If no line matches, skip only the first logical line.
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

        # Stop at the first helper with advice. Omit --foreground so timeout can
        # kill children holding stdout open. This isolates helpers from Ctrl+C.
        for helper in $HELPERS/*; do
            if [[ -f $helper && -x $helper ]]; then
                local help=$(timeout -k 1 5 $helper $argv <<< "$typescript")
                if [[ -n "$help" ]]; then
                    break
                fi
            fi
        done
        if [[ -n "$help" ]]; then
            _helpful "$help"
        elif [[ $status -ne 0 ]]; then

            # Pass the tail of the output and the command line
            _helpless "$(echo "$typescript" | tail -c 8192)" "$argv"
        fi
    else
        _helped
    fi

    # Clear the transcript for the next command
    truncate -s 0 $HELP50
}

function _rhetorical() {
    _alert "That was a rhetorical question. <3"
}

# Run wrapped commands in this shell so aliases, functions, and cd work as usual.
# Delegate help50 options and session management to the executable.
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

# Define any of these hooks before sourcing this file to override its default.
# Pass text explicitly (even "") or pipe it in. A bare helper like _alert
# reads redirected stdin to EOF and can stall the prompt.
#   _helped              Command succeeded, was interrupted or suspended, or was ignored
#   _helpful ADVICE      A helper has advice or a C executable appears out of date
#   _helpless OUTPUT CMD No helper had advice for CMD. OUTPUT may be empty.
if ! type _helped >/dev/null 2>&1; then
    function _helped() { :; }
fi
if ! type _helpful >/dev/null 2>&1; then
    function _helpful() {

        # Intercept replies until the next prompt to avoid running `yes` by accident
        for name in n no y yes; do
            alias $name=_rhetorical
        done

        _ansi "$1" | _alert
    }
fi
if ! type _helpless >/dev/null 2>&1; then
    function _helpless() { :; }
fi

export PROMPT_COMMAND=_help50
