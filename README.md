# Tile Crafter

Create patterned surfaces on SketchUp faces, from a tiled bathroom wall to a paved courtyard. Tile Crafter generates geometry for tiles, stone, wall panels, roofs, curbs and terrain.

![Tiled walls and floor in SketchUp](docs/listing-01-textured-interior.jpg)

**Try it** — Select a rectangular face and open **Extensions → Tile Crafter**. Choose a pattern, set the dimensions and click **Generate**. For a shape of your own, choose **Tiles → Custom Tile**. Select the generated group to update that surface.

| Material samples | Roof coverings |
| --- | --- |
| ![Tile and wood finishes](docs/listing-02-original-textures.jpg) | ![Roof profiles](docs/listing-03-roof-systems.jpg) |
| Curbs and paving | Terrain |
| ![Paving around a curb](docs/listing-04-curbs-and-paving.jpg) | ![Three terrain surfaces](docs/listing-05-terrain.jpg) |

Source version **1.1215.0931**.

## Installation

For an RBZ release, use SketchUp’s **Extension Manager → Install Extension**. The GitHub source ZIP contains development files. To test from source, copy both `tile_crafter.rb` and the `tile_crafter/` folder into the Plugins directory of a SketchUp test profile and restart SketchUp. Load only one copy.

## Contributing

**Pull requests are welcome.** Include the steps to reproduce a bug, your SketchUp version and operating system, and a screenshot for visual changes. Keep production Ruby compatible with SketchUp 2017 and add a regression test when possible.

Run the 18 Ruby and Node.js checks from the repository root with Bash.

~~~bash
for check in scripts/verify_*.rb; do ruby "$check" || exit 1; done
for check in scripts/verify_*.js; do node "$check" || exit 1; done
~~~

## License

Copyright © 2026 Bogdan Demchenko. Original project code is released under the [GNU General Public License version 3 only](LICENSE). Contributions are welcome under the same license. See the [SketchUp Bridge notice](tile_crafter/support/NOTICE.md) and [Lucide icon license](tile_crafter/support/LUCIDE-LICENSE.txt) for third-party terms.
