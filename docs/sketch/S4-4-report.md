# S4-4 report: line and arrow endpoint handles, and connectors

Status: implemented; approved by the owner for local commits. S4-4a is committed as `f1e5531` and S4-4b to S4-4d as `aff9330`. The Note10+ results (section 3) are recorded in a separate documentation commit. LifeFlow untouched (`172dd76`, clean). Nothing pushed. All device runs are automated with synthetic input. **The Note10+ connector benchmark was not run**: the phone was locked (`isKeyguardShowing=true`), so the Android numbers below are missing, not estimated.

Decisions and design: ADR-0015, section "S4-4 implementation". The proposal (`S4-4-connectors-proposal.md`) is kept as a record and marked as superseded where the owner decided otherwise.

## 1. What was built

### S4-4a: endpoint handles for lines and arrows
- A single selected straight `line` or `arrow` (two points) shows **two endpoint handles**, no box handles and no rotation handle. A multi-selection keeps the union box.
- Dragging an endpoint moves only that point (`Transforms.moveEndpoint`). The other point keeps its exact coordinates, the frame keeps its rotation and stays at the start point (`points = [0, 0, dx, dy]`), and there is one undo step per drag.
- Shift snaps the moved end to 15° steps about the fixed end, with exact zeros at 90° multiples.
- Dragging the body still moves the whole line.
- Hit targets are 7 px (mouse) and 18 px (touch and stylus). When both ends are in reach, the nearer one wins.
- A drag that would make the ends coincide keeps the last valid position.

### S4-4b: the connector model and engine
- **`ConnectorElement`** (type `connector`, always top-level):
  - two ends, each `AttachedEnd(elementId, u, v, at)` or `FreeEnd(x, y)`;
  - `routing` (straight by default, or orthogonal) and `waypoints`;
  - `startArrow` and `endArrow` (none by default, arrow or triangle);
  - stroke, width, `dash` (solid, dashed or dotted), opacity and an optional label.
- **Anchors:** (u, v) is normalized to the target's geometry box in its own frame. The attachment point is where the ray from the box centre through (u, v) leaves the target's outline: rectangle-like boxes, ellipse, triangle and polygon. Side midpoints are the defaults. Eligible targets are outlined shapes, text boxes, sticky notes and images; not ink, frames, groups or connectors.
- **z placement:** `Connectors.create` puts a new connector immediately above the higher of its attached objects, in that object's layer. Nothing else moves.
- **Following:** every operation runs a follow step that refreshes the resolved end positions of connectors whose targets (or their groups) changed, in the same undo step.
  - Deleting a target frees the end at its last position, in the same step; undo restores the identical connector.
  - Duplicating re-attaches to the copies.
  - Grouping leaves connectors top-level.
- **Persistence:**
  - The route is never stored; `at` is written as recovery data.
  - On load every attachment is re-resolved from the current geometry.
  - A missing target keeps the connector and its reference, and the editor shows a notice.
  - The B6 unknown-value policy is implemented as described in ADR-0015: presentation values fall back to the default, warn and are kept; unknown structure is refused.
- **Rendering, hit testing and export:**
  - The walker draws connectors in z-order. Dashes are expanded in the engine, so SVG and Flutter agree. Filled heads pull the line back to their base, and the line has a gap under the label.
  - Hit testing works along the route and on the label box.
  - SVG export goes through the same walker.

### S4-4c: editor
- **Connector tool (`C`, toolbar):** drag from an object or empty space to an object or empty space.
  - While dragging, the object under the pointer shows its box and side midpoints.
  - An end snaps to a midpoint within 12 screen px (provisional). Elsewhere on the object it attaches at the boundary point towards the pointer. Over empty space the end is free.
  - A tap or a drag shorter than 8 px creates nothing. In whiteboard mode the new connector is selected and the tool returns to Select.
- **Selected connector:**
  - endpoint handles (filled when attached, hollow when free);
  - waypoint squares;
  - small insert handles on segment midpoints, shown when the segment is at least 48 px long on screen.
- **Editing gestures:**
  - Dragging an end re-attaches it or detaches it.
  - Dragging an insert handle adds a waypoint; dragging a waypoint moves it; double-tapping a waypoint removes it. "Remove waypoints" clears them all.
  - Double-tapping the connector edits its label in the text overlay, one undo step per session. An emptied label is removed; the connector stays.
- **Toolbar:** routing, start and end arrowheads, and dash, shown for the connector tool or a selected connector. A change applies to the selection in one step and becomes the default for new connectors. Color and width come from the brush, as for shapes.
- **Finger policy:** in whiteboard mode a finger can use the connector tool. In sketch mode a finger pans, and a stylus or mouse draws connectors.

### S4-4d: cache, tests, benchmarks
- **Cache rule:** connectors attached to anything being dragged, resized or rotated are added to the cache's live range. No validity rule was needed: a connector whose target changed is a new object, so a stale bitmap can never be served for it.
- **Mutation check:** with the live-range rule removed, the three drag-compositing tests fail on pixels and the resize test drops out of the cache. With the rule in place they pass.

## 2. Tests

All checks pass (`tools/check_all.ps1`): engine 238 (was 207), sketch_flutter 228 (was 195), example 10, spikes/s1 49; analyzers clean, engine purity and package boundaries OK.

| File | Covers |
|---|---|
| `sketch_engine/test/endpoints_test.dart` (7) | Endpoint moves at origin 0 and 1e6, the other end exact, rotated frames, inside a rotated group, rejections (coincide, locked, polyline, rectangle, NaN), JSON round trip |
| `sketch_engine/test/connectors_test.dart` (24) | **Anchors:** midpoints at 1e6, boundary anywhere, rotation and resize, ellipse, triangle and polygon outlines, eligibility.<br>**z placement:** interleaved, across layers, free ends, above a group, rejections.<br>**Following:** move, resize and rotate a target; a target inside a moved group; moving the connector alone; delete-and-detach with undo and redo; duplicate re-attach and half-copy; grouping; untouched connectors keep their identity.<br>**Files:** JSON and SKCH round trips; `at` written; route not stored; deterministic bytes; stale `at` re-resolved; missing target kept with a warning and re-saved; unknown presentation values preserved; unknown routing and end forms refused; newer version refused; validation errors and warnings.<br>**Drawing:** hit along the route and z-order wins; render events; dashes; live drag drawing; SVG; deterministic orthogonal routes |
| `sketch_flutter/test/line_endpoints_test.dart` (12) | Both ends at zoom 0.5, 1 and 4 and at 1e6 with one undo step each; body drag; no rotation or box handles; multi-selection box; Shift 15° and exact vertical; touch target 14 px off; coincide guard; locked line |
| `sketch_flutter/test/connectors_editor_test.dart` (15) | **Creation:** attach both ends at midpoints, above the higher object, at three zoom and origin combinations; free ends; boundary attach; tap or tiny drag creates nothing.<br>**Editing:** an attached object moves and one undo restores both; detach and re-attach; waypoints added, moved and removed by double tap; orthogonal route; delete-and-detach; label session; style commands.<br>**Input:** finger and stylus per mode; `C` key and toolbar; load notice for a missing target |
| `sketch_flutter/test/connector_cache_test.dart` (6) | Exact fixture placement (connectors interleaved with other content); dragging translucent objects below, between and above the stack, each with two attached translucent connectors (one dashed, one with a filled head), compared to vectors on every frame (max channel difference ≤ 4), then after commit before and after recapture; resizing from the cache, then undo; deleting a hub frees three ends, before and after capture |

Visual check: the S4-1 evidence test now draws the selected line with two endpoint handles and no box (`docs/sketch/results/s4-1-shapes-line-selection.png`, regenerated by the test run). The committed S4-1 evidence image is kept as it was; restore it with `git checkout` before committing, like `s4-2-editing.png`.

## 3. Benchmarks

### Engine (Windows, `dart compile exe`, `packages/sketch_engine/results/connectors_bench.txt`)
The scene is 80 % small strokes and 20 % rectangles. "2 %" adds 2 % of n connectors and a hub with five. Times are microseconds per operation.

| n | scene | move unconnected | move hub (5) | resize hub | delete hub | undo delete | load JSON (ms) |
|---|---|---|---|---|---|---|---|
| 2,000 | plain | 179 | 163 | 163 | 273 | 181 | 6.4 |
| 2,000 | 2 % | 165 | 170 | 170 | 303 | 185 | 7.7 |
| 10,000 | plain | 1,501 | 1,427 | 1,491 | 2,183 | 1,512 | 38.1 |
| 10,000 | 2 % | 1,462 | 1,465 | 1,495 | 2,335 | 1,537 | 41.2 |
| 50,000 | plain | 9,722 | 9,457 | 9,514 | 12,823 | 10,365 | 198.5 |
| 50,000 | 2 % | 9,640 | 9,849 | 9,953 | 13,677 | 10,285 | 219.1 |

The first version of the follow step scanned all elements and built a placement index on every operation. It cost 0.9 ms per operation at 10k elements and 6 ms at 50k, even when nothing connected moved, and undoing a delete cost twice as much. It now carries the connector id list from scene to scene, walks groups only when a group was touched, and resolves top-level targets from their own frame. The overhead is now within run-to-run noise for operations. Loading is 3 to 20 ms (about 10 %) slower, from re-resolving every attachment.

### Flutter, Windows (profile, 2 runs, `docs/sketch/results/s4-4-connector-bench-windows-run{1,2}.json`)
Environment: RTX 5060, 75 Hz display, 1264 x 615 logical, DPR 1, the same as the S4-3 runs. The scene is the editor mixed scene: overlapping content, partly translucent (30 % of strokes at half opacity, 30 % of images translucent). On top of that are connectors between neighbouring objects (2 % of n; a quarter with end arrows, a quarter dashed) and a hub shape with five connectors. Each scenario runs 2 s of synthetic mouse input, one move per frame.

Run 1 / run 2, frame time in ms (p50 / p95 / worst), with frames from the cache or from vectors:

| Scenario | n = 2,000 | n = 10,000 |
|---|---|---|
| first capture, ms until sharp | 279 / 281 | 427 / 584 |
| pan | 1.8 / 3.1 / 24.2 and 1.8 / 3.0 / 15.3; all cache | 1.9 / 3.0 / 11.3 and 1.9 / 2.9 / 6.9; all cache |
| drag the hub (6 live elements, z span 117 / **1,419**) | 3.7 / 4.6 / 5.5 and 3.5 / 4.8 / 45.5; 156 and 151 cache, 0 vector | **13.3 / 14.9 / 16.7 and 13.2 / 15.0 / 17.4; 0 cache, 149 and 150 vector** |
| resize the hub | 3.9 / 4.9 / 5.4 and 3.9 / 5.1 / 48.1; all cache | **16.4 / 19.9 / 23.8 and 16.3 / 20.3 / 23.6; 0 cache, 136 and 135 vector** |
| drag a connector end (re-attach preview every frame) | 3.7 / 4.7 / 28.9 and 3.4 / 4.4 / 5.8; all cache | 5.5 / 7.4 / 10.6 and 5.2 / 6.6 / 8.1; all cache |
| add and drag a waypoint | 3.5 / 4.5 / 5.4 and 3.3 / 4.4 / 5.1; all cache | 5.4 / 7.2 / 8.7 and 5.4 / 6.9 / 10.0; all cache |
| draw a connector with the tool (overlay only) | 2.0 / 3.2 / 4.4 and 1.9 / 3.2 / 4.8 | 2.1 / 3.4 / 6.2 and 2.0 / 3.1 / 6.2 |
| cache memory after first use (MB) | 23.7 | 23.7 |
| RSS growth since load (MB) | 42 / 46 | 91 / 96 |

- **Invalidation:** after the hub drag is committed, the cache serves sharply again 12 ms later at 2,000 elements. At 10,000 elements the value is missing: the drag never came from the cache, so there was no recapture to time. No scenario captured during the gesture (`cacheCaptures` 0).
- **Available memory:** `memAvailableMB` is recorded on Android (`/proc/meminfo`); Windows has no such value, so it is empty there.

**Known limitation, accepted for S4-4 (owner decision):** the 10,000-element hub drag and resize fall back to vectors on every frame.
- **Why:** the hub and its five connectors span 1,419 positions in z-order, more than `maxLive` (400). Each connector sits just above the higher of its two objects (B1), and in this scene spatial neighbours have random z positions.
- **Cost:** 13.2 to 13.3 ms p50 for the drag and 16.3 to 16.4 ms for the resize, against about 6 ms for a cached drag of the same size in S4-3.
- **Kept as is:** exact z-order, alpha compositing and transparency. The limit is not raised, there is no multi-range cache, and connectors are not moved in the stacking order.
- **Next step:** reassess after the Note10+ connector benchmark.

**Correction to the earlier figures (23 to 24 ms p50).** The first two S4-4 runs were taken while engine benchmark processes were still running on the same machine. That load raised every scenario's frame times: pan p50 was 10 ms instead of 1.8 ms. Those runs are kept, labelled, as `s4-4-connector-bench-windows-loaded-run{1,2}.json`, from a suite version without the waypoint scenario and p95. They are not representative. The ranking is the same in both: the 10,000-element hub drag and resize are the only vector fallbacks.
### Flutter, Note10+ (automated, profile, 2 runs, `docs/sketch/results/s4-4-connector-bench-note10plus-run{1,2}.json`)
**Device:** SM-N975F, Android 12, 60 Hz, 360 x 677 logical, DPR 4. Both runs started with the phone unlocked and idle on the launcher; the normal app (`aff9330`) was reinstalled afterwards. **Input:** synthetic pointer events from the benchmark driver. This measures rendering and editor cost, **not physical S Pen or finger behaviour**.

Run 1 / run 2, frame time in ms (p50 / p95 / worst), with frames from the cache or from vectors:

| Scenario | n = 2,000 | n = 10,000 |
|---|---|---|
| first capture, ms until sharp | 384 / 367 | 1,753 / 1,712 |
| pan | 6.8 / 16.1 / 20.2 and 9.1 / 24.5 / 40.3; all cache | 8.9 / 14.2 / 50.7 and 9.0 / 17.1 / 48.6; all cache |
| drag the hub (6 live elements, z span 117 / **1,419**) | 13.5 / 23.8 / 36.8 and 14.5 / 21.0 / 26.1; all cache, 11 ms to sharp after commit | **60.6 / 77.9 / 81.5 and 61.5 / 71.8 / 76.9; 0 cache, 43 and 40 vector** |
| resize the hub | 14.0 / 22.1 / 27.2 and 15.7 / 23.1 / 32.3; all cache | **46.4 / 80.2 / 86.3 and 43.4 / 77.4 / 91.5; 0 cache, 52 and 55 vector** |
| drag a connector end | 12.9 / 17.0 / 23.8 and 14.7 / 20.3 / 28.5; all cache | 23.6 / 32.0 / 34.4 and 16.7 / 33.8 / 45.0; all cache, 60 and 86 frames in 2 s |
| add and drag a waypoint | 14.9 / 22.6 / 37.2 and 16.3 / 24.3 / 56.9; all cache | 27.2 / 32.9 / 39.5 and 16.8 / 33.2 / 44.1; all cache, 60 and 88 frames in 2 s |
| draw a connector with the tool | 10.5 / 12.2 / 21.0 and 10.7 / 15.2 / 46.2 | 8.4 / 15.0 / 49.7 and 10.5 / 17.6 / 35.0 |
| cache memory (MB) | 42.8 | 42.8 |
| RSS growth since load (MB) | 173 / 178 | 137 / 135 |
| MemAvailable during the runs (MB) | 3,218 to 3,299 | 3,139 to 3,271 |

Findings:
- **The live-range fallback is a user-facing problem on the phone.** At 10,000 elements, dragging an object whose connectors span 1,419 z positions runs at about 16 fps (60 to 61 ms p50, up to 82 ms). Resizing it runs at 43 to 46 ms p50, up to 91 ms. Every frame is drawn as vectors. This meets the reassessment condition you set. I have not changed anything; it is a decision for you (section 6).
- **Connector-end and waypoint drags at 10,000 elements are CPU-bound, not raster-bound.** They are served from the cache, but run at 17 to 27 ms p50, with 60 to 88 frames in 2 s. Each pointer move applies a preview operation to the whole scene (a 10,000-entry copy), then searches every element for an attachment target.
- At 2,000 elements every scenario comes from the cache, at 13 to 16 ms p50 and 21 to 24 ms p95.
- Memory is stable: about 3.2 GB available throughout, cache 42.8 MB.

### Manual S Pen and finger testing
General Sketch use with the S Pen on the Note10+ was reported positive by the owner. **Connector-specific physical checks are still open.** Everything above comes from simulated pointers and is not physical validation. Open checks, on the device checklist:
- attach, detach and re-attach;
- endpoint drag;
- waypoint editing;
- moving and resizing connected objects;
- undo and redo;
- finger interaction (whiteboard and sketch modes);
- Samsung Keyboard behaviour while editing connector labels.

### Decision needed after the Note10+ run
The reassessment condition is met (section 3). Options that keep exact z-order and compositing, and do not move connectors:
1. **Banded cache:** several live elements at non-adjacent z positions, with a cached bitmap for each band between them. This is a change to ADR-0016.
2. **Cheaper connector-edit previews:** replace only the connector during the drag instead of copying the scene, and find targets with a spatial query. This addresses the 17 to 27 ms end and waypoint drags; it needs no ADR change.
3. **Accept the fallback** at 10,000 elements on phones.

Raising `maxLive` would not help on the phone: about 1,400 elements would be drawn as vectors every frame.
## 4. Limitations and open items
- **Manual input:** S Pen, finger and keyboard behaviour with connectors is unverified; the device checklist is still with you. The 12 px midpoint snap, the 8 px creation threshold and the 48 px insert-handle spacing are provisional.
- **Routing:** no obstacle avoidance or layout. Orthogonal routes leave through the anchor's side rounded to a document axis. The route of a rotated connector frame uses document axes.
- **Anchor geometry:** rounded-rectangle anchors near a corner sit on the box corner, not on the arc.
- **Insert handles:** the insert handle at a segment midpoint takes presses there, so on a short straight connector the body is grabbed elsewhere. A double tap there still edits the label.
- **Labels:** the label box uses estimated text metrics, so Flutter text can be a little wider or narrower than its gap.
- **Not built:** grouped targets and frame targets (B3) are not attachable. The `center` and `auto` anchors from the proposal were not built.
- **Live drawing:** during a drag, the selection outline of a selected connector translates as a whole. The connector itself is drawn correctly, with attached ends staying on their targets.
- **Unknown values:** an unknown top-level member of a connector uses the existing `extra` round-trip rule, so a newer writer must declare semantic additions in `requires` to be refused by this build.
- **Overview spike:** off by default and not merged (Part E).
- **Before LifeFlow integration (Part F):** the asset lifecycle, backup and restore, sync, conflicts, font licensing and unknown-feature preservation need their own review. Standalone acceptance of ADR-0013, 0014 and 0015 does not cover them.

## 5. Files
- **Engine:**
  - new `lib/src/connectors.dart`;
  - `model.dart`: `ConnectorElement`, ends, label, `Scene.connectorIds`;
  - `ops.dart`: follow step, touched tracking, top-level rule, group exclusion;
  - `transform.dart`: `moveEndpoint`, connector scale, box and duplicate;
  - `render.dart`: connector paths and label run;
  - `hit.dart`, `codec_json.dart`, `validate.dart`;
  - `benchmark/connectors_bench.dart`.
- **Flutter:**
  - `selection_handles.dart`: endpoint, waypoint and insert handles;
  - `editor_controller.dart`: connector tool, editing, labels, style, live range, load notice;
  - `editor_toolbar.dart`, `sketch_canvas.dart` (`C`).
- **Example:** `editor_bench.dart` (`connectorScene`; connector suite with live-element, z-span, recapture and available-memory fields), `bench.dart` (p95 added to frame summaries), `main.dart` (`SUITE=connectors`).
- **Docs:** ADR-0015 (S4-4 section), proposal status, README, this report, benchmark results.
