#!/usr/bin/env bash
# Repackage a SoundZ Linux tarball as a single-file Flatpak bundle:
#
#   $DIST/soundz-<version>-linux-<arch>.flatpak
#
# Usage: packaging/linux/flatpak-bundle.sh [--no-test] [TARBALL]
#
# TARBALL defaults to $DIST/soundz-<version>-linux-<arch>.tar.gz from package.sh. The bundle
# is built for the host architecture (x86_64 or aarch64), which must match the tarball's.
# Needs flatpak, flatpak-builder and the SVG pixbuf loader (librsvg2-common) for the host's
# `appstreamcli compose`; the freedesktop runtime and SDK named in the manifest are
# installed per-user from Flathub. Unless --no-test, the bundle is then installed per-user and
# `soundz-cli --version` is run inside the sandbox as a smoke test.
# Manifest: packaging/linux/flatpak/com.pintaz.soundz.bundle.yml.
set -euo pipefail
# shellcheck source=../env.sh
. "$(dirname "${BASH_SOURCE[0]}")/../env.sh"
HERE="$ROOT/packaging/linux"
APP_ID=com.pintaz.soundz
FLATPAK_ID="$APP_ID"
# The remote indexes both app IDs on the stable ref branch; IDs isolate installations.
FLATPAK_BRANCH=stable
if [[ "${SOUNDZ_BUILD_CHANNEL:-}" == nightly-v1 || "$VERSION" == *-nightly* ]]; then
  FLATPAK_ID="$APP_ID.nightly"
fi
FLATHUB=https://dl.flathub.org/repo/flathub.flatpakrepo
# The OCI repository serves only the latest stable release, so a prerelease bundle gets no update
# source: Flatpak would otherwise replace it with that older stable build.
OCI_REPO=oci+https://github.com/danish0440/soundz
if [[ "$VERSION" == *-* ]]; then OCI_REPO=""; fi

TEST=1
OCI=0
TARBALL=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-test) TEST=0; shift ;;
    --oci) OCI=1; shift ;;
    -h | --help) sed -n '2,14p' "$0"; exit 0 ;;
    -*) echo "unknown argument: $1" >&2; exit 2 ;;
    *) TARBALL="$1"; shift ;;
  esac
done

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ;;
  aarch64 | arm64) ARCH=aarch64 ;;
  *) echo "unsupported architecture $ARCH" >&2; exit 2 ;;
esac
BASENAME="soundz-$VERSION-linux-$ARCH"
TARBALL="${TARBALL:-$DIST/$BASENAME.tar.gz}"
[[ -f "$TARBALL" ]] || { echo "error: $TARBALL not found (run packaging/linux/package.sh --formats tar first)" >&2; exit 1; }
for tool in flatpak flatpak-builder; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found (apt install flatpak flatpak-builder librsvg2-common)" >&2; exit 1; }
done

echo "==> SoundZ $VERSION Flatpak bundle for $ARCH from $(basename "$TARBALL")"

# The packaged app unpacks to tens of MB; an archive that lists far more would fill the build
# host's disk before anything here could check it.
MAX_UNPACKED_BYTES=$((2 * 1024 * 1024 * 1024))
UNPACKED="$(tar --numeric-owner -tzvf "$TARBALL" | awk '{ s += $3 } END { print s + 0 }')"
[[ "$UNPACKED" -le "$MAX_UNPACKED_BYTES" ]] || { echo "error: $TARBALL unpacks to $UNPACKED bytes, more than $MAX_UNPACKED_BYTES" >&2; exit 1; }

WORK="$CARGO_TARGET_DIR/flatpak-bundle"
rm -rf "$WORK"
mkdir -p "$WORK/stage"
tar -xzf "$TARBALL" -C "$WORK/stage" --strip-components=1
[[ -x "$WORK/stage/bin/soundz" ]] || { echo "error: $TARBALL has no bin/soundz" >&2; exit 1; }
if [[ "$FLATPAK_ID" != "$APP_ID" ]]; then
  # The Nightly tarball already separates the launcher (bin/soundz) from the GUI
  # (bin/soundz-bin); this bundle installs its own wrapper in bin/soundz and the GUI in
  # /app/bin/soundz-bin, which starts with the Launcher's private profile. Inside the sandbox
  # $XDG_CONFIG_HOME is this app id's own folder, so the profile never meets stable's.
  if [[ ! -e "$WORK/stage/bin/soundz-bin" ]]; then
    mv "$WORK/stage/bin/soundz" "$WORK/stage/bin/soundz-bin"
  fi
  rm -f "$WORK/stage/bin/soundz"
  cat >"$WORK/stage/bin/soundz" <<'WRAPPER'
#!/bin/sh
set -eu
bin=/app/bin/soundz-bin
profile="${XDG_CONFIG_HOME:-${HOME:-}/.config}/soundz-nightly"
# The Launcher's protocol, and a bare version query, pass through untouched.
case "${1-}" in
  --launch-profile | --profile-root | --version | -V) exec "$bin" "$@" ;;
esac
exec "$bin" --launch-profile nightly-v1 --profile-root "$profile" -- "$@"
WRAPPER
  chmod 755 "$WORK/stage/bin/soundz"
  sed -e "s|^Icon=$APP_ID$|Icon=$FLATPAK_ID|" \
      -e "s|^Name=SoundZ$|Name=SoundZ Nightly|" \
      -e 's|^StartupWMClass=.*|StartupWMClass=com.pintaz.soundz.nightly-v1|' \
      -e '/^MimeType=/d' \
      "$WORK/stage/share/applications/$APP_ID.desktop" >"$WORK/stage/share/applications/$FLATPAK_ID.desktop"
  rm -f "$WORK/stage/share/applications/$APP_ID.desktop"
  sed -e "s|<id>$APP_ID</id>|<id>$FLATPAK_ID</id>|g" \
      -e "s|<name>SoundZ</name>|<name>SoundZ Nightly</name>|g" \
      -e "s|<launchable type=\"desktop-id\">$APP_ID.desktop</launchable>|<launchable type=\"desktop-id\">$FLATPAK_ID.desktop</launchable>|g" \
      -e "s|<icon type=\"stock\">$APP_ID</icon>|<icon type=\"stock\">$FLATPAK_ID</icon>|g" \
      -e '/<mediatype>/d' \
      "$WORK/stage/share/metainfo/$APP_ID.metainfo.xml" >"$WORK/stage/share/metainfo/$FLATPAK_ID.metainfo.xml"
  rm -f "$WORK/stage/share/metainfo/$APP_ID.metainfo.xml"
  mv "$WORK/stage/share/mime/packages/$APP_ID.xml" "$WORK/stage/share/mime/packages/$FLATPAK_ID.xml"
  NIGHTLY_ICON="$ROOT/assets/app-icon/soundz-nightly.png"
  [[ -f "$NIGHTLY_ICON" ]] || NIGHTLY_ICON="$ROOT/assets/app-icon/hicolor/256x256/apps/$APP_ID.png"
  rm -rf "$WORK/stage/share/icons/hicolor"
  install -Dm644 "$NIGHTLY_ICON" \
    "$WORK/stage/share/icons/hicolor/256x256/apps/$FLATPAK_ID.png"
  # The shared manifest installs bin/soundz (= this wrapper); the Nightly bundle also installs
  # the GUI beside it. The line is added here so the stable bundle's manifest stays untouched.
  sed -e "s|ai\.storyteller\.soundz|$FLATPAK_ID|g" \
      -e "s|^      - install -Dm755 bin/soundz /app/bin/soundz\$|&\n      - install -Dm755 bin/soundz-bin /app/bin/soundz-bin|" \
      "$HERE/flatpak/$APP_ID.bundle.yml" >"$WORK/$FLATPAK_ID.yml"
  grep -qx '      - install -Dm755 bin/soundz-bin /app/bin/soundz-bin' "$WORK/$FLATPAK_ID.yml" || {
    echo "error: could not add the Nightly GUI to the Flatpak manifest" >&2
    exit 1
  }
else
  cp "$HERE/flatpak/$APP_ID.bundle.yml" "$WORK/$FLATPAK_ID.yml"
fi

flatpak remote-add --user --if-not-exists flathub "$FLATHUB"
# --disable-rofiles-fuse: no FUSE in containers and CI runners.
flatpak-builder --user --install-deps-from=flathub --disable-rofiles-fuse --force-clean \
  --default-branch="$FLATPAK_BRANCH" --repo="$WORK/repo" --state-dir="$WORK/state" "$WORK/build" "$WORK/$FLATPAK_ID.yml"

OUT="$DIST/$BASENAME.flatpak"
# A release build (the shared release workflow sets SIGNING_FPR, SIGNING_PUBKEY and GNUPGHOME)
# signs the commit and embeds the public key, so Flatpak verifies the bundle when installing it.
GPG_KEYS=()
REPO_URL=(--repo-url="$OCI_REPO")
if [[ -n "${SIGNING_FPR:-}" ]]; then
  flatpak build-sign "$WORK/repo" "$FLATPAK_ID" "$FLATPAK_BRANCH" --gpg-sign="$SIGNING_FPR" --gpg-homedir="${GNUPGHOME:?}"
  GPG_KEYS=(--gpg-keys="${SIGNING_PUBKEY:?}")
  # A signed bundle's origin verifies updates, which needs the signature service to be live: until
  # the `release` environment variable LINUX_OCI_SIGNATURES_READY is 1, a stable bundle sets no
  # update source, so a new installation has nothing for `flatpak update` to fail on. The shared
  # release workflow may pass the value on as OCI_SIGNATURES_READY, so a 1 under either name keeps
  # the source. --repo-url is left out, not emptied: an empty value would also clear the address of
  # an existing origin, which can be the shared artcraft-oci remote of every ArtCraft app.
  if [[ -n "$OCI_REPO" && "${OCI_SIGNATURES_READY:-}" != 1 && "${LINUX_OCI_SIGNATURES_READY:-}" != 1 ]]; then REPO_URL=(); fi
else
  warn "SIGNING_FPR is not set: $BASENAME.flatpak is unsigned"
fi
# --runtime-repo lets `flatpak install` fetch the freedesktop runtime from Flathub if missing.
# --repo-url sets the installed origin's update source: the ArtCraft OCI repository, or for a
# prerelease an explicitly empty one, so installing it over a stable bundle clears that source.
# build-bundle can't set the origin's signature lookaside; docs/releasing.md has the one-time
# `flatpak remote-modify --signature-lookaside` step for a stable bundle installed by hand.
flatpak build-bundle --runtime-repo="$FLATHUB" "${REPO_URL[@]}" "${GPG_KEYS[@]}" "$WORK/repo" "$OUT" "$FLATPAK_ID" "$FLATPAK_BRANCH"
echo "wrote $OUT"
if [[ "$OCI" = 1 ]]; then
  OUT_OCI="$DIST/$BASENAME-oci"
  rm -rf "$OUT_OCI"
  flatpak build-bundle --oci "$WORK/repo" "$OUT_OCI" "$FLATPAK_ID" "$FLATPAK_BRANCH"
  echo "wrote OCI layout to $OUT_OCI"
fi

if [[ "$TEST" = 1 ]]; then
  flatpak install --user -y --noninteractive --reinstall "$OUT"
  flatpak info --user "$FLATPAK_ID"
  flatpak run --command=soundz-cli "$FLATPAK_ID" --version
  if [[ "$FLATPAK_ID" != "$APP_ID" ]]; then
    # The Nightly bundle starts through its wrapper, which answers a version query before any window.
    flatpak run "$FLATPAK_ID" --version
  fi
  flatpak run --command=sh "$FLATPAK_ID" -c 'ls /app/share/applications /app/share/metainfo /app/share/mime/packages /app/share/icons/hicolor/*/apps'
fi
echo "==> done"
ls -lh "$OUT"
