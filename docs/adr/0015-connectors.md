# ADR-0015: Connectors

- Status: **Approved by the owner (S4-2 review) for S4-4**, with the model additions below.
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
