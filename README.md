<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/header-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/header-light.svg">
  <img alt="Vu — Document viewer for macOS, by unga" src="docs/header-light.svg">
</picture>

<p align="center">
  Vu opens text, Markdown, code, JSON, CSV and TSV on macOS. It refreshes when the file changes.
</p>

<p align="center">
  <img src="docs/screenshot-both.png" alt="A Markdown document in Vu, in light and dark appearance">
</p>

## Install

Build from source (Swift 6 toolchain, macOS 13+):

```sh
./build.sh
rm -rf /Applications/Vu.app && ditto Vu.app /Applications/Vu.app
```

`build.sh` checks the bundled highlight.js files, builds with SwiftPM, assembles `Vu.app` and signs it ad hoc with `vu.entitlements`. `./test.sh` runs the tests.

Packaged builds, when available, are on the [releases page](https://github.com/davidunga/glance/releases).

### Coming from Glance

Vu is the new name of Glance. It keeps the same bundle identifier, so your settings, editor choices and scroll positions carry over. Glance's own updater can't install Vu: quit Glance, install Vu as above, and remove `Glance.app` once you're happy. If you go back, Glance still reads the same settings.

## Documents and windows

Each window is one document, and each document has at most one window: opening a file that's already open brings its window forward. Open files from Finder, the Dock icon, the command line or a link.

Vu starts where you left off, with the documents that were open when you quit. If there were none, it asks for a file. Closing the last window quits.

## Command line

```sh
vu file.md                 # open files in the viewer
vu --render file.md        # print rendered HTML to stdout
open -a Vu file.md         # without installing the command
```

Install the `vu` command with `./install-cli.sh`. It links into `~/.local/bin`, never replaces something it didn't create, and tells you if that directory isn't on your `PATH`.

```sh
./install-cli.sh --glance-alias   # also repoint an old `glance` link at Vu
./install-cli.sh --uninstall      # remove the links
```

## What documents can do

Documents are shown, not run. Scripts and remote images never load, and HTML inside Markdown is limited to simple formatting. Local images appear once you allow their folder; **Vu ▸ Forget Allowed Folders** takes that back. Links open only when clicked: web links in your browser, text files in Vu.

---

## Built on

- [swift-markdown](https://github.com/apple/swift-markdown) for parsing
- [highlight.js](https://highlightjs.org) for code (bundled, BSD 3-Clause)

## License

MIT — see [LICENSE](LICENSE).
