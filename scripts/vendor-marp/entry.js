// Entry point of the vendored Marp bundle (scripts/vendor-marp.sh).
// Exposes window.MarpCore = { Marp, browser }: the renderer and its browser runtime
// (auto-scaling and the WebKit polyfill for <foreignObject>).
const { Marp } = require("@marp-team/marp-core");
const { browser } = require("@marp-team/marp-core/browser");
module.exports = { Marp, browser };

