# Tile Crafter

Create patterned surfaces on SketchUp faces, from a tiled bathroom wall to a paved courtyard. Tile Crafter generates geometry for tiles, stone, wall panels, roofs, curbs and terrain.

![Tiled walls and floor in SketchUp](docs/listing-01-textured-interior.jpg)

**Try it** â€” Select a rectangular face and open **Extensions â†’ Tile Crafter**. Choose a pattern, set the dimensions and click **Generate**. For a shape of your own, choose **Tiles â†’ Custom Tile**. Select the generated group to update that surface.

| Material samples | Roof coverings |
| --- | --- |
| ![Tile and wood finishes](docs/listing-02-original-textures.jpg) | ![Roof profiles](docs/listing-03-roof-systems.jpg) |
| Curbs and paving | Terrain |
| ![Paving around a curb](docs/listing-04-curbs-and-paving.jpg) | ![Three terrain surfaces](docs/listing-05-terrain.jpg) |

Source version **1.1215.0931**.

## Installation

1. [Download the source ZIP from GitHub](https://github.com/hamzah1985/tile-crafter/archive/refs/heads/main.zip) and extract it.
2. Close SketchUp. Copy **both** `tile_crafter.rb` and the entire `tile_crafter/` folder from the extracted directory into your SketchUp **Plugins** directory.
3. Restart SketchUp and choose **Extensions → Tile Crafter**.

## Contributing

**Pull requests are welcome.** Include the steps to reproduce a bug, your SketchUp version and operating system, and a screenshot for visual changes. Keep production Ruby compatible with SketchUp 2017 and add a regression test when possible.

Run the 18 Ruby and Node.js checks from the repository root with Bash.

~~~bash
for check in scripts/verify_*.rb; do [[ "$check" == *_native.rb ]] && continue; ruby "$check" || exit 1; done
for check in scripts/verify_*.js; do node "$check" || exit 1; done
~~~

## License

Copyright Â© 2026 Bogdan Demchenko. Original project code is released under the [GNU General Public License version 3 only](LICENSE). Contributions are welcome under the same license. See the [SketchUp Bridge notice](tile_crafter/support/NOTICE.md) and [Lucide icon license](tile_crafter/support/LUCIDE-LICENSE.txt) for third-party terms.
