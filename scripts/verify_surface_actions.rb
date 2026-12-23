#!/usr/bin/env ruby
# frozen_string_literal: true

# Run the production batch lookup/removal with a small in-memory SketchUp host.
# Also exercise the production overhang planning block without native geometry.
# ruby scripts/verify_surface_actions.rb
require 'set'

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
    def initialize(*_args); end
  end
end
module Sketchup
  class SelectionObserver; end
  class OptionsProviderObserver; end
  class ModelObserver; end
  class AppObserver; end
  class ComponentInstance; end
  class Entity
    attr_accessor :alive, :parent, :fail_erase
    attr_reader :attributes
    def initialize(parent)
      @parent = parent
      @alive = true
      @attributes = {}
    end
    def entityID; object_id; end
    def persistent_id; object_id; end
    def valid?; @alive; end
    def model; parent.is_a?(SurfaceModel) ? parent : parent.model; end
    def get_attribute(_dict, key, fallback = nil); @attributes.fetch(key, fallback); end
    def set_attribute(_dict, key, value); @attributes[key] = value; end
    def delete_attribute(_dict, key); @attributes.delete(key); end
    def erase!
      raise 'injected erase failure' if @fail_erase
      @alive = false
    end
  end
  class Edge < Entity
    def length; 1.0; end
    def curve; nil; end
  end
  class Face < Entity
    attr_accessor :material, :back_material
    def area; 1.0; end
  end
  class Group < Entity
    attr_reader :entities
    attr_accessor :name, :transformation
    def initialize(parent)
      super
      @entities = SurfaceEntities.new(self)
    end
    def explode
      parent.entities.items.concat(entities.to_a)
      erase!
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
module UI
  def self.messagebox(_message, *_args); IDYES; end
end
MB_YESNO = 1
IDYES = 1
def file_loaded?(_path); true; end
$LOADED_FEATURES << 'sketchup.rb'
require File.expand_path('../tile_crafter/main', __dir__)
TC = BogdanDemchenko::TileCrafter

class SurfaceEntities
  include Enumerable
  attr_reader :parent, :items
  def initialize(parent); @parent = parent; @items = []; end
  def each(&block); @items.select(&:valid?).each(&block); end
  def erase_entities(groups); groups.each(&:erase!); end
  def add_group; @items << Sketchup::Group.new(parent); @items.last; end
  def add_cpoint(_point); @items << Sketchup::Entity.new(parent); @items.last; end
end
class SurfaceSelection
  include Enumerable
  def initialize(model); @model = model; end
  def each(&block); @model.picked.select(&:valid?).each(&block); end
  def clear; @model.picked.clear; end
  def add(entities); @model.picked.concat(Array(entities)); end
  def length; to_a.length; end
  def empty?; length.zero?; end
end
class SurfaceModel
  attr_reader :entities, :materials, :commits, :aborts
  attr_accessor :picked
  def initialize
    @entities = SurfaceEntities.new(self)
    @materials = { 'front' => :original_front, 'back' => :original_back }
    @commits = @aborts = 0
    @picked = []
  end
  def selection; @selection ||= SurfaceSelection.new(self); end
  def active_entities; @entities; end
  def all_entities
    visit = lambda { |entities| entities.to_a.flat_map { |entity| [entity] + (entity.is_a?(Sketchup::Group) ? visit.call(entity.entities) : []) } }
    visit.call(@entities)
  end
  def find_entity_by_persistent_id(pid); all_entities.find { |entity| entity.persistent_id == pid }; end
  def start_operation(*_args)
    @snapshot = all_entities.map do |entity|
      [entity, entity.alive, entity.attributes.dup,
       entity.is_a?(Sketchup::Face) ? [entity.material, entity.back_material] : nil]
    end
    true
  end
  def commit_operation; @commits += 1; end
  def abort_operation
    @aborts += 1
    @snapshot.each do |entity, alive, attributes, materials|
      entity.alive = alive
      entity.attributes.replace(attributes)
      entity.material, entity.back_material = materials if materials
    end
  end
end

def fixture
  model = SurfaceModel.new
  face = Sketchup::Face.new(model)
  face.material = face.back_material = :grout
  face.attributes.replace('orig_mat' => 'front', 'orig_back_mat' => 'back')
  model.entities.items << face
  group = Sketchup::Group.new(model)
  group.attributes.replace('tilemaker' => true, 'face_pids' => face.persistent_id.to_s,
                           'face_ids' => face.entityID.to_s)
  model.entities.items << group
  model.picked = [face]
  Sketchup.active_model = model
  TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
  TC.instance_variable_set(:@batches, [])
  TC.instance_variable_set(:@batch_index_hydrated, false)
  TC.instance_variable_set(:@dialog, nil)
  [model, face, group]
end

checks = 0
assert = lambda do |label, condition|
  raise label unless condition
  checks += 1
end
model, face, original = fixture
TC.send(:hydrate_tagged_batch_index, model)
# Add a copy AFTER hydration to exercise a stale dialog index.
copy = Sketchup::Group.new(model)
copy.attributes.replace(original.attributes)
model.entities.items << copy
model.picked = [copy]
assert.call('a directly selected copied surface is recognized before Load', TC.selection_has_generated_target?(model))
model.picked = [original, copy]
assert.call('multiple selected groups have no single removable target', !TC.selection_has_generated_target?(model))
model.picked = [original, face]
assert.call('mixed group/source selection has no single removable target', !TC.selection_has_generated_target?(model))
model.picked = [Sketchup::Group.new(model)]
assert.call('an ordinary group is not a generated target', !TC.selection_has_generated_target?(model))
model.picked = [original]
assert.call('a selected generated group counts as the faces it was built from', TC.selected_face_count(model) == 1 && TC.send(:selected_faces, model) == [face])
assert.call('a selected generated group exposes its source via selected_group_sources', TC.send(:selected_group_sources, model)[:faces] == [face])
model.picked = [face]
assert.call('a plain face selection is unchanged', TC.selected_face_count(model) == 1 && TC.send(:selected_group_sources, model).nil?)
model.picked = [Sketchup::Group.new(model)]
assert.call('an ordinary group selects no faces', TC.selected_face_count(model) == 0)
model.picked = [original, copy]
assert.call('two selected groups select no faces', TC.selected_face_count(model) == 0)
face.alive = false
model.picked = [original]
assert.call('a group whose source face is gone selects no faces', TC.selected_face_count(model) == 0)
face.alive = true
model.picked = [copy]
result = TC.send(:remove_tile_batches, model, [copy], 'Remove copy')
assert.call('removing a copy erases only the copy', result == [1, 0] && !copy.valid? && original.valid?)
assert.call('a surviving owner keeps its grout and original metadata', face.material == :grout && face.back_material == :grout && face.attributes == { 'orig_mat' => 'front', 'orig_back_mat' => 'back' })
result = TC.send(:remove_tile_batches, model, [original], 'Remove last owner')
assert.call('the final owner restores front and back independently', result == [1, 1] && face.material == :original_front && face.back_material == :original_back && face.attributes.empty?)
assert.call('each successful removal is one transaction', model.commits == 2 && model.aborts.zero?)

model, face, original = fixture
copy = Sketchup::Group.new(model)
copy.attributes.replace(original.attributes)
model.entities.items << copy
# A source-face selection can still point to a surviving copy after removal.
bridge = Object.new
def bridge.call(*args); @last_call = args; end
def bridge.last_call; @last_call; end
dialog = Object.new
def dialog.visible?; true; end
TC.instance_variable_set(:@dialog, dialog)
TC.instance_variable_set(:@bridge, bridge)
TC.send(:remove_tile_batches, model, [copy], 'Remove copy by source')
assert.call('dialog retains a surviving source target after removal', bridge.last_call == ['setFaceCount', 1, 1.0, 0, true])

model, face, original = fixture
copy = Sketchup::Group.new(model)
copy.attributes.replace(original.attributes)
model.entities.items << copy
result = TC.send(:remove_tile_batches, model, [original, copy], 'Remove all')
assert.call('removing every copy restores each source once', result == [2, 1] && face.material == :original_front && face.attributes.empty?)

model, face, original = fixture
copy = Sketchup::Group.new(model)
copy.attributes.replace(original.attributes)
copy.fail_erase = true
model.entities.items << copy
failed = false
begin
  TC.send(:remove_tile_batches, model, [original, copy], 'Failed removal')
rescue RuntimeError => error
  failed = error.message == 'Could not remove every selected Tile Crafter group.'
end
assert.call('failed removal rolls back already erased groups', failed && original.valid? && copy.valid? && model.commits.zero? && model.aborts == 1)
assert.call('failed removal preserves source paint and metadata', face.material == :grout && face.attributes['orig_mat'] == 'front')
assert.call('rollback invalidates the batch index', !TC.instance_variable_get(:@batch_index_hydrated))

model, face, road = fixture
edge = Sketchup::Edge.new(model)
curb = Sketchup::Group.new(model)
curb.attributes.replace('tilemaker' => true, 'edge_pids' => edge.persistent_id.to_s, 'edge_ids' => edge.entityID.to_s)
model.entities.items.concat([edge, curb])
model.picked = [face, edge]
assert.call('the dialog can resolve a curb before its layout is persisted', TC.context_target_group(model, 'tile_curb') == curb)
assert.call('face generation keeps face-first lookup', TC.context_target_group(model, 'grid') == road)
TC.settings[:layout] = 'tile_curb'
assert.call('the mixed road face and edge selection enables curb removal', TC.selection_has_generated_target?(model))
TC.remove_selected_tiles
assert.call('curb removal erases the curb and preserves the road', !curb.valid? && road.valid? && face.material == :grout)

model, first_face, outer = fixture
second_face = Sketchup::Face.new(model)
second_face.material = second_face.back_material = :grout
second_face.attributes.replace(first_face.attributes)
inner = Sketchup::Group.new(outer)
inner.attributes.replace('tilemaker' => true, 'face_pids' => second_face.persistent_id.to_s, 'face_ids' => second_face.entityID.to_s)
model.entities.items << second_face
outer.entities.items << inner
TC.remove_all_tiles
assert.call('Remove All restores the external source of a nested batch',
            model.entities.grep(Sketchup::Group).empty? && [first_face, second_face].all? do |source|
              source.material == :original_front && source.back_material == :original_back && source.attributes.empty?
            end)

model, face, original = fixture
copy = Sketchup::Group.new(model)
copy.attributes.replace(original.attributes)
copy.transformation = :copied_position
model.entities.items << copy
model.picked = [copy]
assert.call('loading a copy keeps the exact generated group selected',
            TC.send(:select_surface_for_edit, model, copy) == 1 && model.selection.to_a == [copy])
edge = Sketchup::Edge.new(model)
model.entities.items << edge
copy.attributes['edge_pids'] = edge.persistent_id.to_s
copy.attributes['edge_ids'] = edge.entityID.to_s
renderer = TC::PreviewRenderer.allocate
renderer.instance_variable_set(:@model, model)
renderer.instance_variable_set(:@line_points, [])
renderer.instance_variable_set(:@fill_points, [])
renderer.instance_variable_set(:@fill_batches, [])
def renderer.build_one_face(_face, _layout, _limit, edge_ids, face_ids)
  @source_ids = [edge_ids.keys, face_ids.keys]
  1
end
renderer.send(:build_face_preview, 'grid')
assert.call('preview uses the selected group source face and saved trim edge',
            renderer.instance_variable_get(:@source_ids) == [[edge.entityID], [face.entityID]])

TC.define_singleton_method(:get_or_create_material) { |*_args| :grout }
def model.materials; []; end
TC.define_singleton_method(:tile_face) do |_face, _picker, _grout, _face_ids, _edge_ids, entities, _settings|
  entities.add_cpoint(nil)
  1
end
result = TC.tile_selection_run
replacement = model.selection.first
assert.call('Update replaces the selected copy and keeps its placement',
            result[:ok] && original.valid? && !copy.valid? && replacement && replacement != original &&
            replacement.transformation == :copied_position)
result = TC.tile_selection_run
assert.call('the replacement stays selected for a second Update',
            result[:ok] && original.valid? && !replacement.valid? && model.selection.length == 1 &&
            model.selection.first.transformation == :copied_position)

# Use the actual production corner planner, including its subtraction/triangulation.
# Native add_face/pushpull topology is covered by verify_openings_native.rb.
source = File.read(File.expand_path('../tile_crafter/main.rb', __dir__))
planner_start = source.index('      subtract_rect = lambda do |rect, cutters|', source.index('    def self.tile_face('))
planner_end = source.index('      # Keep the finish/capture/trim phase', planner_start)
raise 'Could not locate production overhang planner' unless planner_start && planner_end
planner = source[planner_start...planner_end]
%w[lower_left upper_left lower_right upper_right].each do |location|
  [true, false].repeated_permutation(2) do |first_reaches, second_reaches|
    minx = miny = 0.0
    maxx = maxy = 100.0
    depth = 1.0
    tol = 0.01
    cap_nx = cap_px = cap_ny = cap_py = 0.0
    nx_lo = nx_hi = ny_lo = ny_hi = px_lo = px_hi = py_lo = py_hi = 50.0
    skirts = []
    case location
    when 'lower_left'
      cap_nx = cap_ny = depth
      nx_lo = 0.0 if first_reaches
      ny_lo = 0.0 if second_reaches
      skirts = [[-1, nx_lo, 0, 100], [ny_lo, -1, 100, 0]]
    when 'upper_left'
      cap_nx = cap_py = depth
      nx_hi = 100.0 if first_reaches
      py_lo = 0.0 if second_reaches
      skirts = [[-1, 0, 0, nx_hi], [py_lo, 100, 100, 101]]
    when 'lower_right'
      cap_px = cap_ny = depth
      px_lo = 0.0 if first_reaches
      ny_hi = 100.0 if second_reaches
      skirts = [[100, px_lo, 101, 100], [0, -1, ny_hi, 0]]
    when 'upper_right'
      cap_px = cap_py = depth
      px_hi = 100.0 if first_reaches
      py_hi = 100.0 if second_reaches
      skirts = [[100, 0, 101, px_hi], [0, 100, py_hi, 101]]
    end
    face_tris = []
    eval(planner, binding, 'tile_face overhang planner')
    expected = first_reaches && second_reaches ? 1.0 : 0.0
    area = face_tris.inject(0.0) { |total, tri| total + TC.send(:poly_area2d, tri) }
    assert.call("#{location}: overhang requires both edges to meet (#{first_reaches}, #{second_reaches})", (area - expected).abs < 1.0e-9)
  end
end
puts "Surface action verification passed (#{checks} checks)."
