#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
MIKAGE_SOURCE_REVISION="$(git rev-parse --short=12 HEAD)"
# In CI the build number is the number of the iOS build, so every build has a
# higher one. Elsewhere project.yml's stays.
build_number=()
if [[ -n "${GITHUB_RUN_NUMBER:-}" ]]; then
  build_number=("CURRENT_PROJECT_VERSION=${GITHUB_RUN_NUMBER}")
fi
xcodebuild build \
  -project Mikage.xcodeproj \
  -scheme Mikage \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES \
  MIKAGE_SOURCE_REVISION="${MIKAGE_SOURCE_REVISION}" \
  ${build_number[@]+"${build_number[@]}"} \
  BANGUMI_APP_ID="${BANGUMI_APP_ID:-}" \
  BANGUMI_APP_SECRET="${BANGUMI_APP_SECRET:-}" \
  | tee build/device-build.log
