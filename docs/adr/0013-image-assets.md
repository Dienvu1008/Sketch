# ADR-0013: Image assets

- Status: **Approved in principle by the owner (S4-2 review). Accepted only after the S4-3 verification list below passes.**
- Evidence: `sketch_engine/lib/src/sha256.dart` (FIPS 180-4 test vectors pass, about 125 MB/s AOT; `docs/sketch/results/hash_bench.txt`), `sniffImageMime`; existing `AssetRef` and `ImageElement`; SKCH block design (ADR-0005)

## Model

`AssetRef` (persisted inside the element):

| Field | Meaning |
|---|---|
| `id` | `sha256:<64 hex>`: content address of the original bytes. Stable, globally unique, and the same for the same image everywhere. Never a file path. |
| `mimeType` | sniffed from the bytes (`image/png`, `image/jpeg`, `image/webp`, `image/gif`); declared types are not trusted |
| `pixelWidth`, `pixelHeight` | read from the image header on import |
| `byteLength` | size of the original bytes (new) |
| `sha256` | equal to the hex in `id`; kept as a separate field for clarity and validation |

No image bytes, base64 or thumbnails go into the scene JSON. Thumbnails are optional and deferred, because no measured need exists.

## Storage: both, behind one interface

- **Inside SKCH (portable documents, the standalone app):** a new block kind, *asset*, alongside sample blocks. The structure gains `assets: [{id, mime, byteLength, pixelSize, block}]`. Each asset is stored **once** however many elements refer to it (deduplicated by hash). This needs a typed block table, so it is SKCH container version 2. Readers keep reading version 1; the format is not frozen (ADR-0005), so this is allowed.
- **Outside SKCH (LifeFlow later):** the container is written with `embedAssets: false`, so asset blocks are left out and only the references stay. The host stores bytes in its own attachment store (content-addressed, encrypted, workspace-scoped) and resolves them by `id`.
- **Engine interface:** `AssetSource { Uint8List? bytesFor(AssetRef) }`, pure Dart. File picking, file access, decoding and size limits live in the Flutter or application adapter.

## Integrity and failure handling

| Case | Behavior |
|---|---|
| Import of a file with unknown magic bytes | refused with a message; nothing added |
| Import over the size limits (default 25 MB file, 8192 x 8192 pixels, both configurable in the adapter) | refused, or downsampled for display only, with a notice. The original is never silently altered. |
| Asset block whose SHA-256 differs from its id | the image is treated as missing (placeholder + warning); the element keeps its reference; the rest of the document loads |
| Missing bytes (not embedded, not in the host store) | placeholder box with a warning in the editor, PNG and SVG; the reference is kept, so restoring the bytes restores the image |
| Several elements, one image | one asset block, many references |
| Element deleted | the asset stays while any element still refers to it; unreferenced assets are dropped at the next save (in standalone SKCH), never by the engine on its own |

Hashing costs about 8 ms per MB (SHA-256, pure Dart), so a 5 MB photo takes about 40 ms. It is paid at import and when an embedded block is verified on read.

## Export

PNG draws decoded images. SVG embeds them as `data:` URIs when the host resolves bytes, and otherwise draws a placeholder and warns (this already exists). Crop is applied in PNG; in SVG it is reported as a limitation (existing warning) until it is implemented with `<clipPath>`.

## Owner decisions (S4-2 review)

Approved, with these requirements added to the design above:

- **AssetReference** carries at least the asset id, content hash, MIME type, pixel dimensions, byte length, and a storage reference or block identity. In SKCH that is the asset block's index in the typed block table; in host-store mode it is an opaque host key, never an absolute or machine-specific path.
- **Image bytes stay out of the JSON structure.** They live in independently addressable asset blocks in the SKCH container (container version 2).
- **Deduplication** is by content hash within a document: one block per distinct image.
- **Portability:** a standalone Sketch document must be complete. Exporting and importing a document must keep every referenced asset. A document written with `embedAssets: false` is marked as not standalone, and an export for sharing must embed the assets.
- **Missing or damaged assets never delete content.** The `ImageElement` keeps its reference. The editor, PNG and SVG show a clear placeholder, and diagnostics name the asset id and the reason (missing, hash mismatch, undecodable, over limits). Unrelated content loads normally.
- **No destructive overwrite.** When a loaded document has an asset whose bytes cannot be resolved, saving must not silently produce a file without it:
  - A damaged block whose bytes were read is carried through byte for byte under its original id, so the damage is not made worse.
  - A missing asset keeps its reference and its manifest entry.
  - The save reports the unresolved assets. A host that would lose bytes it once had (for example, saving over a file whose asset block could not be read) must ask the user before overwriting.
  - Unreferenced assets are dropped at save only when they are not unresolved.
- **Engine and adapters:** decoding, file picking and platform file access stay outside `sketch_engine`. The engine sees bytes through `AssetSource` only.

## Verification required before acceptance (S4-3)

1. Asset round trip through SKCH: bytes, hash and metadata are identical after save and reopen.
2. Duplicate handling: the same image inserted twice gives one block and two references. Deleting one reference keeps the block.
3. Corrupt and missing assets: hash mismatch, truncated block and absent bytes each show a placeholder and a diagnostic, lose no other content, and survive a resave per the no-destructive-overwrite rules.
4. Large images and memory bounds: the 25 MB and 8192 px limits are enforced at import. Decoded display images are bounded, with downsampling for display only, measured.
5. Undo and redo of insert, delete, move and resize.
6. Save and reopen in both embedded and host-store modes.
7. Export and import portability: a document exported with embedded assets opens on another machine (in another directory) with all images.
