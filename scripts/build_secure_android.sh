#!/bin/bash
# Zayka Admin - Secure Build Script for Android
# 
# This script builds a release AppBundle (AAB) or APK with code obfuscation enabled.
# Obfuscation makes it significantly harder for attackers to reverse engineer your Flutter
# application and extract hardcoded logic or constants.
#
# Usage:
#   chmod +x scripts/build_secure_android.sh
#   ./scripts/build_secure_android.sh [apk|appbundle]

BUILD_TYPE=${1:-appbundle}
VERSION_NAME=$(grep 'version: ' pubspec.yaml | awk '{print $2}')
DEBUG_INFO_DIR="build/app/outputs/symbols"

echo "=========================================================="
echo "🔒 Building Secure Zayka Admin ($BUILD_TYPE) v$VERSION_NAME"
echo "=========================================================="
echo "Creating debug info directory at: $DEBUG_INFO_DIR"
mkdir -p "$DEBUG_INFO_DIR"

echo "Running flutter clean..."
flutter clean
flutter pub get

echo "Building obfuscated $BUILD_TYPE..."
flutter build $BUILD_TYPE --release \
  --obfuscate \
  --split-debug-info="$DEBUG_INFO_DIR"

if [ $? -eq 0 ]; then
  echo ""
  echo "✅ Secure build complete!"
  if [ "$BUILD_TYPE" = "apk" ]; then
    echo "📦 Output: build/app/outputs/flutter-apk/app-release.apk"
  else
    echo "📦 Output: build/app/outputs/bundle/release/app-release.aab"
  fi
  echo "⚠️  IMPORTANT: Keep the files in $DEBUG_INFO_DIR safe!"
  echo "    You will need these symbol files to read crash reports in Firebase Crashlytics."
else
  echo ""
  echo "❌ Build failed. See logs above."
fi
