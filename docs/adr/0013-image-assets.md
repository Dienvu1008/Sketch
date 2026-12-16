# ADR-0013: Image assets

- Status: **Accepted for the standalone editor (S4-3).** The verification list passes in automated Windows tests (see the S4-3 section at the end). It was approved in principle by the owner in the S4-2 review. Android and the LifeFlow host store are unverified.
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

## S4-3 implementation and verification (Windows evidence)

Status after S4-3: **Accepted for the standalone editor**, with every verification item below passing in automated tests on Windows. Android behavior, real camera photos and the host-store integration in LifeFlow are not verified.

What was built:
- `AssetRef` carries id (`sha256:<hex>`), MIME type, pixel size, SHA-256 and byte length.
- The document's asset store (`SketchDocument.assets`) holds bytes and a status (ok, missing, damaged). It is not part of the scene, so undo and redo never touch it.
- **SKCH container version 2** has typed blocks (samples, asset). It is written only when assets exist; documents without images are still version 1, byte for byte. In version 2 the trailing CRC covers header, structure and block table, and every block has its own CRC, so a damaged asset block does not stop a document from opening. The structure lists assets in a manifest (`assets: [{id, mime, pixelSize, byteLength, sha256, storage, block | hostKey, status?}]`). Image bytes never enter the JSON.
- `importImage` checks magic bytes, reads the header size (PNG, JPEG, GIF, WebP) and enforces the limits (25 MB, 8192 px per side; provisional). `verifyAsset` checks hash, length, type and header on every load. `assetDiagnostics` lists every problem with the images that use it.
- `encodeDocumentBinaryWithReport` returns what happened to each asset: embedded, carried damaged, missing, dropped, external. `lossy` tells a host to ask before overwriting; the example app does.
- `AssetSource` is the host-store interface. `embedAssets: false` writes references and host keys only.
- Flutter `AssetImageCache` decodes asynchronously, once per asset, at most 2048 px on the longer side (so at most 16 MB per image), within a 192 MB LRU budget. Missing, damaged and undecodable assets get labelled placeholders.

Verification items (tests in `sketch_engine/test/assets_test.dart` and `sketch_flutter/test/editor_images_frames_test.dart`):

| Item | Result |
|---|---|
| Asset round trip | bytes, hash and metadata identical after SKCH save and reopen; re-encoding gives identical bytes |
| Duplicates | the same image twice gives one block and one store entry; deleting one reference keeps the asset |
| Corrupt and missing | a flipped byte in an asset block: the document opens, no element is removed, the asset is damaged with its bytes kept, and re-saving carries those bytes through unchanged (report `carriedDamaged`, `lossy`). Swapped blocks with valid CRCs are caught by the content hash. A missing asset keeps its manifest entry through save and reopen. Damage to the header, structure or table still refuses the file. |
| Large images and memory | import limits enforced; decode bounded to 2048 px (a 3000 x 600 image decodes to 1024 x 205 with a 1024 limit in the test); LRU eviction measured; original bytes untouched |
| Undo and redo | delete then undo keeps the asset; save after undo embeds it; save after delete drops it |
| Save and reopen | through the editor: the image comes back with identical bytes and draws again |
| Export and import portability | no paths in the file; a document read through a host store and saved standalone embeds the bytes and reopens elsewhere; SVG embeds verified images as `data:` URIs |

Storage measurements (`docs/sketch/results/s4-3-asset-bench-windows.txt`, pure Dart AOT, Windows):

| Assets | Import (type check + SHA-256) | Write | Read + verify | Container overhead |
|---|---|---|---|---|
| 1 x 1 MB | 9.4 ms | 3.3 ms | 11.4 ms | 1,725 bytes |
| 1 x 5 MB | 41 ms | 16 ms | 58 ms | 1,725 bytes |
| 1 x 25 MB | 211 ms | 77 ms | 272 ms | 1,729 bytes |
| 100 x 100 KB | 85 ms | 31 ms | 112 ms | 133 KB (1.3 %) |

Reading verifies every asset's SHA-256, which is most of the read time (about 125 MB/s). Reading with one damaged block took the same time and kept every element.

Open points:
- The limits are provisional.
- Unreferenced verified assets are dropped at save.
- No thumbnails, no crop editing, and no file picker in `sketch_flutter`: hosts pick files, and the example app reads an import folder or a path.
- Memory: the asset store keeps original bytes in memory for the whole session.
