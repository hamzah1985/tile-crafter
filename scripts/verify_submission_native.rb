# Run inside SketchUp through the local development bridge. No geometry is
# created, and model unit options are restored even if an assertion fails.
require "json"
root = File.expand_path("..", __dir__)
if defined?(BogdanDemchenko::TileCrafter)
  previous_tc = BogdanDemchenko::TileCrafter
  closer = previous_tc.instance_variable_get(:@force_close)
  closer.call if closer
  previous_dialog = previous_tc.instance_variable_get(:@dialog)
  previous_dialog.close if previous_dialog
end
main_path = File.join(root, "tile_crafter", "main.rb")
Sketchup.require File.join(root, "tile_crafter", "support", "bridge")
Sketchup.require File.join(root, "tile_crafter", "support", "preview")
file_loaded(main_path) # verify source without registering duplicate menus
load main_path
tc = BogdanDemchenko::TileCrafter
model = Sketchup.active_model
units = model.options["UnitsOptions"]
saved = %w[LengthFormat LengthUnit LengthPrecision SuppressUnitsDisplay].map { |key| [key, units[key]] }
checks = 0
samples = []
begin
  units["SuppressUnitsDisplay"] = false
  units["LengthPrecision"] = 4
  codes = [0, 1, 2, 3, 4]
  codes << Length::Yard if defined?(Length::Yard)
  codes.each do |code|
    units["LengthFormat"] = Length::Decimal
    units["LengthUnit"] = code
    length = 1234.567.mm
    number = tc.to_display(length, code)
    raise "Unit #{code} round trip" unless (tc.to_internal(number, code).to_f - length.to_f).abs < 1e-7
    formatted = tc.send(:format_dialog_lengths, { "edge" => 1.234 })["edge"][:text]
    raise "Unit #{code} formatter" unless formatted == 1.234.mm.to_s
    samples << { unit: code, edge: formatted }
    checks += 2
  end
  [[Length::Architectural, 0], [Length::Fractional, 0], [Length::Engineering, 1]].each do |format, unit|
    units["LengthFormat"] = format
    units["LengthUnit"] = unit
    units["LengthPrecision"] = 2
    text = tc.send(:format_dialog_lengths, { "width" => 600 })["width"][:text]
    raise "Native format #{format}" unless text == 600.mm.to_s
    raise "Formatted input #{format}" unless tc.send(:parse_dialog_length, text)[:ok]
    samples << { format: format, width: text }
    checks += 2
  end
  { "1.5m" => 1500, "5'" => 1524, '1 1/2"' => 38.1 }.each do |text, mm|
    result = tc.send(:parse_dialog_length, text)
    raise "Native input #{text}" unless result[:ok] && (result[:mm] - mm).abs < 1e-6
    checks += 1
  end
  ["", "garbage", "-5mm", "101m"].each do |text|
    raise "Invalid input #{text.inspect}" if tc.send(:parse_dialog_length, text)[:ok]
    checks += 1
  end
ensure
  saved.each { |key, value| units[key] = value }
end
result = { ok: true, version: tc::RELEASE_VERSION, sketchup: Sketchup.version, checks: checks, samples: samples }
File.write(File.join(root, "output", "submission-native-results.json"), JSON.pretty_generate(result))
result
