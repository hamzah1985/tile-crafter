#!/usr/bin/env ruby
# frozen_string_literal: true
require_relative "sketchup_units_stub"

# Custom tile: the shape/interlock engine, its settings plumbing and the
# "Use selected face" capture, run against a minimal SketchUp host.
#   ruby scripts/verify_custom_tile.rb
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

  class Vector3d
    attr_reader :x, :y, :z

    def initialize(x, y, z); @x = x.to_f; @y = y.to_f; @z = z.to_f; end

    def cross(o); Vector3d.new(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x); end

    def normalize
      len = Math.sqrt(x * x + y * y + z * z)
      Vector3d.new(x / len, y / len, z / len)
    end
  end
end

module Sketchup
  class SelectionObserver; end
  class OptionsProviderObserver; end
  class ModelObserver; end
  class AppObserver; end
  class Edge; end

  # A face that reports a flat outline in whatever plane it is given.
  class Face
    attr_reader :normal, :outer_loop

    def initialize(normal, points)
      @normal = Geom::Vector3d.new(*normal)
      vertices = points.map { |p| Struct.new(:position).new(Struct.new(:x, :y, :z).new(*p)) }
      @outer_loop = Struct.new(:vertices).new(vertices)
    end

    def area; 1.0; end
    def valid?; true; end
  end

  class << self
    attr_accessor :active_model
    def version; "2018.0"; end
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
    attr_reader :callbacks, :scripts, :size, :options

    def initialize(options = {}); @options = options; @callbacks = {}; @scripts = []; @visible = false; end
    def add_action_callback(name, &block); @callbacks[name] = block; end
    def execute_script(script); @scripts << script; end

    def call(name, *parameters)
      payload = JSON.generate({ name: name, parameters: parameters, id: nil })
      @callbacks.fetch("Bridge.receive").call(nil, payload)
    end

    def set_file(*_args); end
    def set_size(width, height); @size = [width, height]; end
    def set_on_closed(&_block); end
    def show; @visible = true; end
    def visible?; @visible; end
    def bring_to_front; end

    def calls(name)
      @scripts.map { |script| JSON.parse(script[/\ABridge\.__invoke\((.*)\);\z/m, 1]) }.select { |c| c[1] == name }.map { |c| c[2] }
    end
  end

  class << self
    def inputbox(*_args); [nil]; end
    def messagebox(*_args); IDYES; end
  end
end
def file_loaded?(_path); true; end
$LOADED_FEATURES << "sketchup.rb"
require File.expand_path("../tile_crafter/main", __dir__)

TC = BogdanDemchenko::TileCrafter
CT = TC::CustomTile
TC.define_singleton_method(:disable_preview) { |*_args| }
TC.define_singleton_method(:detach_dialog_observers) { }
TC.define_singleton_method(:attach_dialog_observers) { |*_args| }
TC.define_singleton_method(:hydrate_tagged_batch_index) { |*_args| }
TC.define_singleton_method(:selection_has_generated_target?) { |*_args| false }

checks = 0
assert = lambda do |label, condition|
  raise "FAILED: #{label}" unless condition
  checks += 1
end
raises = lambda do |label, &block|
  begin
    block.call
    raise "FAILED: #{label} (nothing raised)"
  rescue ArgumentError
    checks += 1
  end
end

convex_ccw = lambda do |poly|
  poly.each_index.all? do |i|
    CT.cross(poly[i], poly[(i + 1) % poly.length], poly[(i + 2) % poly.length]) >= -1.0e-9
  end
end

# --- Normalisation ---------------------------------------------------------
default = CT.normalize(nil)
assert.call("an absent definition is the capsule default", default[:shape] == "capsule" && default[:nest] == 1.0)
assert.call("default points are independent copies", !default[:points].equal?(CT.copy_default[:points]))
clean = CT.normalize("shape" => "hexagon", "round" => 7, "nest" => -2, "facing" => "sideways", "axis" => "columns")
assert.call("numbers clamp to 0..1", clean[:round] == 1.0 && clean[:nest] == 0.0)
assert.call("unknown facing falls back, valid axis is kept", clean[:facing] == "up" && clean[:axis] == "columns")
assert.call("an unknown shape falls back to the default", CT.normalize(shape: "blob")[:shape] == "capsule")
assert.call("JSON text round-trips", CT.normalize(CT.normalize(shape: "arch", round: 0.25).to_json)[:round] == 0.25)
raises.call("malformed JSON is rejected") { CT.normalize("{nope") }
raises.call("a list is not a definition") { CT.normalize([1, 2]) }
raises.call("a non-numeric roundness is rejected") { CT.normalize(round: "wide") }
raises.call("more than the point limit is rejected") { CT.normalize(points: Array.new(49) { |i| [i / 49.0, 0.5] }) }
raises.call("a malformed point is rejected") { CT.normalize(points: [[0, 0], [1], [1, 1]]) }
assert.call("fewer than three points mean no outline", CT.normalize(points: [[0, 0], [1, 1]])[:points] == [])

# --- Outlines --------------------------------------------------------------
CT::SHAPES.each do |shape|
  definition = CT.normalize(shape: shape, round: 0.6, points: [[0, 0.1], [0.9, 0], [1, 0.8], [0.2, 1]])
  [[3.0, 12.0], [12.0, 3.0], [6.0, 6.0]].each do |w, h|
    poly = CT.outline(definition, w, h)
    xs = poly.map(&:first)
    ys = poly.map(&:last)
    assert.call("#{shape} #{w}x#{h} outline is convex and counter-clockwise", convex_ccw.call(poly))
    assert.call("#{shape} #{w}x#{h} outline fills its box", xs.min.abs < 1.0e-6 && ys.min.abs < 1.0e-6 && (xs.max - w).abs < 1.0e-6 && (ys.max - h).abs < 1.0e-6)
  end
end
assert.call("a capsule's ends are semicircles", CT.outline(CT.normalize(shape: "capsule"), 3, 12).length == 26)

# --- Interlock -------------------------------------------------------------
# Two rounded ends nest into the gap between neighbours: their centres sit a
# grout-width-plus-diameter apart, which fixes the row pitch exactly.
w = 3.0; h = 12.0; g = 0.25
pitch = w + g
analytic = (h - w) + Math.sqrt(pitch * pitch - (pitch / 2.0)**2)
rise = CT.row_rises(CT.normalize(shape: "capsule"), CT.outline(CT.normalize(shape: "capsule"), w, h), CT.turned(CT.outline(CT.normalize(shape: "capsule"), w, h), w, h), w, h, g, 0.5)
assert.call("half-bond capsules nest at the analytic row pitch", (rise[0] - analytic).abs < 1.0e-4)
flat = CT.row_rises(CT.normalize(shape: "capsule", nest: 0), CT.outline(CT.normalize(shape: "capsule"), w, h), CT.turned(CT.outline(CT.normalize(shape: "capsule"), w, h), w, h), w, h, g, 0.5)
assert.call("no interlock stacks rows a full tile plus grout apart", (flat[0] - (h + g)).abs < 1.0e-9)
aligned = CT.row_rises(CT.normalize(shape: "capsule"), CT.outline(CT.normalize(shape: "capsule"), w, h), CT.turned(CT.outline(CT.normalize(shape: "capsule"), w, h), w, h), w, h, g, 0.0)
assert.call("aligned rounded ends cannot nest", (aligned[0] - (h + g)).abs < 1.0e-4)
assert.call("alternating rows have a separate rise each way", CT.row_rises(CT.normalize(shape: "arch", round: 1, facing: "alternate"), CT.outline(CT.normalize(shape: "arch", round: 1), 4, 8), CT.turned(CT.outline(CT.normalize(shape: "arch", round: 1), 4, 8), 4, 8), 4, 8, 0.2, 0.5).length == 2)

# --- Clearance: every pair of tiles keeps at least the grout apart ----------
clearance = lambda do |label, definition, tw, th, gap, stagger|
  cells = CT.cells(CT.normalize(definition), 0.0, 0.0, 30.0, 30.0, tw, th, gap, stagger)
  assert.call("#{label} fills the box", cells.length > 4)
  closest = Float::INFINITY
  cells.each_with_index do |a, i|
    ba = CT.bounds(a)
    cells.each_with_index do |b, j|
      next if j <= i
      bb = CT.bounds(b)
      next if ba[0] > bb[2] + gap || bb[0] > ba[2] + gap || ba[1] > bb[3] + gap || bb[1] > ba[3] + gap
      closest = [closest, CT.distance(a, b)].min
    end
  end
  assert.call("#{label} keeps the grout gap (closest #{closest.round(4)})", closest >= gap - 1.0e-6)
  assert.call("#{label} cells are convex and counter-clockwise", cells.all? { |c| convex_ccw.call(c) })
end
CT::SHAPES.each do |shape|
  %w[up alternate down].each do |facing|
    %w[rows columns].each do |axis|
      [0.0, 0.5, 0.3].each do |stagger|
        clearance.call("#{shape}/#{facing}/#{axis}/#{stagger}",
                       { shape: shape, facing: facing, axis: axis, round: 0.5, points: [[0, 0.1], [0.9, 0], [1, 0.8], [0.2, 1]] },
                       4.0, 7.0, 0.2, stagger)
      end
    end
  end
end

# Columns mirror rows: the same tile laid with columns shifting is the transpose.
rows_layout = CT.cells(CT.normalize(shape: "capsule", axis: "rows"), 0, 0, 40, 40, 3, 12, 0.25, 0.5)
cols_layout = CT.cells(CT.normalize(shape: "capsule", axis: "columns"), 0, 0, 40, 40, 12, 3, 0.25, 0.5)
assert.call("a rows layout and its transposed columns layout have equal counts", rows_layout.length == cols_layout.length)

# --- Settings plumbing -----------------------------------------------------
host = Object.new
host.define_singleton_method(:options) { { "UnitsOptions" => { "LengthUnit" => 2 } } }
Sketchup.active_model = host
settings = TC.send(:deep_dup_defaults)
settings[:layout] = "tile_custom"
settings[:custom_tile] = CT.normalize(shape: "arch", round: 0.8, facing: "alternate", nest: 0.4)
dump = TC.send(:settings_to_h, settings)
assert.call("settings export carries the custom tile", dump[:custom_tile][:shape] == "arch")
restored = TC.send(:deep_dup_defaults)
TC.send(:apply_settings_h, JSON.parse(JSON.generate(dump), symbolize_names: true), restored)
assert.call("a stamped tiling restores its custom tile", restored[:custom_tile] == settings[:custom_tile] && restored[:layout] == "tile_custom")
older = TC.send(:deep_dup_defaults)
TC.send(:apply_settings_h, { layout: "grid" }, older)
assert.call("an older stamped tiling keeps the default custom tile", older[:custom_tile] == CT.normalize(nil))
partial = TC.send(:deep_dup_defaults)
TC.send(:apply_settings_from, { custom_tile: { shape: "diamond" } }, partial)
assert.call("a dialog payload updates the custom tile", partial[:custom_tile][:shape] == "diamond")
TC.send(:apply_settings_from, { tile_w: 300, unit_code: 2 }, partial)
assert.call("a payload without it leaves the custom tile alone", partial[:custom_tile][:shape] == "diamond")
raises.call("a bad custom tile in a payload is rejected") { TC.send(:apply_settings_from, { custom_tile: { nest: "x" } }, partial) }
assert.call("tile_custom is a valid saved layout", TC::PATTERN_TYPES.include?("tile_custom"))
assert.call("defaults are not shared between settings", !TC.send(:deep_dup_defaults)[:custom_tile].equal?(TC.send(:deep_dup_defaults)[:custom_tile]))

TC.instance_variable_set(:@settings, settings)
TC.send(:save_settings)
TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
TC.send(:load_settings)
assert.call("the custom tile survives a restart", TC.settings[:custom_tile][:shape] == "arch" && TC.settings[:custom_tile][:round] == 0.8)

# --- Cells reach the shared pipeline ---------------------------------------
settings[:tile_w] = 76.mm
settings[:tile_h] = 305.mm
settings[:grout] = 3.mm
settings[:offset_ratio] = 0.5
settings[:custom_tile] = CT.normalize(shape: "capsule")
cells = TC.send(:pattern_cells, 0.0, 0.0, 40.0, 40.0, "tile_custom", settings)
assert.call("pattern_cells lays custom tiles", cells.length > 20 && cells.all? { |c| c.length >= 3 })
settings[:grout] = 0.0
assert.call("a zero grout gap still lays tiles", TC.send(:pattern_cells, 0.0, 0.0, 40.0, 40.0, "tile_custom", settings).length > 20)
settings[:tile_w] = 1.mm
settings[:tile_h] = 1.mm
begin
  TC.send(:pattern_cells, 0.0, 0.0, 5000.0, 5000.0, "tile_custom", settings)
  raise "FAILED: a huge face of tiny tiles must hit the cell cap"
rescue TC::CellBudgetExceeded
  checks += 1
end

# --- Use selected face -----------------------------------------------------
wall = ->(points) { Sketchup::Face.new([0, -1, 0], points.map { |x, z| [x, 0.0, z] }) }
capsule = CT.outline(CT.normalize(shape: "capsule"), 3.0, 12.0)
selection = [wall.call(capsule)]
model = Object.new
model.define_singleton_method(:selection) { selection }
model.define_singleton_method(:options) { { "UnitsOptions" => { "LengthUnit" => 2 } } }
found = TC.send(:capture_custom_tile, model, CT.normalize(nil))
assert.call("a wall face reads as its true size", (found[:width] - 3.0).abs < 1.0e-9 && (found[:height] - 12.0).abs < 1.0e-9)
assert.call("a capture becomes a polygon tile", found[:definition][:shape] == "polygon" && found[:definition][:points].length >= 3)
assert.call("a convex face is not reported as simplified", found[:concave] == false)
rebuilt = CT.outline(found[:definition], found[:width], found[:height])
assert.call("the captured outline reproduces the face", rebuilt.length == capsule.length)
selection.replace([wall.call([[0, 0], [4, 0], [4, 1], [1, 1], [1, 4], [0, 4]])])
l_shape = TC.send(:capture_custom_tile, model, CT.normalize(nil))
assert.call("a concave face falls back to its convex hull", l_shape[:concave] == true && l_shape[:definition][:points].length == 5)
selection.replace([Sketchup::Face.new([0, 0, 1], [[0, 0, 0], [6, 0, 0], [6, 2, 0], [0, 2, 0]])])
floor = TC.send(:capture_custom_tile, model, CT.normalize(nil))
assert.call("a face lying flat reads along X and Y", (floor[:width] - 6.0).abs < 1.0e-9 && (floor[:height] - 2.0).abs < 1.0e-9)
selection.replace([])
assert.call("capturing with nothing selected explains itself", TC.send(:capture_custom_tile, model, nil)[:error].include?("Select the face"))
selection.replace([wall.call(capsule), wall.call(capsule)])
assert.call("two faces are refused", TC.send(:capture_custom_tile, model, nil)[:error].include?("just one face"))
selection.replace([wall.call([[0, 0], [2, 0], [4, 0], [4, 6], [0, 6]])])
assert.call("a rectangle with an extra edge vertex is still convex", TC.send(:capture_custom_tile, model, nil)[:concave] == false)
selection.replace([wall.call([[0, 0], [0.01, 0], [0.01, 5], [0, 5]])])
assert.call("a sliver is refused", TC.send(:capture_custom_tile, model, nil)[:error].include?("too small"))
many = (0...100).map { |i| a = i * 2 * Math::PI / 100; [3.0 + 3.0 * Math.cos(a), 3.0 + 3.0 * Math.sin(a)] }
selection.replace([wall.call(many)])
thinned = TC.send(:capture_custom_tile, model, nil)
assert.call("a round outline is thinned to the point limit and stays convex", thinned[:definition][:points].length == CT::POINT_LIMIT && !thinned[:concave])

# --- The dialog action -----------------------------------------------------
Sketchup.active_model = model
model.define_singleton_method(:active_view) { nil }
TC.instance_variable_set(:@settings, TC.send(:deep_dup_defaults))
TC.show_dialog
dialog = TC.instance_variable_get(:@dialog)
selection.replace([wall.call(capsule)])
dialog.call("capture_custom_tile")
live = TC.settings
assert.call("the dialog action stores the captured tile", live[:layout] == "tile_custom" && live[:custom_tile][:shape] == "polygon" && (live[:tile_h].to_f - 12.0).abs < 1.0e-9)
assert.call("the dialog is told it worked", dialog.calls("showOk").last == ["Tile shape captured from the selected face."])
selection.replace([])
dialog.call("capture_custom_tile")
assert.call("the dialog is told when nothing is selected", dialog.calls("onError").last[0].include?("Select the face"))

puts "Custom tile verification passed (#{checks} checks)."
