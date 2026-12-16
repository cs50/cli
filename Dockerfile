# The workflow reads RELEASE to tag both architectures.
ARG RELEASE=26.04

FROM ubuntu:${RELEASE} AS builder
ARG DEBIAN_FRONTEND=noninteractive
ARG BUILDARCH


# Shared build dependencies
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        build-essential \
        ca-certificates \
        curl


# Install Go
# https://go.dev/dl/
RUN cd /tmp && \
    curl --remote-name --location https://go.dev/dl/go1.27.4.linux-${BUILDARCH}.tar.gz && \
    tar xzf go1.27.4.linux-${BUILDARCH}.tar.gz && \
    rm --force go1.27.4.linux-${BUILDARCH}.tar.gz && \
    mv go /opt/ && \
    mkdir --parent /opt/bin && \
    ln --symbolic /opt/go/bin/* /opt/bin/ && \
    chmod a+rx /opt/bin/*


# Install OpenJDK
# https://jdk.java.net/
RUN cd /tmp && \
    if [ "$BUILDARCH" = "arm64" ]; then ARCH="aarch64"; else ARCH="x64"; fi && \
    curl --remote-name https://download.java.net/java/GA/jdk27.0.1.1/c3a705caf5044be8aa0b09e62be69b20/4/GPL/openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    tar xzf openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    rm --force openjdk-27.0.1.1_linux-${ARCH}_bin.tar.gz && \
    mv jdk-27.0.1.1 /opt/jdk && \
    mkdir --parent /opt/bin && \
    ln --symbolic /opt/jdk/bin/* /opt/bin/ && \
    chmod a+rx /opt/bin/*


# Install Node.js with n
RUN curl --location https://raw.githubusercontent.com/tj/n/master/bin/n --output /usr/local/bin/n && \
    chmod a+x /usr/local/bin/n && \
    n 26.14.0


# Install http-server
RUN npm install --global \
    http-server@14.1.1


# Hide the Node.js version in directory listings
COPY index.js.patch /tmp
RUN cd /usr/local/lib/node_modules/http-server/lib/core/show-dir && \
    patch index.js < /tmp/index.js.patch && \
    rm --force /tmp/index.js.patch


# Install CPython build dependencies, including headers for optional modules
RUN apt update && \
    apt install --no-install-recommends --no-install-suggests --yes \
        build-essential ca-certificates curl git \
        libssl-dev libbz2-dev libreadline-dev libsqlite3-dev \
        llvm libncursesw5-dev libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev \
        libgdbm-dev libgdbm-compat-dev `# For dbm.gnu and dbm.ndbm` \
        libmpdec-dev `# For the _decimal accelerator` \
        libzstd-dev `# For compression.zstd` \
        make tk-dev unzip wget xz-utils zlib1g-dev


# Build optimized CPython with a shared libpython and omit the test suite.
# Running configure again with defaults would discard these build flags.
RUN cd /tmp && \
    curl --remote-name https://www.python.org/ftp/python/3.15.3/Python-3.15.3.tgz && \
    tar xzf Python-3.15.3.tgz && \
    rm --force Python-3.15.3.tgz && \
    cd Python-3.15.3 && \
    CFLAGS="-Os" ./configure --disable-test-modules --enable-optimizations --enable-shared --with-lto && \
    make -j "$(nproc)" `# Parallelize both passes of the profile-guided build` && \
    make install && \
    ldconfig `# Register libpython in /usr/local/lib` && \
    cd .. && \
    rm --force --recursive Python-3.15.3 && \
    ln --relative --symbolic /usr/local/bin/pip3 /usr/local/bin/pip && \
    ln --relative --symbolic /usr/local/bin/python3 /usr/local/bin/python && \
    pip3 install --no-cache-dir --upgrade "pip>=26.2.2" `# GHSA-6q48-6c7w-9gw2`


# Build Ruby with an ASFLAGS workaround on arm64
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


# Keep RubyGems on Ruby's bundled release line. Verify the version because
# the updater can exit successfully without installing the requested version.
# https://github.com/ruby/rubygems/issues/10173
RUN echo "gem: --no-document" > /etc/gemrc && \
    gem update --system 4.0.25 && \
    { test "$(gem --version)" = 4.0.25 || { echo "RubyGems is $(gem --version), not 4.0.25; gem update --system exits 0 even when it fails to install the update" >&2; exit 1; }; } && \
    gem install --force \
        jekyll \
        pygments.rb \
        specific_install && \
    gem specific_install https://github.com/cs50/jekyll-theme-cs50 develop && \
    gem cleanup


# Build the SQLite shell with plain prompts and no startup banner
# https://www.sqlite.org/download.html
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


# Runtime image
FROM ubuntu:${RELEASE}
LABEL maintainer="sysadmins@cs50.harvard.edu"
ARG DEBIAN_FRONTEND=noninteractive


# Remove Ubuntu's default account and home directory before recreating them
RUN userdel --force --remove ubuntu && \
    rm --force --recursive /home/ubuntu


# Copy the toolchains and register the shared Python library
COPY --from=builder /opt /opt
COPY --from=builder /usr/local /usr/local
RUN ldconfig


# Generate locales and install apt-utils before configuring the remaining packages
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
        bsdextrautils `# For col in help50` \
        build-essential \
        ca-certificates \
        clang \
        clang-format \
        colorized-logs `# For ansi2txt in help50` \
        coreutils `# For fold` \
        cowsay \
        curl \
        dos2unix \
        dnsutils `# For nslookup` \
        expect \
        file `# For help50` \
        fonts-noto-color-emoji `# For render50` \
        fzf \
        gdb \
        git \
        git-lfs \
        jq \
        less \
        libc6-dbg `# Debug symbols for stepping through libc in GDB` \
        libclang-rt-21-dev `# Must match Clang for sanitizer builds` \
        libgdbm6t64 libgdbm-compat4t64 `# For Python's _gdbm and _dbm` \
        liblapack3 \
        libmagic-dev `# For style50` \
        libmpdec4 `# For Python's _decimal` \
        libncurses-dev \
        libpango-1.0-0 libharfbuzz0b libpangoft2-1.0-0 `# For render50` \
        libpangocairo-1.0-0 \
        libtiff6 \
        libtk8.6 `# For Python's _tkinter` \
        libxt6 \
        libgmp-dev `# For native Ruby gems` \
        libffi-dev `# For native Ruby gems` \
        libyaml-0-2 `# For Ruby's YAML parser` \
        libzstd1 `# For Python's _zstd` \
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
        zlib1g-dev `# For Bundler` && \
    apt clean


# Install the CS50 C library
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


# Install BFG Repo-Cleaner for the bfg alias
# https://rtyley.github.io/bfg-repo-cleaner/
RUN mkdir --parents /opt/share && \
    curl --location https://repo1.maven.org/maven2/com/madgag/bfg/1.15.0/bfg-1.15.0.jar --output /opt/share/bfg.jar


# Install the Docker CLI and socat for the host socket proxy in /etc/init.d/docker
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


# Install the GitHub CLI
RUN cd /tmp && \
    curl --remote-name https://cli.github.com/packages/githubcli-archive-keyring.gpg && \
    mv githubcli-archive-keyring.gpg /etc/apt/keyrings/ && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null && \
    apt update && \
    apt install gh --no-install-recommends --no-install-suggests --yes


# Install CS50's configuration, command wrappers, and helpers
COPY ./etc /etc
COPY ./opt /opt
RUN chmod a+rx /opt/cs50/bin/*


# Some Node.js 14 and 16 releases require this OpenSSL include directory
# when nodejs_conf is set. Remove it with etc/ssl/openssl.conf.d/cs50.cnf (#261).
RUN mkdir --parents /var/lib/crypto-config/profiles/current/openssl.conf.d


# Disable bracketed paste
# https://bugs.launchpad.net/ubuntu/+source/bash/+bug/1926256
RUN echo >> /etc/inputrc && \
    echo "# Disable bracketed paste" >> /etc/inputrc && \
    echo "set enable-bracketed-paste off" >> /etc/inputrc


# Create the ubuntu account with a private home, passwordless sudo, and Docker access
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


# Save VCS_REF in /etc/issue. Direct child builds append their own value.
ARG VCS_REF
RUN echo "$VCS_REF" > /etc/issue
ONBUILD USER root
ONBUILD ARG VCS_REF
ONBUILD RUN echo "$VCS_REF" >> /etc/issue
ONBUILD USER ubuntu

# Start in the ubuntu user's home directory
USER ubuntu
WORKDIR /home/ubuntu
ENV WORKDIR=/home/ubuntu
