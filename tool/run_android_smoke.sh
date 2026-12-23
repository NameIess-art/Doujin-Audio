#!/usr/bin/env bash
set -euo pipefail

device=emulator-5554

collect_diagnostics() {
  adb -s "$device" logcat -d > android-device-logcat.txt || true
  adb -s "$device" exec-out screencap -p > android-device-screen.png || true
}

targets=(app_smoke)
if [[ ${GITHUB_REF_TYPE:-} == tag ]]; then
  targets+=(android_native_smoke)
fi

for name in "${targets[@]}"; do
  target="integration_test/${name}_test.dart"
  apk="$RUNNER_TEMP/$name.apk"
  case "${1:-}" in
    build)
      # The Dart driver collects results, not Android instrumentation.
      flutter build apk --debug --no-pub --target-platform android-x64 \
        --dart-define=INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false \
        --target="$target"
      cp build/app/outputs/flutter-apk/app-debug.apk "$apk"
      ;;
    run)
      trap collect_diagnostics ERR
      # flutter test cannot launch a prebuilt APK. Drive connects directly to the VM.
      flutter drive --debug --no-pub --no-dds -d "$device" \
        --driver=integration_test/support/work_detail_layout_driver.dart \
        --target="$target" --use-application-binary="$apk"
      ;;
    *)
      echo "Usage: $0 build|run" >&2
      exit 2
      ;;
  esac
done
