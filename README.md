<p align="center">
  <img src="doc/design/app-icon.png" width="96" height="96" alt="">
</p>

# iDraftReed

**English** · [简体中文](README.zh-CN.md)

A native Markdown editor for macOS, built with Swift, AppKit and TextKit 2. Edit a formatted document, switch to its Markdown source in place, and save a plain UTF-8 file you can open in any editor.

![iDraftReed showing a document outline, an editable table and a Mermaid route diagram](doc/design/editor-en.png)

## What you can do

- **Write in place.** Edit headings, lists, links, code blocks and tables directly. Press Tab to move between cells or add a row at the end of a table.
- **Navigate a folder.** Open files in tabs, jump to a heading, browse the file tree or search filenames and text across Markdown files.
- **Read diagrams and equations offline.** Mermaid and MathJax ship with the app. Open a diagram to zoom in, or edit its source in the document.
- **Keep the original text.** The editor preserves a UTF-8 BOM and LF or CRLF line endings. Mixed LF/CRLF files keep their original bytes until you edit and save them, then use the first line ending throughout.
- **Share a copy.** Export PDF, HTML or Markdown from **File → Export**. The interface is available in English and Simplified Chinese.

## Build and run

The app targets **macOS 14 or later**. Use a recent Xcode or Command Line Tools installation with Swift and Make. The package uses Swift tools 5.10 and has no external Swift package dependencies.

From the repository root, build a Release app and try the included sample without installing it.

```sh
make package
open -a "$PWD/.build/iDraftReed.app" "$PWD/doc/markdown-tests/markdown-samples.md"
```

| Command | Result |
| --- | --- |
| `make package` | Builds and signs `.build/iDraftReed.app` locally. |
| `make app` | Builds and installs or updates `/Applications/iDraftReed.app`. |
| `make run` | Installs the app and opens the installed copy. |
| `make check` | Packages the app, verifies its resources and signature, and runs offline regression tests. |

To open a folder from Terminal, run `./Scripts/idraftreed doc/markdown-tests`. The launcher prefers the copy in `/Applications` and falls back to the local build.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Switch between formatted text and source | ⌥⌘S |
| Toggle the sidebar | ⇧⌘0 |
| Show the outline, document list or file tree | ⇧⌘1 / ⇧⌘2 / ⇧⌘3 |
| Search in the current folder | ⇧⌘F |
| Open a new tab | ⌘T |

## Development

[GitHub Actions](.github/workflows/ci.yml) runs `make check` on macOS for pushes to `main`, pull requests and manual runs. Successful runs provide a ZIP and a SHA-256 checksum for seven days. These test builds use an ad hoc signature and have not been notarized.

The [documentation index](doc/README.md) links to the design notes, test instructions and measurements, mostly in Chinese. The [full CommonMark and GFM checks](doc/markdown-tests/standard-conformance.md) and [interactive performance tests](doc/performance/README.md) run separately from CI.

Bundled components include [Mermaid](Resources/Mermaid/LICENSE) and its [third-party notices](Resources/Mermaid/THIRD_PARTY_NOTICES), [MathJax](Resources/Math/MathJax-LICENSE), [mhchemparser](Resources/Math/mhchemparser-LICENSE) and [emoji data](Resources/Emoji/LICENSE).
