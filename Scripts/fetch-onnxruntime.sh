#!/bin/zsh
# Приносить ONNX Runtime для читання вголос нейронним голосом.
#
# Рушій у репозиторії не лежить: це 39 МБ чужого коду на кожну платформу, і
# в git їм нічого робити. Скрипт тягне офіційний архів CocoaPods, звіряє
# SHA-256 і розкладає статичні бібліотеки в `Vendor/onnxruntime/`, звідки їх
# бере Xcode. Нічого не робить, якщо потрібна версія вже на місці.
#
# Окремо про Mac Catalyst. В офіційному xcframework шматка під Catalyst
# немає взагалі — є `ios-arm64`, симулятор і `macos`, — і лінкер на це
# відповідає помилкою, не попередженням. Але шматок `macos` це статичний
# архів з одним членом, а код macOS-arm64 і macCatalyst-arm64 це той самий
# ABI: різниця лише в тому, що написано в `LC_BUILD_VERSION`. Тому платформу
# переписуємо `vtool`. Зміряно 6 грудня 2026: лінкується, запускається,
# модель проганяє 29× реального часу. Див. PLAN-TTS.md.
set -euo pipefail

VERSION="1.24.2"
# Хеш архіву. Поки що взятий із дзеркала, бо офіційний хост
# (`download.onnxruntime.ai`) з цієї мережі віддає сертифікат на чуже ім'я,
# а `github.com/microsoft/onnxruntime` відповідає 404. Перед випуском його
# треба звірити з офіційним релізом — доки це не зроблено, у збірці для
# людей нейронного голосу бути не може.
SHA256="f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54"
URL="${ORT_URL:-https://download.onnxruntime.ai/pod-archive-onnxruntime-c-${VERSION}.zip}"

ROOT="${0:A:h:h}"
VENDOR="$ROOT/Vendor/onnxruntime"
STAMP="$VENDOR/.version"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$VERSION" ]]; then
  exit 0
fi

echo "ONNX Runtime $VERSION: беру з $URL"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if ! curl -fsSL --max-time 600 -o "$WORK/pod.zip" "$URL"; then
  echo "error: не вдалося завантажити рушій." >&2
  echo "       Хост недосяжний? Дайте своє посилання: ORT_URL=... $0" >&2
  exit 1
fi

ACTUAL="$(shasum -a 256 "$WORK/pod.zip" | cut -d' ' -f1)"
if [[ "$ACTUAL" != "$SHA256" ]]; then
  echo "error: хеш не збігся." >&2
  echo "       чекали $SHA256" >&2
  echo "       отримали $ACTUAL" >&2
  exit 1
fi

unzip -q -o "$WORK/pod.zip" -d "$WORK/pod"
XC="$WORK/pod/onnxruntime.xcframework"

rm -rf "$VENDOR"
mkdir -p "$VENDOR/include" \
         "$VENDOR/lib/iphoneos" \
         "$VENDOR/lib/iphonesimulator" \
         "$VENDOR/lib/maccatalyst"

cp "$XC/ios-arm64/onnxruntime.framework/Headers/"*.h "$VENDOR/include/"
cp "$WORK/pod/LICENSE" "$VENDOR/LICENSE"

cp "$XC/ios-arm64/onnxruntime.framework/onnxruntime" \
   "$VENDOR/lib/iphoneos/libonnxruntime.a"
cp "$XC/ios-arm64_x86_64-simulator/onnxruntime.framework/onnxruntime" \
   "$VENDOR/lib/iphonesimulator/libonnxruntime.a"

# Catalyst: шматок macOS із переписаною платформою, обидві архітектури.
#
# Обидві, бо Release збирається універсальним, і тонкий arm64 давав помилку
# лінкування на x86_64 — зміряно. Тому кожну архітектуру витягуємо окремо,
# переписуємо їй платформу й зшиваємо назад у товстий архів.
MACOS_LIB="$XC/macos-arm64_x86_64/onnxruntime.framework/Versions/A/onnxruntime"
THIN=()
for ARCH in arm64 x86_64; do
  lipo -thin "$ARCH" "$MACOS_LIB" -output "$WORK/macos-$ARCH.a"
  mkdir -p "$WORK/members-$ARCH"
  (cd "$WORK/members-$ARCH" && ar -x "$WORK/macos-$ARCH.a")
  PATCHED=()
  for OBJECT in "$WORK/members-$ARCH/"*.o; do
    vtool -set-build-version maccatalyst 17.0 15.2 -replace \
          -output "$OBJECT.catalyst" "$OBJECT" >/dev/null
    PATCHED+=("$OBJECT.catalyst")
  done
  libtool -static -o "$WORK/catalyst-$ARCH.a" "${PATCHED[@]}" 2>/dev/null
  THIN+=("$WORK/catalyst-$ARCH.a")
done
lipo -create "${THIN[@]}" -output "$VENDOR/lib/maccatalyst/libonnxruntime.a"

echo "$VERSION" > "$STAMP"
echo "ONNX Runtime $VERSION: розкладено в Vendor/onnxruntime"
