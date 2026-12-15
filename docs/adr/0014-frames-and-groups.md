# ADR-0014: Frames are regions with explicit membership; groups are containers

- Status: **Proposed. Needs owner approval before S4-3 implements frames.**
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

## Membership rules (deterministic, explicit, persisted)

- Membership changes only through operations, never by rendering or loading.
- When a move or creation ends, an element whose bounds' centre lies inside a frame joins that frame. If frames overlap, the topmost containing frame wins. An element moved out of all frames leaves its frame. This is computed once in the edit, stored, and undone with it.
- An element belongs to at most one frame. Members are top-level elements (a group as a whole can be a member; elements inside a group cannot).
- Deleting a member removes it from `memberIds` in the same batch. Deleting a frame keeps its members (they become free); "delete with contents" is an explicit second command.
- Validation: unknown member id (`dangling-member`), member listed in two frames, frame as member, or member inside a group are errors.

## Why not frames as groups

A group owns z-order and coordinates. Making a frame a group would force members out of their layers, change their z-positions when they enter or leave, and make "drop into frame" rewrite every member's coordinates. A membership list keeps the frame a lightweight organizer, and it maps directly to "export this frame".

## Approval needed

1. Membership by centre point on drop.
2. No clipping in the MVP.
3. No nesting.
