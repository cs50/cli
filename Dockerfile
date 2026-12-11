# Ubuntu version
ARG RELEASE=26.04

# Build stage
FROM ubuntu:${RELEASE} AS builder


# Build-time variables
ARG DEBIAN_FRONTEND=noninteractive
ARG BUILDARCH


# Stage-wide dependencies
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        build-essential \
        ca-certificates \
        curl


# Install Go 1.27.x
# https://go.dev/dl/
RUN cd /tmp && \
    curl --remote-name --location https://go.dev/dl/go1.27.4.linux-${BUILDARCH}.tar.gz && \
    tar xzf go1.27.4.linux-${BUILDARCH}.tar.gz && \
    rm --force go1.27.4.linux-${BUILDARCH}.tar.gz && \
    mv go /opt/ && \
    mkdir --parent /opt/bin && \
    ln --symbolic /opt/go/bin/* /opt/bin/ && \
    chmod a+rx /opt/bin/*


# Install Java 27.x
# https://jdk.java.net/27/
RUN cd /tmp && \
    if [ "$BUILDARCH" = "arm64" ]; then ARCH="aarch64"; else ARCH="x64"; fi && \
    curl --remote-name https://download.java.net/java/GA/jdk27.0.1.1/c3a705caf5044be8aa0b09e62be69b20/4/GPL/openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    tar xzf openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    rm --force openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    mv jdk-27.0.1.1 /opt/jdk && \
    mkdir --parent /opt/bin && \
    ln --symbolic /opt/jdk/bin/* /opt/bin/ && \
    chmod a+rx /opt/bin/*


# Install Node.js 26.x
# https://nodejs.dev/en/download/
# https://github.com/tj/n#installation
RUN curl --location https://raw.githubusercontent.com/tj/n/master/bin/n --output /usr/local/bin/n && \
    chmod a+x /usr/local/bin/n && \
    n 26.14.0


# Install Node.js packages
RUN npm install --global \
    http-server@14.1.1


# Patch index.js in http-server
COPY index.js.patch /tmp
RUN cd /usr/local/lib/node_modules/http-server/lib/core/show-dir && \
    patch index.js < /tmp/index.js.patch && \
    rm --force /tmp/index.js.patch


# Suggested build environment for Python, per pyenv, even though we're building ourselves
# https://github.com/pyenv/pyenv/wiki#suggested-build-environment
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        build-essential ca-certificates curl git \
        libssl-dev libbz2-dev libreadline-dev libsqlite3-dev \
        llvm libncursesw5-dev libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev \
        libgdbm-dev libgdbm-compat-dev `# For _gdbm and _dbm, without which dbm.gnu and dbm.ndbm do not import` \
        libmpdec-dev `# For _decimal; 3.15 no longer falls back to the bundled copy` \
        libzstd-dev `# For _zstd, without which compression.zstd does not import` \
        make tk-dev unzip wget xz-utils zlib1g-dev


# Install Python 3.15.x
# https://www.python.org/downloads/
# A single ./configure: a second bare one used to regenerate the Makefile with default
# flags, silently dropping --enable-optimizations, --enable-shared, and --with-lto.
# --disable-test-modules is the real flag for leaving out Lib/test and the _test*
# extension modules; --without-tests and --disable-static were never CPython options
# (configure warned "unrecognized options" and shipped the 176 MB test suite).
RUN cd /tmp && \
    curl --remote-name https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tgz && \
    tar xzf Python-3.15.3.tgz && \
    rm --force Python-3.15.3.tgz && \
    cd Python-3.15.3 && \
    CFLAGS="-Os" ./configure --disable-test-modules --enable-optimizations --enable-shared --with-lto && \
    make -j "$(nproc)" `# PGO's two compiles and the LTO link now really run; serial, they take most of the build` && \
    make install && \
    ldconfig `# libpython is now a shared library in /usr/local/lib` && \
    cd .. && \
    rm --force --recursive Python-3.15.3 && \
    ln --relative --symbolic /usr/local/bin/pip3 /usr/local/bin/pip && \
    ln --relative --symbolic /usr/local/bin/python3 /usr/local/bin/python && \
    pip3 install --no-cache-dir --upgrade "pip>=26.2.2" `# GHSA-6q48-6c7w-9gw2`


# Install Ruby 4.0.x
# https://www.ruby-lang.org/en/downloads/
# https://bugs.ruby-lang.org/issues/20085#note-5
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        autoconf \
        libyaml-dev && \
    apt clean && \
    rm --force --recursive /var/lib/apt/lists/* && \
    cd /tmp && \
    curl https://cache.ruby-lang.org/pub/ruby/4.0/ruby-4.0.10.tar.gz --output ruby-4.0.10.tar.gz && \
    tar xzf ruby-4.0.10.tar.gz && \
    rm --force ruby-4.0.10.tar.gz && \
    cd ruby-4.0.10 && \
    if [ "$BUILDARCH" = "arm64" ]; then ASFLAGS=-mbranch-protection=pac-ret; else ASFLAGS=; fi && \
    ASFLAGS=${ASFLAGS} CFLAGS=-Os ./configure --disable-install-doc --enable-load-relative && \
    make && \
    make install && \
    cd .. && \
    rm --force --recursive ruby-4.0.10


# Install Ruby packages
# RubyGems 4.0.x is the line Ruby 4.0 itself ships; 4.1.x is a feature release
# The check after the update is there because of https://github.com/ruby/rubygems/issues/10173
RUN echo "gem: --no-document" > /etc/gemrc && \
    gem update --system 4.0.25 && \
    { test "$(gem --version)" = 4.0.25 || { echo "RubyGems is $(gem --version), not 4.0.25; gem update --system exits 0 even when it fails to install the update" >&2; exit 1; }; } && \
    gem install --force \
        jekyll \
        pygments.rb \
        specific_install && \
    gem specific_install https://github.com/cs50/jekyll-theme-cs50 develop && \
    gem cleanup


# Install SQLite 3.5x
# https://www.sqlite.org/download.html
# https://www.sqlite.org/howtocompile.html#compiling_the_command_line_interface
# https://www.sqlite.org/cliprompt.html
# SQLITE_PS1 and SQLITE_PS2 keep the plain `sqlite> ` and `   ...> ` prompts. Since 3.54 the shell otherwise
# shows the version and filename in color, and SQLITE_OMIT_DYNAPROMPT, which this used to pass, no longer exists.
COPY shell.c.patch /tmp
RUN cd /tmp && \
    curl --remote-name https://www.sqlite.org/2026/sqlite-amalgamation-3550000.zip && \
    unzip sqlite-amalgamation-3550000.zip && \
    rm --force sqlite-amalgamation-3550000.zip && \
    cd sqlite-amalgamation-3550000 && \
    patch shell.c < /tmp/shell.c.patch && \
    gcc -D HAVE_READLINE -D SQLITE_DEFAULT_FOREIGN_KEYS=1 -D 'SQLITE_PS1="sqlite> "' -D 'SQLITE_PS2="   ...> "' shell.c sqlite3.c -lpthread -ldl -lm -lreadline -lncurses -o /usr/local/bin/sqlite3 && \
    cd .. && \
    rm --force --recursive sqlite-amalgamation-3550000 && \
    rm --force /tmp/shell.c.patch


# Final stage
FROM ubuntu:${RELEASE}
LABEL maintainer="sysadmins@cs50.harvard.edu"
ARG DEBIAN_FRONTEND=noninteractive


# Remove exisiting ubuntu user (if any) and home directory
RUN userdel --force --remove ubuntu && \
    rm --force --recursive /home/ubuntu


# Copy files from builder
COPY --from=builder /opt /opt
COPY --from=builder /usr/local /usr/local
RUN ldconfig `# For libpython3.x.so in /usr/local/lib`


# Avoid "delaying package configuration, since apt-utils is not installed"
# Install locales
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        apt-utils \
        locales && \
    locale-gen \
        en_US.utf8 \
        zh_CN.utf8 \
        zh_TW.utf8 \
        fr_FR.utf8 \
        de_DE.utf8 \
        it_IT.utf8 \
        es_ES.utf8 \
        ja_JP.utf8 \
        ko_KR.utf8 \
        ru_RU.utf8 \
        pt_BR.utf8 \
        tr_TR.utf8 \
        pl_PL.utf8 \
        cs_CZ.utf8 \
        hu_HU.utf8 \
        bg_BG.UTF-8
ENV LANG=C.UTF-8


# Install Ubuntu packages
RUN apt update && \
    apt upgrade --yes && \
    apt install --no-install-recommends --no-install-suggests --yes \
        astyle \
        bash-completion \
        bsdextrautils `# For col, for help50` \
        build-essential `# dpkg-dev, libc, gcc, g++, make, etc.` \
        ca-certificates \
        clang \
        clang-format \
        colorized-logs `# For help50` \
        coreutils `# For fold` \
        cowsay \
        curl \
        dos2unix \
        dnsutils `# For nslookup` \
        expect `# For help50` \
        file `# For help50` \
        fonts-noto-color-emoji `# For render50` \
        fzf `# For help50` \
        gdb \
        git \
        git-lfs \
        jq \
        less \
        libc6-dbg `# For gdb to show libc source (cs50/codespace installs the sources)` \
        libclang-rt-21-dev `# For clang` \
        libgdbm6t64 libgdbm-compat4t64 `# Runtime packages for Python's _gdbm and _dbm` \
        liblapack3 `# For R` \
        libmagic-dev `# For style50` \
        libmpdec4 `# Runtime package for Python's _decimal` \
        libncurses-dev \
        libpango-1.0-0 libharfbuzz0b libpangoft2-1.0-0 `# For render50` \
        libpangocairo-1.0-0 `# For R` \
        libtiff6 `# For R` \
        libtk8.6 `# Runtime package for Python's _tkinter, which the builder's tk-dev builds` \
        libxt6 `# For R` \
        libgmp-dev `# For gem` \
        libffi-dev `# For gem` \
        libyaml-0-2 `# Runtime package for gem` \
        libzstd1 `# Runtime package for Python's _zstd` \
        man \
        man-db \
        nano \
        openssh-client `# For ssh-keygen` \
        psmisc `# For fuser` \
        sudo \
        tzdata `# For TZ` \
        unzip \
        valgrind \
        vim \
        wget \
        zip \
        zlib1g-dev `# For bundle` && \
    apt clean


# Install CS50 library
RUN curl https://packagecloud.io/install/repositories/cs50/repo/script.deb.sh | bash && \
    apt update && \
    apt install --yes \
        libcs50


# Install Python packages
RUN pip3 install --no-cache-dir \
        autopep8 \
        cachelib \
        "certifi>=2026.10.19" `# GHSA-6q48-6c7w-9gw2` \
        "check50<4" \
        cli50 \
        "compare50>=1.2.15" \
        cs50==9.5.0 \
        Flask \
        Flask-Session \
        pytest \
        render50 \
        setuptools \
        "style50>=3.0.0" \
        submit50==3.2.3 \
        lib50 
    

# Install BFG
# https://rtyley.github.io/bfg-repo-cleaner/
RUN mkdir --parents /opt/share && \
    curl --location https://repo1.maven.org/maven2/com/madgag/bfg/1.15.0/bfg-1.15.0.jar --output /opt/share/bfg.jar


# Install Docker CLI
# https://docs.docker.com/engine/install/ubuntu/
# https://docs.docker.com/engine/install/linux-postinstall/
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        ca-certificates \
        curl \
        socat && \
    install -d /etc/apt/keyrings -m 0755 && \
    curl --fail --location --show-error --silent https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc && \
    chmod a+r /etc/apt/keyrings/docker.asc && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null && \
    apt update && \
    sudo apt install --no-install-recommends --no-install-suggests --yes \
        docker-ce-cli && \
    groupadd docker


# Install GitHub CLI
# https://github.com/cli/cli/blob/trunk/docs/install_linux.md#debian
RUN cd /tmp && \
    curl --remote-name https://cli.github.com/packages/githubcli-archive-keyring.gpg && \
    mv githubcli-archive-keyring.gpg /etc/apt/keyrings/ && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null && \
    apt update && \
    apt install gh --no-install-recommends --no-install-suggests --yes


# Copy files to image
COPY ./etc /etc
COPY ./opt /opt
RUN chmod a+rx /opt/cs50/bin/*


# Create a directory that Ubuntu's openssl.cnf includes
# https://github.com/cs50/cli/issues/261
# Only the crypto-config package, which the image does not install, creates it. While
# etc/ssl/openssl.conf.d/cs50.cnf sets nodejs_conf, Node.js 14 (from 14.20.0) and 16 (from 16.16.0)
# exit with "OpenSSL configuration error" when it is missing. Temporary: remove together with that file.
RUN mkdir --parents /var/lib/crypto-config/profiles/current/openssl.conf.d


# Disable bracketed paste
# https://bugs.launchpad.net/ubuntu/+source/bash/+bug/1926256
RUN echo >> /etc/inputrc && \
    echo "# Disable bracketed paste" >> /etc/inputrc && \
    echo "set enable-bracketed-paste off" >> /etc/inputrc


# Add user
RUN useradd --home-dir /home/ubuntu --shell /bin/bash ubuntu && \
    umask 0077 && \
    mkdir --parents /home/ubuntu && \
    chown --recursive ubuntu:ubuntu /home/ubuntu && \
    echo "\n# CS50 CLI" >> /etc/sudoers && \
    echo "ubuntu ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers && \
    echo "Defaults umask_override" >> /etc/sudoers && \
    echo "Defaults umask=0022" >> /etc/sudoers && \
    sed --expression="s/^Defaults\tsecure_path=.*/Defaults\t!secure_path/" --in-place /etc/sudoers && \
    usermod --append --groups docker ubuntu


# Version the image (and any descendants)
ARG VCS_REF
RUN echo "$VCS_REF" > /etc/issue
ONBUILD USER root
ONBUILD ARG VCS_REF
ONBUILD RUN echo "$VCS_REF" >> /etc/issue
ONBUILD USER ubuntu

# Set user
USER ubuntu
WORKDIR /home/ubuntu
ENV WORKDIR=/home/ubuntu
