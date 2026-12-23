#!/usr/bin/env ruby
# frozen_string_literal: true
require_relative "sketchup_units_stub"

# Run the real preset callbacks/storage with a minimal SketchUp host.
# ruby scripts/verify_presets.rb
class Numeric
  def mm; to_f / 25.4; end
  def cm; mm * 10; end
  def m; mm * 1000; end
  def inch; to_f; end
  def feet; to_f * 12; end
  def to_l; to_f; end
  def to_mm; to_f * 25.4; end
  def to_cm; to_mm / 10; end
  def to_m; to_mm / 1000; end
  def to_inch; to_f; end
  def to_feet; to_f / 12; end
end
Length = Numeric
MB_YESNO = 4
IDYES = 6

module Geom
  class Point3d
    def initialize(*_coordinates); end
  end
end
module Sketchup
  class SelectionObserver; end
  class OptionsProviderObserver; end
  class ModelObserver; end
  class AppObserver; end
  class Edge; end
  class Face; end
  class << self
    attr_accessor :active_model
    def version; '2018.0'; end
    def require(path); Kernel.require(path); end
    def read_default(section, key, fallback = nil); (@store ||= {}).fetch([section, key], fallback); end
    def write_default(section, key, value); (@store ||= {})[[section, key]] = value; end
    def set_status_text(*_args); end
  end
end
module UI
  class HtmlDialog
    STYLE_DIALOG = 0
    STYLE_UTILITY = 2
    attr_reader :callbacks, :scripts, :size
    attr_reader :options, :bring_count
    def initialize(options = {}); @options = options; @callbacks = {}; @scripts = []; @visible = false; @bring_count = 0; end
    def add_action_callback(name, &block); @callbacks[name] = block; end
    def execute_script(script); @scripts << script; end
    def call(name, *parameters)
      payload = JSON.generate({ name: name, parameters: parameters, id: nil })
      @callbacks.fetch('Bridge.receive').call(nil, payload)
    end
    def set_file(*_args); end
    def set_size(width, height); @size = [width, height]; end
    def set_on_closed(&_block); end
    def show; @visible = true; end
    def visible?; @visible; end
    def bring_to_front; @bring_count += 1; end
    def calls(name)
      @scripts.map { |script| JSON.parse(script[/\ABridge\.__invoke\((.*)\);\z/m, 1]) }.select { |call| call[1] == name }.map { |call| call[2] }
    end
  end
  class << self
    attr_accessor :input_name, :answer, :input_count, :confirm_count
    def inputbox(*_args); self.input_count += 1; [input_name]; end
    def messagebox(*_args); self.confirm_count += 1; answer; end
  end
end
def file_loaded?(_path); true; end
$LOADED_FEATURES << 'sketchup.rb'
require File.expand_path('../tile_crafter/main', __dir__)
TC = BogdanDemchenko::TileCrafter
TC.define_singleton_method(:disable_preview) { |*_args| }
TC.define_singleton_method(:detach_dialog_observers) { }
TC.define_singleton_method(:attach_dialog_observers) { |*_args| }
TC.define_singleton_method(:hydrate_tagged_batch_index) { |*_args| }
TC.define_singleton_method(:selection_has_generated_target?) { |*_args| false }
model = Object.new
def model.options; @options ||= { 'UnitsOptions' => { 'LengthUnit' => 2 } }; end
Sketchup.active_model = model
UI.input_count = UI.confirm_count = 0
UI.answer = IDYES
TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
TC.show_dialog
dialog = TC.instance_variable_get(:@dialog)
checks = 0
assert = lambda do |label, condition|
  raise label unless condition
  checks += 1
end
assert.call('dialog must use the sticky utility window style', dialog.options[:style] == UI::HtmlDialog::STYLE_UTILITY)
assert.call('pre-2019 dialogs must receive the compact fallback size', dialog.size == [352, 660])
TC.tile_selection
assert.call('opening Tile Crafter again must reuse and raise the existing dialog', TC.instance_variable_get(:@dialog).equal?(dialog) && dialog.bring_count > 0)
payload = TC::DEFAULTS.dup
TC::PRESET_LEN_KEYS.each { |key| payload[key] = payload[key].to_mm }
payload.merge!(unit_code: 2, tile_w: 300, tile_h: 150, layout: 'grid')
name = "Kitchen's \"brick\""
dialog.call('save_preset', payload.to_json, name)
assert.call('inline save must skip the native name prompt', UI.input_count == 0)
assert.call('inline save must round-trip quoted names', TC.send(:preset_names) == [name])
saved = dialog.calls('setPresets').last
assert.call('save success must identify its saved name', saved[2] == name)
assert.call('summary must describe the saved dimensions', saved[1][name] == { 'mode' => 'tile', 'tile_w' => 300.0, 'tile_h' => 150.0, 'unit' => 'mm' })
assert.call('save feedback must follow persistence', dialog.calls('showOk').last == ['Preset saved.'])

payload.merge!(tile_w: 420, tile_h: 330, layout: 'tile_roof')
dialog.call('save_preset', payload.to_json, 'Roof')
metadata = TC.send(:preset_metadata, 2)
assert.call('different presets must retain different dimensions', metadata[name][:tile_w] == 300 && metadata['Roof'][:tile_w] == 420)
assert.call('different presets must retain their own surface mode', metadata[name][:mode] == 'tile' && metadata['Roof'][:mode] == 'roof')
imperial = TC.send(:preset_metadata, 0)
assert.call('preset summaries must follow model units', imperial[name][:unit] == 'in' && (imperial[name][:tile_w] - 11.811).abs < 0.001)

UI.answer = 7
payload[:tile_w] = 900
dialog.call('save_preset', payload.to_json, name)
assert.call('overwrite rejection must preserve the saved snapshot', TC.send(:preset_metadata, 2)[name][:tile_w] == 300)
assert.call('same-name save must retain a confirmation', UI.confirm_count == 1)
UI.answer = IDYES
dialog.call('save_preset', payload.to_json, name)
assert.call('confirmed overwrite must update the snapshot', TC.send(:preset_metadata, 2)[name][:tile_w] == 900)

UI.input_name = 'Legacy preset'
dialog.call('save_preset', payload.to_json)
assert.call('legacy save must retain its native prompt', UI.input_count == 1 && TC.send(:preset_names).include?('Legacy preset'))
dialog.call('save_preset', payload.to_json, '  ')
assert.call('an empty inline name must not open a native prompt', UI.input_count == 1)
dialog.call('delete_preset', 'Roof')
assert.call('delete must refresh both names and snapshot metadata', !dialog.calls('setPresets').last[0].include?('Roof') && !dialog.calls('setPresets').last[1].key?('Roof'))
puts "Preset verification passed (#{checks} checks)."
