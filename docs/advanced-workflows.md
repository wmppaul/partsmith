# Advanced Partsmith workflows

Start with the illustrated [Getting Started guide](getting-started.md) for opening a score, running Auto Extract and exporting your first parts. These instructions describe the downloadable Alpha 8 app.

Partsmith preserves the source's printed notation. Before using a part in rehearsal or performance, compare its pages with the full score: check the instrument, every measure, notes, lyrics and directions. Clean-looking crops alone do not establish a complete part.

## Extract one movement

Suppose the movement starts partway down page 6 and ends halfway through page 9. The title and composer are on page 1.

1. In **Auto Extract → Selected Pages**, choose pages 6–9. Leave page 1 out. Use the PDF page numbers shown in Partsmith.
2. Set up the instruments in the order they appear in the movement. Pick the printed names on the score or enter them yourself.
3. Under **Printed score header**, enable **Find the printed title and composer automatically**. Choose **Header page → Page 1**. If the project already has a header, Partsmith keeps it. Use **Adjust Header on Score** to edit that selection.
4. Run **Auto**. On page 6, turn on **Keep Out** and drag from the first unwanted staff through the last staff of the preceding movement. The skipped rows turn grey across the page. On page 9, grey out the staves below the movement. Both cuts can be on the same page.
5. To make an exact cut, use **Start** and **End** to choose the first and last numbered staves to **keep**. For example, if the first system has four unwanted staves, set **Start** to 5. Click a grey staff in **Keep Out** or drag from grey to restore rows. The undo arrow reverses the last change on that page. **Reset** restores that page’s original staves.
6. Check the surviving systems and title preview, then choose **Add Parts**. Use **Adjust on Score** to remove an unwanted movement subtitle from the header crop. If detection misses the header, use **Select Header on Score**. In Preview, inspect the first and last systems of each part.

![Keep Out in Auto Extract review. Grey rows 1–6 are skipped. Start is 7 and End is 18, leaving twelve staves to assign.](images/keep-out.png)

Keep Out applies across all instruments in the review. Skipped music contributes no systems or counted rests. The original PDF stays intact. **Reset** also restores the assignments the page had before the first cut. Check any first and second endings near a cut. Partsmith can omit both copied markings if their system numbers change.

For a player who is silent during music you want to keep, use [Assign Instruments](#scores-that-hide-silent-instruments). If a movement starts inside a measure or halfway along a staff, this tool cannot split the line horizontally.

## Add unnamed or repeated instruments

In **Auto Extract**, choose **Select Instrument Names on Score**, or **Add Names from Score** if your list already has entries.

- **A label is incomplete:** drag a box around the whole label, including an instrument number such as `1.` or `II`. Drag its green corner handles to reread a different area. You can also correct the name in the setup list.
- **No name is printed:** drag a box in the blank area beside that staff. When no name is recognized, a name field appears in the bar below the score. Type the instrument's name, choose its staff count and press **Add Instrument** or Return. **Cancel** discards that pending box.
- **Two staves have the same name:** make a separate selection for each instrument. Separate boxes produce separate parts with unique names. Do not select the same label again to create another instrument.

Work from top to bottom within one complete system, then choose **Done — Back to Auto Extract**. Check the resulting order and names. Use **More → Replace List from Score** if you want to rebuild the entire list.

![An empty name selection opens a typed-name field, staff count and Add Instrument button](images/getting-started/10-manual-name.png)

This example shows a pending name in the blank margin of a continuation system. During initial setup, add each instrument once; if you already selected its printed name in an earlier system, you do not need to add it again.

The name boxes identify instrument entries; they do not select the staff crops. Staff counts and assignments are checked separately during Auto. You can also enter the list directly with **Add Instrument** in setup.

## Piano, vocal parts and divided staves

Give a piano grand staff **2 staves** in the instrument list. Those two staves belong to one part and one system. A score with separate violin instruments normally has one entry and **1 staff** for each violin, rather than one two-staff violin part.

Enable **Lyrics** for each vocal part. After extraction, check all verses, syllables, shared lyric lines and footnotes. If lyrics or detached directions need more room, open **Crop Context — Padding and Source Margins** in Auto setup. Increase **Below all parts**, or enable **Custom padding for…** for only the relevant instrument. Padding is measured in staff spaces.

Use **Compact — follow notation** for a starting crop that follows nearby ink. **Fixed padding** uses the chosen distances consistently and can retain more neighboring notation. Either mode needs source comparison where ink overlaps.

For a temporary split or divided section, use the per-system staff counts in **Assign Instruments** described below.

## Scores that hide silent instruments

Use this workflow when different systems contain different instruments. For example, a concerto may switch from a full ensemble to piano alone. Assigning every detected staff by a repeating fixed order can put music in the wrong parts.

1. In Auto setup, include every instrument needed for the score. Enable **Instrument layout changes between systems**, then run **Auto**.
2. Choose **Assign Instruments** in the review, or **Assign Instruments on Enlarged Score**. Move or resize the Auto window and use **Fit Width** or the zoom buttons to see the staff group clearly.
3. Drag across **every printed staff in one complete system**. The staves highlight as you drag. Click individual staves to adjust the selection; Shift-click or Shift-drag adds staves. Use **Clear** to start the selection again.
4. Under **Instruments printed in this system**, check only the instruments actually present, in score order. Set each one's printed staff count. The selected total must agree with **staves expected**.
5. Check **Page N · System N**. System numbers restart on each source page. Enter **First bar** if known; it is optional. Check or enter **Bars in system**, then choose **Assign System**.
6. Repeat for each layout or unresolved system. Returning to an assigned system recalls its instruments, counts and optional first bar. **Load** restores the selected system's saved assignment too.

![Select a system's staves and use the page, system, instrument and bar-count controls](images/getting-started/09-assign-system.png)

This screenshot uses the fixed Brahms quartet to demonstrate the assignment controls. For a score with changing instrumentation, select its actual system and check only the instruments printed there.

Partsmith suggests **Bars in system** from clear, shared printed barlines when possible. A piano grand staff counts measures once. A single selected staff, unclear scans or disconnected barlines may require a manual count. Pickups and measures split across systems need musical checking: printed compartments are not always whole bars.

Unchecked instruments receive that many bars of inserted rest. Confirm they are actually silent, and retain any tempo, meter or rehearsal change at its proper measure. A count entered for one system is not a valid substitute for checking another.

### Reuse an assigned layout

After assigning one example of a layout, expand **Reuse Assigned Layouts** and choose **Find Similar Systems**. Use **Show** to inspect each proposal on the score. Select the correct proposals, check their individual bar counts and choose **Use Selected Layouts**.

Two systems with the same number of staves can still contain different instruments. Check identities as well as geometry. Suggestions help with repeated layouts; unresolved systems still need assignment.

## Clean overlapping crops in the part view

1. Add the parts, select an instrument in the sidebar and switch to **Preview**.
2. Click a system. Drag its blue top or bottom handle to trim extra staff fragments. Release to apply; Escape cancels the drag.
3. Compare the changed crop with **Source**, including the ink just outside each edge. Preserve the intended notes, ledger lines, slurs, dynamics, lyrics and directions. Undo restores the previous crop.
4. If something is missing, select the system and use **Expand Crop** in the Inspector. **Extra context** sets how many source points to add on each side; repeat if needed, then check again.

![A selected Brahms violin system with blue crop handles and Expand Crop in the Inspector](images/getting-started/07-preview-crop.png)

The selected system exposes its crop handles in Preview. Neighboring fragments are visible in this example; check the full score before trimming them.

Preview, Source, the saved project and exported PDF use the same crop. If a strip is compressed as a multi-bar rest, choose **Restore Original Crop** before refining it.

Keep neighboring ink when removing it could remove target notation. A top or bottom crop cannot separate notes that physically overlap. **Whiteout Areas** can hide a spatially separate fragment, but their boundaries are entered numerically. Check that no intended ink crosses the area; **Delete Area** restores the source ink. Crop or page-alignment changes require checking existing whiteouts again.

For horizontal source trims, use **Trim left margin** and **Trim right margin** in Auto setup. Check clefs, instrument labels, signatures, ending barlines and directions before trimming. Direct Preview handles adjust the top and bottom edges.

## Enlarge the music and choose page turns

Select a part in Preview and use **Score Layout** in the Inspector.

| Control | What to expect |
| --- | --- |
| **Scale** | Applies the requested enlargement, including above 1.00×. **Fits Within Margins** is guidance; exceeding it can put notation beyond the paper edge. Inspect the right and left edges in Preview and the exported PDF. |
| **Side Margins** | Changes the output page's available width. New projects start at 18 pt. This is separate from trimming the source image. |
| **System Gap** | Sets the actual space between systems, from 4 to 200 pt. Larger gaps can add pages. |
| **Use Consistent Scale** | Keeps relative source sizes and horizontal alignment within the part. Leave it enabled when neighboring source systems should remain aligned. |
| **Balance Page Fill** | Redistributes complete systems across pages while preserving the selected gap. It does not read the music to choose page turns. |

Sliders update the Preview after you release them. Large PDFs can take time to redraw; wait for **Updating preview…** to finish before judging the result.

**Scale**, **System Gap** and **Side Margins** are shared across parts by default. Enable **Customize This Part** for an exception; turn it off to resume the shared settings. **Use These Settings for All Parts** applies the selected part's layout across the score and clears local overrides. Page balancing and consistent scale remain per-part choices.

For a movement or a better turn, click its first system and enable **Start on New Page** under **Selected Band**. An **Editorial Label** can add a movement title or a clearly transcribed direction above that system. Inspect the page before and after each turn for a usable resting opportunity.

## Show system-start bar numbers

### Number a whole part

1. Select an instrument and a staff. In the Inspector, under **Bar Number**, click **Review Bar Numbers…**.
2. Keep **Selected Part** to number one instrument across all pages. This is useful when the top staff already has printed numbers. Choose **All Parts** to edit the included staves of each identified system together.
3. Click **Set All Bar Numbers to Manual**. This keeps existing manual entries, uses matching manual numbers where possible, and leaves unknowns blank. Check any numbers carried over from Auto. **Mixed** means the staves have different entries. Type a number to replace them together or leave the row alone to preserve those differences.
4. Enter the first bar of each system, for example **7**, **13**, **19**. Tab or Return moves to the next field and shows that staff on the source page. Clear the field to leave the original music without an added number. Click **Done** to return to the Inspector.

| Selected Part | All Parts |
| --- | --- |
| <img src="images/bar-review-selected.png" width="300" alt="Alto with example numbers on two pages and the next field ready for entry."> | <img src="images/bar-review-all.png" width="300" alt="All Parts shows Mixed on the two systems where instruments have different entries."> |

Preview and PDF export use a shared right-aligned number column. New detections place each number beside the staff center. Older or hand-drawn crops use the crop center. If you enlarge a single part beyond its available width, Partsmith can put the numbers above the music throughout that part.

### Correct one system

During **Assign a System**, enter **First bar** to print that number on the assigned parts, then click **Assign System**. For example, a system that starts at bar 37 and spans six measures takes **First bar** 37 and **Bars in system** 6. The second field determines the duration of inserted rests. Check the next system yourself, especially around pickups, repeats and split measures.

After **Add Parts**, select an individual band and find **Bar Number** in the Inspector.

- **Auto** looks for a printed number at the start of the system. Check its confidence and use **Refresh Auto Detection** to retry. **Output Order → Refresh Auto** refreshes bands already set to Auto for that part.
- **Manual** prints the value you enter in Preview and the exported PDF. When another staff in this system already has a manual value, Partsmith offers it here. A staff with its own hidden manual edit keeps that edit when you switch back.
- **Hidden** leaves off the added number. This is the default for Auto Extract bands without an assigned first bar. Numbers already printed inside the source crop remain visible.

For example, if Auto reads 19 where the score says 13, select **Violini → Bar Number → Manual** and enter **13**. Select the Viola staff in the same system and choose **Manual**. It starts at **13** and you can edit it independently.

To set every included part at once, click **Apply to Whole System** after entering 13. This replaces other manual values in that system, including the start numbers of inserted rests. One **Undo** restores the earlier settings. This button appears on included bands with a known system from Auto Extract. For older or hand-drawn crops, check each prefilled number because Partsmith estimates which neighboring staves belong together.

Inserted rests support Manual and Hidden. Start each new system with its own number. Partsmith does not generate a continuous bar sequence for an entire movement.

## Printed title and shared directions

Leave **Find the printed title and composer automatically** enabled in Auto setup to suggest a header above the first music system. **Header page** also accepts a separate cover or earlier music page. Check its preview before **Add Parts**. Use **Adjust on Score** to resize the selection, or turn off **Use Printed Header**. If no header is found, choose **Select Header on Score**.

After extraction, the Inspector's **Header → Source Header → Edit** lets you select the printed header manually. Drag the rectangle or its corner handles and choose **Save**. The selection is shared by the parts. Choose **Typed** for an editable title and subtitle instead; **Show Title Block** and **Show Part Name In Header** control their visibility.

**Copy detected tempos, repeats and paired endings (experimental)** can help with shared directions when instrumentation is consistent. In Auto review, dashed purple boxes identify copies; select a listed copy to locate it and use **Remove Copy** if unwanted. After adding, a selected system's **Shared Score Markings → Remove** also removes a copied marking.

Compare the original for missing rehearsal letters, meter changes, repeats, endings and other shared instructions. If a needed direction is just outside a crop, retain it by expanding the crop. For a simple missing text direction at the start of a system, use an accurately transcribed **Editorial Label**. A label appears above the system; it cannot position a direction at an interior measure. The app does not currently provide a general drawing tool for adding arbitrary new source-marking copies.

## Combine full-bar rests

Keep **Count and compress full-bar rests automatically** enabled in Auto setup to check newly added strips. For an existing part, choose **Find & Compress Rests**. For one selected strip, open **Multi-bar Rest → Count & Compress This Strip**.

Eligible complete strips become counted rests, with printed opening and ending context retained. Piano grand staffs can compress when both hands have matching whole-bar rests and barlines. Consecutive confirmed rests join by default, including a compressed opening followed by inserted rests for omitted instruments.

Directions, changed printed context, repeats, page breaks and gaps in the source can keep rests separate. Mixed playing/resting systems and uncertain ink remain as original notation. A skipped compression is a reason to inspect the source, not a reason to force a count.

- **Keep inserted rests separate:** select the later inserted rest, uncheck **Join with previous rest** and choose **Update Rest**. The same option is available for manually counted replacements without printed source context.
- **Count a reviewed exception:** open **Set Count Manually**, enter **Bars of rest** and choose **Replace with Rest** or **Update Rest**. Use this only for whole resting bars without interior changes, cues, repeats or fermatas that need preserving.
- **Recover the notation:** choose **Restore Original Crop** on a compressed source strip, or Undo. Inserted rests for an absent instrument have no printed source crop; correct their **Bars of rest** and choose **Update Rest**.

Recheck every rest count and the following entrance against the full score. Compression cannot recover notes already removed by an incorrect crop.

## Combine instruments in one part

Use this for a rehearsal part with two or more instruments reading the same measures together. You can use the same bass line in **Voice + Bass** and **Violin + Bass**.

1. Give each instrument at least one included crop. Select the first instrument in the sidebar and click **Combine Parts…** below **New Part**. The current instrument starts checked.
2. Check the other instruments. Their staves appear in list order, one group per system. Keep the suggested name or type your own.
3. Click **Create Combined Part**. Preview opens the result. Repeat to create another combination, then save the project.
4. Choose **Export PDF** for this combination alone or **File → Export All…** for every individual and combined part.

<img src="images/combine-parts.png" alt="Combine Parts with Soprano and Basso ed Organo checked and a suggested name" width="510">

New combinations start without added instrument names or a combined name above the music. To enable either, select the combination and use **Inspector → Header → Show Names Beside Staves** or **Show Combined Name in Header**. The combination name still identifies the sidebar entry and PDF file. Names printed in the original score remain in the crops.

Select an entry under **Combined Parts** and choose **Edit…** in Preview to change its name or players. To adjust the music, open the original instrument and edit its crop. Every combination that uses it updates too. To change spacing for just the combination, turn on **Customize This Part** in its Inspector. Deleting a combined part leaves the instruments intact.

Partsmith keeps each group together at page turns. Any member's explicit page break starts a new page for the group. A long piano rest is shown one system at a time so the pianist can follow another player's entries. The individual piano part can still join those rests.

For manual crops, check that each instrument has a band for every system on the page, in top-to-bottom order. Exclude a band to hide it while keeping its place. If a player drops out of the score, use [system assignment](#scores-that-hide-silent-instruments) to add counted rests. Combining parts alone cannot infer silence.

## Save, reopen and export

Use **File → Save** or Command-S to save an editable `.partsmithproject`. It contains the embedded source PDF, assignments, crops and settings. Reopen that project to continue editing; opening an exported part PDF does not restore the project.

**Export PDF** in Preview exports the selected part. Switch to **Source** and choose **Export All**, or use **File → Export All…**, to write one PDF per part. Choose a destination; Partsmith creates an export folder inside it. Exporting PDFs is separate from saving the editable project. Check the actual exported PDFs for page-edge clipping, missing notation, rest counts and page turns before sharing them.

## Troubleshooting

| What you see | What to try |
| --- | --- |
| macOS blocks the downloaded app | After trying to open it, use **System Settings → Privacy & Security → Open Anyway**. The alpha supports Apple Silicon and Intel on macOS 14 or later and is not notarized. |
| Names are missing or misread | Drag a complete label, correct its setup entry, or drag an empty box beside an unnamed staff and type its name. Finish or cancel a pending name before choosing Done. |
| No staves detected on a music page | Inspect its orientation and staff lines. Align the page and rerun Auto. **View Skipped Pages** lets you check automatically skipped pages; **Restore Page** brings an excluded page back for correction. |
| Deskew is unavailable in Auto setup | Existing crops or a header can disable that setup action. In **Source**, use **Rectification → Auto Rectify Page**, **Auto Rectify All**, or **Manual**. Manual lets you drag four page corners and finish with **Done**. Recheck crops, header and whiteouts afterward. |
| **Add Parts** is unavailable | Read the review's unresolved message. Correct staff assignments, required counts for absent instruments or conflicting populated part names. Blank pages do not require an acknowledgement box. |
| Too much neighboring music remains | Refine each crop in Preview. Preserve target notation; overlapping ink may need to remain. Increase crop context if target marks were missed. |
| Enlarging music cuts off its edge | Reduce **Scale** or **Side Margins**, inspect source trims and check the exported PDF. A width warning does not reduce your chosen scale automatically. |
| A rest strip stays uncompressed | Check for playing notes, internal instructions, unclear barlines or neighboring ink. Keep the original, or use a reviewed manual count where appropriate. |

See [Known Limitations](../KNOWN_LIMITATIONS.md) for recognition boundaries and [the extraction workflow](../EXTRACTION_WORKFLOW.md) for detailed review guidance, example outputs and reproducible checks.
