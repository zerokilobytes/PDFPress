<p align="center">
  <img src="docs/icon.png" width="128" alt="PDF Press icon">
</p>

<h1 align="center">PDF Press</h1>

<p align="center">
  A free PDF toolbox for the Mac: merge anything into one PDF, compress, split, convert, sign, protect and more.<br>
  Everything runs on your Mac. Your files are never uploaded.
</p>

<p align="center">
  <img src="docs/1-home.png" width="820" alt="PDF Press home screen with all tools">
</p>

## Tools

| | |
|---|---|
| **Merge & Organize** | **Merge Anything to PDF** (Word, PowerPoint, Excel, pictures, e-books, web pages and PDFs in one go), Merge PDF, Split PDF, Organize Pages |
| **Compress & Repair** | Compress PDF, Repair PDF, Recognize Text (OCR), PDF to PDF/A |
| **Convert to PDF** | Word, PowerPoint, Excel, Images, E-book (EPUB, MOBI, AZW, AZW3, FB2, LIT and more, and CBZ or CBR comics), Web Page |
| **Convert from PDF** | Word, PowerPoint, Excel, Images, Text, Markdown |
| **Edit Pages** | Rotate, Page Numbers, Watermark, Crop, Sign |
| **Security** | Protect (AES-256), Unlock (with the password), Redact |

Pick a tool, drop files in, choose the settings, and click the button. You can also drop files straight onto a tool's card, or onto the Dock icon.

| Merge anything | Choose the quality |
|---|---|
| ![Merging four kinds of files](docs/2-merge.png) | ![Compression choices](docs/3-compress.png) |
| **See it before you save** | **Work with pages** |
| ![Watermark with live preview](docs/5-watermark.png) | ![Reordering pages](docs/6-organize.png) |

### Good to know

- **Quality is your choice.** Compress has four levels, custom resolution and quality sliders, and **Fit a size limit**, which uses the best quality that stays under the size you set. If a file can't get smaller, you get it back unchanged. Merge has the same levels.
- **Smart Sort** puts files in course order when you merge: it reads "Week 3", "Module 1" or "Lecture 2" from the first page or the file name.
- **List, Grid or Pages.** See your files as a list or as picture cards, and drag them into order. When merging, **Pages** shows every page of every file, so you can move, rotate or delete single pages before you merge. The **+** card adds more files.
- **Bookmarks.** A merged PDF gets a bookmark for each file, with that file's own bookmarks underneath.
- **Your originals are never changed.** Results go in a folder named after the tool, next to your files, such as `Compressed/` or `Merged/`. Running a tool again replaces its earlier result there.
- **Continue With** passes the result on to another tool, for example merge, then compress, then protect.

### Limits

- **PDF to Word** gives you a picture of each page with its editable text below. It doesn't rebuild the layout.
- **PDF to Excel** finds columns from the gaps between words, so check tables with empty cells.
- **Sign** places a picture of your signature. It isn't a certificate-based digital signature.
- **Redact** turns pages with a match into pictures so nothing is left underneath. It can't find words inside photos, so read the result before you share it.
- **OCR** can take a few minutes the first time, while macOS prepares its text recognition. If a scan has bad text from an earlier OCR, choose **Replace existing text** (like `ocrmypdf --force-ocr`).
- **E-books** with copy protection (DRM), which includes most books bought from the Kindle store, can't be converted. Neither can Kindle's KFX files.
- **PDF/A** files haven't been checked with an official validator. If someone requires PDF/A, check yours with theirs.

## Install

### 1. Get the app

**Download:** grab `PDF-Press.zip` from the [latest release](../../releases/latest), unzip it, and drag **PDF Press** into **Applications**.

The app isn't signed with a paid Apple Developer ID, so the first time you open it macOS will say it can't check it for malicious software. To open it anyway, do one of these:

- Right-click (or Control-click) **PDF Press** in Applications, choose **Open**, then click **Open** again.
- Or go to **System Settings → Privacy & Security** and click **Open Anyway**.
- Or run:

  ```bash
  xattr -dr com.apple.quarantine "/Applications/PDF Press.app"
  ```

**Or build it yourself** (needs Xcode or the Xcode Command Line Tools):

```bash
git clone https://github.com/zerokilobytes/PDFPress.git
```

```bash
cd PDFPress && ./build.sh && cp -R "build/PDF Press.app" /Applications/
```

The build is universal, so it runs on both Apple Silicon and Intel Macs. It needs macOS 14 Sonoma or later.

### 2. Let the setup wizard install the tools

PDF Press uses free command-line tools from [Homebrew](https://brew.sh). On first launch, if any are missing, a setup wizard walks you through installing them, with live progress. Tools that need something missing stay locked until it's installed; the rest work right away. You can reopen it anytime with **PDF Press → Check Tools…**.

<p align="center">
  <img src="docs/4-setup.png" width="520" alt="Setup wizard">
</p>

- **Homebrew:** if you don't have it, **Open in Terminal** runs Homebrew's installer there, because it asks for your Mac password. When it finishes, switch back to PDF Press and it notices on its own.
- **Tools:** **Install** runs Homebrew for each missing tool, one at a time.

| Engine | Size | Used for |
|---|---|---|
| LibreOffice | about 300 MB | Converting Word, PowerPoint and Excel, and PDF to PowerPoint |
| Poppler | about 30 MB | Text, Word, Excel and pictures from PDFs |
| Ghostscript | about 50 MB | Compress, Repair and PDF/A |
| qpdf | about 3 MB | Merging, bookmarks and passwords |
| calibre (optional) | about 415 MB | E-books. You're only asked for it when you add one |

Pictures, web pages, OCR, page editing and redaction use what's built into macOS.

Prefer the command line? This does the same thing:

```bash
brew install --cask libreoffice
```

```bash
brew install poppler ghostscript qpdf
```

## For developers

It's a Swift package: open the folder in Xcode to edit and run it, or use `./build.sh` to make the `.app`.

```
Sources/PDFPress/
├── App/       Entry point, command line, menus, README screenshots
├── Core/      What a tool is, running programs, page ranges, saving results
├── Engines/   LibreOffice, Ghostscript, qpdf, Vision, WebKit and file writers
├── Tools/     Every tool, described in one place each
├── Model/     The open tool, app state, setup wizard state
└── Views/     Home, tool screen, options, page grids, preview, setup wizard
Scripts/       Icon drawing and the tool tests
build.sh       Builds build/PDF Press.app (add --zip for a release zip)
```

**Adding a tool:** describe a `PDFTool` in `Tools/` (title, icon, accepted files, options and a `run` function) and list it in `Toolbox.all`. Its card, options, saved settings and command-line access come from that description.

**Adding a file type to merge or convert:** add a `Converter` in `Engines/` and list it in `Converters.all`.

**Adding a command-line engine:** add it to `SetupModel.dependencies` so the setup wizard installs it, and name it in the tool's `requires`.

### Command line

Every tool also runs without a window:

```bash
"/Applications/PDF Press.app/Contents/MacOS/PDFPress" --list
```

```bash
"/Applications/PDF Press.app/Contents/MacOS/PDFPress" --tool compress --set level=strong --out ~/Desktop report.pdf
```

Don't pass a password you care about with `--set`: other programs on the Mac can see command lines. Use the app for that.

### Tests

```bash
swift build && Scripts/test_tools.sh
```

This runs the tools on small files it makes itself and takes about 15 seconds.

The screenshots in `docs/` come from `--snapshot <file.png> --open <tool> <files>`. Add `--simulate-missing brew,libreoffice` to show the setup wizard.

## License

[MIT](LICENSE)
