#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [[ -d "$HOME/.local/opt/jdk-21" ]]; then
  export JAVA_HOME="$HOME/.local/opt/jdk-21"
  export PATH="$JAVA_HOME/bin:$PATH"
fi

if [[ -z "${ANDROID_HOME:-}" && -d "$HOME/Android/Sdk" ]]; then
  export ANDROID_HOME="$HOME/Android/Sdk"
fi

LOCAL_GRADLE="$HOME/.local/opt/gradle-8.11.1/bin/gradle"
if [[ -x "$LOCAL_GRADLE" ]]; then
  GRADLE_CMD="$LOCAL_GRADLE"
elif [[ -x "./gradlew" ]]; then
  GRADLE_CMD="./gradlew"
else
  echo "Neither $LOCAL_GRADLE nor ./gradlew found." >&2
  exit 1
fi

VERSION_NAME="$(grep -E 'versionName\s*=' app/build.gradle.kts | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/')"
if [[ -z "$VERSION_NAME" ]]; then
  VERSION_NAME="0.1.0"
fi

cmd="${1:-help}"
case "$cmd" in
  test)
    "$GRADLE_CMD" :markdown:test :app:testDebugUnitTest
    ;;
  debug)
    "$GRADLE_CMD" :app:assembleDebug
    echo "Debug APK: $(pwd)/app/build/outputs/apk/debug/app-debug.apk"
    ;;
  release)
    "$GRADLE_CMD" :app:assembleRelease
    mkdir -p dist
    OUT_APK="dist/NotesSync-AI-${VERSION_NAME}.apk"
    if [[ -f "app/build/outputs/apk/release/app-release.apk" ]]; then
      cp "app/build/outputs/apk/release/app-release.apk" "$OUT_APK"
    elif [[ -f "app/build/outputs/apk/release/app-release-unsigned.apk" ]]; then
      cp "app/build/outputs/apk/release/app-release-unsigned.apk" "$OUT_APK"
    else
      echo "Release APK not found in app/build/outputs/apk/release/" >&2
      exit 1
    fi
    echo "Release APK: $(pwd)/$OUT_APK"
    ;;
  *)
    echo "Usage: $0 {test|debug|release}" >&2
    exit 1
    ;;
esac
