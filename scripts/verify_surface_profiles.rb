#!/usr/bin/env ruby
require_relative 'verify_generation'
layouts = (TC::LAYOUTS + TC::STONE_TYPES.keys + TC::PATTERN_TYPES) - TC::ROOF_TYPES
checks = 0
layouts.each do |layout|
  [1.mm, 10.mm, 100.mm].each do |depth|
    [2.mm, 100.mm, 6000.mm].each do |span|
      detail = TC.send(:surface_detail, layout, depth, span)
      raise "Corner exceeds footprint: #{layout}" unless detail[:radius].between?(0, span * 0.20)
      raise "Relief exceeds stock: #{layout}" unless detail[:relief].between?(0, depth * 0.35)
      raise "Unbounded relief: #{layout}" unless detail[:relief] <= 8.mm
      checks += 1
    end
  end
end
raise 'Large ceramic rounded like a pillow' unless TC.send(:surface_detail, 'grid', 10.mm, 6000.mm)[:radius] <= 1.5.mm
raise 'Wood edge too rounded' unless TC.send(:surface_detail, 'tile_wood_plank', 18.mm, 150.mm)[:radius] <= 0.8.mm
[0, 0.5.mm, 10.mm].each do |depth|
  [0, 0.85, 1].each do |fill|
    [0, 1.mm, 20.mm].each do |bevel|
      height = TC.send(:surface_joint_height, depth, fill, bevel)
      raise 'Mortar outside stock' unless height.between?(0, depth)
      raise 'Mortar above shoulder' if depth > bevel + 0.3.mm && height > depth - bevel - 0.3.mm + 1.0e-9
      checks += 1
    end
  end
end
# Exercise the real colour loop. Previously an unrelated pasted expression raised
# NameError and every mortar-bed caller silently fell back to a flat single colour.
original = TC.method(:get_or_create_material)
TC.define_singleton_method(:get_or_create_material) { |_model, _name, rgb| rgb }
begin
  first = TC.send(:color_variants, nil, 'Grout_HZ', [130, 127, 120], 0.06, 5)
  second = TC.send(:color_variants, nil, 'Grout_HZ', [130, 127, 120], 0.06, 5)
  raise 'Shade pool missing / unstable' unless first.length == 5 && first == second
  raise 'Duplicate shade weighting' unless first.uniq == first
ensure
  TC.define_singleton_method(:get_or_create_material, original)
end
puts "Surface verification passed (#{checks} dimensional cases, corner caps, stable mortar shades)."
