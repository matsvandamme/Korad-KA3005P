#!/bin/sh
# Builds and runs the standalone test programs in Tests/ (no Xcode, so no XCTest).
# Each Tests/*Tests.swift names the app sources it needs on its first line:
#   // sources: Sources/Format.swift Sources/Other.swift
#
#   ./test.sh            run every test
#   ./test.sh Format     run Tests/FormatTests.swift only
set -e
cd "$(dirname "$0")"
mkdir -p build/tests
status=0
for t in Tests/*Tests.swift; do
    name=$(basename "$t" .swift)
    case "$name" in *"$1"*) ;; *) continue ;; esac
    sources=$(sed -n '1s|^// sources: ||p' "$t")
    # shellcheck disable=SC2086
    if swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" \
        $sources Tests/Support.swift "$t" -o "build/tests/$name"; then
        "build/tests/$name" || status=1
    else
        echo "FAIL $name: didn't compile"
        status=1
    fi
done
exit $status
