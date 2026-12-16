# ADR-0015: Connectors

- Status: **Accepted by the owner for the standalone Sketch editor (S4-4 review)**, implemented in S4-4. The section "S4-4 implementation" at the end supersedes the earlier sections where they differ. Its "Status of each part" table separates what is accepted from what is provisional, a known limitation, or deferred. Standalone acceptance does not approve LifeFlow integration (host synchronization, backup, restore, persistence); that review is open.
- Evidence: `sketch_engine/lib/src/routing.dart`, `test/routing_sha_test.dart` (400 random end-pair cases: axis-aligned, exact end points, perpendicular exit and entry, deterministic)

## Lines and arrows stay shapes

`ShapeElement` kinds `line` and `arrow` remain free drawing elements with their own points. A **connector** is a separate element type that expresses a relationship between objects.

## Model

```
ConnectorElement
  id
  start, end: Endpoint
      attached: { elementId, anchor }    anchor = top | right | bottom | left | center | auto
      free:     { x, y }                 document coordinates
  waypoints: [(x, y)]                    optional, document coordinates (used by straight routing)
  routing: straight | orthogonal
  startArrow, endArrow: none | arrow | triangle
  stroke color, width, dash (none | dashed)
  label: { text, position 0..1 along the path }   optional
```

- **Geometry is derived, not stored.** The route is computed at render and hit-test time from the attached elements' current document bounds and anchors (`routeStraight` or `routeOrthogonal`). Moving or resizing an attached object therefore needs **no edit to the connector**: undo of the move restores the object, and the connector follows by itself. Undo and redo stay consistent by construction.
- **Anchors** are side midpoints of the element's local bounds, transformed by its document transform, so rotated shapes work. `auto` picks the side facing the other end. Ties are broken in the fixed order right, bottom, left, top, so the result is deterministic.
- **Routing** (S4-4 MVP):
  - straight: a line through the waypoints;
  - orthogonal: a 16-unit stub out of each attached side, then an L or a Z through the midpoint;
  - no obstacle avoidance, no automatic layout.
- **Bounds** depend on other elements, so connectors are resolved through the scene (as groups are) for culling and hit testing.

## Deletion and consistency

- Deleting an element converts every endpoint attached to it into a **free endpoint at its current document position**, in the same batch. So undo restores the attachment, and nothing dangles.
- Validation rejects an endpoint attached to a missing element, to itself, or to another connector (`dangling-attachment`).
- Connectors can be members of frames (ADR-0014). They move with a frame only when both ends are free; attached ends follow their objects anyway.
- Rendering: a connector whose attached element is part of the live range must itself be drawn live (ADR-0016). The live range is extended to include connectors attached to live elements.

## Serialization

Endpoints serialize as tagged objects (`{"attach": id, "anchor": "auto"}` or `{"x": .., "y": ..}`). Unknown routing or arrow values are errors (not guessed). Round trip and undo tests belong to S4-4.

## Owner decisions (S4-2 review)

Approved. Connectors stay separate from line and arrow shapes. The model above is extended as follows:

- **Endpoints and ports:** an attached endpoint is `{elementId, anchor}`, where the anchor is either a named side (`top`, `right`, `bottom`, `left`, `center`, `auto`) or a **local port coordinate** `(u, v)` normalized to the element's geometry box (0..1 on each axis, in the element's own rotated frame). Named sides are shorthand for the side midpoints. A free endpoint is a document point.
- **Waypoints** are optional. Straight routing draws a polyline through them. Orthogonal routing treats them as required bends and routes each segment with the same L/Z rule.
- **Arrowheads** are configured per end (`startArrow`, `endArrow`: none, arrow, triangle).
- **Labels** are optional: text plus a position 0..1 along the path, with a style that is a subset of the text style (ADR-0012).
- **Transactions:** geometry is derived from the attached elements on every render and hit test, so moving or resizing an attached object needs no connector edit, and undo and redo cannot disagree. If a cached route is ever stored, it must be updated in the same batch as the transform that changed it.
- **Deletion:** deleting an attached element detaches the endpoint at its **last resolved document position**, in the same batch. The connector is never deleted silently.
- **Not in the first version:** obstacle avoidance and graph layout.
- **Before connectors are completed:** line and arrow shapes need endpoint handles (S4-1 follow-up), because connectors are edited the same way.

## S4-4 implementation (supersedes the sections above where they differ)

Owner decisions for S4-4 (B1 to B6), and how they are implemented:

| Decision | Implementation |
|---|---|
| B1: a new connector goes immediately above the higher of its two attached objects, not on top of the scene | `Connectors.create`: the higher by global paint order (top-level ancestor for nested targets), in that object's layer, at its index + 1. With no attached end: top of the active layer. Nothing else moves. |
| B2: attach anywhere on the boundary; side midpoints are the default anchors; stable normalized local representation; follows translate, rotate, resize | `AttachedEnd(elementId, u, v)`: (u, v) in 0..1 on the target's `geometryBox`, in its own frame. The point is where the ray from the box centre through (u, v) leaves the outline (rectangle-like boxes, ellipse, triangle, polygon). The editor snaps to a side midpoint within 12 screen px (provisional), otherwise uses the boundary point towards the pointer (`anchorToward`). |
| B2: eligible targets | Shapes with an outline (not line, arrow or freeform), text boxes, sticky notes, images (`Connectors.isEligibleTarget`). Not ink strokes, frames, groups or connectors. |
| B3: no frame attachment yet | Frames are ineligible. |
| B4: straight and no arrowheads by default; orthogonal is an option; not every connector is directed | Defaults: `routing: straight`, `startArrow`/`endArrow: none`, each end configurable. `orthogonal` routes each leg with the existing L/Z rule, waypoints are required bends. |
| B5: the last resolved world position is recovery data only | `AttachedEnd.atX/atY`, written at save. On load every attachment is re-resolved from the target's current geometry (`Connectors.resolveAll`). A missing target keeps the connector and the reference, the end is drawn at `at`, and a warning is shown (`dangling-attachment`). Deleting a target turns the end into a free end at `at` in the same undo step. |
| B6: unknown optional presentation values | `startArrow`, `endArrow`, `dash`: the default is used, a warning is reported (`unknown-value`), and the original JSON value is kept in `ConnectorElement.preserved` and written back on save until that property is changed. |
| B6: unknown structure or meaning | Never substituted. An unknown `routing`, an end that is neither `{element, anchor, at}` nor `{point}`, or an end with members this build does not know, makes the load fail (`unsupported-routing`, `unsupported-endpoint`). An anchor outside 0..1 fails validation (`bad-anchor`). Unknown element types are still refused (`unknown-type`), and newer format versions are still rejected. Unknown top-level members of the connector element keep the existing `extra` round-trip rule; writers must list semantic additions in `requires`. |

**Route is derived, the inputs are data (Part C).** The file holds the ends, the anchors, `routing`, `waypoints` and style. `ConnectorElement.routeDocument` is computed from the ends' current positions and never stored.

**How attached ends follow (deviation from the "derived at render" text above).** Every `Operation.apply` runs a follow step (`followConnectors`) after the operation. Connectors whose attached elements, or those elements' groups, were changed, added or removed get their resolved positions (`at` and the derived route direction) refreshed in the same working copy. The previous connector objects go into the same inverse, so one user action stays one undo step, and undo restores the identical objects. Equal inputs give equal positions, so applying an inverse never triggers a new change. Why not derive at every render: an element's bounds, hit area and cache identity would then depend on other elements. Every bounds, hit-test and cache path would need the scene. With the follow step, a connector is an ordinary immutable element whose identity changes whenever its picture changes. Cost: proportional to connectors and touched elements, not to scene size (see the S4-4 report benchmarks).

**Structure rules.**
- Connectors are top-level elements of a layer. `AddElement` and `MoveElement` into a group are rejected, `Edits.group` leaves connectors out, and validation reports a nested connector as an error.
- Free ends and waypoints are local to the connector's frame (they move with it). Attached ends are in document space (they follow their targets).
- Duplicating objects together with their connector re-attaches the copy to the copies. An end whose object was not copied becomes free at the copy's position.

**Rendering and cache (ADR-0016).**
- The scene walker draws connectors in z-order, like any element: the stroke (dashes expanded in the engine, so SVG and Flutter agree), arrowheads (open, or filled triangles with the line pulled back to the base), and the label. The label box is centred on the route and sized with the estimate layouter plus a margin. The line leaves a gap under it.
- While objects are dragged (`transformOf`), attached ends move with them in the drawing only.
- **Live-range rule:** connectors attached to anything that moves (drag, resize or rotate preview) are part of the live range (`Connectors.attachedTo`). Cache validity needs no new rule, because the follow step gives a changed connector a new identity. If the live span exceeds `maxLive` (400), the gesture is drawn as vectors. The stacking order is never changed to avoid that.

**Status of each part (owner review of S4-4).**

| Part | Status |
|---|---|
| Connector semantics: normalized local attachments are authoritative; the route is derived from current geometry, routing mode and waypoints; route geometry is never canonical persisted data; `at` is recovery data only; an existing target is always resolved from its current geometry | **Accepted** (standalone) |
| Operation-layer follow step: affected connectors updated in the same logical operation and the same undo/redo transaction; undo and redo restore the exact objects; cache identity changes with every connector change, so no stale endpoint or cached path is served; routes are not recomputed on paint when nothing changed (they are computed once per connector object) | **Accepted** (standalone) |
| z placement, defaults (straight, no arrowheads), B6 unknown-value policy | **Accepted** (standalone) |
| Input thresholds: 12 px midpoint snap, 8 px minimum drag to create, 48 px segment length for insert handles, 4 px target tolerance; endpoint hit radii 7 px mouse, 18 px touch and stylus; the select-tool drag slop and hit radii they inherit | **Provisional**: chosen, not calibrated on any device |
| Cache live range (`maxLive` 400): a gesture whose moving elements and attached connectors span more z positions is drawn as vectors; exact z-order, alpha compositing and transparency are kept | **Known limitation, accepted for S4-4.** Not raised and no multi-range cache now; stacking order is never changed to avoid it. Measured on Windows: see the S4-4 report. Reassess after the Note10+ connector benchmark or other evidence of a user-facing problem. Tracked per run: live elements, z span, vector frames, p50, p95 and worst frame, cache memory and captures |
| Frames and groups as attachment targets | **Deferred** |
| Obstacle avoidance and automatic layout | **Deferred** |

**Limitations.**
- No obstacle avoidance or layout.
- Rounded-rectangle anchors near a corner sit on the box corner, not on the arc.
- The label box uses estimated text metrics, so real text can be slightly wider or narrower than its gap.
- An orthogonal route of a rotated connector frame uses document axes.
- A connector's own frame rotation is allowed but has no handle.