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

All starting pins from PLAN.md existed; none were changed. highlight.js comes from the `@highlightjs/cdn-assets`
package because the `highlight.js` npm package ships no browser bundle.

`print.css` embeds a copy of the light-theme variable block of `gh-markdown.css` so printing is always light.
Re-copy it if `gh-markdown.css` is upgraded.
