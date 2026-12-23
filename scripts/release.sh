#!/usr/bin/env bash
set -euo pipefail

VERSIONS="$(cd "$(dirname "$0")" && pwd)/version.rb"
# The shared metadata tool is normally kept beside all plugin folders. A source
# checkout of Tile Crafter can also be used on its own, so fall back to the local
# copy instead of failing later with Ruby's opaque "No such file" error.
if [[ ! -f "$VERSIONS" ]]; then
  echo "Missing scripts/version.rb (shared or local)." >&2
  exit 1
fi
KEY="tile_crafter"
cd "$(dirname "$0")/.."

# scripts/version.rb owns VERSION and BUILD. Never re-parse the constants here —
# that is how the two drift. Every build gets its own build number; with
# --publish the gate refuses a version that has already been released.
if [[ " $* " == *" --publish "* && " $* " == *" --prepared "* ]]; then
  # Check the release ledger before any source mutation. A failed gate must not
  # consume a build number or change the checkout.
  ruby "$VERSIONS" gate "$KEY"
fi
echo "Checking Ruby syntax..."
while IFS= read -r -d '' file; do
  ruby -c "$file"
done < <(find tile_crafter -name '*.rb' -print0; printf '%s\0' tile_crafter.rb)

echo "Checking dialog markup hooks..."
ruby scripts/verify_dialog.rb
ruby scripts/verify_legacy.rb
ruby scripts/verify_support.rb
ruby scripts/verify_presets.rb
ruby scripts/verify_generation.rb
ruby scripts/verify_surface_actions.rb
ruby scripts/verify_roof_profiles.rb
ruby scripts/verify_surface_profiles.rb
ruby scripts/verify_custom_tile.rb

if command -v rubocop >/dev/null 2>&1; then
  echo "Checking Ruby, SketchUp compatibility, performance, and security cops..."
  rubocop --cache false tile_crafter.rb $(find tile_crafter -name '*.rb' -print)
fi

if ! command -v node >/dev/null 2>&1; then
  echo "Node.js is required for the dialog verification gates." >&2
  exit 1
fi

echo "Checking JavaScript behavior and syntax..."
node scripts/verify_inspector.js
node scripts/verify_surface_defaults.js
node scripts/verify_dialog_validation.js
node scripts/verify_dialog_navigation.js
node scripts/verify_dialog_behavior.js
node scripts/verify_compact_adapter.js
node scripts/verify_compact_fidelity.js
node scripts/verify_custom_tile.js
node scripts/verify_custom_tile_ui.js
node --check tile_crafter/support/bridge.js
node --check tile_crafter/redesign.js
node --check tile_crafter/custom-tile.js
node --check tile_crafter/compact-legacy.js
verify_tmp_dir="$(mktemp -d)"
trap 'rm -rf "$verify_tmp_dir"' EXIT
ruby -e '
  html = File.read("tile_crafter/dialog.html", encoding: "UTF-8")
  script = html[/<script>(.*?)<\/script>/m, 1]
  abort("embedded dialog script not found") unless script
  File.write(ARGV.fetch(0), script, encoding: "UTF-8")
' "$verify_tmp_dir/dialog.js"
node --check "$verify_tmp_dir/dialog.js"

required_files=(
  'tile_crafter.rb'
  'tile_crafter/main.rb'
  'tile_crafter/dialog.html'
  'tile_crafter/compact-legacy.js'
  'tile_crafter/custom-tile.js'
  'tile_crafter/redesign.js'
  'tile_crafter/redesign.css'
  'tile_crafter/logo.svg'
  'tile_crafter/logo.pdf'
  'tile_crafter/logo.png'
  'tile_crafter/logo_24.png'
  'tile_crafter/logo_32.png'
  'tile_crafter/settings.svg'
  'tile_crafter/tile_crafter_logo.jpg'
  'tile_crafter/support/bridge.rb'
  'tile_crafter/support/bridge.js'
  'tile_crafter/support/custom_tile.rb'
  'tile_crafter/support/preview.rb'
  'tile_crafter/support/NOTICE.md'
)
for required in "${required_files[@]}"; do
  if [[ ! -f "$required" ]]; then
    echo "Missing required release file: $required" >&2
    exit 1
  fi
done

# All gates have passed. Consume the next build number only immediately before
# packaging, so syntax/compatibility failures leave BUILD unchanged.
if [[ " $* " != *" --prepared "* ]]; then ruby "$VERSIONS" stamp "$KEY"; fi
ruby "$VERSIONS" check "$KEY"
if [[ " $* " == *" --publish "* ]]; then ruby "$VERSIONS" gate "$KEY"; fi
version="$(ruby "$VERSIONS" get "$KEY" version)"
name="tile_crafter-${version}.rbz"

echo "Tile Crafter ${version}"
echo "Building RBZ..."
mkdir -p dist
[[ ! -f "dist/${name}" ]] || { echo "Archive exists; stamp a fresh version." >&2; exit 1; }
# Keep the explicit support-folder entry and the root loader last. This is the
# conventional RBZ layout expected by Extension Warehouse validators.
zip -q "dist/${name}" 'tile_crafter/'
zip -q "dist/${name}" "${required_files[@]:1}"
zip -q "dist/${name}" 'tile_crafter.rb'

echo "Verifying RBZ..."
unzip -tq "dist/${name}"
contents="$(zipinfo -1 "dist/${name}")"
top_level="$(printf '%s\n' "$contents" | awk -F/ '{print $1}' | sort -u | paste -sd'|' -)"
[[ "$top_level" == 'tile_crafter|tile_crafter.rb' ]] || {
  echo "RBZ must contain exactly tile_crafter.rb and tile_crafter/: $top_level" >&2
  exit 1
}
for required in "${required_files[@]}"; do
  grep -qx "$required" <<< "$contents" || {
    echo "Missing required RBZ file: $required" >&2
    exit 1
  }
done

echo "Checksum:"
shasum -a 256 "dist/${name}"

if [[ " $* " == *" --publish "* ]]; then
  echo "Upload dist/${name} and type EXACTLY ${version} into the Warehouse form."
  echo "After the Warehouse upload succeeds, run: ruby \"$VERSIONS\" publish \"$KEY\""
fi
