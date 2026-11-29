# Shared by the CI jobs. Sourced, not run.
#
# Everything CI needs lives under $CI_HOME (default ~/kinglet-ci): its own git config and
# ssh config (so the machine's own git setup is never touched), work clones, logs and
# reports. The repositories are public, so neither holds a key.

CI_HOME="${KINGLET_CI_HOME:-$HOME/kinglet-ci}"
export GIT_CONFIG_GLOBAL="$CI_HOME/gitconfig"
export GIT_SSH_COMMAND="ssh -F $CI_HOME/ssh_config -o BatchMode=yes"
# Cargo fetches the forks with git itself, so the config above applies.
export CARGO_NET_GIT_FETCH_WITH_CLI=true
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

FAILED=0

# step NAME COMMAND...: runs one check, records the result as a CI-RESULT line that the
# report picks up, and goes on with the next step either way.
step() {
    local name="$1"; shift
    local start; start=$(date +%s)
    echo "=== CI-STEP $name: $*"
    if "$@"; then
        echo "=== CI-RESULT $name ok $(( $(date +%s) - start ))s"
    else
        echo "=== CI-RESULT $name FAIL $(( $(date +%s) - start ))s"
        FAILED=1
        return 1
    fi
}

# checkout URL REV DEST: a work clone at exactly REV. Build output (target/) survives, so
# the next run only rebuilds what changed.
checkout() {
    local url="$1" rev="$2" dest="$3"
    [ -d "$dest/.git" ] || git clone --quiet "$url" "$dest" || return 1
    git -C "$dest" remote set-url origin "$url" &&
    git -C "$dest" fetch --quiet origin "$rev" &&
        git -C "$dest" checkout --quiet --force --detach "$rev" &&
        git -C "$dest" clean -qfdx -e target
}
