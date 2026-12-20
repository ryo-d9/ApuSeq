# ApuSeq

**ApuSeq** (Alignment Preview Utility for Sequences) is a sequence alignment viewer and editor for macOS, designed for fast viewing and editing with a simple interface.

- **Requirement**: macOS Tahoe 26 or later
- **Languages**: English and Japanese
- **Distribution**: [Mac App Store](https://apps.apple.com/app/apuseq/id6794863866)

## Features
ApuSeq currently supports FASTA, CLUSTAL, CLUSTAL W, MUSCLE, and plain text sequence alignment files.

- **Common features**
  - Reference, Consensus, and Identity panels
  - Background coloring modes: None, Residue, Minority, Ref Mismatch, and Identity
  - Copy Sequence and Copy as FASTA from the context menu
  - Nucleotide translation with selectable genetic codes
  - Reverse complement generation for nucleotide alignments
  - Gapless overlap alignment for two nucleotide reads
  - Bundled MAFFT 7.526 alignment with automatic strategy selection, preserving residue case and stop symbols (`*`)
  - Codon alignment for coding FASTA sequences
  - Quick Look preview extension with lightweight residue coloring
- **View mode**
  - Display ordering: Original, Name, and UPGMA
- **Edit mode**
  - Column selection and multi-range editing
  - Adding, renaming, and deleting sequences, including FASTA input from the clipboard or one or more files
  - Adding FASTA files as reverse complements
  - Insert Gap Column, Remove All-Gap Columns, Trim Trailing Gaps, and Sort Sequences commands, treating `-` and `.` as gaps where applicable
  - MAFFT alignment for selected columns

## Viewing Behavior

Background coloring can be changed from the footer or View > Background Color.

- Minority colors: residues differ from the column majority
- Reference coloring: residues that differ from the selected reference sequence (appears after a reference is selected)
- Identity coloring: columns are shown at three levels. Change the threshold in Settings > General.

## Editing Behavior

Changes in edit mode are autosaved. Use File > Revert To to restore an earlier version.

- Files with rows of different lengths open with their original lengths. Editing an alignment that starts with two or more equal-length rows keeps the rows the same length. Insertions reuse untouched trailing `-` gaps before extending the alignment, and deletions remove newly all-gap trailing columns.
- Insert gap columns with Edit > Insert Gap Column, remove all-gap columns with Alignment > Remove All-Gap Columns, and trim individual row ends with Alignment > Trim Trailing Gaps.
- Add FASTA records with Edit > Add FASTA > From Clipboard or From Files. Use From Reverse-Complemented Files to reverse-complement nucleotide records while adding them.
- Sort sequences by name or UPGMA (3–300 sequences).
- Reverse Complement, Translation, and Align with MAFFT create new FASTA documents.
- Alignment > Align Two Reads by Overlap positions exactly two nucleotide reads by their shared overlap in a new FASTA document without using MAFFT or introducing internal gaps.
- Selected columns can be realigned independently using MAFFT.
- Coding nucleotide FASTA sequences can be translated, aligned as amino acids with MAFFT, and mapped back to nucleotide codons with Alignment > Align with MAFFT > Codon Alignment.

## Quick Look

The Quick Look extension provides a compact HTML preview for supported alignment files. Previews are intentionally limited in size so Finder remains responsive.

## Project Structure

- `ApuSeq/App` - app entry point, document type, commands, settings, and the main SwiftUI document view
- `ApuSeq/Core` - alignment model, parsing, rendering, analysis, and MAFFT integration
- `ApuSeq/Viewer` - SwiftUI panels and TextKit 2 alignment editor
- `ApuSeq/ApuSeqHelp.help` - bundled Apple Help Book
- `ApuSeq/ApuSeqQuickLookExtension` - Quick Look preview extension
- `SampleData` - small synthetic alignments for review and manual testing
- `Vendor/MAFFT` - bundled MAFFT files and MAFFT license notice
- `Scripts` - build helper scripts and file lists for bundled tools
- `Signing` - helper entitlements used when signing bundled command-line tools
- `ApuSeqIcon.icon` - Icon Composer app icon

## Development
  - macOS 26.6
  - Xcode 26.6

## Build

1. Open `ApuSeq.xcodeproj` in Xcode.
2. Select the `ApuSeq` scheme.
3. Build and run with `⌘R`.

For Quick Look development, use the `ApuSeqQuickLookExtension` target and install the built app so macOS can discover the extension.

## License

ApuSeq is released under the MIT License. See `LICENSE` for details.

The following materials are not covered by the MIT License unless explicitly stated otherwise:

- Screenshots, App Store images, icons, and other branding or promotional assets.

Documentation screenshots may use alignments derived from public NCBI sequence records. See `SampleData/README.md` for accession numbers and source information.

MAFFT 7.526 (2024/Apr/26) is bundled under its BSD-style license. See `Vendor/MAFFT/LICENSE-MAFFT.txt` or the About ApuSeq window in the app.
