#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build Generated
if [[ ! -x .build/xcodegen/bin/xcodegen ]]; then
 curl -fLSs --retry 3 https://github.com/yonaskolb/XcodeGen/releases/download/2.44.1/xcodegen.zip -o .build/xcodegen.zip
 echo 'a2e905fb68446e9bb4008cdfe2e13e3f176d0cbcca828b71770f8e53fca91b73  .build/xcodegen.zip' | shasum -a 256 -c -
 unzip -oq .build/xcodegen.zip -d .build
fi
.build/xcodegen/bin/xcodegen generate
