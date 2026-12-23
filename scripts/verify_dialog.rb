#!/usr/bin/env ruby
# frozen_string_literal: true

root = File.expand_path("..", __dir__)
html_path = File.join(root, "tile_crafter", "dialog.html")
main_path = File.join(root, "tile_crafter", "main.rb")

html = File.read(html_path, encoding: "UTF-8")
main = File.read(main_path, encoding: "UTF-8")
compact = File.read(File.join(root, "tile_crafter", "redesign.js"), encoding: "UTF-8")
errors = []

ids = html.scan(/\bid\s*=\s*["']([^"']+)["']/).flatten
duplicate_ids = ids.group_by(&:itself).select { |_id, values| values.length > 1 }.keys
errors << "duplicate HTML ids: #{duplicate_ids.sort.join(', ')}" unless duplicate_ids.empty?

id_refs = html.scan(/\$\(\s*["']([^"']+)["']\s*\)/).flatten.uniq
missing_ids = id_refs - ids
errors << "JavaScript references missing ids: #{missing_ids.sort.join(', ')}" unless missing_ids.empty?

dom_id_refs = html.scan(/getElementById\(\s*["']([^"']+)["']\s*\)/).flatten.uniq
missing_dom_ids = dom_id_refs - ids
errors << "getElementById references missing ids: #{missing_dom_ids.sort.join(', ')}" unless missing_dom_ids.empty?

dialog_scripts = html + "\n" + compact
js_bridge = (dialog_scripts.scan(/\brubyCall\(\s*["']([^"']+)["']/) +
             dialog_scripts.scan(/\bBridge\.(?:get|call)\(\s*["']([^"']+)["']/)).flatten.uniq
ruby_bridge = main.scan(/@bridge\.on\(["']([^"']+)["']\)/).flatten.uniq
missing_callbacks = js_bridge - ruby_bridge
errors << "JavaScript bridge calls without Ruby callbacks: #{missing_callbacks.sort.join(', ')}" unless missing_callbacks.empty?

required_tokens = {
  "primary Generate action" => "btn-gen",
  "viewport Preview action" => "preview_btn",
  "right-click Tile Crafter submenu" => "UI.add_context_menu_handler",
  "context Change Material action" => "Change Material",
  "spread image switch" => "tex_span",
  "randomize texture switch" => "randomize_texture",
  "live piece progress" => "tcProgress(done,total,pieces",
  "automatic viewport preview" => "Preparing live viewport preview",
  "live preview scheduling" => "schedulePreview()",
  "preview cleanup action" => "rubyCall('preview_off'",
  "texture import bridge action" => "import_texture",
  "texture sidecar handling" => "copy_texture_sidecars",
  "context target resolution" => "context_target_group",
  "context option validation" => "context_option_validation",
  "context texture toggle" => "toggle_context_texture_option",
  "stone generation engine" => "tile_stone_face",
  "terrain generation route" => "build_terrain_run",
  "curb generation route" => "build_curb_run",
  "accessible live status" => "aria-live",
  "reduced-motion treatment" => "prefers-reduced-motion",
  "legacy Grid fallback" => "@supports (display:grid)",
  "legacy sticky fallback" => "@supports (position:sticky)"
}
source = html + "\n" + main
required_tokens.each do |label, token|
  errors << "missing #{label} (#{token})" unless source.include?(token)
end

retired_tokens = ["vendor/modus/modus.min.css", "bg-panel-background"]
retired_tokens.each { |token| errors << "retired token remains: #{token}" if html.include?(token) }

if errors.empty?
  puts "Dialog verification passed (#{ids.length} ids, #{js_bridge.length} bridge actions)."
else
  warn errors.map { |error| "- #{error}" }.join("\n")
  exit 1
end
