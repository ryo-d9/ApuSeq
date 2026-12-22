# Changelog

## 1.3.0

### Added
- Added FASTA import from files, with optional reverse complementation.
- Added a command to align two nucleotide reads by overlap.

### Changed
- Improved editing performance and sped up copying selections as FASTA.
- Improved Dark Mode contrast and refined identity coloring.
- Updated English and Japanese Help.

### Fixed
- Fixed unwanted trailing gaps when opening or editing alignments.
- Fixed loss of letter case and stop symbols in MAFFT results.
- Fixed an issue that allowed edits the current file format could not save.

## 1.2.2 - 2026-09-20

### Added
- Added support for macOS 27 Golden Gate.

### Changed
- Refined the inspector for clearer organization.

## 1.2.1 - 2026-08-26

### Added
- Integrated open source license notices into the About ApuSeq window.
- Localized Quick Look truncation messages in Japanese.

### Changed
- Improved Japanese localization across app menus, settings, dialogs, Help Book, and Quick Look.
- Updated inspector command localization and shortcut behavior.
- Refined terminology for sequence, alignment, genetic code, display order, and edit-mode warnings.

## 1.2.0 - 2026-08-24

### Added
- Added alignment printing.
- Added print font size setting.
- Added Help Book documentation for printing.

### Changed
- Made printing respect visible alignment panels.

## 1.1.0 - 2026-08-12

### Added
- Added sequence editing commands, including adding, deleting, renaming, sorting, and gap editing.
- Added sequence name search and navigation tools.
- Added reference, consensus, and identity panels with keyboard shortcuts.
- Added translation, reverse complement, and MAFFT-based alignment workflows.
- Added codon alignment for coding nucleotide FASTA files.

### Changed
- Improved alignment viewport layout, clipping, ruler sizing, and name column behavior.
- Improved disabled states for alignment menu commands.
- Hardened alignment parsing and Quick Look preview handling.

## 1.0.0 - 2026-08-06

### Added
- Initial release of ApuSeq as a lightweight macOS alignment viewer.
- Added support for FASTA, CLUSTAL, MUSCLE-style, and plain-text sequence files.
- Added Quick Look preview support for sequence alignment files.
