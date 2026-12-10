#!/usr/bin/env bash
# Makes jq and ripgrep available for the static audits on the Linux runner.
#
# Both audits shell out to rg, and audit-localization.sh also needs jq. Each
# exits non-zero with a "required" message when the tool is missing, which
# would look like a real audit failure rather than a missing dependency, so
# the workflow installs them up front.
#
# The runner's apt can't always find ripgrep: on ubuntu-latest (26.04) an
# `apt-get update` succeeds and `apt-get install ripgrep` still says "Unable
# to locate package ripgrep" now and then (#1142). So ripgrep comes from, in
# order: the image, apt, apt again after enabling universe, and last a pinned
# release binary from GitHub whose checksum is checked. The script says which
# one it used, and fails if none of them worked.
#
# On GitHub Actions a downloaded rg is put on the PATH of later steps through
# $GITHUB_PATH.
set -euo pipefail

RG_VERSION=14.1.1
# sha256 of the release tarballs, from the .sha256 files published next to them.
RG_SHA256_X86_64=4cf9f2741e6c465ffdb7c26f38056a59e2a2544b51f7cc128ef28337eeae4d8e
RG_SHA256_AARCH64=c827481c4ff4ea10c9dc7a4022c8de5db34a5737cb74484d62eb94a95841ab2f

log() { echo "ensure-audit-tools: $*"; }

# Runs, not just exists: a binary for the wrong platform is on the PATH too.
rg_works() { rg --version >/dev/null 2>&1; }

sha256_of() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

apt_install() {
  sudo apt-get update -q && sudo apt-get install -y -q "$@"
}

ripgrep_from_release() {
  local target expected
  case "$(uname -m)" in
    x86_64 | amd64)
      target=x86_64-unknown-linux-musl
      expected=$RG_SHA256_X86_64
      ;;
    aarch64 | arm64)
      target=aarch64-unknown-linux-gnu
      expected=$RG_SHA256_AARCH64
      ;;
    *)
      log "no pinned ripgrep release for $(uname -m)"
      return 1
      ;;
  esac
  # Only the tests set this: they can't produce a tarball with the real hash.
  expected=${RG_RELEASE_SHA256_OVERRIDE:-$expected}

  local name="ripgrep-$RG_VERSION-$target"
  local url="https://github.com/BurntSushi/ripgrep/releases/download/$RG_VERSION/$name.tar.gz"
  local dir="${RG_INSTALL_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ripgrep-$RG_VERSION}"
  mkdir -p "$dir"
  local tarball="$dir/$name.tar.gz"

  if ! curl -fsSL --retry 3 -o "$tarball" "$url"; then
    log "could not download $url"
    return 1
  fi
  local actual
  actual=$(sha256_of "$tarball")
  if [ "$actual" != "$expected" ]; then
    log "checksum mismatch for $name.tar.gz: expected $expected, got $actual"
    rm -f "$tarball"
    return 1
  fi
  tar -xzf "$tarball" -C "$dir"
  rm -f "$tarball"
  chmod +x "$dir/$name/rg"
  export PATH="$dir/$name:$PATH"
  # This runs inside an `if`, so errexit is off: only hand the folder to later
  # steps once the binary in it actually runs.
  rg_works || return 1
  if [ -n "${GITHUB_PATH:-}" ]; then
    echo "$dir/$name" >>"$GITHUB_PATH"
  fi
  rg_source="the pinned GitHub release $RG_VERSION ($target, checksum ok)"
}

ensure_ripgrep() {
  if rg_works; then
    rg_source="the runner image"
    return
  fi
  if apt_install ripgrep && rg_works; then
    rg_source="apt"
    return
  fi
  log "apt could not install ripgrep; enabling universe and trying again"
  if command -v add-apt-repository >/dev/null &&
    sudo add-apt-repository -y universe &&
    apt_install ripgrep && rg_works; then
    rg_source="apt, after enabling universe"
    return
  fi
  log "apt still could not install ripgrep; downloading the release binary"
  if ripgrep_from_release; then
    return
  fi
  local msg="ripgrep is not available: the image, apt, apt with universe and the GitHub release all failed"
  log "error: $msg" >&2
  # Shows on the run's summary page, not only in the step log.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error title=Static audits::$msg"; fi
  exit 1
}

if command -v jq >/dev/null; then
  jq_source="the runner image"
else
  apt_install jq
  jq_source="apt"
fi

rg_source=""
ensure_ripgrep

log "jq from $jq_source: $(jq --version)"
log "ripgrep from $rg_source: $(rg --version | head -1)"
