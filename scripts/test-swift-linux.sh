#!/bin/bash
# Runs the tests of the iOS app that need nothing but Foundation, without a Mac (US-308).
#
#   scripts/test-swift-linux.sh
#
# Copies the files below into a package of their own and runs `swift test` there. When a
# file listed here starts to need an Apple framework, this fails: move that part out, or
# take the file off the list.
set -euo pipefail
cd "$(dirname "$0")/.."

sources=(
  Services/AccountLink.swift
  Services/AlertHistory.swift
  Services/AlertSettings.swift
  Services/AuthFailureClassifier.swift
  Services/GeofencePlan.swift
  Services/KeychainItemStore.swift
  Utilities/HaversineDistance.swift
  Utilities/InputSanitizer.swift
  Utilities/LocationFix.swift
  Utilities/PasswordValidator.swift
  Utilities/ServerTimestamp.swift
  Utilities/StoreFiles.swift
)
tests=(
  GeofencePlanTests.swift
  KeychainItemStoreTests.swift
  PureLogicTests.swift
  StoreFilesTests.swift
  TestDoubles.swift
)

package=$(mktemp -d)
trap 'rm -rf "$package"' EXIT
mkdir -p "$package/Sources/Lociate" "$package/Tests/LociateTests"
for file in "${sources[@]}"; do cp "Lociate/$file" "$package/Sources/Lociate/"; done
for file in "${tests[@]}"; do cp "LociateTests/$file" "$package/Tests/LociateTests/"; done

cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Lociate",
    targets: [
        .target(name: "Lociate"),
        .testTarget(name: "LociateTests", dependencies: ["Lociate"]),
    ]
)
SWIFT

# Foundation for Linux has no string catalogs. The key is the English text.
cat > "$package/Sources/Lociate/Linux.swift" <<'SWIFT'
extension String {
    init(localized text: String) {
        self = text
    }
}
SWIFT

swift test --package-path "$package"
