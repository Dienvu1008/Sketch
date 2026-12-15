# ADR-0013: Image assets

- Status: **Proposed. Needs owner approval before S4-3 implements it.**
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

## Approval needed

1. SKCH container version 2 with typed blocks.
2. The default size limits.
3. Dropping unreferenced embedded assets at save time.
