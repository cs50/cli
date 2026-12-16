# Configure the shell for non-root users
if [ `id -u` -ne 0 ]; then

    # Prefer CS50's command wrappers
    export PATH="/opt/cs50/bin":"/opt/bin":"$PATH"

    # Show the current directory and Git branch when __git_ps1 is available
    _cwdSlashAtEnd () {
        TITLE="$(dirs +0)"
        TITLE="${TITLE%/}"
        echo -n "${TITLE}/"
    }
    if type __git_ps1 > /dev/null 2>&1; then
        PS1='\[$(printf "\x0f")\033[01;34m\]$(_cwdSlashAtEnd)\[\033[00m\]$(__git_ps1 " (%s)") $ '
    fi

    # Aliases
    alias bfg="java -jar /opt/share/bfg.jar"
    alias cd="HOME=\"$WORKDIR\" cd"
    alias cowsay="/usr/games/cowsay"
    alias cp="cp -i"
    alias curl="curl --http2"
    alias gdb="gdb -q" # Hide the GDB startup banner
    alias grep="grep --color"
    alias ls="ls --color -F --ignore=lost+found" # Mark directories with a trailing slash
    alias mv="mv -i"
    alias pip="pip --no-cache-dir"
    alias python="python -q"
    alias rm="rm -i"
    alias sudo="sudo " # The trailing space lets Bash expand the next alias

    # Editor
    export EDITOR="nano"

    # Make new files and directories private by default
    umask 0077

    # Append new history at each prompt unless help50 replaces the hook
    export HISTCONTROL='ignoredups' # Skip consecutive duplicates
    export PROMPT_COMMAND='history -a'

    # Java
    export JAVA_HOME="/opt/jdk"

    # Make
    export CC="clang"
    export CFLAGS="-ferror-limit=1 -gdwarf-4 -ggdb3 -O0 -std=c23 -Wall -Werror -Wextra -Wno-gnu-folding-constant -Wno-sign-compare -Wno-unused-parameter -Wno-unused-variable -Wno-unused-but-set-variable -Wshadow"
    export LDLIBS="-lcrypt -lcs50 -lm"

    # Node.js
    export NODE_ENV="dev"

    # Python
    export PATH="$HOME"/.local/bin:"$PATH"
    export PYTHONDONTWRITEBYTECODE="1"

    # Ruby
    export GEM_HOME="$HOME"/.gem
    export PATH="$GEM_HOME"/bin:"$PATH"

    # Valgrind
    export VALGRIND_OPTS="--memcheck:leak-check=full --memcheck:show-leak-kinds=all --memcheck:track-origins=yes"

    # Restrict help50 to interactive terminals to keep `script` from hanging batch jobs
    if [[ $- == *i* && -t 0 ]] && help50 is-enabled > /dev/null; then
        help50 start
    fi
fi
