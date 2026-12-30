# Combined parts, Alpha 7

## What was tested

- **Ave verum corpus** — The [demo project](../../../docs/Partsmith-Ave-Combined-Demo.zip) contains eight original instruments and two combinations. Editing Basso ed Organo updated both previews. Export All produced ten PDFs. The Voice + Bass preview and export matched pixel for pixel on both pages. Both combinations had eight systems across two pages.
- **Mozart K. 488** — The piano part still joins 39 silent bars. Alongside Violin I, it retained the opening piano context and eight separate rests of 5, 5, 6, 5, 4, 4, 5 and 5 bars.
- **Brahms Op. 67** — The 39-page scan from the October 4 reviewed project produced 31 pages of Violin I + Cello. All 151 pairs appeared in order, with no split across page turns.
- **Editor** — A private, inactive native window exercised the [checkbox sheet](../../../docs/images/combine-parts.png), including automatic naming, adding a third output, duplicate-name feedback and changing a duet to a trio.

Visual review covered both pages of each Mozart combination and pages 1, 16 and 31 of the Brahms duet. Original printed labels can appear beside added labels. Some crops retain neighboring fragments, especially on the scan. The checks establish grouping and output behavior. They do not certify every note or performance page turn.

## Repeat on macOS

Run from the repository root in a graphical session with Xcode available. The scanned-score export needs access to Core Image for the existing deskew corrections. An initial sandboxed run failed to render the first corrected page. The same test executable completed with access to the native rendering services.

| Command | Result |
| --- | --- |
| `bash tools/test_combined_parts.sh` | 57 checks passed |
| `bash tools/test_combined_parts_ui.sh` | 7 checks passed |
| `bash tools/test_shared_layout.sh` | 42 checks passed |
| `bash tools/test_layout_export.sh` | 7,157 layout assertions and 169 native crop and export checks passed |

## Archive

The Release build used all 37 Swift sources on each architecture. Both Intel and Apple Silicon target macOS 14.0. The extracted ZIP matched the original app's files and modes. Strict signature verification passed on both architectures before and after packaging. The build is ad hoc signed without notarization. See the [app and build input hashes](source-hashes.json) and [packaging record](publication.json).
