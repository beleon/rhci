#!/usr/bin/env bash
# Clean-room install tests for the .deb and .rpm, using podman.
#
# Each package is installed by the distribution's own package manager into a
# stock container, from old releases to current ones: the binary is static,
# so it must run on all of them. Then rhci is used the ways the README shows
# (a one-liner, a filter over stdin, a script, a REPL session, a type error's
# exit status), and the package is removed again, leaving nothing behind.
#   packaging/test-packages.sh [packages-dir]      (rake test_packages)
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
DIR=$(cd "${1:-"$REPO/build/packages"}" && pwd)
VERSION=$(sed -n "s/^ *VERSION = '\(.*\)'/\1/p" "$REPO/lib/rhci/version.rb")
DEB="rhci_${VERSION}_amd64.deb"
RPM="rhci-${VERSION}-1.x86_64.rpm"
for p in "$DEB" "$RPM"; do
    [ -f "$DIR/$p" ] || { echo "error: $DIR/$p not found; run rake packages" >&2; exit 1; }
done

INNER=$(mktemp -t rhci-pkgtest-XXXXXX.sh)
trap 'rm -f "$INNER"' EXIT
cat > "$INNER" <<'IN'
set -euo pipefail
fail() { echo "FAIL: $*"; exit 1; }
quiet() { "$@" > /tmp/pm.log 2>&1 || { cat /tmp/pm.log; fail "$*"; }; }
case "$PM" in
    apt) export DEBIAN_FRONTEND=noninteractive
         quiet apt-get update
         quiet apt-get install -y --no-install-recommends "/pkgs/$PKG"
         manifest=$(dpkg -L rhci) ;;
    dnf) quiet dnf install -y --setopt=install_weak_deps=False "/pkgs/$PKG"
         manifest=$(rpm -ql rhci) ;;
esac
[ "$(stat -c %U:%G /usr/bin/rhci)" = root:root ] || fail "/usr/bin/rhci is not owned by root"
# Docs are checked in the manifest: some images skip installing them.
for f in README.md LICENSE THIRD_PARTY_NOTICES copyright; do
    printf '%s\n' "$manifest" | grep -qx "/usr/share/doc/rhci/$f" || fail "$f not in the package"
done

v=$(rhci --version 2>&1); echo "  $v"
[ "$(rhci -c 'sum [1..100]')" = 5050 ] || fail "rhci -c"
[ "$(printf 'one\ntwo\n' | rhci -i -c 'unlines . map reverse . lines')" = "$(printf 'eno\nowt')" ] || fail "rhci -i -c"
printf 'main :: IO ()\nmain = mapM_ print (take 3 (iterate (*2) 1))\n' > /tmp/t.hs
[ "$(rhci -r /tmp/t.hs | tr '\n' ' ')" = "1 2 4 " ] || fail "rhci -r"
repl=$(printf 'let xs = [1..5]\nmap (*2) xs\n:t map\n:q\n' | rhci 2>&1)
printf '%s\n' "$repl" | grep -qF '[2,4,6,8,10]' || { printf '%s\n' "$repl"; fail "REPL evaluation"; }
printf '%s\n' "$repl" | grep -qF 'map :: (a -> b) -> [a] -> [b]' || { printf '%s\n' "$repl"; fail "REPL :t"; }
ec=0; rhci -c '1 + True' > /dev/null 2>&1 || ec=$?
[ "$ec" -eq 3 ] || fail "a type error should exit 3, got $ec"
echo "  one-liner, filter, script, REPL and type error all fine"

case "$PM" in
    apt) quiet apt-get remove -y rhci ;;
    dnf) quiet dnf remove -y rhci ;;
esac
[ ! -e /usr/bin/rhci ] || fail "/usr/bin/rhci left behind after removal"
hash -r  # bash remembers where rhci was; ask the PATH again
command -v rhci > /dev/null && fail "rhci still on PATH after removal"
echo "  removed cleanly"
IN

run() {  # image, package manager, package
    echo "== $1: $3"
    podman --log-level=error run --rm --memory 2g -e PM="$2" -e PKG="$3" \
        -v "$DIR:/pkgs:ro" -v "$INNER:/test.sh:ro" "$1" bash /test.sh
}

run docker.io/library/ubuntu:18.04         apt "$DEB"   # glibc 2.27: static means age does not matter
run docker.io/library/debian:12            apt "$DEB"
run docker.io/library/debian:13            apt "$DEB"
run docker.io/library/ubuntu:22.04         apt "$DEB"
run docker.io/library/ubuntu:24.04         apt "$DEB"
run docker.io/library/ubuntu:26.04         apt "$DEB"
run docker.io/rockylinux/rockylinux:9      dnf "$RPM"
run docker.io/library/fedora:43            dnf "$RPM"
run docker.io/library/fedora:45            dnf "$RPM"
echo "all package tests passed"
