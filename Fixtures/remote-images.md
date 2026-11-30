# Remote images

A test document for remote content blocking (Settings ▸ Load remote content). To try "Not in
downloaded files", copy this file and mark the copy as downloaded:

    xattr -w com.apple.quarantine "0083;00000000;Safari;" remote-copy.md

When remote content is blocked, the preview shows a bar with **Load Remote Content**, and each image
below shows its alt text in a dashed box.

## Markdown images

![Wikipedia logo](https://upload.wikimedia.org/wikipedia/commons/thumb/8/80/Wikipedia-logo-v2.svg/200px-Wikipedia-logo-v2.svg.png)

An inline remote image ![GitHub mark](https://github.githubassets.com/images/modules/logos_page/GitHub-Mark.png) in a sentence.

An image with no alt text: ![](https://www.w3.org/Icons/w3c_home.png)

A linked image: [![Swift logo](https://www.swift.org/assets/images/swift.svg)](https://www.swift.org)

A local image is never blocked: ![local](images/diptych-test.png)

## Raw HTML

<img src="https://www.w3.org/Icons/valid-html401.png" alt="Valid HTML badge" width="88">

<picture>
  <source srcset="https://www.w3.org/Icons/w3c_main.png 2x">
  <img src="https://www.w3.org/Icons/w3c_home.png" alt="W3C (picture element)">
</picture>

## Links still work

[This link](https://example.com/) opens in the browser whether or not remote content is blocked.
