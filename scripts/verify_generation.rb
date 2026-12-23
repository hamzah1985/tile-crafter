#!/usr/bin/env ruby
# frozen_string_literal: true

# Exercise the real generation transaction and preview lifecycle without SketchUp.
# Geometry construction is replaced at its boundary; all transaction decisions run
# in main.rb. Run: ruby scripts/verify_generation.rb
require "set"
require_relative "sketchup_units_stub"

class Numeric
  def mm; to_f / 25.4; end
  def cm; mm * 10; end
  def m; mm * 1000; end
  def inch; to_f; end
  def feet; to_f * 12; end
  def to_l; to_f; end
end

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
  class Face
    attr_accessor :material, :behavior, :model
    attr_reader :attributes

    def initialize(behavior)
      @behavior = behavior
      @material = :existing_grout
      @attributes = {}
    end

    def entityID; object_id; end
    def valid?; true; end
    def get_attribute(_dict, key, fallback = nil); @attributes.fetch(key, fallback); end
    def delete_attribute(_dict, key)
      raise "Attribute deletion outside operation" unless @model.operation_open
      @attributes.delete(key)
    end
  end

  class << self
    attr_accessor :active_model
    def require(path); Kernel.require(path); end
    def read_default(_section, _key, fallback = nil); fallback; end
    def write_default(*_args); true; end
    def set_status_text(*_args); end
  end
end

def file_loaded?(_path); true; end

$LOADED_FEATURES << "sketchup.rb"
require File.expand_path("../tile_crafter/main", __dir__)
TC = BogdanDemchenko::TileCrafter

class FakeEntity
  attr_accessor :alive

  def initialize; @alive = true; end
  def entityID; object_id; end
  def valid?; @alive; end
  def erase!; @alive = false; end
end

class FakeEntities
  include Enumerable
  attr_reader :items

  def initialize; @items = []; end
  def each(&block); @items.select(&:valid?).each(&block); end
  def add_cpoint(_point); add_piece; end
  def add_piece; @items << FakeEntity.new; @items.last; end
  def add_group; @items << FakeGroup.new(self); @items.last; end
end

class FakeGroup < FakeEntity
  attr_accessor :name
  attr_reader :entities

  def initialize(parent)
    super()
    @parent = parent
    @entities = FakeEntities.new
  end

  def set_attribute(*_args); end

  def explode
    @parent.items.concat(@entities.to_a)
    erase!
  end
end

class FakeModel
  attr_reader :selection, :active_entities, :commits, :aborts, :active_view, :operation_names, :operation_open

  def initialize(behaviors)
    @selection = behaviors.map { |behavior| Sketchup::Face.new(behavior) }
    @selection.each { |face| face.model = self }
    @active_entities = FakeEntities.new
    @commits = @aborts = 0
    @operation_names = []
    @active_view = Object.new
    def @active_view.invalidate; end
  end

  def materials; []; end

  def start_operation(name, *_args)
    raise "Nested operation" if @operation_open
    @operation_open = true
    @operation_names << name
    @before_entities = @active_entities.to_a
    @before_materials = @selection.map(&:material)
    @before_attributes = @selection.map { |face| face.attributes.dup }
    true
  end

  def commit_operation; @commits += 1; @operation_open = false; end

  def abort_operation
    @aborts += 1
    @operation_open = false
    (@active_entities.to_a - @before_entities).each(&:erase!)
    @before_entities.each { |entity| entity.alive = true }
    @selection.zip(@before_materials) { |face, material| face.material = material }
    @selection.zip(@before_attributes) { |face, attrs| face.attributes.replace(attrs) }
  end
end

# Keep the high-level generation transaction real while replacing only the
# SketchUp geometry boundary below.
TC.define_singleton_method(:hydrate_tagged_batch_index) { |_model, *_args| }
TC.define_singleton_method(:estimate_piece_count) { |*_args| 2 }
TC.define_singleton_method(:get_or_create_material) { |*_args| :new_grout }
TC.define_singleton_method(:build_tile_picker) { |*_args| lambda { |*_coords| :tile } }
TC.define_singleton_method(:entity_persistent_id_set) { |_entities| nil }
TC.define_singleton_method(:find_tagged_batch_group) { |*_args| nil }
TC.define_singleton_method(:save_settings) { }
TC.define_singleton_method(:restore_face_material) { |face| face.material = :original }
TC.define_singleton_method(:tile_face) do |face, _picker, _grout, _faces, _edges, entities, _settings|
  face.material = :new_grout
  next 0 if face.behavior == :zero
  entities.add_piece # even a failed build can have created partial geometry
  raise NoMemoryError, "injected allocation failure" if face.behavior == :oom
  raise "injected face failure" if face.behavior == :error
  face.behavior == :empty ? 0 : 1
end

baseline = TC.send(:deep_dup_defaults)
TC.instance_variable_set(:@settings, baseline)
TC.send(:apply_settings_from, { tile_w: 900, unit_code: 2 }, baseline)

failures = []
checks = 0
check = lambda do |label, &block|
  checks += 1
  unless block.call
    failures << label
    warn "FAIL: #{label}"
  end
end

generation_source = File.read(File.expand_path("../tile_crafter/main.rb", __dir__), encoding: "UTF-8")
required_generation_methods = %w[
  tile_stone_face
  tile_relief_panel_face
  tile_slat_face
  build_terrain_run
  build_curb_run
]
check.call("specialized generation methods remain present") do
  required_generation_methods.all? do |method_name|
    generation_source =~ /^\s*def self\.#{Regexp.escape(method_name)}\b/
  end
end

check.call("partial settings preserve omitted values") do
  baseline[:tile_w] == 900.mm && baseline[:tile_h] == TC::DEFAULTS[:tile_h] &&
    baseline[:grout_rgb] == TC::DEFAULTS[:grout_rgb]
end

captured_settings = TC.instance_variable_get(:@settings)
TC.send(:load_settings)
check.call("reload keeps the settings object captured by an open dialog") do
  TC.instance_variable_get(:@settings).equal?(captured_settings)
end

nested_entities = FakeEntities.new
nested_face = Sketchup::Face.new(:ok)
nested_face.define_singleton_method(:parent) { nested_entities }
active_entities = FakeEntities.new
check.call("selected faces resolve their owning entity context") do
  TC.send(:common_entity_container, [nested_face], active_entities).equal?(nested_entities)
end

# Restore the fixture state after the reload-identity check.
TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))

[
  ["partial failed regeneration", [:ok, :error], true, false],
  ["partial empty regeneration", [:ok, :empty], true, false],
  ["entirely empty regeneration", [:empty, :empty], true, false],
  ["complete regeneration", [:ok, :ok], true, true],
  ["initial partial build", [:ok, :error], false, true]
].each do |label, behaviors, has_prior, should_commit|
  model = FakeModel.new(behaviors)
  Sketchup.active_model = model
  old_group = has_prior ? model.active_entities.add_group : nil
  old_group.entities.add_piece if old_group
  batches = old_group ? [{ model: model, ids: model.selection.map(&:entityID).to_set,
                           kind: :face, group: old_group }] : []
  TC.instance_variable_set(:@batches, batches)
  TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
  result = TC.tile_selection_run
  check.call("#{label}: correct transaction outcome") do
    should_commit ? model.commits == 1 && model.aborts.zero? : model.commits.zero? && model.aborts == 1
  end
  if should_commit
    check.call("#{label}: successful output replaces only its prior batch") do
      result[:ok] && result[:tiles] > 0 && model.active_entities.count == 1 &&
        (!old_group || !old_group.valid?)
    end
  else
    check.call("#{label}: previous geometry and source paint survive") do
      old_group.valid? && model.active_entities.to_a == [old_group] &&
        model.selection.all? { |face| face.material == :existing_grout } &&
        TC.instance_variable_get(:@batches).first[:group].equal?(old_group)
    end
    check.call("#{label}: no successful replacement is reported") do
      !result[:ok] || result[:tiles].to_i.zero?
    end
  end
end

[:stale_metadata, :clean_face].each do |fixture|
  model = FakeModel.new([:zero])
  face = model.selection.first
  face.attributes.replace("orig_mat" => "old_front", "orig_back_mat" => "old_back") if fixture == :stale_metadata
  Sketchup.active_model = model
  TC.instance_variable_set(:@batches, [])
  TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
  result = TC.tile_selection_run
  check.call("all-empty initial Generate #{fixture}: rollback and named metadata cleanup") do
    result[:ok] && result[:tiles] == 0 && model.aborts == 1 && !model.operation_open &&
      model.commits == (fixture == :stale_metadata ? 1 : 0) && face.attributes.empty? &&
      model.operation_names == (fixture == :stale_metadata ? ["Tile Faces", "Clear Tile Material Data"] : ["Tile Faces"])
  end
end

oom_model = FakeModel.new([:oom])
Sketchup.active_model = oom_model
TC.instance_variable_set(:@batches, [])
TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
oom_escaped = false
begin
  TC.tile_selection_run
rescue NoMemoryError
  oom_escaped = true
end
check.call("an allocation failure still closes the SketchUp transaction") do
  oom_escaped && oom_model.commits.zero? && oom_model.aborts == 1
end

# Exercise the layout router itself. The ordinary face transaction above keeps
# tile_face real; these narrow stubs let each specialized branch prove it was
# selected without requiring SketchUp's polygon/mesh APIs in this verifier.
generation_dispatches = []
TC.define_singleton_method(:tile_stone_face) do |face, _picker, _grout, entities, _settings, *_args|
  generation_dispatches << :stone
  face.material = :new_grout
  entities.add_piece
  1
end
TC.define_singleton_method(:tile_relief_panel_face) do |face, _picker, entities, _settings|
  generation_dispatches << :relief
  face.material = :new_grout
  entities.add_piece
  1
end
TC.define_singleton_method(:tile_slat_face) do |face, _picker, _grout, entities, _settings|
  generation_dispatches << :slat
  face.material = :new_grout
  entities.add_piece
  1
end
TC.define_singleton_method(:build_terrain_run) do |_model, _faces, _settings, _selected_group|
  generation_dispatches << :terrain
  { ok: true, kind: :terrain }
end
TC.define_singleton_method(:build_curb_run) do |_model, _settings, _selected_group|
  generation_dispatches << :curb
  { ok: true, kind: :curb }
end

[
  ["stone layout routes to the polygon stone engine", "stone_mosaic", :stone],
  ["relief panel routes to the relief engine", "panel_wave", :relief],
  ["slat panel routes to the linear panel engine", "panel_slat", :slat],
  ["terrain layout routes before face validation", "terrain_rolling", :terrain],
  ["curb layout routes before face validation", "tile_curb", :curb]
].each do |label, layout, expected_engine|
  model = FakeModel.new([:ok])
  Sketchup.active_model = model
  generation_dispatches.clear
  TC.instance_variable_set(:@batches, [])
  settings = TC.send(:deep_dup_defaults)
  settings[:layout] = layout
  TC.instance_variable_set(:@settings, settings)
  result = TC.tile_selection_run
  check.call(label) { result[:ok] && generation_dispatches == [expected_engine] }
end

class FakeRenderer
  attr_reader :updates
  def initialize; @updates = 0; end
  def update(*_args); @updates += 1; self; end
  def message; "Live preview"; end
  def cell_count; 2; end
  def truncated?; false; end
end

class FakeOverlay
  attr_accessor :enabled
  attr_reader :renderer
  def initialize; @enabled = false; end
  def update_renderer(renderer); @renderer = renderer; end
end

model = FakeModel.new([:ok])
Sketchup.active_model = model
renderer = FakeRenderer.new
overlay = FakeOverlay.new
{ preview_model: model, preview_renderer: renderer, preview_backend: overlay,
  preview_backend_kind: :overlay, preview_enabled: false }.each do |key, value|
  TC.instance_variable_set("@#{key}", value)
end
payload = { unit_code: 2, layout: "grid", tile_w: 600, tile_h: 600, grout: 2,
            depth: 10, corner_r: 0, tile_rgb: [235, 235, 230], grout_rgb: [130, 127, 120] }
state = TC.update_preview(payload)
check.call("restart after native disable re-enables the registered overlay") { overlay.enabled && state["enabled"] }
check.call("restarting refreshes and reuses the renderer") { renderer.updates == 1 && overlay.renderer.equal?(renderer) }

abort "#{failures.length} of #{checks} generation/preview checks failed." unless failures.empty?
puts "Generation/preview verification passed (#{checks} checks)."
