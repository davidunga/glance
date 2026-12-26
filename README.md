<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/header-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/header-light.svg">
  <img alt="Vu — Document viewer for macOS, by unga" src="docs/header-light.svg">
</picture>

<p align="center">
  Text, Markdown, Code, CSV, & more.
</p>

<p align="center">
  <img src="docs/screenshot-both.png" alt="A Markdown document in Vu, in light and dark appearance">
</p>

- One window per document, refreshed when the file changes.
- Reopens what you had open last time.
- Documents can't run scripts or load anything from the web. Local images appear once you allow their folder.

## Install

Requires macOS 13+ and Swift 6.

```sh
./build.sh
rm -rf /Applications/Vu.app && ditto Vu.app /Applications/Vu.app
```

Packaged builds, when available, are on the [releases page](https://github.com/davidunga/glance/releases).

**Coming from Glance?** Vu is its new name, and your settings carry over. Glance can't update itself to Vu: quit it, install Vu, then delete `Glance.app`.

## Command line

```sh
./install-cli.sh           # adds `vu` to ~/.local/bin (--uninstall removes it)

vu file.md                 # open
vu --render file.md        # print as HTML
```

## Credits

[swift-markdown](https://github.com/apple/swift-markdown) and [highlight.js](https://highlightjs.org). [MIT license](LICENSE).
