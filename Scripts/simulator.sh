#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
ds=[d for group in json.load(sys.stdin)["devices"].values() for d in group if d["name"].startswith("iPhone")]
print(next((d for d in ds if d["name"]=="iPhone 16 Pro Max"),ds[0])["udid"])')
echo "$device" | tee out/device.txt
xcrun simctl bootstatus "$device" -b
xcrun simctl io "$device" recordVideo --codec=h264 out/Simulator.mp4 &
pid=$!
trap 'kill -INT "$pid" || true; wait "$pid" || true' EXIT
xcodebuild -project Sled.xcodeproj -scheme Sled -destination "platform=iOS Simulator,id=$device" -derivedDataPath .build/Derived -resultBundlePath out/UI.xcresult -parallel-testing-enabled NO test | tee out/simulator.txt
xcrun xcresulttool export attachments --path out/UI.xcresult --output-path out/screens
