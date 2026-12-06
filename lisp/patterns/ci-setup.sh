#!/bin/sh
# Install the tools the nami-patterns tests need (Linux amd64): the pinned SBCL
# (lisp/patterns/sbcl-version) and Quicklisp with Parachute.
# Usage: lisp/patterns/ci-setup.sh <install-dir>
# Skips anything already in <install-dir> (CI caches it), writes ~/.sbclrc on
# every run, and writes <install-dir>/path holding SBCL's bin directory.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <install-dir>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
version=$(cat "$here/sbcl-version")
mkdir -p "$1"
dir=$(cd "$1" && pwd)
sbcl_root="$dir/sbcl-$version"
sbcl="$sbcl_root/bin/sbcl"
ql_dir="$dir/quicklisp"

fetch() { curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o "$2" "$1"; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -e "$sbcl" ]; then
  echo "SBCL $version already installed"
else
  name="sbcl-$version-x86-64-linux"
  fetch "https://downloads.sourceforge.net/project/sbcl/sbcl/$version/$name-binary.tar.bz2" "$work/sbcl.tar.bz2"
  tar -xjf "$work/sbcl.tar.bz2" -C "$work"
  (cd "$work/$name" && INSTALL_ROOT="$sbcl_root" sh install.sh)
fi

# install.sh puts bin/sbcl and lib/sbcl/sbcl.core under INSTALL_ROOT, and sbcl
# finds its core relative to its own executable, so SBCL_HOME is not needed.
if [ -e "$ql_dir/setup.lisp" ]; then
  echo "Quicklisp already installed"
else
  fetch "https://beta.quicklisp.org/quicklisp.lisp" "$work/quicklisp.lisp"
  "$sbcl" --noinform --non-interactive --no-userinit --load "$work/quicklisp.lisp" \
    --eval "(quicklisp-quickstart:install :path \"$ql_dir/\")"
fi

# The home directory is not cached, so write this every run.
cat > "$HOME/.sbclrc" <<RC
(load "$ql_dir/setup.lisp")
RC

# Download Parachute into the cached Quicklisp directory.
"$sbcl" --noinform --non-interactive --eval '(ql:quickload :parachute)'

echo "$sbcl_root/bin" > "$dir/path"
