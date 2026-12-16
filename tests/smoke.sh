#!/bin/bash
# Smoke-test cs50/cli with tests/smoke.sh [IMAGE]

set -o errexit -o nounset -o pipefail

IMAGE="${1:-cs50/cli}"
# Time out each container run in case the shell hangs.
run() { timeout 60 docker run --rm "$@"; }

echo "Checking $IMAGE"

echo "- non-interactive login shell exits (help50 must not start without a terminal)"
run "$IMAGE" bash --login -c 'echo ok' | grep -qx ok
echo true | run --interactive "$IMAGE" bash --login

echo "- a command repeated in a row is saved to history once"
run "$IMAGE" bash --login -c 'set -o history; history -c; history -s ls; history -s ls; test "$(history | wc -l)" -eq 1'

echo "- runtime dependencies of help50 are installed"
run "$IMAGE" bash --login -c 'for c in ansi2txt col file script fold; do command -v "$c" > /dev/null || { echo "missing $c" >&2; exit 1; }; done'

echo "- help50 controller is the Bash version, on PATH, and enabled by default"
run "$IMAGE" bash --login -c 'test "$(type -P help50)" = /opt/cs50/bin/help50 && help50 is-enabled && test "$(help50 status)" = stopped' > /dev/null

echo "- wrappers print their message even when stdin is redirected"
run "$IMAGE" bash --login -c 'valgrind python x.py < /dev/null; test $? -eq 1' 2>&1 | grep -q 'does not support Python'

echo "- _fold wraps without a terminal"
run "$IMAGE" bash --login -c '. /opt/cs50/lib/cli; TERM= _fold "$(printf "a %.0s" {1..100})"' | head -n 1 | grep -qE '^.{1,80}$'

# Enable errexit inside each test body, after the login profile has run.
echo "- CLI formatters accept pipes and prefer explicit text over redirected input"
run "$IMAGE" bash --login -c '
    set -e
    . /opt/cs50/lib/cli
    text=$(printf "%s\n" "-n" "Use \`ls\` or \\c")
    expected=$(printf "\033[33m-n\nUse \033[1mls\033[22m or %s\033[39m" "\\c")
    test "$(printf "%s\n" "$text" | _ansi | _alert)" = "$expected"
    test "$(_alert "$(_ansi "$text" <<< ignored)" <<< ignored)" = "$expected"
    test "$(_fold one two <<< ignored)" = "one two"
    test "$(_ansi "" <<< ignored)" = ""
    test "$(printf "%s" "-n" | _fold)" = "-n"
'

echo "- _find accepts a name on stdin with or without a type filter"
run "$IMAGE" bash --login -c '
    set -e
    . /opt/cs50/lib/cli
    WORKDIR=$(mktemp -d)
    cd "$WORKDIR"
    mkdir -p "my files" "my dirs/same name" .hidden
    touch "my files/same name" "my files/unique" .hidden/unique
    test "$(echo unique | _find)" = "my files"
    test "$(echo "same name" | _find)" = ""
    test "$(echo "same name" | _find -type d)" = "my dirs"
    test "$(printf "same name" | _find -type f)" = "my files"
    test "$(_find -type d "same name" <<< unique)" = "my dirs"
    printf -v name "unique\n"
    touch "my dirs/$name"
    test "$(_find -type f "$name" <<< unique)" = "my dirs"
'

echo "- _sure keeps a piped question separate from the answer"
run "$IMAGE" bash --login -c '
    set -e
    . /opt/cs50/lib/cli
    printf "YES\n" | _sure "Continue?"
    printf y | _sure "Continue?"
    if echo no | _sure "Continue?"; then exit 1; fi
    if printf " yes \n" | _sure "Continue?"; then exit 1; fi
    if _sure "Continue?" < /dev/null; then exit 1; fi
    if echo yes | _sure; then exit 1; fi
    if printf "Continue?\nyes\n" | _sure; then exit 1; fi

    # Give the answer on a terminal while stdin carries the question.
    export SHELL=/bin/bash
    question=". /opt/cs50/lib/cli; echo Continue | _sure"
    out=$(echo y | script -qec "$question" /dev/null)
    [[ "$out" == *"Continue [y/N] "* ]]
    if echo n | script -qec "$question" /dev/null > /dev/null; then exit 1; fi
'

echo "- bare CLI helpers return without reading from an idle terminal"
run --tty "$IMAGE" timeout 5 bash --login -c '
    set -e
    test -t 0
    . /opt/cs50/lib/cli
    _alert
    _ansi
    _fold
    if _find || _sure; then exit 1; fi
'

echo "- help50 formats a directory suggestion and keeps reply aliases in the shell"
run "$IMAGE" bash --login -c '
    export WORKDIR=$(mktemp -d) HELP50=$(mktemp)
    . /etc/profile.d/help50.sh
    cd "$WORKDIR" && mkdir -p "my files/demo" docs && touch docs/demo || exit 1
    printf "$ cd demo\r\nbash: cd: demo: No such file or directory\r\n" > "$HELP50"
    set -o history; history -s "cd demo"; set +o history
    false; _help50 > advice
    grep -Fq "$(printf "\033[1mcd %s\033[22m" "my\ files")" advice &&
    test "${BASH_ALIASES[yes]}" = _rhetorical
'

echo "- help50 quotes paths with spaces in make and Python suggestions"
run "$IMAGE" bash --login -c '
    set -e
    export WORKDIR=$(mktemp -d)
    cd "$WORKDIR"
    mkdir "my files"
    touch "my files/demo.c" "my files/my demo.py" "my app.c"
    helpers=/opt/cs50/lib/help50
    make demo 2>&1 | "$helpers/make" | grep -Fq "\`cd my\ files\`"
    make "my files" 2>&1 | "$helpers/make" | grep -Fq "\`cd my\ files\`"
    make "my app.c" 2>&1 | "$helpers/make" | grep -Fq "\`make my\ app\`"
    python "my demo.py" 2>&1 | "$helpers/python" | grep -Fq "\`cd my\ files\`"
    python "wrong/my demo.py" 2>&1 | "$helpers/python" | grep -Fq "\`python my\ files/my\ demo.py\`"
'

echo "- _helpless gets the end of a failed command's long output, plus its command line"
run "$IMAGE" bash --login -c '
    export HELP50=$(mktemp)
    _helpless() { printf "%s" "$1" > /tmp/output; printf "%s" "$2" > /tmp/cmd; }
    . /etc/profile.d/help50.sh

    # Simulate a long script(1) transcript ending in an error.
    { printf "$ ./slow\r\n"; seq 3000 | sed "s/$/\r/"; printf "Error: boom\r\n"; } > "$HELP50"
    set -o history; history -s ./slow; set +o history
    false; _help50
    test "$(cat /tmp/cmd)" = ./slow &&
    test "$(head -n 1 /tmp/output)" = 1 &&
    grep -qx "\[... 1914 lines omitted ...\]" /tmp/output &&
    ! grep -qx 1000 /tmp/output &&
    test "$(tail -n 1 /tmp/output)" = "Error: boom" || exit 1

    # Report the failed command even when the transcript is empty.
    : > "$HELP50"
    set -o history; history -s ./slow; set +o history
    false; _help50
    test "$(cat /tmp/cmd)" = ./slow && test ! -s /tmp/output || exit 1

    # Report the failed command without the help50 prefix.
    : > "$HELP50"
    set -o history; history -s "help50 ./slow"; set +o history
    false; _help50
    test "$(cat /tmp/cmd)" = ./slow || exit 1
'

echo "- errors from ignored commands (check50, plus any in HELP50_IGNORE) are treated as successes"
run "$IMAGE" bash --login -c '
    export HELP50=$(mktemp)
    _helped() { echo helped > /tmp/result; }
    _helpful() { echo helpful > /tmp/result; }
    _helpless() { echo helpless > /tmp/result; }
    . /etc/profile.d/help50.sh
    expect_hook() {
        printf "$ %s\r\nsome error\r\n" "$1" > "$HELP50"
        set -o history; history -s "$1"; set +o history
        : > /tmp/result; false; _help50
        test "$(cat /tmp/result)" = "$2" || exit 1
    }

    # Ignore check50 by name, by path, or via help50.
    expect_hook "check50 cs50/problems/2026/x/hello" helped
    test ! -s "$HELP50" || exit 1 # Clear the transcript even for ignored commands.
    expect_hook "/usr/local/bin/check50 x" helped
    expect_hook "help50 check50 x" helped

    # style50 is not ignored by default.
    expect_hook "style50 x" helpless

    # Another command in a list or pipeline could have failed.
    expect_hook "check50 x && make foo" helpless
    expect_hook "check50 x; make foo" helpless
    expect_hook "check50 x | less" helpless

    # HELP50_IGNORE extends the defaults.
    export HELP50_IGNORE="submit50 style50"
    expect_hook "style50 x" helped
    expect_hook "check50 x" helped
    expect_hook "./check50x" helpless

    # Match names literally even when a glob would expand to a file.
    cd "$(mktemp -d)" && touch foo50
    export HELP50_IGNORE="*50"
    expect_hook "foo50" helpless
'

echo "- the prompt hook stays fast after a failed command printed a huge amount of output"
run "$IMAGE" bash --login -c '
    export HELP50=$(mktemp)
    _helpless() { printf "%s" "$1" > /tmp/output; }
    . /etc/profile.d/help50.sh

    # Reading the whole transcript would delay the prompt.
    { printf "$ ./huge\r\n"; seq 1 4000000 | sed "s/$/\r/"; printf "Error: boom\r\n"; } > "$HELP50"
    size=$(stat -c %s "$HELP50")
    set -o history; history -s ./huge; set +o history
    start=$(date +%s%N); false; _help50; elapsed=$(( ($(date +%s%N) - start) / 1000000 ))
    echo "  hook took ${elapsed} ms for a ${size}-byte typescript"
    test "$elapsed" -lt 1000 &&
    test "$(tail -n 1 /tmp/output)" = "Error: boom" || exit 1
'

echo "- a helper that hangs cannot stall the prompt"
run --user root "$IMAGE" bash --login -c '
    printf "#!/bin/bash\ncat > /dev/null\nsleep 60\n" > /opt/cs50/lib/help50/zz_hang && chmod 755 /opt/cs50/lib/help50/zz_hang
    su ubuntu -c "bash --login -c '"'"'
        export HELP50=\$(mktemp); . /etc/profile.d/help50.sh
        printf \"\$ ./x\\r\\nsome error\\r\\n\" > \"\$HELP50\"
        set -o history; history -s ./x; set +o history
        start=\$(date +%s); false; _help50; elapsed=\$(( \$(date +%s) - start ))
        echo \"hook took \${elapsed} s with a hung helper\"; test \"\$elapsed\" -lt 15
    '"'"'"
'

echo "- HELP50_DISABLED in the environment keeps help50 from starting, and says so"
run "$IMAGE" bash --login -c 'help50 is-enabled | grep -qx enabled'
run --env HELP50_DISABLED=1 "$IMAGE" bash --login -c '
    out=$(help50 is-enabled); test $? -eq 1 && [[ "$out" == *HELP50_DISABLED=1* && "$out" == *unset* ]] || exit 1'
# Treat false values of HELP50_DISABLED as unset.
for value in 0 false FALSE no off ""; do
    run --env HELP50_DISABLED="$value" "$IMAGE" bash --login -c 'help50 is-enabled | grep -qx enabled'
done
# HELP50_DISABLED=0 still honors the lock file from help50 disable.
run --env HELP50_DISABLED=0 "$IMAGE" bash --login -c 'help50 disable && ! help50 is-enabled && help50 enable && help50 is-enabled' > /dev/null
# Use script(1) to provide a terminal for automatic startup.
run "$IMAGE" bash -c 'echo "help50 status; exit" | script -qc "bash --login -i" /dev/null' | grep -q '^started'
run --env HELP50_DISABLED=1 "$IMAGE" bash -c 'echo "help50 status; exit" | script -qc "bash --login -i" /dev/null' | grep -q '^stopped'

echo "- help50 COMMAND runs COMMAND, with its exit status"
run "$IMAGE" bash --login -c 'help50 true && ! help50 false && test "$(help50 echo x)" = x'
run "$IMAGE" bash --login -c 'help50 valgrind python x.py < /dev/null; test $? -eq 1' 2>&1 | grep -q 'does not support Python'

echo "- help50 COMMAND fails as COMMAND would have, so that helpers recognize the error"
run "$IMAGE" bash --login -c 'out=$(help50 1s 2>&1); test $? -eq 127 && test "$out" = "bash: 1s: command not found"'
run "$IMAGE" bash --login -c 'out=$(help50 --version 2>&1); test $? -eq 127 && test "$out" = "bash: --version: command not found"'
run "$IMAGE" bash --login -c 'out=$(help50 cd nothere 2>&1); test $? -eq 1 && test "$out" = "bash: cd: nothere: No such file or directory"'
run "$IMAGE" bash --login -c 'cd "$(mktemp -d)" && touch foo.c && out=$(help50 ./foo.c 2>&1); test $? -eq 126 && test "$out" = "bash: ./foo.c: Permission denied"'
run "$IMAGE" bash --login -c 'cd "$(mktemp -d)" && mkdir foo && out=$(help50 ./foo 2>&1); test $? -eq 126 && test "$out" = "bash: ./foo: Is a directory"'

echo "- help50 preserves repeated spaces in C filename suggestions"
run "$IMAGE" bash --login -c '
    cd "$(mktemp -d)" || exit 1
    printf "#include <stdio.h>\nint main(void) { return 0; }\n" > "my  file"
    out=$(echo "bash: ./my  file: Permission denied" | /opt/cs50/lib/help50/bash)
    [[ "$out" == *"\`my  file\`"*"\`my  file.c\`"* ]]
'

echo "- help50 alone prints usage and exits 0"
run "$IMAGE" bash --login -c 'help50 | grep -q "^Usage: help50 COMMAND" && help50 -h > /dev/null && help50 --help > /dev/null'

echo "- root (as via sudo) may run help50 COMMAND but not its subcommands"
run "$IMAGE" bash --login -c 'test "$(sudo help50 echo x)" = x && test -z "$(sudo help50 is-enabled 2>&1)"'

echo "- within a help50 session, help50 COMMAND runs in the shell itself, so cd and aliases apply"
run "$IMAGE" bash --login -c '
    export HELP50=$(mktemp)
    . /etc/profile.d/help50.sh
    shopt -s expand_aliases
    alias rm="echo aliased"
    help50 cd /tmp && test "$PWD" = /tmp || exit 1
    test "$(help50 rm x)" = "aliased x" || exit 1
    help50 false; test $? -eq 1 || exit 1
    out=$(help50 cd nothere 2>&1); test $? -eq 1 && [[ "$out" == *"cd: nothere: No such file or directory" ]] || exit 1
    help50 is-enabled > /dev/null && test "$(help50 status)" = started || exit 1
'

echo "- flask run accepts an attached host starting with s and an attached port"
run "$IMAGE" bash --login -c '
    # Inspect the arguments without stopping processes or starting a server.
    fuser() { :; }
    function /usr/local/bin/python() { echo "$*"; }
    out=$(source /opt/cs50/bin/flask run -hserver -p5050)
    test "$out" = "/opt/cs50/lib/flask run -hserver -p5050 --reload"
'

echo "- Vim searches forward and backward for the visual selection"
run "$IMAGE" vim -Nu NONE -i NONE -n -es \
    -c 'source /etc/vim/vimrc.local' \
    -c 'call setline(1, ["foo bar", "foo", "foo bar", "bar", "foo bar"])' \
    -c 'normal 3G0v$*' -c 'call assert_equal(5, line("."))' \
    -c 'normal 3G0v$#' -c 'call assert_equal(1, line("."))' \
    -c 'if !empty(v:errors) | cquit | endif' -c 'qa!'

echo "- Python is 3.15, built with the configure flags the Dockerfile asks for, and the CS50 Python tools run"
run "$IMAGE" bash --login -c '
    python --version | grep -q "^Python 3\.15\." || { echo "unexpected $(python --version)" >&2; exit 1; }
    test "$(type -P python)" = /usr/local/bin/python || exit 1

    # Check the build flags and the shared libpython used in the final image.
    python -c "import sysconfig, sys; a = sysconfig.get_config_var(\"CONFIG_ARGS\"); missing = [f for f in (\"--enable-optimizations\", \"--enable-shared\", \"--with-lto\") if f not in a]; sys.exit(f\"CONFIG_ARGS lacks {missing}: {a}\" if missing else 0)" || exit 1
    python -c "import sysconfig, sys; sys.exit(0 if sysconfig.get_config_var(\"Py_ENABLE_SHARED\") == 1 else \"Py_ENABLE_SHARED is not 1\")" || exit 1
    ldd /usr/local/bin/python3 | grep -q "libpython3.15.so.1.0 => /usr/local/lib/" || { echo "python3 does not resolve libpython from /usr/local/lib:"; ldd /usr/local/bin/python3; exit 1; } >&2

    # --disable-test-modules should omit both Lib/test and test extensions.
    test ! -d /usr/local/lib/python3.15/test || { echo "Lib/test is installed; --disable-test-modules did not take effect" >&2; exit 1; }
    python -c "import _testcapi" 2> /dev/null && { echo "_testcapi is installed; --disable-test-modules did not take effect" >&2; exit 1; }

    # Check that each CLI starts and handles --help.
    for c in check50 submit50 compare50 style50 cli50 render50 flask autopep8 pytest; do
        out=$("$c" --help 2>&1) || { printf "%s --help failed:\n%s\n" "$c" "$out" >&2; exit 1; }
    done

    # Check _decimal explicitly because decimal has a pure Python fallback.
    python -c "import cs50, flask, flask_session, cachelib, numpy" || exit 1
    python -c "import bz2, ctypes, curses, decimal, lzma, readline, sqlite3, ssl, zlib" || exit 1
    python -c "import decimal, sys; sys.exit(0 if decimal.__name__ and \"_decimal\" in sys.modules else \"decimal is the pure-Python fallback, _decimal did not build\")" || exit 1

    # Exercise _zstd with a compression round trip.
    python -c "from compression import zstd; data = b\"cs50\" * 1000; assert zstd.decompress(zstd.compress(data)) == data" || { echo "compression.zstd does not work; _zstd did not build" >&2; exit 1; }

    # Exercise the dbm.gnu and dbm.ndbm backends.
    python -c "import dbm.gnu, dbm.ndbm, tempfile; d = tempfile.mkdtemp(); g = dbm.gnu.open(d + \"/gnu\", \"c\"); g[\"k\"] = \"v\"; assert g[\"k\"] == b\"v\"; g.close(); n = dbm.ndbm.open(d + \"/ndbm\", \"c\"); n[\"k\"] = \"v\"; assert n[\"k\"] == b\"v\"; n.close()" || { echo "dbm.gnu or dbm.ndbm does not work; _gdbm or _dbm did not build, or libgdbm is missing from the final stage" >&2; exit 1; }

    # tkinter.Tcl() exercises _tkinter without a display.
    python -c "import tkinter, turtle; assert tkinter.Tcl().eval(\"expr 6 * 7\") == \"42\"" || { echo "tkinter does not load; _tkinter did not build, or libtk is missing from the final stage" >&2; exit 1; }

    # Check which extensions configure marked as missing.
    python -c "import sysconfig, sys; m = sorted(k[7:-6].lower() for k, v in sysconfig.get_config_vars().items() if k.startswith(\"MODULE_\") and k.endswith(\"_STATE\") and v == \"missing\"); sys.exit(f\"CPython did not build {m}; the builder lacks their -dev packages\" if m else 0)" || exit 1
    # Import each shared extension to catch missing runtime libraries.
    python -c "import importlib, pathlib, sysconfig; [importlib.import_module(p.name.split(\".\")[0]) for p in sorted(pathlib.Path(sysconfig.get_config_var(\"DESTSHARED\")).glob(\"*.so\"))]" || { echo "an extension module in lib-dynload does not load; its runtime library is missing from the final stage" >&2; exit 1; }

    # Check the minimum pip and certifi versions offline.
    pip install --quiet --no-index --dry-run "pip>=26.2.2" "certifi>=2026.10.19" || { echo "pip/certifi below pinned floor" >&2; exit 1; }

    # Exercise comparison and style checks that --help skips.
    cd "$(mktemp -d)"
    printf "def total(xs):\n    s = 0\n    for x in xs:\n        s += x\n    return s\n\nprint(total([1, 2, 3]))\n" > a.py
    printf "def total(nums):\n    s = 0\n    for n in nums:\n        s += n\n    return s\n\nprint(total([4, 5, 6]))\n" > b.py
    out=$(compare50 a.py b.py --output results 2>&1) && test -f results/match_1.html || { printf "compare50 failed:\n%s\n" "$out" >&2; exit 1; }
    out=$(style50 a.py 2>&1) || { printf "style50 failed:\n%s\n" "$out" >&2; exit 1; }
'

echo "- TLS ClientHello fits in one TCP segment (no post-quantum key share), for Python, openssl, and Node.js alike (#261)"
run "$IMAGE" bash --login -c '
    openssl list -providers | grep -q "OpenSSL Default Provider" || { echo "openssl.conf.d drop-in broke provider loading" >&2; exit 1; }
    python - <<"EOF" || exit 1
import socket, ssl, subprocess, threading
server = socket.socket(); server.bind(("127.0.0.1", 0)); server.listen(1); server.settimeout(10)
port = server.getsockname()[1]
def client_hello(connect):
    hello = []
    def sink():
        try: conn, _ = server.accept(); conn.settimeout(10); hello.append(conn.recv(65536)); conn.close()
        except OSError: pass
    t = threading.Thread(target=sink); t.start(); connect(); t.join()
    # Verify the handshake record (0x16) and ClientHello (0x01) before measuring.
    assert hello and hello[0][:1] == b"\x16" and hello[0][5:6] == b"\x01", f"{connect.__name__} sent no TLS ClientHello (first bytes: {hello[0][:7].hex() if hello else None}); TLS is broken in the image: is the openssl.conf.d drop-in valid?"
    return len(hello[0])
def python():
    try: ssl.create_default_context().wrap_socket(socket.create_connection(("127.0.0.1", port)), server_hostname="pypi.org")
    except Exception: pass
def openssl():
    subprocess.run(["openssl", "s_client", "-connect", f"127.0.0.1:{port}", "-servername", "pypi.org"], stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
def node():
    subprocess.run(["node", "-e", f"require(`tls`).connect({port}, `127.0.0.1`, {{servername: `pypi.org`}}).on(`error`, () => {{}})"], stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
for name, connect in ("python", python), ("openssl", openssl), ("node", node):
    n = client_hello(connect)
    assert n < 1400, f"{name} ClientHello is {n} bytes (post-quantum key share offered; openssl.conf.d drop-in not in effect)"
EOF
    test -d /var/lib/crypto-config/profiles/current/openssl.conf.d || { echo "/var/lib/crypto-config/profiles/current/openssl.conf.d is missing (the Dockerfile creates it): while the openssl.conf.d drop-in sets nodejs_conf, Node.js 14 (from 14.20.0) and 16 (from 16.16.0) would not start" >&2; exit 1; }
'

echo "- language toolchains are on PATH and compile, link, and run"
run "$IMAGE" bash --login -c '
    cd "$(mktemp -d)"

    # Calling get_string forces the make, sanitizer, and GCC builds to link libcs50.
    test "$CC" = clang && test -n "$CFLAGS" && test -n "$LDLIBS" && test "$(type -P make)" = /opt/cs50/bin/make || { echo "CS50 make environment not exported" >&2; exit 1; }
    cat > hello.c <<"EOF"
#include <cs50.h>
#include <stdio.h>

int main(void)
{
    string s = get_string("%s", "");
    printf("%s\n", s == NULL ? "EOF" : s);
}
EOF
    make hello && out=$(echo hi | ./hello) && test "$out" = hi || { echo "make hello failed" >&2; exit 1; }
    clang $CFLAGS -fsanitize=address,undefined hello.c -o hello_san $LDLIBS && out=$(echo hi | ./hello_san) && test "$out" = hi || { echo "sanitizer build failed (libclang-rt does not match clang $(clang -dumpversion)?)" >&2; exit 1; }
    gcc -std=c23 hello.c -o hello_gcc -lcs50 && out=$(echo hi | ./hello_gcc) && test "$out" = hi || { echo "gcc build failed" >&2; exit 1; }

    printf "package main\nimport \"fmt\"\nfunc main() { fmt.Println(\"hi\") }\n" > hello.go
    test "$(go run hello.go)" = hi || { echo "go failed" >&2; exit 1; }

    printf "class Hello { public static void main(String[] a) { System.out.println(\"hi\"); } }\n" > Hello.java
    javac Hello.java && test "$(java Hello)" = hi || { echo "java failed" >&2; exit 1; }

    node --version | grep -q "^v" || { echo "node failed" >&2; exit 1; }
    npm --version > /dev/null || { echo "npm failed" >&2; exit 1; }

    ruby --version | grep -q "^ruby " || { echo "ruby failed" >&2; exit 1; }
    gem --version > /dev/null || { echo "gem failed" >&2; exit 1; }
    bundle --version > /dev/null || { echo "bundle failed" >&2; exit 1; }
    jekyll --version | grep -q "^jekyll " || { echo "jekyll failed" >&2; exit 1; }
    gem list --installed --exact jekyll-theme-cs50 > /dev/null || { echo "jekyll-theme-cs50 missing" >&2; exit 1; }

    sqlite3 --version | grep -q "^3\." || { echo "sqlite3 failed" >&2; exit 1; }
    echo "SELECT 1;" | sqlite3 -list | grep -qx 1 || { echo "sqlite3 query failed" >&2; exit 1; }
    test "$(type -P sqlite3)" = /opt/cs50/bin/sqlite3 || exit 1
'

echo "- RubyGems is the version the Dockerfile asks for (gem update --system exits 0 even when it fails to install the update)"
want=$(sed -n 's/.*gem update --system \([0-9][0-9A-Za-z.]*\).*/\1/p' "$(dirname "$0")/../Dockerfile" | head -n 1)
got=$(run "$IMAGE" bash --login -c 'gem --version')
test -n "$want" && test "$got" = "$want" || { echo "gem is ${got:-?}, but the Dockerfile asks for ${want:-?}" >&2; exit 1; }

echo "- sqlite3 has the plain prompts and no banner, shows NULL as NULL, and opens a database whose name starts with a dot"
run "$IMAGE" bash --login -c '
    cd "$(mktemp -d)"

    # Check NULL formatting with SQL on stdin.
    out=$(echo "CREATE TABLE t (x); INSERT INTO t VALUES (NULL); SELECT x FROM t;" | sqlite3 test.db 2>&1) &&
        grep -qx "| NULL |" <<< "$out" || { printf "NULL is not shown as NULL with SQL on stdin:\n%s\n" "$out" >&2; exit 1; }

    # Use a multiline statement to check both interactive prompts.
    out=$(printf "SELECT x\nFROM t;\n.quit\n" | script -qc "sqlite3 test.db" /dev/null 2>&1 | tr -d "\r")
    grep -qx "| NULL |" <<< "$out" || { printf "NULL is not shown as NULL at the prompt:\n%s\n" "$out" >&2; exit 1; }
    grep -qx "sqlite> SELECT x" <<< "$out" && grep -qx "   \.\.\.> FROM t;" <<< "$out" || { printf "sqlite3 does not show the sqlite> and ...> prompts:\n%s\n" "$out" >&2; exit 1; }
    ! grep -q "SQLite version" <<< "$out" || { printf "sqlite3 prints its banner (shell.c.patch did not take effect):\n%s\n" "$out" >&2; exit 1; }

    # A dot-command after the database name should still run.
    test "$(sqlite3 test.db .tables < /dev/null)" = t || { echo "sqlite3 test.db .tables did not list the table" >&2; exit 1; }

    # Treat .hidden.db as a filename in both batch and interactive modes.
    echo "CREATE TABLE h (x); INSERT INTO h VALUES (50);" | sqlite3 .hidden.db && test -f .hidden.db &&
        echo "SELECT x FROM h;" | sqlite3 .hidden.db | grep -qx "| 50 |" || { echo "sqlite3 does not open a database named .hidden.db" >&2; exit 1; }
    test "$(sqlite3 .hidden.db .tables < /dev/null)" = h || { echo "sqlite3 .hidden.db .tables did not list the table" >&2; exit 1; }
    out=$(printf "SELECT x FROM h;\n.quit\n" | script -qc "sqlite3 .hidden.db" /dev/null 2>&1 | tr -d "\r")
    grep -qx "| 50 |" <<< "$out" || { printf "sqlite3 does not open .hidden.db at the prompt:\n%s\n" "$out" >&2; exit 1; }

    # Confirm creation of a new hidden database at the prompt.
    out=$(printf "y\n.quit\n" | script -qc "sqlite3 .new.db" /dev/null 2>&1 | tr -d "\r")
    test -s .new.db && ! grep -q "Error" <<< "$out" || { printf "sqlite3 .new.db did not create and open the database:\n%s\n" "$out" >&2; exit 1; }

    # Treat .tables alone as a filename and .schema before test.db as a command.
    # A misread filename can leave a stray database named "VACUUM;".
    printf "y\n.quit\n" | script -qc "sqlite3 .tables" /dev/null > /dev/null 2>&1
    sqlite3 .schema test.db < /dev/null > /dev/null 2>&1
    test "$(ls -A | sort | tr "\n" " ")" = ".hidden.db .new.db .tables test.db " || { echo "unexpected files left by sqlite3: $(ls -A | sort | tr "\n" " ")" >&2; exit 1; }
'

echo "- http-server serves a directory listing through the patched index.js"
run "$IMAGE" bash --login -c '
    cd "$(mktemp -d)" && touch hello.txt
    http-server > /tmp/http-server.log 2>&1 &
    for i in $(seq 1 20); do curl -fs http://127.0.0.1:8080/ > index.html 2> /dev/null && break; sleep 0.5; done
    grep -q hello.txt index.html || { echo "http-server failed:" >&2; cat /tmp/http-server.log >&2; exit 1; }
    kill %1
'

echo "OK"
