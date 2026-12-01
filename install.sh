#!/bin/sh
# Installs ryven, the Postgres dashboard in one binary.
#
#   curl -fsSL https://raw.githubusercontent.com/vic-Rokx/ryven/main/install.sh | sh
#
# Run it again, or `ryven upgrade`, to upgrade.
#
# Environment:
#   RYVEN_VERSION      version to install, e.g. 0.6.0 (default: latest release)
#   RYVEN_INSTALL_DIR  where to put the binary (default: the directory of an
#                      existing writable `ryven` on PATH, else ~/.local/bin)
#   RYVEN_REPO         GitHub repository to download from
#   RYVEN_NO_MODIFY_PATH  set to leave shell startup files alone. Otherwise,
#                      when ~/.local/bin is not on PATH, one line adding it is
#                      appended to your shell's startup file (once).
#
# No sudo: the default directory is your own. To install system-wide, run
#   curl -fsSL … | sudo RYVEN_INSTALL_DIR=/usr/local/bin sh
set -eu

REPO="${RYVEN_REPO:-vic-Rokx/ryven}"
# For testing against a local mirror of the release assets.
DOWNLOAD_BASE="${RYVEN_DOWNLOAD_BASE:-}"

say() { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "'$1' is required but not installed"; }

need curl
need tar
need uname

case "$(uname -s)" in
    Darwin) os=macos ;;
    Linux) os=linux-musl ;;
    *) fail "unsupported OS: $(uname -s) (ryven ships for macOS and Linux)" ;;
esac

case "$(uname -m)" in
    arm64 | aarch64) arch=aarch64 ;;
    x86_64 | amd64) arch=x86_64 ;;
    *) fail "unsupported architecture: $(uname -m)" ;;
esac

# Rosetta reports x86_64 on an Apple Silicon Mac; prefer the native binary.
if [ "$os" = macos ] && [ "$arch" = x86_64 ] &&
    [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then
    arch=aarch64
fi

if [ -n "${RYVEN_VERSION:-}" ]; then
    version="${RYVEN_VERSION#v}"
elif [ -n "$DOWNLOAD_BASE" ]; then
    fail "RYVEN_VERSION is required with RYVEN_DOWNLOAD_BASE"
else
    # /releases/latest redirects to /releases/tag/v<version>; reading the
    # redirect avoids the API and its rate limit.
    latest_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest") ||
        fail "could not reach github.com/$REPO"
    version="${latest_url##*/v}"
    case "$version" in
        "" | */*) fail "could not determine the latest release of $REPO" ;;
    esac
fi

name="ryven-v$version-$arch-$os"
base="${DOWNLOAD_BASE:-https://github.com/$REPO/releases/download/v$version}"

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t ryven)
trap 'rm -rf "$tmp"' EXIT INT TERM

say "Downloading ryven $version for $arch-$os..."
curl -fsSL -o "$tmp/$name.tar.gz" "$base/$name.tar.gz" ||
    fail "download failed: $base/$name.tar.gz"
curl -fsSL -o "$tmp/SHA256SUMS" "$base/SHA256SUMS" ||
    fail "download failed: $base/SHA256SUMS"

expected=$(awk -v f="$name.tar.gz" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
[ -n "$expected" ] || fail "no checksum for $name.tar.gz in SHA256SUMS"
if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$tmp/$name.tar.gz" | awk '{ print $1 }')
else
    actual=$(shasum -a 256 "$tmp/$name.tar.gz" | awk '{ print $1 }')
fi
[ "$expected" = "$actual" ] || fail "checksum mismatch for $name.tar.gz (expected $expected, got $actual)"

tar -xzf "$tmp/$name.tar.gz" -C "$tmp"
[ -f "$tmp/ryven" ] || fail "archive did not contain ryven"

# Upgrade in place when an existing ryven is on PATH and writable, so a new
# copy does not end up shadowed by the old one.
chosen_dir=
if [ -z "${RYVEN_INSTALL_DIR:-}" ]; then
    existing=$(command -v ryven 2>/dev/null || true)
    if [ -n "$existing" ] && [ -w "$(dirname "$existing")" ]; then
        RYVEN_INSTALL_DIR=$(dirname "$existing")
    else
        RYVEN_INSTALL_DIR="$HOME/.local/bin"
        chosen_dir=1
    fi
fi

mkdir -p "$RYVEN_INSTALL_DIR" || fail "cannot create $RYVEN_INSTALL_DIR"
[ -w "$RYVEN_INSTALL_DIR" ] || fail "$RYVEN_INSTALL_DIR is not writable; set RYVEN_INSTALL_DIR or rerun with sudo"

# Write beside the target, then rename: atomic, and safe while ryven is
# running. curl does not quarantine what it downloads, so macOS runs the
# unsigned binary as it is.
cp "$tmp/ryven" "$RYVEN_INSTALL_DIR/.ryven.new"
chmod 755 "$RYVEN_INSTALL_DIR/.ryven.new"
mv -f "$RYVEN_INSTALL_DIR/.ryven.new" "$RYVEN_INSTALL_DIR/ryven"

say "Installed ryven $version to $RYVEN_INSTALL_DIR/ryven"

# `ryven upgrade` sets RYVEN_UPGRADE: the binary it replaced was already
# found on PATH, and the user knows how to start it.
[ -n "${RYVEN_UPGRADE:-}" ] && exit 0

# The startup file the user's login shell reads, and the line that puts
# $1 on PATH in it.
shell_name=$(basename "${SHELL:-sh}")
profile_for_shell() {
    case "$shell_name" in
        zsh) printf '%s\n' "${ZDOTDIR:-$HOME}/.zshrc" ;;
        bash)
            if [ "$os" = macos ]; then
                # Terminal.app starts login shells, which read only the first
                # of these that exists; creating .bash_profile next to an
                # existing .profile would stop .profile being read.
                for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
                    if [ -f "$f" ]; then printf '%s\n' "$f"; return; fi
                done
                printf '%s\n' "$HOME/.bash_profile"
            else
                printf '%s\n' "$HOME/.bashrc"
            fi
            ;;
        fish) printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" ;;
        *) printf '%s\n' "$HOME/.profile" ;;
    esac
}
path_line() {
    case "$shell_name" in
        fish) printf 'set -gx PATH "%s" $PATH\n' "$1" ;;
        *) printf 'export PATH="%s:$PATH"\n' "$1" ;;
    esac
}

ryven_cmd=ryven
found=$(command -v ryven 2>/dev/null || true)
case ":$PATH:" in
    *":$RYVEN_INSTALL_DIR:"*)
        if [ -n "$found" ] && [ "$found" != "$RYVEN_INSTALL_DIR/ryven" ]; then
            say ""
            say "note: '$found' comes first on your PATH and will run instead."
            say "      Remove it, or reorder PATH."
        fi
        ;;
    *)
        profile=$(profile_for_shell)
        # $HOME-relative, so the line still works in dotfiles synced to
        # another machine.
        path_dir=$RYVEN_INSTALL_DIR
        case "$path_dir" in "$HOME"/*) path_dir="\$HOME${path_dir#"$HOME"}" ;; esac
        line=$(path_line "$path_dir")
        marker="# added by the ryven installer"
        say ""
        # Only for the directory chosen here: one the user named is theirs.
        if [ -n "$chosen_dir" ] && [ -z "${RYVEN_NO_MODIFY_PATH:-}" ]; then
            if grep -qsF "$marker" "$profile"; then
                say "$RYVEN_INSTALL_DIR is already added to PATH in $profile."
            elif mkdir -p "$(dirname "$profile")" 2>/dev/null &&
                printf '\n%s\n%s\n' "$marker" "$line" >>"$profile" 2>/dev/null; then
                say "Added $RYVEN_INSTALL_DIR to PATH in $profile."
            else
                say "Could not write $profile. Add this line to your shell's startup file:"
                say "  $line"
            fi
            say "New terminals will find ryven. For this one, run:"
            say "  $line"
        else
            say "$RYVEN_INSTALL_DIR is not on your PATH. Add this line to $profile:"
            say "  $line"
        fi
        # This terminal cannot see the change yet, so spell out the path.
        ryven_cmd="$RYVEN_INSTALL_DIR/ryven"
        case "$ryven_cmd" in "$HOME"/*) ryven_cmd="~${ryven_cmd#"$HOME"}" ;; esac
        ;;
esac

say ""
say "Get started:"
say "  $ryven_cmd add local postgres://user:password@localhost:5432/mydb"
say "  $ryven_cmd local --open"
