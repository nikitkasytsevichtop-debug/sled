#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p out
python3 Scripts/verify.py
xcodebuild -version | tee out/toolchain.txt
swift --version | tee -a out/toolchain.txt
swift test --package-path Core | tee out/core.txt
bash Scripts/generate.sh
common=(-project Sled.xcodeproj -scheme Sled -derivedDataPath .build/Derived)
xcodebuild "${common[@]}" -destination 'generic/platform=iOS' -configuration Release ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build | tee out/build.txt
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
ditto .build/Derived/Build/Products/Release-iphoneos/Sled.app "$stage/Payload/Sled.app"
out="$PWD/out"
(cd "$stage" && /usr/bin/zip -qrX "$out/Sled.ipa" Payload)
python3 Scripts/audit.py out/Sled.ipa | tee out/audit.txt
shasum -a 256 out/Sled.ipa | tee out/Sled.sha256
lock=Sled.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
if [[ -f "$lock" ]]; then cp "$lock" out/; fi
