#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
runtimes=json.load(sys.stdin)["devices"]
ds=[d for key in sorted(runtimes,reverse=True) if ".iOS-" in key for d in runtimes[key] if d["name"].startswith("iPhone")]
if not ds:sys.exit("No iOS simulator available")
print(next((d for d in ds if d["name"]=="iPhone 16 Pro Max"),ds[0])["udid"])')
mkdir -p out
echo "$device" | tee out/device.txt
common=(-project Sled.xcodeproj -scheme Sled -destination "platform=iOS Simulator,id=$device" -derivedDataPath .build/Derived -parallel-testing-enabled NO)
xcrun simctl boot "$device" || true
xcodebuild "${common[@]}" build-for-testing | tee out/sim-build.txt
xcrun simctl bootstatus "$device" -b
xcrun simctl io "$device" recordVideo --codec=h264 out/Simulator.mp4 &
pid=$!
trap 'kill -INT "$pid" || true; wait "$pid" || true' EXIT
result=0
xcodebuild "${common[@]}" -resultBundlePath out/UI.xcresult test-without-building | tee out/simulator.txt || result=$?
xcrun xcresulttool export attachments --path out/UI.xcresult --output-path out/screens
exit "$result"
