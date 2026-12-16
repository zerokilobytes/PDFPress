<p align="center">
  <img src="docs/icon.png" width="128" alt="PDF Press icon">
</p>

<h1 align="center">PDF Press</h1>

<p align="center">
  A small, free Mac app that turns a pile of slides, documents and PDFs into one ordered PDF,<br>
  plus smaller copies and a text version. Everything runs on your Mac. Nothing is uploaded.
</p>

<p align="center">
  <img src="docs/3-done.png" width="760" alt="PDF Press after merging five files">
</p>

## What it does

1. **Drop** files or a whole folder: PowerPoint, Word, Excel, images and PDFs.
2. **Sort.** PDF Press reads each title slide for "Week 3", "Module 1", "Lecture 2" and so on, and puts the files in that order. It falls back to the file name when a title has no number. Review guides go first, and cheat sheets and examples go after their lecture. Drag rows to fine-tune.
3. **① Convert** saves every file as its own PDF.
4. **② Merge** joins them in list order. You can also make a smaller copy, a smallest copy and a `.txt` with the text of every page.

Nothing runs until you click a step, and the window shows progress for each file.

| Drop files | Ready to merge |
|---|---|
| ![Empty window](docs/1-empty.png) | ![Files added and sorted](docs/2-files-added.png) |

### Where the files go

By default the results go in the folder your files came from. If you dropped a folder, they go in that folder. You can pick another folder with **Change…**.

```
Intro to Networking/
├── Individual PDFs/            ← ① one PDF per file
├── Merged/                     ← ② the merged PDF and its smaller copies
│   ├── Intro to Networking.pdf
│   ├── Intro to Networking - small.pdf
│   └── Intro to Networking - smallest.pdf
└── Intro to Networking.txt     ← text of every page, with "===== Page N =====" markers
```

Running a step again replaces its earlier output instead of making copies. Your toggles are remembered for next time.

## Install

### 1. Install the tools it uses

PDF Press uses free command-line tools from [Homebrew](https://brew.sh). If any are missing, the app shows a banner with an **Install with Homebrew** button. You can also install them yourself:

```bash
brew install --cask libreoffice
```

```bash
brew install poppler ghostscript
```

| Tool | Used for |
|---|---|
| LibreOffice | Converting PowerPoint, Word, Excel and images to PDF |
| Poppler (`pdfunite`, `pdftotext`) | Merging PDFs and extracting text |
| Ghostscript (`gs`) | Making the smaller copies |

### 2. Get the app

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
git clone https://github.com/<your-account>/PDFPress.git
```

```bash
cd PDFPress && ./build.sh && cp -R "build/PDF Press.app" /Applications/
```

The build is universal, so it runs on both Apple Silicon and Intel Macs. It needs macOS 14 Sonoma or later.

## Tips

- **Drop onto the Dock icon** to add files without opening the window first.
- **Right-click a row** to move it to the top or bottom, show it in Finder, or remove it.
- Press **Delete** to remove the selected rows. Press **⌘O** to add files.
- **Show Log** (bottom right) shows exactly what each tool printed, which helps when a file won't convert.
- The **smallest** copy lowers image quality a lot. Use the **smaller** copy if you'll zoom into diagrams.
- Text inside pictures isn't in the `.txt`. It only contains text you could select in the PDF.

## How it works

PDF Press is a single SwiftUI file ([`Sources/PDFPress.swift`](Sources/PDFPress.swift)) that runs these commands for you:

| Step | Command |
|---|---|
| Convert | `soffice --headless --convert-to pdf file.pptx` |
| Merge | `pdfunite 1.pdf 2.pdf … Merged/name.pdf` |
| Smaller copy | `gs -sDEVICE=pdfwrite -dPDFSETTINGS=/ebook …` (`/screen` for the smallest) |
| Text | `pdftotext -layout name.pdf name.txt` |

For lecture numbers it reads the first two pages with PDFKit. It only trusts short title lines that start with Week, Module, Lecture, Chapter, Unit or Lesson.

### Project layout

| File | What it is |
|---|---|
| `Sources/PDFPress.swift` | The whole app |
| `Info.plist` | App bundle settings |
| `make_icon.swift` | Draws the app icon |
| `build.sh` | Builds `build/PDF Press.app`. Add `--zip` to make a release zip |

### Testing without the window

```bash
"build/PDF Press.app/Contents/MacOS/PDFPress" --selftest ~/path/to/folder
```

This adds the folder, prints the detected order, then runs Convert and Merge, writing into that folder.

The screenshots in `docs/` were made by launching with `--snapshot-dir <folder>`, which adds **Window → Save Window Snapshot** (⌥⌘S).

## License

[MIT](LICENSE)
