# frozen_string_literal: true

# Run with load in SketchUp's Ruby console after loading Tile Crafter.
# Builds a wall with a door notch (outer loop) and a window hole (inner loop) plus
# a perpendicular wall forming an inside corner, tiles both with a filled grout bed,
# and checks: (1) no generated geometry lies inside an opening, (2) the grout bed is
# present and joint-sized, (3) the losing wall stops thickness + joint short of the
# corner so a grout joint remains. Uses a temporary operation which is always aborted.
raise "Run this check inside SketchUp" unless defined?(Sketchup)
require "set"

tc = BogdanDemchenko::TileCrafter
model = Sketchup.active_model
mm = lambda { |v| v.to_f / 25.4 }
pt = lambda { |x, y, z| Geom::Point3d.new(mm.call(x), mm.call(y), mm.call(z)) }
in_poly = lambda do |x, y, poly|
  inside = false; j = poly.length - 1
  poly.each_with_index do |a, i|
    b = poly[j]
    inside = !inside if ((a[1] > y) != (b[1] > y)) && (x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0])
    j = i
  end
  inside
end
near_loop = lambda do |x, y, loops, tol|
  loops.any? do |l|
    l.each_with_index.any? do |a, i|
      b = l[(i + 1) % l.length]
      dx = b[0] - a[0]; dy = b[1] - a[1]; ll = dx * dx + dy * dy
      t = ll > 0 ? [[((x - a[0]) * dx + (y - a[1]) * dy) / ll, 0.0].max, 1.0].min : 0.0
      Math.hypot(x - (a[0] + t * dx), y - (a[1] + t * dy)) < tol
    end
  end
end
collect = nil
collect = lambda do |ents, tr, acc|
  ents.each do |e|
    acc << [e, tr] if e.is_a?(Sketchup::Face)
    collect.call(e.entities, tr * e.transformation, acc) if e.is_a?(Sketchup::Group)
  end
  acc
end

# layout, [tile w, h] mm, door notch x-range mm (door touches the frame start or end)
cases = [
  ["grid", [1200, 600], [50, 824]],
  ["grid", [1200, 600], [1076, 1850]],
  ["tile_hexagon", [200, 200], [1076, 1850]],
  ["stone_cobble", [1200, 600], [1076, 1850]]
]
results = []
cases.each do |layout, size, notch|
  started = model.start_operation("Verify openings and corners", true)
  raise "Could not start verification" unless started
  begin
    root = model.active_entities.add_group
    ents = root.entities
    n0, n1 = notch
    ents.add_face([pt.call(0, 0, 0), pt.call(n0, 0, 0), pt.call(n0, 0, 2200), pt.call(n1, 0, 2200),
                   pt.call(n1, 0, 0), pt.call(1900, 0, 0), pt.call(1900, 0, 3000), pt.call(0, 0, 3000)])
    unless (200..800).cover?(n0) || (200..800).cover?(n1) || (n0 < 200 && n1 > 800)
      hole = ents.add_face([pt.call(200, 0, 1200), pt.call(800, 0, 1200), pt.call(800, 0, 1800), pt.call(200, 0, 1800)])
      hole.erase! if hole
    end
    wall_a = ents.grep(Sketchup::Face).max_by(&:area)
    wall_a.reverse! if wall_a.normal.y > 0
    wall_b = ents.add_face([pt.call(0, 0, 0), pt.call(0, -1500, 0), pt.call(0, -1500, 3000), pt.call(0, 0, 3000)])
    wall_b.reverse! if wall_b.normal.x < 0

    s = tc.send(:deep_dup_defaults)
    s[:layout] = layout; s[:tile_w] = mm.call(size[0]); s[:tile_h] = mm.call(size[1])
    s[:grout] = mm.call(2); s[:grout_fill] = 0.85; s[:depth] = mm.call(10)
    grout = tc.send(:get_or_create_material, model, "Grout_HZ", s[:grout_rgb])
    pick = tc.send(:build_tile_picker, model, s)
    ids = [wall_a.entityID, wall_b.entityID].to_set
    stone = tc::STONE_TYPES.key?(layout) || tc::PATTERN_TYPES.include?(layout)
    groups = [wall_a, wall_b].map do |face|
      tg = ents.add_group
      if stone
        tc.send(:tile_stone_face, face, pick, grout, tg.entities, s, Set.new, ids)
      else
        tc.send(:tile_face, face, pick, grout, ids, Set.new, tg.entities, s)
      end
      tg
    end

    # (1) nothing inside an opening; (2) a joint-sized grout bed exists.
    [[wall_a, groups[0], "wall A"], [wall_b, groups[1], "wall B"]].each do |face, tg, label|
      nrm = face.normal
      xa = Z_AXIS.cross(nrm).normalize
      inv = Geom::Transformation.axes(face.vertices[0].position, xa, nrm.cross(xa).normalize, nrm).inverse
      outer = face.outer_loop.vertices.map { |v| p = v.position.transform(inv); [p.x.to_f, p.y.to_f] }
      holes = face.loops.reject(&:outer?).map { |l| l.vertices.map { |v| p = v.position.transform(inv); [p.x.to_f, p.y.to_f] } }
      faces = collect.call(tg.entities, tg.transformation, [])
      stray = faces.count do |f, tr|
        mesh = f.mesh
        (1..mesh.count_polygons).any? do |i|
          t = mesh.polygon_points_at(i)
          c = Geom::Point3d.new((t[0].x + t[1].x + t[2].x) / 3.0, (t[0].y + t[1].y + t[2].y) / 3.0,
                                (t[0].z + t[1].z + t[2].z) / 3.0).transform(tr).transform(inv)
          next false if c.z.abs > mm.call(200)
          on_face = in_poly.call(c.x, c.y, outer) && holes.none? { |h| in_poly.call(c.x, c.y, h) }
          !on_face && !near_loop.call(c.x, c.y, [outer] + holes, mm.call(3))
        end
      end
      grout_front = faces.select { |f, tr| f.material && f.material.display_name.start_with?("Grout") && f.normal.transform(tr).transform(inv).z > 0.99 }
                         .inject(0.0) { |t, (f, _tr)| t + f.area } * 0.00064516
      face_m2 = face.area * 0.00064516
      raise "#{layout} #{notch}: #{label} has #{stray} face(s) inside an opening" unless stray.zero?
      unless grout_front > face_m2 * 0.004 && grout_front < face_m2 * 0.15
        raise "#{layout} #{notch}: #{label} grout bed #{grout_front.round(4)} m2 is not joint-sized (face #{face_m2.round(3)} m2)"
      end
    end

    # (3) inside corner: the losing wall (B) stops depth + joint short of the corner.
    b_tiles = collect.call(groups[1].entities, groups[1].transformation, [])
                     .select { |f, _tr| f.material.nil? || !f.material.display_name.start_with?("Grout") }
    near = b_tiles.map { |f, tr| f.vertices.map { |v| v.position.transform(tr) } }.flatten
                  .select { |p| p.z > mm.call(700) && p.z < mm.call(900) }
    max_y = near.map { |p| p.y.to_f }.max
    raise "#{layout} #{notch}: corner tiles reach y=#{(max_y * 25.4).round(1)} mm; expected <= -11.9" if max_y && max_y > mm.call(-11.9)
    results << "#{layout} #{size.join('x')} door #{notch.join('-')}: passed"
  ensure
    model.abort_operation
  end
end
puts results.join("\n")
