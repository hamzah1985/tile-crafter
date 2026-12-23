# Third-party notices — Tile Crafter support library

The bridge files identified below are derived from an open-source SketchUp
extension design and are redistributed under the MIT licence. They have been
trimmed to what Tile Crafter uses and re-namespaced under `BogdanDemchenko::TileCrafter`.

`preview.rb` is original Tile Crafter code and is not third-party material.

## bridge.rb, bridge.js

A port of the DESIGN of **SketchUp Bridge** — https://github.com/Aerilius/sketchup-bridge
Copyright (c) 2019 Aerilius

Not a copy of the upstream code: the distributed bundle is ES2017 (classes,
async/await, spread) and this repo must stay parseable by SketchUp 2017's
Chromium and by Ruby 2.2. The message protocol, the promise-based `get`, the
single demultiplexed action callback and the JS-error channel are the same
design; the implementation is written fresh against those constraints.

---

MIT License

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
