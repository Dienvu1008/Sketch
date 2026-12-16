# S4-4 proposal: line and arrow endpoint handles, and connectors

Status: **reviewed; superseded where the owner decided otherwise.** The owner's S4-4 decisions are: z placement just above the higher attached object; attachment anywhere on the boundary, with side midpoints as defaults; no frames or strokes as targets; straight routing and no arrowheads by default; `at` as recovery data; and a strict unknown-value policy (B6) instead of section 10.6. They are recorded, with what was built, in ADR-0015 (section "S4-4 implementation") and in `S4-4-report.md`. The `center` and `auto` anchors, group targets and the "derived at every render" design below were not built. This document is kept as the record of the proposal.

Existing pieces it reuses:
- `routing.dart`: `RouteEnd`, `AnchorSide`, `routeStraight`, `routeOrthogonal` (16-unit stub, L or Z, deterministic), `polylineLength`, `pointAlong`.
- Hit-test-first selection (S4-2b).
- Frames with explicit membership (S4-3).
- The layered cache (ADR-0016).

## 1. Prerequisite: endpoint handles for lines and arrows (S4-4a)

- **Selection:** a single selected `line` or `arrow` shape shows **two endpoint handles** instead of the box handles, and no rotation handle (rotation is what the endpoints do).
- **Dragging an endpoint** moves only that point. The element's frame and the other point stay, so there is one `ReplaceElement` per drag. Shift snaps the segment to 15° steps; length is free.
- **Dragging the body** moves the whole line, as now. Multi-selections keep the union box and `scaleAbout`, as now.
- **Hit areas:** 7 px for a mouse and 18 px for touch and stylus, the same as the other handles.
- **Polylines:** freeform shapes (points) keep box handles; polyline vertex editing is not in scope.
- **Tests:** endpoint drag at zoom 0.5, 1 and 4 and at 1e6 coordinates; Shift snap; undo/redo; rotated line frames; touch target; no rotation handle.

## 2. Model (S4-4b)

```
ConnectorElement (type "connector"), always top-level, frame = identity (geometry is in document coordinates)
  start, end: Endpoint
    AttachedEndpoint { elementId, anchor, at? }
        anchor = side (top | right | bottom | left | center | auto)
               | port (u, v): 0..1 on each axis of the element's geometry box, in the element's own (rotated) frame
        at    = the resolved document point written at save time (derived; see section 8)
    FreeEndpoint { x, y }   document coordinates
  routing: straight | orthogonal
  waypoints: [(x, y)]      optional, document coordinates
  startArrow, endArrow: none | arrow | triangle      default: none / arrow
  stroke color, width (document units), dash: none | dashed, opacity
  label?: { text, t: 0..1 along the route, fontSize, color, background? }   style is a subset of TextElement
```

- **Attachable:** shapes, text boxes, sticky notes, images and groups (as a whole). Not frames: a frame is a region, and connecting to one is deferred. Not other connectors.
- **Anchor geometry:**
  - Ports and sides are points on the target's `geometryBox`, mapped through its document transform, so rotated objects work. For a group, the union of its children's boxes is used, axis-aligned.
  - `auto` picks the side whose outward normal faces the other end best. Ties are broken in the fixed order right, bottom, left, top, so it is deterministic.
  - `center` attaches to the centre and clips the route at the box outline, so arrowheads stay visible.

## 3. Routing and geometry

`resolveConnector(scene, connector)` returns the document polyline and the arrowhead points:
- **straight:** through the waypoints;
- **orthogonal:** the existing L/Z rule per segment, with waypoints as required bends;
- **no obstacle avoidance and no graph layout** in this version.

The geometry is **derived on every render and hit test, never stored** (ADR-0015). A per-connector memo keyed by the connector object and the identities of its attached elements avoids recomputing unchanged routes. It is an `Expando`, like the path cache.

## 4. Object movement, resizing and transactions

| User action | Connector data change | Undo steps |
|---|---|---|
| Move, resize or rotate an attached object | **none**: the route follows by derivation | the existing one step |
| Move a selection that contains the connector | free endpoints and waypoints are translated in the same batch; attached ends follow their objects | 1 |
| Move a frame whose members include the connector | as above, via `Frames.withMembers` | 1 |
| Drag a connector endpoint onto an object or a port | `ReplaceElement` (attach or re-anchor) | 1 |
| Drag an endpoint off into empty space | `ReplaceElement` (detach to a free point) | 1 |
| Drag a waypoint, add one (from a segment midpoint) or remove one (double tap) | `ReplaceElement` | 1 per drag |
| Edit the label (text overlay, as for text boxes) | one `ReplaceElement` per editing session | 1 |
| Style change on a selection | one batch | 1 |
| Delete an attached object | the connector's endpoint becomes a **free point at its last resolved position**, in the same batch as the delete | 1 (undo restores the attachment) |
| Delete the connector | only the connector | 1 |
| Duplicate objects and the connectors between them | copies are re-attached to the copies; a connector whose other end was not copied keeps that end attached to the original | 1 |

The connector is never deleted silently.

## 5. Z-order and rendering

- **Placement:** a new connector is placed just above the higher of its two attached objects in their layer; with free ends, at the top of the active layer. After that, z-order commands apply like any element. Connectors are drawn by the scene walker in z-order, with transparency and layer opacity unchanged.
- **Hit testing:** along the polyline (stroke half-width plus the pointer's hit radius), plus the endpoints and label box. A connector above an object wins where it is hit, as with any z-order.
- **Layered cache (new dependency rule):** a connector's pixels depend on the elements it is attached to, so the cache must know.
  - **Validity:** `CacheState` treats a cached connector as unchanged only if its attached elements are also unchanged (by identity). Otherwise the cache is refused, and recaptured at idle.
  - **Live range:** while an object is dragged, connectors attached to it join the live range. If that makes the span larger than `maxLive`, the drag is drawn as vectors (the same rule as frames). The compositing order never changes.
- **Export:** PNG uses the same walker. SVG writes a `path` with arrowhead paths and the label as text (per ADR-0012's SVG limitations).

## 6. Serialization

JSON (and so SKCH; no new block kind):

```json
{"id":"c1","type":"connector","frame":[0,0,0],
 "start":{"attach":"shape-1","anchor":"auto","at":[120.0,80.0]},
 "end":{"x":400.0,"y":300.0},
 "routing":"orthogonal","waypoints":[[250.0,80.0]],
 "startArrow":"none","endArrow":"arrow","stroke":4280295456,"strokeWidth":2.0,"dash":"none","opacity":1.0,
 "label":{"text":"Bước tiếp theo","t":0.5,"fontSize":14.0,"color":4280295456}}
```

- **Ports** serialize as `"anchor":{"u":0.25,"v":1.0}`.
- **`at`** is written at save time from the resolved geometry. It is not authoritative while the attachment resolves; it is the fallback if the attached element is missing.
- **Validation:**
  - An endpoint attached to a missing element is a **warning**, not an error, so the document still opens (the same policy as frame members). The connector draws that end at `at`, and the editor offers to detach it.
  - Attaching to itself, to another connector, or to a frame is a warning, and that end is treated as free at `at`.
  - Unknown `routing`, arrow or dash values are errors only if a future version marks them in `requires`. Otherwise the default value is used, with a warning.
- **Cache identity:** unchanged connector objects in files read back give identical bytes (deterministic encoding, as for every element).

## 7. Editor (S4-4c)

- **Connector tool (`C`):** drag from an object (attaches start, `auto` anchor) or from empty space (free start) to an object or empty space.
- **While dragging:** objects under the pointer show their side midpoints as targets. Dropping on a target attaches with that side; dropping elsewhere on the object attaches `auto`; Alt places a port at the exact point.
- **Selection:** a selected connector shows endpoint handles, waypoint handles and segment-midpoint "add waypoint" handles. Hit-test-first selection and the finger policy apply as for other objects (whiteboard mode: a finger can select and drag handles; it never inks).
- **Toolbar:** routing (straight or orthogonal), start and end arrowheads, dash, and color and width from the brush.

## 8. Tests (S4-4b to S4-4d)

- **Engine:**
  - anchor resolution (sides, ports, rotated targets, groups, auto tie-breaks);
  - routing with waypoints;
  - `resolveConnector` determinism;
  - translate with and without attached ends; delete-to-free in one batch, and undo restoring the attachment;
  - duplicate re-attachment;
  - frames moving connectors;
  - validation warnings (dangling, self, frame target);
  - JSON and SKCH round trips including `at` and labels;
  - hit testing along polylines.
- **Flutter:**
  - create by drag (free and attached), re-anchor, detach, waypoint add, move and remove, label edit session, style commands, undo and redo of each;
  - zoom 0.5, 1 and 4 and far coordinates;
  - the finger policy in both modes;
  - **cache regression:** dragging an object with attached connectors below, between and above other content, with pixels matching vectors; and a cached connector whose attached object changed must not be served.
- **Benchmarks:** the mixed scene with about 2 % connectors, including dragging an object with five connectors attached at 2,000 and 10,000 elements, on Windows and the Note10+.

## 9. Milestones

| | Content |
|---|---|
| S4-4a | line and arrow endpoint handles (section 1) |
| S4-4b | model, resolution, routing integration, rendering, hit testing, serialization, validation, engine tests |
| S4-4c | editor: tool, attach and detach, handles, waypoints, labels, toolbar, widget tests |
| S4-4d | cache dependency rule, regression tests, benchmarks (Windows and Note10+), report and ADR-0015 update |

## 10. Decisions requested

1. **Default z placement:** just above the higher attached object (proposed), or always at the top of the layer.
2. **Ports:** arbitrary `(u, v)` with Alt, plus side midpoints (proposed); or side midpoints only in the first version.
3. **Attaching to frames:** deferred (proposed), or allowed in the first version.
4. **Defaults:** orthogonal or straight routing for new connectors (proposed: straight); end arrow on (proposed).
5. **The `at` fallback:** writing it at save time (proposed). This is a derived value in the file, chosen for robustness against dangling references.
6. **Unknown enum values:** default plus a warning (proposed), instead of ADR-0015's "error". This keeps documents openable.
