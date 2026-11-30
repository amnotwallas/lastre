# Verification

From the project root, run `Tests/verify.sh` to check scanning, history, cancellation, and the review and Trash flow. The tests use temporary fixtures.

## Native window tests

```sh
xcodebuild -project Lastre.xcodeproj -scheme Lastre -configuration Release \
  -derivedDataPath build/verification SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
  PRODUCT_BUNDLE_IDENTIFIER=com.walter.lastre.verification COMPILER_INDEX_STORE_ENABLE=NO build
/usr/bin/python3 Tests/window.py \
  build/verification/Build/Products/Release/Lastre.app/Contents/MacOS/Lastre
```

The app runs with a separate bundle identifier and a temporary profile. Launch time is measured through the first AppKit draw. The runner takes three CPU and resident memory samples with `ps` after the idle interval.

## Mac mini baseline

Reference build measured on November 29, 2026, on a Mac mini with Apple M5 Pro and 24 GB of memory.

| Measurement | Baseline |
| --- | --- |
| Initial launch with empty state | 243 ms |
| Three launches with saved history | 241, 207, and 212 ms |
| Idle after relaunch | 0.0–0.1% CPU and 105.4–106.0 MiB RSS |
| Scan and rescan of temporary data | 46 ms for 10,008 files and 47 ms for 10,009 |
| Cancellation after switching views | 135 ms from scan start. The previous result stayed available. |

MacBook Air performance validation is pending.
