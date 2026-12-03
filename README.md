# eBooks

eBooks opens a book from Finder and remembers your page when you close it. Your files stay where you put them. This macOS reader is a fork of [Leaf](https://github.com/chengffei/leaf), originally written by Felix Atelier.

[Download eBooks for Apple silicon](https://download.camille.studio/apps/ebooks/latest/macos-arm64.zip). Requires macOS 15 or later. Unzip the download and drag eBooks to Applications. This build is ad-hoc signed. If macOS asks for approval on first launch, use **Open Anyway** in System Settings under Privacy & Security.

![Two-column view of chapter four of Alice’s Adventures in Wonderland](docs/images/reading.png)

## Reading

Open an EPUB, DRM-free MOBI or AZW3, PDF, FB2, or CBZ with eBooks. PDF pages keep their original layout. In reflowable books, the **Aa** button lets you change the typeface, spacing, margins, or column count. Literata comes with the app. You can also use a font installed on your Mac. Japanese books with vertical text open in their original reading direction.

Click the chapter name at the foot of the page to open the contents. The panel floats over the book so the text stays in place. Click the percentage on the other side to see your location or estimated reading time.

![The contents panel open at “The Rabbit Sends in a Little Bill”](docs/images/toc.png)

| To | Shortcut |
| --- | --- |
| Turn the page | Left or right arrow, Space, or a trackpad swipe |
| Open the contents | ⌘T |
| Search the book | ⌘F, then ⌘G for the next match |
| Jump to a location | ⌘L |
| Return after following a footnote | ⌘[ |
| Change text size | ⌘+ or ⌘−, then ⌘0 to reset |
| Bookmark the page | ⌘D |
| Show notes and highlights | ⇧⌘N |
| Look up a selected word | ⌃⌘D |

Select a passage to highlight it or attach a note. You can export your annotations as Markdown or Kindle My Clippings text.

## Updates and connections

Books, fonts, and reading progress stay on your Mac. The reader blocks remote resources embedded in EPUB pages. When an EPUB references online images, eBooks lists their hosts before connecting. Choose **Keep Reading Offline** to remember that choice for this book, or use the download button to embed the images in the open EPUB. Fetching an image reveals your IP address to its host. The book keeps its filename, reading position, and annotations. You can try skipped images later from **Offline Images**.

The importer reads the image bytes to identify the format. It converts images supported by macOS, including WebP, AVIF, JPEG, GIF, HEIC, and PNG, into local PNGs. Animated images retain their frames within the size limits. Static SVG artwork can be embedded when its elements and attributes pass the safety checks. Active content, private network destinations, and cross-host redirects are skipped.

Clicking a web or email link opens your default browser or mail app.

Choose **eBooks > Check for Updates** to contact `download.camille.studio`. If a newer build is available, choose **Update** and select the folder containing the installed app. eBooks checks the download’s SHA-256 digest and the replacement app’s signature, identity, and version before swapping the two copies. Reopen eBooks after the update. There is no scheduled check.

## Build from source

Install Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). From the repository root, run

```sh
xcodegen generate
xcodebuild -project eBooks.xcodeproj -scheme eBooks -configuration Release \
  -derivedDataPath .build/DerivedData build
```

The app is in `.build/DerivedData/Build/Products/Release/eBooks.app`.

## License and credits

eBooks is maintained by Camille Studio under the [GNU General Public License, version 3](LICENSE). Felix Atelier and the Leaf contributors wrote the original reader. The English screenshots show the reading and contents views from Leaf. The sample books come from [Project Gutenberg](https://www.gutenberg.org/).

- [foliate-js](https://github.com/johnfactotum/foliate-js) by John Factotum handles ebook parsing and layout ([MIT](Web/foliate/LICENSE)).
- [zip.js](https://github.com/gildas-lormeau/zip.js) by Gildas Lormeau and [fflate](https://github.com/101arrowz/fflate) by Arjun Barrett handle compressed archives ([BSD-3-Clause](Web/foliate/vendor/zip-LICENSE.txt), [MIT](Web/foliate/vendor/fflate-LICENSE.txt)).
- The Literata Project Authors provide the bundled [Literata typeface](Web/fonts/Literata-OFL.txt) under the SIL Open Font License 1.1.

EPUB editing uses [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), distributed under the [MIT license](eBooks/ZIPFoundation-LICENSE.txt).
