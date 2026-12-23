# frozen_string_literal: true
# =============================================================================
#  CustomTile — user-defined tile shapes and how they interlock
#
#  The built-in patterns each hard-code one outline. A custom tile is described
#  by a small Hash instead, so anyone can ask for the tile they actually bought:
#
#      shape   one of SHAPES — a rounded finger, an arch, an elongated hexagon…
#              "polygon" uses `points`, the outline captured from a model face
#      round   0..1  how rounded / pointed / chamfered the shape is
#      nest    0..1  how far each row tucks into the row below (0 = stacked
#              flat, 1 = as close as the grout gap allows — rounded ends nest)
#      facing  "up" | "alternate" | "down" — alternate rows are turned 180°
#      axis    "rows" (rows stagger sideways) | "columns" (columns stagger up)
#      points  [[x, y], …] 0..1 outline inside the tile box, for "polygon"
#
#  Everything here is plain Ruby on Arrays of [x, y] pairs: no SketchUp API, no
#  unit helpers, so it can be tested outside SketchUp. Lengths are whatever unit
#  the caller uses (SketchUp passes internal inches). Cells are CONVEX, which is
#  what the shared clipping/bevel path requires; a concave outline is reduced to
#  its convex hull by `outline`.
#
#  Ruby 2.2 (SketchUp 2017): no `&.`, no `Array#sum`, no `<<~`.
# =============================================================================

module BogdanDemchenko
  module TileCrafter
    module CustomTile
      SHAPES = %w[rectangle rounded capsule arch pointed chamfer hexagon diamond polygon].freeze
      FACINGS = %w[up alternate down].freeze
      AXES = %w[rows columns].freeze
      POINT_LIMIT = 48
      ARC_SEGMENTS = 6 # per quarter turn — a finger end is 12 segments

      DEFAULT = {
        shape: "capsule", round: 0.5, nest: 1.0, facing: "up", axis: "rows", points: []
      }.freeze

      # Shapes whose outline is already smooth or deliberately shaped. The shared
      # "Round corners" fillet would multiply their vertex count for no visible gain.
      SELF_ROUNDED = %w[rounded capsule arch polygon].freeze

      EPS = 1.0e-9

      # Accepts a Hash (symbol or string keys) or its JSON text and returns a clean,
      # fully populated Hash. Out-of-range numbers are clamped; unknown shapes fall
      # back to the default; malformed structure raises ArgumentError.
      def self.normalize(value)
        value = parse_json(value) if value.is_a?(String)
        return copy_default if value.nil?
        raise ArgumentError, "Custom tile must be an object." unless value.is_a?(Hash)

        source = {}
        value.each { |key, entry| source[key.to_s] = entry }
        shape = source["shape"].to_s
        shape = DEFAULT[:shape] unless SHAPES.include?(shape)
        facing = source["facing"].to_s
        facing = DEFAULT[:facing] unless FACINGS.include?(facing)
        axis = source["axis"].to_s
        axis = DEFAULT[:axis] unless AXES.include?(axis)
        {
          shape: shape,
          round: unit_number(source.fetch("round", DEFAULT[:round]), "round"),
          nest: unit_number(source.fetch("nest", DEFAULT[:nest]), "nest"),
          facing: facing,
          axis: axis,
          points: normalize_points(source.fetch("points", []))
        }
      end

      def self.copy_default
        copy = DEFAULT.dup
        copy[:points] = []
        copy
      end

      def self.parse_json(text)
        return nil if text.strip.empty?
        JSON.parse(text)
      rescue JSON::ParserError => e
        raise ArgumentError, "Custom tile is not valid JSON: #{e.message}"
      end

      def self.unit_number(value, name)
        number = value.is_a?(Numeric) ? value.to_f : Float(value.to_s)
        raise ArgumentError, "Custom tile #{name} must be finite." unless number.finite?
        [[number, 0.0].max, 1.0].min
      rescue ArgumentError, TypeError
        raise ArgumentError, "Custom tile #{name} must be a number from 0 to 1."
      end

      # Points arrive as [[x, y], …] (or flat "x,y" pairs from older text). They are
      # clamped to the unit box and capped; fewer than three distinct points mean "no
      # outline yet" and yield an empty list rather than an error.
      def self.normalize_points(value)
        return [] if value.nil?
        raise ArgumentError, "Custom tile points must be a list." unless value.is_a?(Array)
        raise ArgumentError, "Custom tile has more than #{POINT_LIMIT} points." if value.length > POINT_LIMIT

        points = value.map do |pair|
          raise ArgumentError, "Each custom tile point needs an x and a y." unless pair.is_a?(Array) && pair.length == 2
          [unit_number(pair[0], "point x"), unit_number(pair[1], "point y")]
        end
        points.uniq.length >= 3 ? points : []
      end

      # --- Outlines ---------------------------------------------------------

      # Convex counter-clockwise outline of the tile in [0, w] x [0, h].
      def self.outline(definition, w, h)
        shape = definition[:shape].to_s
        r = definition[:round].to_f
        half_min = [w, h].min / 2.0
        points =
          case shape
          when "rectangle" then rect_points(w, h)
          when "rounded"   then rounded_points(w, h, [r * half_min] * 4)
          when "capsule"   then rounded_points(w, h, [half_min] * 4)
          when "arch"
            top = r * w / 2.0
            rounded_points(w, h, [0.0, 0.0, top, top])
          when "pointed"
            rise = [r * w, h * 0.9].min
            rise < EPS ? rect_points(w, h) : [[0.0, 0.0], [w, 0.0], [w, h - rise], [w / 2.0, h], [0.0, h - rise]]
          when "chamfer"
            c = [r * half_min, half_min - EPS].min
            [[c, 0.0], [w - c, 0.0], [w, c], [w, h - c], [w - c, h], [c, h], [0.0, h - c], [0.0, c]]
          when "hexagon"
            t = r * h / 2.0
            [[w / 2.0, 0.0], [w, t], [w, h - t], [w / 2.0, h], [0.0, h - t], [0.0, t]]
          when "diamond"
            [[w / 2.0, 0.0], [w, h / 2.0], [w / 2.0, h], [0.0, h / 2.0]]
          when "polygon"
            polygon_points(definition[:points], w, h)
          else
            rect_points(w, h)
          end
        tidy(points)
      end

      def self.rect_points(w, h)
        [[0.0, 0.0], [w, 0.0], [w, h], [0.0, h]]
      end

      # Corner radii are [bottom-left, bottom-right, top-right, top-left]. They are
      # scaled down together until neighbouring corners fit on every side.
      def self.rounded_points(w, h, radii)
        bl, br, tr, tl = radii.map { |radius| [radius.to_f, 0.0].max }
        scale = 1.0
        [[bl + br, w], [tl + tr, w], [bl + tl, h], [br + tr, h]].each do |sum, room|
          scale = [scale, room / sum].min if sum > room && sum > EPS
        end
        bl *= scale; br *= scale; tr *= scale; tl *= scale
        points = []
        points << [bl, 0.0] << [w - br, 0.0]
        arc(points, w - br, br, br, -90.0)
        points << [w, h - tr]
        arc(points, w - tr, h - tr, tr, 0.0)
        points << [tl, h]
        arc(points, tl, h - tl, tl, 90.0)
        points << [0.0, bl]
        arc(points, bl, bl, bl, 180.0)
        points
      end

      def self.arc(points, cx, cy, radius, from_degrees)
        if radius < EPS
          points << [cx, cy]
          return
        end
        (0..ARC_SEGMENTS).each do |step|
          angle = (from_degrees + 90.0 * step / ARC_SEGMENTS) * Math::PI / 180.0
          points << [cx + radius * Math.cos(angle), cy + radius * Math.sin(angle)]
        end
      end

      def self.polygon_points(unit_points, w, h)
        pts = Array(unit_points)
        return rounded_points(w, h, [0.0] * 4) if pts.length < 3
        xs = pts.map { |p| p[0] }
        ys = pts.map { |p| p[1] }
        span_x = xs.max - xs.min
        span_y = ys.max - ys.min
        return rect_points(w, h) if span_x < EPS || span_y < EPS
        # Stretch the captured outline to fill the tile box exactly, so tile_w / tile_h
        # remain the real overall size of the tile.
        pts.map { |p| [(p[0] - xs.min) / span_x * w, (p[1] - ys.min) / span_y * h] }
      end

      # Convex hull, counter-clockwise, consecutive duplicates removed.
      def self.tidy(points)
        hull = convex_hull(points)
        return hull if hull
        rect_points(1.0, 1.0)
      end

      def self.convex_hull(points)
        pts = points.map { |p| [p[0].to_f, p[1].to_f] }.uniq
        return nil if pts.length < 3
        pts = pts.sort_by { |p| [p[0], p[1]] }
        lower = []
        pts.each do |p|
          lower.pop while lower.length >= 2 && cross(lower[-2], lower[-1], p) <= EPS
          lower << p
        end
        upper = []
        pts.reverse_each do |p|
          upper.pop while upper.length >= 2 && cross(upper[-2], upper[-1], p) <= EPS
          upper << p
        end
        hull = lower[0...-1] + upper[0...-1]
        hull.length >= 3 ? hull : nil
      end

      def self.cross(o, a, b)
        (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
      end

      def self.turned(poly, w, h)
        poly.map { |p| [w - p[0], h - p[1]] }
      end

      def self.transposed(poly)
        poly.map { |p| [p[1], p[0]] }.reverse
      end

      # --- Distance between convex polygons ----------------------------------

      def self.bounds(poly)
        xs = poly.map { |p| p[0] }
        ys = poly.map { |p| p[1] }
        [xs.min, ys.min, xs.max, ys.max]
      end

      def self.shifted(poly, dx, dy)
        poly.map { |p| [p[0] + dx, p[1] + dy] }
      end

      # SAT overlap test for convex polygons (touching counts as no overlap).
      def self.overlap?(a, b)
        [a, b].each do |poly|
          poly.each_with_index do |p, i|
            q = poly[(i + 1) % poly.length]
            nx = q[1] - p[1]
            ny = p[0] - q[0]
            a_proj = a.map { |v| v[0] * nx + v[1] * ny }
            b_proj = b.map { |v| v[0] * nx + v[1] * ny }
            return false if a_proj.max <= b_proj.min + EPS || b_proj.max <= a_proj.min + EPS
          end
        end
        true
      end

      def self.point_segment(px, py, a, b)
        dx = b[0] - a[0]
        dy = b[1] - a[1]
        len2 = dx * dx + dy * dy
        t = len2 < EPS ? 0.0 : ((px - a[0]) * dx + (py - a[1]) * dy) / len2
        t = [[t, 0.0].max, 1.0].min
        Math.hypot(px - (a[0] + t * dx), py - (a[1] + t * dy))
      end

      # Smallest distance between two convex polygons (0 when they overlap).
      def self.distance(a, b)
        return 0.0 if overlap?(a, b)
        best = Float::INFINITY
        [[a, b], [b, a]].each do |points, poly|
          points.each do |p|
            poly.each_with_index do |q, i|
              d = point_segment(p[0], p[1], q, poly[(i + 1) % poly.length])
              best = d if d < best
            end
          end
        end
        best
      end

      # --- Lattice ---------------------------------------------------------

      # Row-to-row distance (tile bottom to the bottom of the tile in the row above)
      # that keeps every pair of tiles at least `grout` apart, found by bisection.
      # `lower` and `upper` are the outlines of the two rows; `shift` is how far the
      # upper row is displaced sideways and `pitch_x` the spacing inside a row.
      def self.tightest_rise(lower, upper, shift, pitch_x, grout, stack)
        return stack if stack <= EPS
        lo = 0.0
        hi = stack
        36.times do
          mid = (lo + hi) / 2.0
          if clear?(lower, upper, shift, pitch_x, mid, grout)
            hi = mid
          else
            lo = mid
          end
        end
        hi
      end

      def self.clear?(lower, upper, shift, pitch_x, rise, grout)
        lbx0, lby0, lbx1, lby1 = bounds(lower)
        (-2..1).each do |k|
          moved = shifted(upper, shift + k * pitch_x, rise)
          ubx0, uby0, ubx1, uby1 = bounds(moved)
          next if ubx0 >= lbx1 + grout - EPS || ubx1 <= lbx0 - grout + EPS ||
                  uby0 >= lby1 + grout - EPS || uby1 <= lby0 - grout + EPS
          if grout <= 1.0e-7
            return false if overlap?(lower, moved)
          else
            return false if distance(lower, moved) < grout - 1.0e-7
          end
        end
        true
      end

      # Rises between successive rows: one value, or two when rows alternate.
      def self.row_rises(definition, base, turned_base, w, h, grout, stagger)
        pitch_x = w + grout
        shift = (stagger * pitch_x) % pitch_x
        stack = h + grout
        nest = definition[:nest].to_f
        floor = stack / 2.0 # rows two apart must never overlap
        pairs =
          case definition[:facing].to_s
          when "alternate" then [[base, turned_base], [turned_base, base]]
          when "down"      then [[turned_base, turned_base]]
          else                  [[base, base]]
          end
        pairs.map do |lower, upper|
          tight = tightest_rise(lower, upper, shift, pitch_x, grout, stack)
          rise = stack - nest * (stack - tight)
          [[rise, floor].max, stack].min
        end
      end

      # Tile cells covering the box [minx, maxx] x [miny, maxy]. `stagger` is the
      # fraction of a tile pitch each successive row shifts (the Bond stagger).
      # Cells are pushed onto `buffer` (an Array, or the shared capped CellBuffer).
      def self.cells(definition, minx, miny, maxx, maxy, w, h, grout, stagger, buffer = [])
        w = [w.to_f, EPS].max
        h = [h.to_f, EPS].max
        grout = [grout.to_f, 0.0].max
        stagger = [[stagger.to_f, 0.0].max, 1.0].min
        if definition[:axis].to_s == "columns"
          # Work in a frame with x and y swapped, then swap each cell back.
          lay_rows(definition, transposed(outline(definition, w, h)), miny, minx, maxy, maxx,
                   h, w, grout, stagger) { |poly| buffer << transposed(poly) }
        else
          lay_rows(definition, outline(definition, w, h), minx, miny, maxx, maxy,
                   w, h, grout, stagger) { |poly| buffer << poly }
        end
        buffer
      end

      def self.lay_rows(definition, base, minx, miny, maxx, maxy, w, h, grout, stagger)
        turned_base = turned(base, w, h)
        rises = row_rises(definition, base, turned_base, w, h, grout, stagger)
        cycle = rises.inject(0.0) { |total, rise| total + rise }
        pitch_x = w + grout
        top_row = ((maxy - miny) / (cycle / rises.length)).ceil + 3
        (-3..top_row).each do |row|
          laps, within = row.divmod(rises.length)
          y = miny + laps * cycle + (within.zero? ? 0.0 : rises[0])
          next if y > maxy || y + h < miny
          poly = definition[:facing].to_s == "down" || (definition[:facing].to_s == "alternate" && row.odd?) ? turned_base : base
          shift = (row * stagger * pitch_x) % pitch_x
          x = minx + shift - pitch_x
          while x < maxx + pitch_x
            yield shifted(poly, x, y) if x <= maxx && x + w >= minx
            x += pitch_x
          end
        end
      end
    end
  end
end
