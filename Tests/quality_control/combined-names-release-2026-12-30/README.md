# Partsmith Alpha 8 review

## Bar numbers

- The native Inspector test used the Ave verum corpus project. **Manual** on a second instrument inherited 13, and **Apply to Whole System** respected exclusions, generated rests and page boundaries. **Selected Part** left the other instruments alone. Tab crossed a page break, Return moved to the next system, and **All Parts** identified mixed entries before editing. There were 26 UI checks including the combined-part editor.
- The document suite passed 220 checks with the source-header and movement options. It covers clearing a number without printing 1, preserving conflicting manual values, scoped edits, undo, redo, saving and reopening.
- The detection suite uses synthetic digital and raster systems beginning at 7, 13 and 19, including a missing middle number. It also checks 144, 150 and 153 on Mozart K. 488, page 17. An unrecognized or misplaced number can still need correction.
- The [alignment check](../../../tools/test_number_alignment.swift) assigns illustrative one-, two- and three-digit numbers to nine Brahms systems. At three margin sizes the numbers share a right edge, meet the detected staff centers within half a point and leave the original horizontal registration intact. The exported page was rendered and inspected. Original indents, scan drift and neighboring ink remain. The test numbers are examples, not a transcription.

## Movement boundaries and titles

The Brahms quartet check uses the IMSLP 09200 scan. It kept the Trio from page 17 system 2 through page 18 system 3, taking the header from page 1. Each of the four instruments received seven systems. A second extraction kept only the middle three systems on page 17. All eight PDFs opened and were inspected. The scan includes some adjacent notation and a small fragment near the header, so inspect crops before performance.

The review model passed 97 checks, including restoring a cut, editing an assignment between cuts and avoiding orphaned ending copies. The movement UI check covered dragging, page changes, reset, undo and a separate title page at 1024 × 680. These tests used local fixtures. The photographed Handel score was unavailable as a PDF.

## Layout and combinations

- The document window was exercised at 1280 × 800, 1280 × 720, 1024 × 680 and 900 × 600, including zoom and combined Preview. Restored frame checks used the available screen area. The system setting controls the macOS title-bar double-click action.
- The 66 combination checks include the Ave project, Mozart piano systems and a Brahms quartet pairing. New combinations omit added names by default. Original ink stays in the part.
- The 211 generated-rest checks include all nine Mozart exports. For four wind parts, six and three bars of silence join as nine bars starting at 144. Opting out restores separate starts at 144 and 150. The next printed system begins at 153.

## Reproduce on a Mac

Run from the repository root with Xcode installed and the local score fixtures present. The Vision and window tests require a Mac user session.

```sh
bash tools/test_score_document.sh --source-header --movement
bash tools/test_bar_detection.sh
bash tools/test_number_alignment.sh
bash tools/test_combined_parts_ui.sh
bash tools/test_combined_parts.sh
bash tools/test_window_layout.sh
bash tools/test_review_initialization.sh
bash tools/test_system_bar_ui.sh --movement
bash tools/test_generated_rests.sh
```

[Build inputs](source-hashes.json) · [Archive verification](publication.json) · [Release notes](../../../docs/releases/v0.1.0-alpha.8.md)
