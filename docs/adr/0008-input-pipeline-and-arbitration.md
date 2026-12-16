# ADR-0008: Input pipeline and pointer arbitration

- Status: **Proposed (architecture implemented and tested; blocked: all device-dependent values need Note10+ data)**
- Evidence: `input.dart` (engine), `pointer_adapter.dart` (sketch_flutter), `input_hit_test.dart`, `export_input_test.dart`, `example/test/sketch_page_test.dart`
- What this ADR does **not** claim: any pressure resolution, stylus sample rate, contact-radius behavior, cancellation behavior, palm or finger interference behavior, or Android input responsiveness. None has been measured on a device.

## Decision (architecture, validated by automated tests only)

Four concerns are separate and each can change without touching the others:

1. **Raw events** (`PointerSample`): kind, phase, position, microsecond timestamp, buttons, raw pressure with the range the platform reported, tilt, orientation, contact radius. Nothing is interpreted. The Flutter adapter is a pure mapping (tested), a trackpad is mouse-like, an unknown kind stays unknown.
2. **Normalization** (`normalizePressure`, `PointerSample.pressure`, `toStrokeSample`): once, from the reported range, unrounded; absent for mouse, touch, unknown, an empty range (Flutter reports min = max for a mouse) or non-finite input. Tilt and azimuth are kept for pen kinds only.
3. **Pressure response** (`PressureResponse.gamma` in the brush): width mapping at render time. Configuration, never written into samples. Safe behavior without pressure: `MissingPressureMode.constant` (a fixed value) or `speed` (a documented render heuristic). A device without pressure support therefore draws a stable, positive width.
4. **Arbitration** (`PointerArbiter` with `ArbitrationConfig`): a pure, deterministic policy over the events, no Flutter, no clock.

## Policy and its status

| Rule | Default | Status |
|---|---|---|
| Pen contact draws; the eraser end erases | on | design choice; the eraser kind is only known to arrive on devices that report `invertedStylus` (unverified) |
| Touch is ignored while a pen is in contact (`ignoreTouchWhilePenDown`) | on | logical rule, no threshold; effectiveness on a real device unverified |
| A pen arriving cancels touch gestures in progress (`cancelTouchWhenPenArrives`) | on | logical rule; unverified |
| Grace period after the pen lifts (`palmGraceMicros`) | **0 (off)** | the 400,000 us value exists only as `ArbitrationConfig.provisionalGrace()`, labelled an unvalidated guess; not an architectural constant |
| Contact-size rejection (`palmRadius`) | **null (off)** | needs measured contact radii; a missing radius is never treated as a palm (tested) |
| One finger pans, two pinch and pan, a third is ignored | on | gesture design |
| Finger draws when no pen has been seen (`touchDrawsWhenNoPen`) | off | product choice |
| Unknown pointer kind acts as a mouse only when alone and no pen was seen | on | safe default; a strict mode exists |
| A system cancel of a stroke discards it | on | tested; whether Android sends cancel when it rejects a palm is device behavior, unverified |

**The engine does not detect palms.** It applies the rules above to what the platform exposes. No claim of palm rejection is made on any platform.

## Calibration plan (when the Note10+ report exists)

From `docs/sketch/device-checklist.md`: record per kind the distinct raw pressure values, reported range, move interval, tilt and orientation ranges, contact radius for fingertip and palm, `buttons` while the pen button is held, whether `invertedStylus` ever arrives, and what the OS cancels. Then decide, per device class: whether `palmGraceMicros` is useful and its value, a `palmRadius` that separates a palm from a fingertip if the device reports one, and the default pressure gamma. Defaults may become per-device profiles; the config class already supports that.

## Tests

14 arbitration tests in the engine (all rules, third finger, lifting a finger without a jump, defaults, grace on and off, radius threshold inert unless set, cancel, stray events, unknown kinds), adapter tests, an integration test that runs a synthetic stylus stream through adapter, arbiter and recorder and checks the stored samples, and four example-app tests driving pointer events through the whole page (pen plus ignored palm, finger pan, mouse draw, wheel zoom, eraser with undo and cancel).

## S3 update (status unchanged: Proposed)

The editor uses this pipeline unchanged: the adapter, then the arbiter, then the recorder. Defaults are still the conservative ones (no grace period, no contact-radius rule). The example app exposes the provisional rules only under "Provisional settings", and its diagnostics export records which settings were active. No device data has arrived, so nothing here is validated.

## S4-2b update: mode-aware finger policy and hit-test-first selection (owner decision; still Proposed)

Stylus first, with one explicit rule per mode and no general input-mode framework:

| | Sketch mode | Whiteboard mode |
|---|---|---|
| S Pen | draws with the pen tool; selects, moves and resizes with the select tool | same |
| Finger, one | pans | interacts: on an object it selects, moves, or resizes by a handle; on empty canvas it pans, and a tap there clears the selection. With the shape, text or sticky tool it creates that object. It never inks or erases, whatever tool is chosen |
| Fingers, two | pinch and pan | pinch and pan; a second finger cancels the first finger's gesture without changing anything |
| Mouse | as before | as before |

- **Mechanism:** one arbiter flag, `ArbitrationConfig.touchInteracts`. The editor sets it from the mode (`SketchEditorController.effectiveArbitration`). With the flag, the first finger starts a `drawBegin` with `interact: true`, and the editor maps it to the select tool unless a creation tool is chosen. The flag changes nothing for pens, mice or palm rules. A pen arriving still cancels finger gestures.
- **Text fields:** while a field is open, presses inside the edited element go to the field (cursor placement and selection with a finger or the pen), and the keyboard and IME are not involved in arbitration. A press elsewhere ends the edit and is swallowed.
- **Hit-test-first selection (select tool, every pointer kind):**
  - Pointer down hit-tests first: handles, then the topmost eligible object (visible, unlocked, z-order, rotation, zoom).
  - An object under the pointer becomes a *pending* target. A tap selects it. Movement past the threshold drags it at once: the selection if it was selected, otherwise the object, which replaces the selection.
  - Empty canvas inside the selection bounds drags the selection; the union box never takes a press away from an object.
  - With Shift, Ctrl or Command (additive), a press adds to the selection, a tap on a selected object removes it, and a box adds.
- **Thresholds (provisional, logical pixels):** drag threshold mouse 4, stylus 6, touch 10; hit radius mouse 6, stylus 8, touch 12. These are policy choices to be replaced by values from Note10+ data.
- **Not validated:** finger interaction on the Note10+, the Samsung Keyboard and Vietnamese IME inside the field, S Pen cursor placement. Tests are synthetic Windows widget tests (`touch_interact_test.dart`, `editor_interaction_test.dart`).
