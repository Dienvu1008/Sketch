# ADR-0014: Frames are regions with explicit membership; groups are containers

- Status: **Approved by the owner (S4-2 review) and implemented in S4-3** (Windows evidence). Membership-validation severity and title-bar priority are S4-3 decisions, recorded at the end. The owner replaced the proposed automatic membership on drop with explicit membership actions.
- Evidence: existing `GroupElement`, `FrameElement` and operations (S2); this ADR changes only the frame semantics

## The difference

| | Group | Frame |
|---|---|---|
| What it is | a logical bundle of elements | a named, visible region of the canvas (title, bounds, optional background) |
| Data relation | **container**: children live in the group's local frame and are listed in `childIds`; z-order of children is inside the group | **membership list**, not a container: members stay where they are in their layer's z-order; the frame lists `memberIds` |
| Visual | none | border, title, background |
| Moving it | children move by construction (their frames are relative to the group) | members move with it: the move operation adds the members (and connectors attached to them) to the same batch, as one undo step |
| Resizing it | scales children (uniform only when any child is rotated) | changes only the frame's own size; **members are not scaled** |
| Clipping | no | **no** in the MVP. Exporting a frame exports its region (cropping happens at export, not in the editor) |
| Nesting | groups nest (existing, depth limit 64) | **frames do not nest**; a frame cannot be a member of a frame (validation error) |
| Z-order | a group takes one z position | a frame is an ordinary element in z-order; new frames are placed at the **back** of their layer so content shows on top |
| Lock | locks the group and everything inside | locks the frame itself (members can still be edited); a separate "lock contents" is not in the MVP |
| Selection | tap selects the whole group | tap on the frame title or border selects the frame; tap inside selects the content under the pointer |
| Deleting it | removes the group and its children (ungroup is a separate command) | removes only the frame: members stay at their document positions and z-order, and only the membership relation is gone |

## Membership rules (deterministic, explicit, persisted)

- Membership changes **only through explicit user actions**, never because of geometric overlap, rendering or loading:
  - **Create frame from selection:** the new frame's bounds enclose the selection (plus a margin), and the selected top-level elements become its members.
  - **Add to frame** and **Remove from frame:** commands on a selection, with a target frame.
  - Moving an element over or out of a frame does **not** change its membership. The editor may show that an element lies outside its frame's bounds, but it does not act on it.
- An element belongs to at most one frame. Members are top-level elements (a group as a whole can be a member; elements inside a group cannot).
- **Moving a frame** moves its members in the same batch, as one undo step.
- **Resizing a frame** changes only its own bounds. Members are neither scaled nor moved.
- **Moving a member** on its own moves only that member. It stays a member.
- **Deleting a member** removes it from `memberIds` in the same batch. **Deleting a frame** keeps its members at their existing document coordinates and z-order and removes only the relation. "Delete with contents" is an explicit second command.
- No clipping in the first version. Nested frames are deferred: a frame cannot be a member of a frame.
- No layout or constraint engine. A frame is bounds plus a member list.
- Validation errors: unknown member id (`dangling-member`), a member listed in two frames, a frame as a member, or a member inside a group.

## Tests required before S4-3 is done
Frame creation and deletion, membership commands, moving a frame, resizing a frame, moving one member, undo and redo of each, serialization round trip (JSON and SKCH), selection (title or border against content inside), and z-order (frames at the back; members keep their z positions).

## Why not frames as groups

A group owns z-order and coordinates. Making a frame a group would force members out of their layers, change their z-positions when they enter or leave, and make "drop into frame" rewrite every member's coordinates. A membership list keeps the frame a lightweight organizer, and it maps directly to "export this frame".

## Owner decisions (S4-2 review)
- Frames are visual regions distinct from groups: approved.
- Membership by centre point on drop: **rejected**. Membership changes only through explicit actions.
- No clipping and no nesting in the first version: approved.

## S4-3 implementation (Windows evidence)

Status after S4-3: **Implemented as approved.** The decisions made while implementing are listed here.

- **Model:** `FrameElement.memberIds` (JSON `members`). The frame title bar (24 units) sits above the box and is part of the frame's bounds.
- **Operations (`Frames`):** `create` (an empty frame at the back of a layer), `createFromSelection` (members, bounds grown by 24 units, at the back), `addMembers`, `removeMembers`, `deleteWithContents`, `duplicate` (the copy gets copies of the members and lists them), `withMembers`, `membersOutside` and `region`. Each is one batch, so one undo step. `Edits.remove` takes a deleted element out of any kept frame in the same batch; deleting a frame keeps its members.
- **Moving:** the editor drags a selected frame together with its unlocked members. **Resizing** changes only the frame box. **Moving a member** alone keeps it a member, even outside the box.
- **Frames do not rotate** (`Transforms.rotate` refuses them, and a selection containing a frame has no rotation handle).
- **Selection:**
  - The title bar and the border band hit the frame. The interior does not, so a tap inside reaches the content (or clears the selection).
  - A frame title takes priority over content drawn on top of it. Frames sit at the back, and without this a covered title could not be picked up; the benchmark showed this.
  - A selection box selects a frame only when it encloses the whole frame.
- **Validation:** membership problems (dangling member, member listed twice or by two frames, frame as member, member inside a group) are **warnings, not errors**. A document with a bad member list still opens and nothing is dropped. Operations never create these states. This replaces "errors" in the original proposal, because an error would make the document impossible to open.
- **Editor:**
  - frame tool (`F`): drag to create an empty frame; nothing joins by lying inside;
  - commands: frame selection, add the selection to the selected frame, remove from frame, delete with contents;
  - duplicate keeps membership; Delete keeps the members.
- **Not done:** editing frame titles in the editor (titles are set at creation: "Frame N"), exporting a frame region from the UI (`Frames.region` exists), and clipping and nesting (deferred by decision).
- **Rendering cost:** dragging a frame keeps the cache only when the frame and its members span at most `maxLive` (400) positions in the z-order. A frame is at the back and its members can be anywhere above it, so in the benchmark (members are spatial neighbours with random z positions, span 1,809 and 9,208) the drag is drawn as vectors: p50 9.5 to 14 ms at 2,000 and 10,000 elements, 29 to 33 ms on the dense 2,000 scene (Windows). A capture is skipped when it could not serve the drag anyway.

## Owner decision after S4-3: frame dragging

- Keep the current behavior. Members are **not** moved next to the frame in z-order when they join; the original global stacking order and compositing are preserved.
- Measured: 10 to 14 ms per frame on normal scenes and 29 to 33 ms on dense scenes (Windows); 51 ms p50 at 10,000 elements on the Note10+ (one run).
- Dense-scene frame dragging is a **known performance limitation**, to be reassessed after S4-4 or when measured user experience shows a problem.
- Any optimization must preserve interleaved z-order and transparency exactly.
