#!/bin/zsh
# Builds Veu.app with whisper.cpp bundled inside (so it runs without Homebrew), signs it,
# and installs it in ~/Applications.
#   ./build.sh             build + install + open
#   ./build.sh --no-open   build + install only
#   ./build.sh --zip       also make build/Veu.zip for a GitHub release
# Needs: Xcode command line tools and `brew install whisper-cpp` (only to build).
set -euo pipefail
cd "${0:A:h}"

if ! swift build -c release > .build-log.txt 2>&1; then
  grep -E 'error' .build-log.txt | head -20
  echo "Build failed; nothing installed"
  exit 1
fi

# Staged where Spotlight won't index it (so only the installed copy shows up).
STAGE=build/stage.noindex
APP=$STAGE/Veu.app
rm -rf build/Veu.app $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources $APP/Contents/Frameworks
cp .build/release/Veu $APP/Contents/MacOS/Veu
cp Resources/Info.plist $APP/Contents/Info.plist
cp -R Resources/*.lproj $APP/Contents/Resources/
mkdir -p $APP/Contents/Resources/Licenses  # of the code that comes with Veu
cp Vendor/FluidAudio/{README.md,LICENSE,fastcluster-LICENSE.md,vbx-LICENSE.md,voice-models-NOTICE.md} $APP/Contents/Resources/Licenses/
# Icon: Resources/Veu.icon (Icon Composer) compiled to the macOS 26+ glass icon when Xcode is
# installed; otherwise the flat Resources/AppIcon.icns copy.
if xcrun --find actool >/dev/null 2>&1 && xcrun actool Resources/Veu.icon --compile $APP/Contents/Resources \
     --platform macosx --minimum-deployment-target 14.0 --app-icon Veu \
     --output-partial-info-plist build/icon-partial.plist >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string Veu' -c 'Add :CFBundleIconName string Veu' $APP/Contents/Info.plist
else
  cp Resources/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' $APP/Contents/Info.plist
fi

# --- Bundle whisper.cpp + ggml (+ OpenMP for the CPU backend) ---
W=/opt/homebrew/opt/whisper-cpp/lib
G=/opt/homebrew/opt/ggml
OMP=/opt/homebrew/opt/libomp/lib/libomp.dylib
FW=$APP/Contents/Frameworks
cp $W/libwhisper.1.dylib $G/lib/libggml.0.dylib $G/lib/libggml-base.0.dylib $FW/
cp $G/libexec/libggml-*.so $FW/
[[ -f $OMP ]] && cp $OMP $FW/
chmod u+w $FW/*

fix() {  # rewrite every Homebrew path in $1 to @rpath, and look for libraries next to it
  local f=$1
  for dep in $(otool -L $f | awk 'NR>1 {print $1}' | grep -E '^/opt/homebrew'); do
    install_name_tool -change $dep @rpath/$(basename $dep) $f 2>/dev/null
  done
  install_name_tool -add_rpath @loader_path $f 2>/dev/null || true
}
for f in $FW/*; do
  install_name_tool -id @rpath/$(basename $f) $f 2>/dev/null
  fix $f
done
BIN=$APP/Contents/MacOS/Veu
for dep in $(otool -L $BIN | awk 'NR>1 {print $1}' | grep -E '^/opt/homebrew'); do
  install_name_tool -change $dep @rpath/$(basename $dep) $BIN
done
install_name_tool -add_rpath @executable_path/../Frameworks $BIN 2>/dev/null || true
if otool -L $BIN $FW/* | grep -q /opt/homebrew; then echo "Warning: still linked to Homebrew"; fi

# --- Sign (your Apple Development certificate keeps permissions between builds) ---
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
SIGN=${IDENTITY:--}
[[ -z $IDENTITY ]] && echo "No Apple Development certificate; signing ad hoc (permissions reset after each build)"
for f in $FW/*; do codesign --force --sign "$SIGN" $f 2>/dev/null; done
codesign --force --sign "$SIGN" --identifier local.veu.app $APP

DEST=$HOME/Applications/Veu.app
pkill -x Veu 2>/dev/null && sleep 0.7 || true
rm -rf $DEST
ditto $APP $DEST
echo "Installed $DEST"
if [[ ${1:-} == --zip ]]; then
  # The public download is signed ad hoc: a personal certificate's name (often an email
  # address) would otherwise be published inside the app.
  REL=build/release.noindex
  rm -rf $REL && mkdir -p $REL
  ditto $APP $REL/Veu.app
  for f in $REL/Veu.app/Contents/Frameworks/*; do codesign --force --sign - $f; done
  codesign --force --sign - --identifier local.veu.app $REL/Veu.app
  rm -f build/Veu.zip
  ditto -c -k --keepParent $REL/Veu.app build/Veu.zip
  echo "Made build/Veu.zip ($(du -h build/Veu.zip | cut -f1))"
fi
[[ ${1:-} == --no-open ]] || open $DEST
