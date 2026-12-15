# Device checklist for the S1 spikes (owner runs these)

Nothing in this file has been executed on hardware. Record results in `docs/sketch/device-results/` as the JSON report plus notes.

## Android: Samsung Galaxy Note10+ with S Pen

Build: `cd spikes/s1 && flutter build apk --profile` then install `build/app/outputs/flutter-apk/app-profile.apk`
(or `flutter run --profile -d <device id>` with USB debugging on). Write down: Android version, One UI version, Flutter 3.47.2, battery saver off, refresh rate setting.

Open the app, tap **Playground**.

1. **Pressure.** Draw slow light strokes, then hard fast strokes, then a very light tap. Tap the copy icon (top right) and paste the JSON. Look at `byKind.stylus`:
   - `distinctRawPressureValues`, `rawPressureMin/Max`, `reportedRangeMin/Max`: the real resolution. Do not assume 4096 levels.
   - `medianMoveIntervalMicros`: real sample rate (assumed 120 Hz in the benchmark).
   - `tiltRange`, `orientationRange`, `maxHoverDistance`, `buttonValuesSeen` (S Pen button).
   - Does the line on screen thin and thicken as you press? Is the first sample of a stroke at pressure 0?
2. **Eraser end / button.** Does the app ever report `invertedStylus`? What `buttons` value appears with the S Pen button held?
3. **Finger and pen interaction** (the log shows each decision):
   - One finger drag pans. Two fingers pinch and pan. Three fingers: third ignored.
   - Rest your palm on the screen, then draw with the pen. Does a stroke appear? Does the log show `ignored (pen down)` or a cancel event? Note whether the OS cancels touches when the pen approaches.
   - Touch the screen just after lifting the pen (within 0.4 s and after 1 s).
   - Start a finger pan, then bring the pen down mid-gesture.
   - Note `contactRadiusRange` for fingertip and for palm. Then try the "reject contact radius" setting at 15, 25, 40 and write which value separates palm from finger on this device.
4. **Performance.** Menu, **Benchmark**, run (tap play). The report is copied to the clipboard. Note device temperature, whether the run completed, and any visible stutter. Compare with `spikes/s1/results/bench-windows-profile.json`.
5. **Export.** Draw something, tap the image icon. Note the reported size and time.
6. **Zoom shimmer.** Draw a thin line, zoom to the maximum, pan far from the origin (several screens), watch for jitter or drift of existing strokes.

Pass criteria are not fixed in advance; the numbers decide the thresholds recorded in the ADRs.

## Windows 11 desktop

Build: `cd spikes/s1 && flutter run --profile -d windows`.

1. Mouse: left drag draws; middle drag pans; wheel zooms around the pointer; right click logs "context menu requested".
2. Keyboard focus: there is no text editing in this spike, so only confirm that the window does not lose pointer events when focus changes.
3. High DPI: set display scaling to 125 % and 150 %, check strokes stay aligned with the pointer and the export size reported is plausible.
4. Touchscreen (if present): same as the Android finger tests.
5. **Windows pressure pen: unverified** until a compatible device is available. If one is, run the Android pressure steps and add the report.

## Report template

```
Device / OS / app build:
Stylus model:
Pressure: distinct values / raw range / reported range / sample rate:
Tilt, orientation, buttons:
Palm test result:
Contact radius finger / palm:
Benchmark file:
Problems seen:
```

---

# Additions for S2 (use the `example` app instead of the S1 spike app)

Build: `cd example && flutter build apk --profile` (a 61 MB profile APK builds; it has never been installed on a device) or `flutter run --profile -d <device id>`. Open **Sketch: pen, mouse, touch, undo, export**.

The app's arbitration controls (palm grace, contact-radius rejection, finger-draws) are **provisional experiments**, off by default. Record what each does; do not assume any is right.

7. **Raw capture for the storage format.** Draw five or six handwriting-like strokes with the S Pen (a sentence, a signature, a sketch with sharp corners). Tap the `{ }` icon (copy document JSON) and save the clipboard as a file. This is real S Pen data for the compression and corner-detection studies in ADR-0005 and ADR-0009. Note whether coordinates look quantized (many repeated decimals) or full precision.
8. **Corner behavior.** With smoothing `cornerPreserving`, draw a zigzag, a check mark, a square with sharp corners, and a tight loop. Switch to `uniform` and `none` and compare. Note any false corner on a smooth tight curve (a visible kink) and any rounded real corner.
9. **Pressure response.** With the pressure gamma slider at 0.6, 1.0 and 2.0, draw light and hard strokes. Note whether the width range feels usable; note the device's lowest nonzero pressure.
10. **Eraser.** Use the pen's eraser end if it has one (does the log say `invertedStylus`?), otherwise the toolbar eraser. Undo the erase.
11. **Interruptions.** While drawing, touch the screen with a palm, pull the pen away mid-stroke, and rotate the device. Does the log show `cancel`? Is a half stroke left behind?
12. **Benchmark** (Benchmark tile, play button): the report goes to the clipboard. Note the thermal state before the run and whether the run completed. Run it three times; absolute numbers varied 2x between runs on Windows.
13. **Export.** Tap the image icon: PNG, SVG and container sizes appear. Open nothing; just record the numbers and the time.

Windows pen: still unverified without hardware. The same steps apply if a pen device becomes available.
