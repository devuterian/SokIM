#!/bin/zsh
set -eu
cd "${0:A:h:h}"
root="$PWD/.checks__del-tmp"
mkdir -p "$root"
temp=$(mktemp -d "$root/tests.XXXXXXXX")
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$temp"; rmdir "$root" 2>/dev/null || true' EXIT
export TMPDIR="$temp/" HOME="$temp" CFFIXED_USER_HOME="$temp" CODE_SIGNING_ALLOWED=NO
export CLANG_MODULE_CACHE_PATH="$temp/clang" SWIFT_MODULECACHE_PATH="$temp/swift"
swiftc -warnings-as-errors -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    -import-objc-header SokIM/HIServices.h \
    SokIM/{Engine,TwoSetEngine,QwertyEngine,Preferences,Helpers,State}.swift \
    Tests/Regression.swift -o "$temp/regression"
"$temp/regression"
"$temp/regression" empty
"$temp/regression" corrupt
