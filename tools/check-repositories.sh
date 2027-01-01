#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
BUILD="$(mktemp -d)"
trap '/bin/rm -rf -- "$BUILD"' EXIT
swiftc -target "$(uname -m)-apple-macosx14.0" -whole-module-optimization -module-cache-path "$BUILD/cache" -o "$BUILD/check" \
  Sources/CommitGraphColors.swift Sources/CommitGraphDrawing.swift \
  Sources/RepositoryDiscovery.swift Sources/RepositoryGit.swift Sources/RepositoryRemoteLink.swift Sources/DiffFileTree.swift Sources/RepoDeck/*.swift Tests/RepositoryChecks.swift
"$BUILD/check" "$BUILD/fixtures"
