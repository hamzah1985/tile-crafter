#!/usr/bin/env ruby
# Pure section checks use the same lightweight SketchUp harness as generation.
require_relative 'verify_generation'
layouts = TC::ROOF_TYPES - %w[tile_barrel tile_standing_seam tile_solar]
layouts.each do |layout|
  [20.mm, 300.mm, 1200.mm].each do |width|
    profile = TC.send(:roof_section, layout, width, 12.mm)
    raise "Invalid endpoints: #{layout}" unless profile.first[0] == 0.0 && profile.last[0] == 1.0
    raise "Invalid section: #{layout}" unless profile.all? { |u, z| u.finite? && z.finite? && z >= -1.0e-9 }
    raise "Reversed section: #{layout}" unless profile.each_cons(2).all? { |a, b| b[0] > a[0] }
    raise "Unbounded rise: #{layout}" unless profile.map(&:last).max <= 42.mm + 1.0e-9
  end
end
%w[tile_roman tile_corrugated tile_concrete tile_metal_tile tile_shake tile_thatch tile_roof tile_fishscale].each do |layout|
  heights = TC.send(:roof_section, layout, 300.mm, 12.mm).map(&:last)
  raise "Flat profile: #{layout}" unless heights.max - heights.min > 0.1.mm
end
puts "Roof profile verification passed (12 styles, 3 widths, 8 shaped sections)."

# Test actual overlapping course footprints and both faces of their shells,
# including random-width shakes, starter pieces and maximum weathering.
def roof_height(cell, settings, top, x, y)
  x1, x2 = cell.map(&:first).minmax
  u = (x - x1) / (x2 - x1)
  section = TC.send(:roof_section, settings[:layout], x2 - x1, settings[:depth])
  a, b = section.each_cons(2).find { |left, right| u >= left[0] - 1.0e-9 && u <= right[0] + 1.0e-9 }
  top.call(x, y) + a[1] + (b[1] - a[1]) * (u - a[0]) / (b[0] - a[0])
end

samples = 0
%w[tile_roof tile_shake tile_slate tile_concrete tile_asphalt tile_arch_shingle].each do |layout|
  [2.mm, 12.mm, 40.mm].each do |depth|
    [0.0, 1.0].each do |relief|
      settings = TC::DEFAULTS.merge(layout: layout, tile_w: 150.mm, tile_h: 400.mm,
                                   depth: depth, grout: 3.mm, stone_seed: 19)
      cells = TC.send(:pattern_cells, 0.0, 0.0, 450.mm, 650.mm, layout, settings).to_a
      tops = cells.each_with_index.map { |cell, i| TC.send(:lapped_roof_top, cell, settings, i, relief, 31) }
      raise "Starter projects beyond eave: #{layout}" if cells.any? { |c| c.map(&:last).min < 0.0 }
      heads = cells.map { |c| c.map(&:last).max }.uniq.sort
      raise "Missing shortened starter: #{layout}" unless heads.first < 400.mm - 3.mm
      cells.each_with_index do |lower, i|
        cells.each_with_index do |upper, j|
          ly1, ly2 = lower.map(&:last).minmax
          uy1, uy2 = upper.map(&:last).minmax
          next unless uy2 > ly2 + 1.0e-9
          x1 = [lower.map(&:first).min, upper.map(&:first).min].max
          x2 = [lower.map(&:first).max, upper.map(&:first).max].min
          y1 = [ly1, uy1].max; y2 = [ly2, uy2].min
          next unless x2 > x1 && y2 > y1
          (0..8).each do |xi|
            x = x1 + (x2 - x1) * xi / 8.0
            [y1, (y1 + y2) / 2.0, y2].each do |y|
              bottom = roof_height(upper, settings, tops[j], x, y) - TC.send(:roof_stock_at, layout, depth, y, uy1, uy2)
              below = roof_height(lower, settings, tops[i], x, y)
              raise "Course collision: #{layout}, depth=#{depth}, relief=#{relief}" if bottom < below - 1.0e-8
              samples += 1
            end
          end
        end
      end
    end
  end
end
raise "Shake head must taper" unless TC.send(:roof_stock_at, "tile_shake", 12.mm, 400.mm, 0, 400.mm) < 3.mm
raise "Slate must retain thickness" unless TC.send(:roof_stock_at, "tile_slate", 12.mm, 400.mm, 0, 400.mm) == 12.mm
puts "Roof overlap verification passed (#{samples} shell-clearance samples, starters, taper and weathering)."
