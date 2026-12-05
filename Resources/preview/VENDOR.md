# Vendored libraries

Pinned, unmodified browser builds downloaded from jsDelivr (`https://cdn.jsdelivr.net/npm/<pkg>@<version>/<path>`).
No npm packages, no build step. Files are renamed only where noted.

| File (in `vendor/`) | Package@version | Source path | SHA-256 |
|---|---|---|---|
| `markdown-it.min.js` | markdown-it@14.1.0 | `dist/markdown-it.min.js` | `38c70a1e7ca91ab40e2d9e6e60129851a717ed1c7d4acbbdd41bf9503791cf68` |
| `markdown-it-footnote.min.js` | markdown-it-footnote@4.0.0 | `dist/markdown-it-footnote.min.js` | `d6fee58a3b56c5742fa18f3e01f1d317cc99975683ebd39c9195cb2aff0c2e42` |
| `markdown-it-task-lists.min.js` | markdown-it-task-lists@2.1.1 | `dist/markdown-it-task-lists.min.js` (its banner says 2.1.0; that is how upstream built the 2.1.1 package) | `4f3b23f41bb3787957da2602fbccc4df0d017928c1fce62583159e096b832a81` |
| `markdown-it-anchor.umd.js` | markdown-it-anchor@9.2.0 | `dist/markdownItAnchor.umd.js` (UMD; global `markdownItAnchor`) | `9ae7874d506368f9628f0ab85ba982cbe6816fff68592fbaf4a9581e86496d4b` |
| `purify.min.js` | dompurify@3.1.6 | `dist/purify.min.js` | `c0845096a7c4a6741f362ac506c94c1c7d27dc603bcc1bf64a587f76f2dbe3a1` |
| `highlight.min.js` | highlight.js@11.9.0 (`@highlightjs/cdn-assets@11.9.0`, the "common languages" build) | `highlight.min.js` | `837a6fa5b0c736b52bbde2b2b6190f305da3fc9ed41681db5321507057b5c846` |
| `hljs-light.min.css` | `@highlightjs/cdn-assets@11.9.0` (renamed from `github.min.css`) | `styles/github.min.css` | `3a9a5def8b9c311e5ae43abde85c63133185eed4f0d9f67fea4b00a8308cf066` |
| `hljs-dark.min.css` | `@highlightjs/cdn-assets@11.9.0` (renamed from `github-dark.min.css`) | `styles/github-dark.min.css` | `9f208d022102b1d0c7aebfecd8e42ca7997d5de636649d2b31ea63093d809019` |
| `gh-markdown.css` | github-markdown-css@5.5.1 (renamed from `github-markdown.css`) | `github-markdown.css` (auto light/dark via `prefers-color-scheme`) | `f8748ea5a2067260000e2fe0bb4810893220720cd8132f9bd38e16d437943d91` |

Added in v1.1 (same source, same rules):

| File (in `vendor/`) | Package@version | Source path | SHA-256 |
|---|---|---|---|
| `mermaid.min.js` (2.7 MB, loaded lazily) | mermaid@11.12.0 | `dist/mermaid.min.js` (IIFE; global `mermaid`) | `07e37dfa97b337ccc85365d57eddf99b9706f09db3b59b260d0333b23b343c4b` |
| `katex/katex.min.js` | katex@0.16.22 | `dist/katex.min.js` | `e8d885505949f3a5f4abdd5dd0d53696bd1371ad26ffbf4f310dcd77c8cdae89` |
| `katex/katex.min.css` | katex@0.16.22 | `dist/katex.min.css` (references `fonts/*.woff2`, `.woff`, `.ttf`; only the woff2 files are vendored, which is all WebKit uses) | `19095127357ed6d29fe0a63a6b000c913a89f7f1963b765dd3715e97c9852e75` |
| `markdown-it-texmath.min.js` | markdown-it-texmath@1.0.0 | `texmath.min.js` (a CommonJS-style file that declares the global function `texmath`; Diptych passes KaTeX in as the engine and supplies its own render rules) | `284e08d8c68e22990d7fc546df68e3eda29e7c81c7d63e55d8227d5c5cd3132a` |

KaTeX fonts, `katex@0.16.22`, `dist/fonts/<name>` (woff2 only):

| File (in `vendor/katex/fonts/`) | SHA-256 |
|---|---|
| `KaTeX_AMS-Regular.woff2` | `0cdd387c9590a1a9f9794560022dbb59654a7d86f187aa0c81495ad42d3a7308` |
| `KaTeX_Caligraphic-Bold.woff2` | `de7701e42cf1f4cf0b766c03fb27977207eee2f4fd5d76fa82188406da43ea4c` |
| `KaTeX_Caligraphic-Regular.woff2` | `5d53e70ad607c2352162dec9e0923fb54ecdafaccbf604cd8dcf7d00facb989b` |
| `KaTeX_Fraktur-Bold.woff2` | `74444efd593c005e3f4573b44524704c0af0a937fe911cca9e94068d0d140d3f` |
| `KaTeX_Fraktur-Regular.woff2` | `51814d270d06ff0255dba0799994fa4d8c84d11f09951d47595f4abb1f3602dc` |
| `KaTeX_Main-Bold.woff2` | `0f60d1b897938ec918c8ce073092411baf9438f6739465693ff18b0f9d20b021` |
| `KaTeX_Main-BoldItalic.woff2` | `99cd42a3c072d918f2f44984a807cf7aa16e13545fd0875fc07c6c65f99e715b` |
| `KaTeX_Main-Italic.woff2` | `97479ca6cce906abc961ecac96faa5f9ca2e61b8e7670d475826bcdee9a7c267` |
| `KaTeX_Main-Regular.woff2` | `c2342cd8b869e01752a9321dc17213fc40d4d04c79688c1d43f2cf316abd7866` |
| `KaTeX_Math-BoldItalic.woff2` | `dc47344dbb6cb5b655c8460d561f4df5f501b90c804ad3c6cec65fe322351ab1` |
| `KaTeX_Math-Italic.woff2` | `7af58c5ec8f132a2ddde9027c6d7814decce4d3b822a11192a42a20e2e973264` |
| `KaTeX_SansSerif-Bold.woff2` | `e99ae51144bf1232efcc1bfe5add36262c6866b0faab24fa75740e1b98577a62` |
| `KaTeX_SansSerif-Italic.woff2` | `00b26ac825e2095056396e0553b8ac26d3f8ad158c3826e28b4c45b385c4714a` |
| `KaTeX_SansSerif-Regular.woff2` | `68e8c73ef42afd3ccec58bf0fba302cce448938e7fc020a5e31f8a952eee1342` |
| `KaTeX_Script-Regular.woff2` | `036d4e95149b69ff9bcc0cd55771efeb25ffa3947293e69acd78d5ac328c684b` |
| `KaTeX_Size1-Regular.woff2` | `6b47c40166b6dbe21a5dfca7718413f2147fd2399be1ba605d8ad39cedf25dfe` |
| `KaTeX_Size2-Regular.woff2` | `d04c54219f9eaec6d4d4fd42dfb28785975a4794d6b2fc71e566b9cd6db842dd` |
| `KaTeX_Size3-Regular.woff2` | `73d591271b1604960cb10bb90fee021670af7297017e0e98480b332d11f51995` |
| `KaTeX_Size4-Regular.woff2` | `a4af7d414440a1c1790825cfb700cf9cf43b0f2c4b04f0ebc523011ad9853ec0` |
| `KaTeX_Typewriter-Regular.woff2` | `71d517d67827787cfabdf186914cc3358eda539e37931941f2b2fd4a21f68c0b` |

`vendor/katex/*.css` is deliberately left out of exports (`ExportDocument.orderedStylesheets`): exports carry MathML only.
Mermaid contains `Function("return this")` global-object probes (guarded); nothing in it, KaTeX or texmath needs `'unsafe-eval'`.

All starting pins from PLAN.md existed; none were changed. highlight.js comes from the `@highlightjs/cdn-assets`
package because the `highlight.js` npm package ships no browser bundle.

`print.css` embeds a copy of the light-theme variable block of `gh-markdown.css` so printing is always light.
Re-copy it if `gh-markdown.css` is upgraded.

Added for Marp slides (issue #4). This is the one exception to the rules above: `@marp-team/marp-core`
ships no self-contained browser build, so the bundle is built once with esbuild from the pinned packages
in `scripts/vendor-marp/` (`package.json` and `package-lock.json`). Run `scripts/vendor-marp.sh` to rebuild
it; the same lock file gives the same bytes. The app build does not run it, and needs no Node.

| File (in `vendor/marp/`) | Package@version | Source | SHA-256 |
|---|---|---|---|
| `marp.bundle.js` (3.7 MB, loaded lazily) | @marp-team/marp-core@4.4.0 with @marp-team/marpit@3.2.3, katex@0.16.22 (pinned by `overrides`, same as `vendor/katex/`), highlight.js@11.12.0, mathjax-full@3.2.2 and their dependencies | esbuild@0.28.2 IIFE bundle of `scripts/vendor-marp/entry.js` (global `MarpCore` = `{ Marp, browser }`); licence comments at the end of the file | `f701730671d38e6152850d696c139b4b4cdc5a88d4f54f81da70d9c2d0c749e8` |
| `marp-browser.js` | @marp-team/marp-core@4.4.0 | `lib/browser.js`, unmodified (the browser runtime, for exported HTML decks) | `88b0ad6e992d26c5c8faa42265071ae268eeae8f5dd1fafb467e661b98066192` |

Slides keep Marp's defaults, including MathJax for maths (SVG output, no fonts or network needed), except
where they would use the network: emoji are native instead of Twemoji images, decks with `math: katex`
take their fonts from `vendor/katex/fonts/`, and the `@import` of web fonts in the `gaia` theme is removed
before the CSS is applied.
