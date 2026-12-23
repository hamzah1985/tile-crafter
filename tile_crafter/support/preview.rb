# frozen_string_literal: true

# Non-destructive viewport preview for Tile Crafter.
#
# SketchUp 2023 added Sketchup::Overlay, which can draw while the native Select
# tool remains active. Older supported hosts (back to SketchUp 2017) only allow
# viewport drawing from a custom Tool. Both backends use the same cached renderer;
# neither creates entities, materials, attributes, or undo records.

module BogdanDemchenko
  module TileCrafter
    PREVIEW_OVERLAY_ID = "hz.tile_crafter.live_preview".freeze

    class PreviewRenderer
      CELL_CAP = 1_600
      FACE_TRIANGLE_CAP = CELL_CAP * 16
      SEGMENT_CAP = 12_000
      FILL_POINT_CAP = 48_000
      TERRAIN_RES_CAP = 24
      RELIEF_RES_CAP = 28
      TRIANGLE_BUCKET_THRESHOLD = 64
      TRIANGLE_BUCKET_DIVISIONS = 24

      attr_reader :bounds, :cell_count, :message

      def initialize(model, settings)
        @model = model
        @settings = settings
        rebuild
      end

      def update(model, settings)
        @model = model
        @settings = settings
        rebuild
        self
      end

      def truncated?
        @truncated ? true : false
      end

      def draw(view)
        original_width = nil
        original_stipple = nil
        width_changed = false
        stipple_changed = false
        return if @line_points.empty? && @fill_points.empty?

        original_width = view.line_width if view.respond_to?(:line_width)
        original_stipple = view.line_stipple if view.respond_to?(:line_stipple)
        begin
          unless @fill_points.empty?
            batches = @fill_batches.empty? ? [[preview_rgb, @fill_points]] : @fill_batches
            batches.each do |rgb, points|
              next if points.empty?
              view.drawing_color = Sketchup::Color.new(rgb[0], rgb[1], rgb[2], 42)
              view.draw(GL_TRIANGLES, points)
            end
          end
        rescue StandardError => error
          # A malformed colour or fill buffer must not suppress the boundary
          # wireframe, which is still useful for diagnosing the selection.
          BogdanDemchenko::TileCrafter.log_error("preview fill", error)
        end
        begin
          unless @line_points.empty?
            if view.respond_to?(:line_stipple=)
              view.line_stipple = ""
              stipple_changed = true
            end
            if view.respond_to?(:line_width=)
              view.line_width = 2.0
              width_changed = true
            end
            view.drawing_color = Sketchup::Color.new(0, 174, 239, 255)
            view.draw(GL_LINES, @line_points)
          end
        rescue StandardError => error
          BogdanDemchenko::TileCrafter.log_error("preview lines", error)
        end
      ensure
        begin
          view.line_width = original_width if width_changed && view.respond_to?(:line_width=) && !original_width.nil?
          view.line_stipple = original_stipple if stipple_changed && view.respond_to?(:line_stipple=) && !original_stipple.nil?
        rescue StandardError => error
          BogdanDemchenko::TileCrafter.log_error("preview reset view state", error)
        end
      end

      private

      def rebuild
        @line_points = []
        @fill_points = []
        @fill_batches = []
        @bounds = Geom::BoundingBox.new
        @cell_count = 0
        @truncated = false
        @message = nil
        @preview_origin = nil
        layout = @settings.fetch(:layout, "grid").to_s
        if BogdanDemchenko::TileCrafter::TERRAIN_TYPES.key?(layout)
          build_terrain_preview
        elsif BogdanDemchenko::TileCrafter::CURB_TYPES.key?(layout)
          build_curb_preview
        else
          build_face_preview(layout)
        end
        @message ||= @cell_count > 0 ? "Live preview" : "Nothing selected to preview"
      rescue StandardError => error
        @line_points = []
        @fill_points = []
        @fill_batches = []
        @bounds = Geom::BoundingBox.new
        @cell_count = 0
        @message = "Preview unavailable: #{error.message}"
        BogdanDemchenko::TileCrafter.log_error("preview rebuild", error)
      end

      def preview_rgb
        value = if BogdanDemchenko::TileCrafter::TERRAIN_TYPES.key?(@settings[:layout].to_s)
                  @settings.fetch(:terrain_rgb, [150, 140, 120])
                else
                  @settings.fetch(:tile_rgb, [235, 235, 230])
                end
        preview_rgb_value(value)
      end

      def preview_rgb_value(value, fallback = [235, 235, 230])
        rgb = Array(value).first(3).map do |channel|
          [[channel.to_f, 0.0].max, 255.0].min.to_i
        end
        rgb.length == 3 ? rgb : fallback
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("reading preview RGB", error)
        fallback
      end

      # The viewport overlay can draw solid colours but not SketchUp material
      # textures. Match the generated colour schemes where a solid preview is
      # possible; image-backed schemes deliberately fall back to colour A.
      def preview_cell_rgb(cell)
        base = preview_rgb
        return base if BogdanDemchenko::TileCrafter::TERRAIN_TYPES.key?(@settings[:layout].to_s)

        scheme = @settings.fetch(:color_scheme, "original").to_s
        return base unless %w[checker alt_rows random].include?(scheme)

        center_x = cell.inject(0.0) { |sum, point| sum + point[0].to_f } / cell.length
        center_y = cell.inject(0.0) { |sum, point| sum + point[1].to_f } / cell.length
        step_x = [@settings.fetch(:tile_w, 600.mm).to_f.abs, 1.mm.to_f].max
        step_y = [@settings.fetch(:tile_h, 600.mm).to_f.abs, 1.mm.to_f].max
        origin_x, origin_y = @preview_origin || [0.0, 0.0]
        # Production colour schemes index from each face's local origin. Use the
        # same origin in the viewport so a face translated in the model does not
        # change checker/alternating/random material assignment.
        column = ((center_x - origin_x) / step_x).floor
        row = ((center_y - origin_y) / step_y).floor
        hash = ((column * 73_856_093) ^ (row * 19_349_663) ^
                @settings.fetch(:stone_seed, 0).to_i) & 0x7fffffff
        alternate = @settings.fetch(:tile_rgb2, base)
        third = @settings.fetch(:tile_rgb3, base)
        rgb = case scheme
              when "checker"
                (column + row).even? ? base : preview_rgb_value(alternate, base)
              when "alt_rows"
                row.even? ? base : preview_rgb_value(alternate, base)
              else
                [base, preview_rgb_value(alternate, base), preview_rgb_value(third, base)][hash % 3]
              end

        shade_count = [[@settings.fetch(:shade_count, 1).to_i, 1].max, 12].min
        return rgb if shade_count <= 1

        shade = hash % shade_count
        delta = ((shade.to_f / (shade_count - 1)) - 0.5) * 30.0
        rgb.map { |channel| [[channel + delta, 0.0].max, 255.0].min.to_i }
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("preview cell colour", error)
        base
      end

      # Keep preview selection semantics aligned with generation.  The
      # production selector is private because it is an internal policy, so
      # call it through `send` when the main extension has defined it.  The
      # fallback keeps this support file loadable in older/test hosts that do
      # not expose that helper yet.
      def selected_preview_faces
        if BogdanDemchenko::TileCrafter.respond_to?(:selected_faces, true)
          return Array(BogdanDemchenko::TileCrafter.send(:selected_faces, @model))
        end

        faces = @model.selection.grep(Sketchup::Face)
        if BogdanDemchenko::TileCrafter.respond_to?(:selectable_face?, true)
          faces.select do |face|
            begin
              BogdanDemchenko::TileCrafter.send(:selectable_face?, face)
            rescue StandardError => error
              BogdanDemchenko::TileCrafter.log_error("preview selectable face", error)
              false
            end
          end
        else
          faces.select do |face|
            face && (face.valid? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", false, $!))
          end
        end
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("preview selected faces", error)
        []
      end

      def build_face_preview(layout)
        faces = selected_preview_faces
        return if faces.empty?
        panel_config = BogdanDemchenko::TileCrafter::PANEL_TYPES[layout]
        return build_relief_preview(faces, panel_config) if panel_config && panel_config[:engine] == :relief

        selected_edge_ids = {}
        BogdanDemchenko::TileCrafter.send(:selected_edges, @model).each { |edge| selected_edge_ids[edge.entityID] = true }
        selected_face_ids = {}
        faces.each { |face| selected_face_ids[face.entityID] = true }
        remaining = CELL_CAP
        faces.each do |face|
          break if remaining <= 0 || segment_count >= SEGMENT_CAP
          next unless face && (face.valid? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", false, $!))

          line_count = @line_points.length
          fill_count = @fill_points.length
          fill_batch_count = @fill_batches.length
          fill_batch_point_count = @fill_batches.last ? @fill_batches.last[1].length : 0
          cell_count = @cell_count
          begin
            used = build_one_face(face, layout, remaining, selected_edge_ids, selected_face_ids)
            remaining -= used
          rescue StandardError => error
            @line_points.slice!(line_count, @line_points.length - line_count)
            @fill_points.slice!(fill_count, @fill_points.length - fill_count)
            @fill_batches.slice!(fill_batch_count, @fill_batches.length - fill_batch_count)
            if fill_batch_count > 0 && @fill_batches[fill_batch_count - 1]
              batch_points = @fill_batches[fill_batch_count - 1][1]
              batch_points.slice!(fill_batch_point_count, batch_points.length - fill_batch_point_count)
            end
            @cell_count = cell_count
            rebuild_bounds
            @message ||= "Preview could not draw a face: #{error.message}"
            BogdanDemchenko::TileCrafter.log_error("preview face", error)
          end
        end
        if remaining <= 0 || segment_count >= SEGMENT_CAP
          @truncated = true
          @message = "Live preview · sampled for speed"
        end
      end

      def build_one_face(face, layout, limit, selected_edge_ids, selected_face_ids)
        frame = face_frame(face, layout)
        return 0 unless frame

        to_world = frame[:to_world]
        to_local = frame[:to_local]
        outer = face.outer_loop.vertices.map do |vertex|
          point = vertex.position.transform(to_local)
          [point.x.to_f, point.y.to_f]
        end
        return 0 if outer.length < 3

        holes = []
        face.loops.each do |loop|
          next if (loop.outer? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", loop == face.outer_loop, $!))
          holes << loop.vertices.map do |vertex|
            point = vertex.position.transform(to_local)
            [point.x.to_f, point.y.to_f]
          end
        end
        loops = [outer] + holes
        xs = outer.map { |point| point[0] }
        ys = outer.map { |point| point[1] }
        minx = xs.min.to_f
        maxx = xs.max.to_f
        miny = ys.min.to_f
        maxy = ys.max.to_f
        return 0 if maxx <= minx || maxy <= miny
        @preview_origin = [minx, miny]

        face_tris = face_triangles(face, to_local)
        return 0 if face_tris.empty?
        edge_geometry = preview_edge_geometry(face, to_local, layout, minx, miny, maxx, maxy,
                                              selected_edge_ids, selected_face_ids)
        face_tris.concat(edge_geometry[:triangles])
        preview_bounds = [minx, miny, maxx, maxy]
        face_tris.each do |triangle|
          triangle.each do |point|
            preview_bounds[0] = point[0] if point[0] < preview_bounds[0]
            preview_bounds[1] = point[1] if point[1] < preview_bounds[1]
            preview_bounds[2] = point[0] if point[0] > preview_bounds[2]
            preview_bounds[3] = point[1] if point[1] > preview_bounds[3]
          end
        end
        tri_bounds = face_tris.map { |tri| polygon_bounds(tri) }
        tri_index = triangle_bucket_index(tri_bounds, preview_bounds[0], preview_bounds[1],
                                          preview_bounds[2], preview_bounds[3])
        generation_bounds = sampled_bounds(preview_bounds[0], preview_bounds[1],
                                           preview_bounds[2], preview_bounds[3], layout, limit, loops)
        cells = planned_cells(layout, generation_bounds, preview_bounds, limit)
        z = preview_height
        used = 0

        cells.each do |raw_cell|
          break if used >= limit || segment_count >= SEGMENT_CAP
          next unless raw_cell && raw_cell.length >= 3
          cell = ccw_polygon(raw_cell)
          cell_bounds = polygon_bounds(cell)
          next if cell_bounds[2] < preview_bounds[0] || cell_bounds[0] > preview_bounds[2] ||
                  cell_bounds[3] < preview_bounds[1] || cell_bounds[1] > preview_bounds[3]

          @current_fill_rgb = preview_cell_rgb(cell)
          begin
            intersects = false
            triangle_candidates(tri_index, cell_bounds, face_tris.length).each do |index|
              tri = face_tris[index]
              tri_bb = tri_bounds[index]
              next if tri_bb[2] < cell_bounds[0] || tri_bb[0] > cell_bounds[2] ||
                      tri_bb[3] < cell_bounds[1] || tri_bb[1] > cell_bounds[3]
              fragment = BogdanDemchenko::TileCrafter.send(:clip_poly_to_convex, tri, cell)
              next unless fragment && fragment.length >= 3
              next if BogdanDemchenko::TileCrafter.send(:poly_area2d, fragment) < BogdanDemchenko::TileCrafter::MIN_GEOMETRY_AREA
              intersects = true
              add_fill_polygon(fragment, z, to_world)
            end
            next unless intersects

            cell.each_with_index do |point, index|
              following = cell[(index + 1) % cell.length]
              clipped_segment_intervals(point, following, loops).each do |segment|
                add_local_segment(segment[0], segment[1], z, to_world)
              end
            end
            used += 1
            @cell_count += 1
          ensure
            @current_fill_rgb = nil
          end
        end

        # The generated boundary pieces are cut to the selected face and every hole.
        # Drawing the loops once shows those cut edges without exposing the face mesh's
        # internal triangulation seams.
        loops.each do |loop|
          loop.each_with_index do |point, index|
            add_local_segment(point, loop[(index + 1) % loop.length], z, to_world)
          end
        end
        edge_geometry[:segments].each do |segment|
          add_local_segment(segment[0], segment[1], z, to_world)
        end
        @truncated = true if cells.length >= limit
        used
      end

      # Return drawing-only skirt geometry for selected edges. The generated engines
      # add the same strips to their face triangulation; preview must plan cells over
      # that expanded envelope or it will systematically stop at the original bbox.
      def preview_edge_geometry(face, to_local, layout, minx, miny, maxx, maxy,
                                selected_edge_ids, selected_face_ids)
        triangles = []
        segments = []
        depth = @settings.fetch(:depth, 10.mm).to_f
        roof = BogdanDemchenko::TileCrafter::ROOF_TYPES.include?(layout)
        overhang = roof ? @settings.fetch(:roof_overhang, 40.mm).to_f : depth
        want_trim = @settings.fetch(:edge_trim, false) ? true : false
        return { triangles: triangles, segments: segments } if overhang <= 0.0 && !want_trim

        points = face.outer_loop.vertices.map do |vertex|
          local = vertex.position.transform(to_local)
          [local.x.to_f, local.y.to_f]
        end
        area = signed_area(points)
        outward_sign = area >= 0.0 ? 1.0 : -1.0
        edge_directions = {}
        (face.loops rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", [face.outer_loop], $!)).each do |loop|
          vertices = loop.vertices
          edges = (loop.edges rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", [], $!))
          next unless vertices.length >= 3 && edges.length == vertices.length
          loop_area = 0.0
          vertices.each_with_index do |first, index|
            second = vertices[(index + 1) % vertices.length]
            a = first.position.transform(to_local)
            b = second.position.transform(to_local)
            loop_area += a.x * b.y - b.x * a.y
          end
          loop_sign = loop_area >= 0.0 ? 1.0 : -1.0
          # Point away from the face material: into the opening for a hole loop.
          loop_sign = -loop_sign unless (loop.outer? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", true, $!))
          edges.each_with_index do |edge, index|
            first = vertices[index]; second = vertices[(index + 1) % vertices.length]
            edge_directions[edge.entityID] = [first.entityID, second.entityID, loop_sign]
          end
        end

        tolerance = [[1.mm.to_f, [maxx - minx, maxy - miny].min.to_f * 0.25].min, 1.0e-6].max
        face.edges.each do |edge|
          selected = selected_edge_ids[edge.entityID]
          vertices = edge.vertices
          first_vertex = vertices[0]
          second_vertex = vertices[1]
          first = first_vertex.position
          second = second_vertex.position
          direction = edge_directions[edge.entityID]
          edge_sign = direction ? direction[2] : outward_sign
          if direction && first_vertex.entityID == direction[1] && second_vertex.entityID == direction[0]
            first, second = second, first
          end
          a = first.transform(to_local)
          b = second.transform(to_local)
          ax = a.x.to_f; ay = a.y.to_f; bx = b.x.to_f; by = b.y.to_f
          auto_eave = roof && (ay - miny).abs < tolerance * 2.0 &&
                      (by - miny).abs < tolerance * 2.0
          next unless selected || auto_eave
          # Metal trim is a narrow bar on the selected boundary, not a tile skirt.
          # Do not show the broad overhang in the preview when that finish is active.
          next if want_trim && !selected
          next unless BogdanDemchenko::TileCrafter.send(:overhang_winner?, face, edge, selected_face_ids)

          dx = bx - ax; dy = by - ay
          length = Math.sqrt(dx * dx + dy * dy)
          next if length <= 1.0e-9
          if want_trim
            segments << [[ax, ay], [bx, by]]
            next
          end
          outward_x = edge_sign * dy / length
          outward_y = -edge_sign * dx / length
          offset_a = [ax + outward_x * overhang, ay + outward_y * overhang]
          offset_b = [bx + outward_x * overhang, by + outward_y * overhang]
          quad = ccw_polygon([[ax, ay], [bx, by], offset_b, offset_a])
          triangles << [quad[0], quad[1], quad[2]]
          triangles << [quad[0], quad[2], quad[3]]
          # The cell-edge clip only draws segments inside the original face loops;
          # add the exposed skirt perimeter explicitly so the lip is visible too.
          segments << [offset_a, offset_b]
          segments << [[ax, ay], offset_a]
          segments << [[bx, by], offset_b]
        end
        { triangles: triangles, segments: segments }
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("preview edge geometry", error)
        { triangles: [], segments: [] }
      end

      # The wave panel is a continuous sculpted heightfield, not a set of slats.
      # Draw a coarse version of the same relief function and clip each grid line to
      # the selected face loops, including openings.
      def build_relief_preview(faces, config)
        remaining = CELL_CAP
        faces.each do |face|
          if remaining < 4 || segment_count >= SEGMENT_CAP
            @truncated = true
            break
          end
          next unless face && (face.valid? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", false, $!))
          used = build_one_relief_face(face, config, remaining)
          remaining -= used
        end
        @message = @truncated ? "Wave relief wireframe · sampled for speed" : "Wave relief wireframe preview"
      end

      def build_one_relief_face(face, config, limit)
        frame = face_frame(face, @settings[:layout].to_s)
        return 0 unless frame
        to_world = frame[:to_world]
        to_local = frame[:to_local]
        outer = face.outer_loop.vertices.map do |vertex|
          point = vertex.position.transform(to_local)
          [point.x.to_f, point.y.to_f]
        end
        return 0 if outer.length < 3
        holes = []
        face.loops.each do |loop|
          next if (loop.outer? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", loop == face.outer_loop, $!))
          holes << loop.vertices.map do |vertex|
            point = vertex.position.transform(to_local)
            [point.x.to_f, point.y.to_f]
          end
        end
        loops = [outer] + holes
        bounds = polygon_bounds(outer)
        minx, miny, maxx, maxy = bounds
        width = maxx - minx
        height = maxy - miny
        return 0 if width <= 1.0e-9 || height <= 1.0e-9

        depth = [@settings.fetch(:depth, 19.mm).to_f, 1.mm.to_f].max
        wavelength = [@settings.fetch(:panel_pitch, config.fetch(:pitch, 180.mm)).to_f,
                      12.mm.to_f].max
        orientation = @settings.fetch(:panel_orient, "v").to_s
        seed = (@settings.fetch(:stone_seed, 0).to_i ^ 0x3dada7) & 0x7fffffff
        height_at = BogdanDemchenko::TileCrafter.send(:relief_height_fn,
                                         config.fetch(:relief, :wave), depth,
                                         wavelength, orientation, seed)
        step = [wavelength / 6.0, 5.mm.to_f].max
        nx = [[(width / step).ceil, 4].max, RELIEF_RES_CAP].min
        ny = [[(height / step).ceil, 4].max, RELIEF_RES_CAP].min
        while nx * ny > limit && (nx > 2 || ny > 2)
          nx = [(nx * 0.85).floor, 2].max
          ny = [(ny * 0.85).floor, 2].max
          @truncated = true
        end
        @truncated = true if (width / step).ceil > nx || (height / step).ceil > ny
        step_x = width / nx.to_f
        step_y = height / ny.to_f
        lift = 0.4.mm.to_f

        (0..ny).each do |row|
          y = miny + row * step_y
          (0...nx).each do |column|
            x = minx + column * step_x
            add_relief_line([x, y], [x + step_x, y], loops, height_at, lift, to_world)
          end
        end
        (0..nx).each do |column|
          x = minx + column * step_x
          (0...ny).each do |row|
            y = miny + row * step_y
            add_relief_line([x, y], [x, y + step_y], loops, height_at, lift, to_world)
          end
        end
        loops.each do |loop|
          loop.each_with_index do |point, index|
            following = loop[(index + 1) % loop.length]
            add_local_height_segment(point, height_at.call(point[0], point[1]) + lift,
                                     following, height_at.call(following[0], following[1]) + lift,
                                     to_world)
          end
        end
        used = nx * ny
        @cell_count += used
        used
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("wave relief preview", error)
        0
      end

      def add_relief_line(first, second, loops, height_at, lift, to_world)
        clipped_segment_intervals(first, second, loops).each do |segment|
          a = segment[0]
          b = segment[1]
          add_local_height_segment(a, height_at.call(a[0], a[1]) + lift,
                                   b, height_at.call(b[0], b[1]) + lift, to_world)
        end
      end

      def add_local_height_segment(first, first_height, second, second_height, to_world)
        return if segment_count >= SEGMENT_CAP
        a = local_to_view(first, first_height, to_world)
        b = local_to_view(second, second_height, to_world)
        return if a.distance(b) <= 1.0e-7
        @line_points << a << b
        @bounds.add(a, b)
      end

      def face_frame(face, layout)
        normal = face.normal.normalize
        world_up = Geom::Vector3d.new(0, 0, 1)
        if world_up.parallel?(normal)
          xaxis = Geom::Vector3d.new(1, 0, 0)
          xaxis = Geom::Vector3d.new(0, 1, 0) if xaxis.parallel?(normal)
          yaxis = normal.cross(xaxis).normalize
          xaxis = yaxis.cross(normal).normalize
        else
          xaxis = world_up.cross(normal).normalize
          yaxis = normal.cross(xaxis).normalize
        end
        if %w[diagonal herringbone herringbone90].include?(layout)
          angle = layout == "herringbone90" ? -Math::PI / 4.0 : Math::PI / 4.0
          cosine = Math.cos(angle)
          sine = Math.sin(angle)
          next_x = Geom::Vector3d.new(
            xaxis.x * cosine + yaxis.x * sine,
            xaxis.y * cosine + yaxis.y * sine,
            xaxis.z * cosine + yaxis.z * sine
          )
          next_y = Geom::Vector3d.new(
            yaxis.x * cosine - xaxis.x * sine,
            yaxis.y * cosine - xaxis.y * sine,
            yaxis.z * cosine - xaxis.z * sine
          )
          xaxis = next_x.normalize
          yaxis = next_y.normalize
        end
        origin = Geom::Point3d.new(0, 0, 0).project_to_plane(face.plane)
        to_world = Geom::Transformation.axes(origin, xaxis, yaxis, normal)
        { to_world: to_world, to_local: to_world.inverse }
      rescue StandardError => error
        @message ||= "Preview could not orient a face: #{error.message}"
        BogdanDemchenko::TileCrafter.log_error("preview face frame", error)
        nil
      end

      def face_triangles(face, to_local)
        triangles = []
        mesh = face.mesh
        (1..mesh.count_polygons).each do |index|
          if triangles.length >= FACE_TRIANGLE_CAP
            @truncated = true
            break
          end
          points = mesh.polygon_points_at(index)
          next unless points && points.length == 3
          tri = points.map do |point|
            local = point.transform(to_local)
            [local.x.to_f, local.y.to_f]
          end
          triangles << ccw_polygon(tri)
        end
        triangles
      rescue StandardError => error
        @message ||= "Preview could not read a face: #{error.message}"
        BogdanDemchenko::TileCrafter.log_error("preview face mesh", error)
        []
      end

      def planned_cells(layout, generation_bounds, face_bounds, limit)
        minx, miny, maxx, maxy = generation_bounds
        cells = if layout == "panel_slat"
                  panel_slat_cells(generation_bounds, face_bounds, limit)
                elsif BogdanDemchenko::TileCrafter::PANEL_TYPES.key?(layout)
                  BogdanDemchenko::TileCrafter.send(:panel_cells, minx, miny, maxx, maxy, layout, @settings)
                elsif BogdanDemchenko::TileCrafter::STONE_TYPES.key?(layout)
                  BogdanDemchenko::TileCrafter.send(:stone_cells, minx, miny, maxx, maxy, layout, @settings)
                elsif BogdanDemchenko::TileCrafter::PATTERN_TYPES.include?(layout)
                  BogdanDemchenko::TileCrafter.send(:pattern_cells, minx, miny, maxx, maxy, layout, @settings)
                elsif layout == "herringbone" || layout == "herringbone90"
                  iterator_cells(:herringbone_each, generation_bounds, limit, face_bounds)
                elsif layout == "basketweave"
                  iterator_cells(:basketweave_each, generation_bounds, limit, face_bounds)
                else
                  regular_grid_cells(generation_bounds, face_bounds, limit)
                end
        cells ||= []
        if cells.length > limit
          @truncated = true
          cells = cells.first(limit)
        end
        cells
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("preview cells", error)
        []
      end

      # Preview counterpart of the dedicated production slat engine. The compact
      # preview must use the same member+gap pitch and centred field; the generic
      # panel-cell fallback otherwise shows many narrow boards at panel_pitch.
      def panel_slat_cells(generation_bounds, face_bounds, limit)
        sample_minx, sample_miny, sample_maxx, sample_maxy = generation_bounds
        minx, miny, maxx, maxy = face_bounds
        member = [@settings.fetch(:panel_member_w, 40.mm).to_f, 5.mm.to_f].max
        gap = [@settings.fetch(:panel_gap, 20.mm).to_f, 0.0].max
        pitch = member + gap
        orient = @settings.fetch(:panel_orient, "v").to_s
        across_min, across_max = orient == "h" ? [miny, maxy] : [minx, maxx]
        along_min, along_max = orient == "h" ? [minx, maxx] : [miny, maxy]
        unless @settings.fetch(:panel_fullwall, true)
          top = [[miny + [@settings.fetch(:panel_wainscot_h, maxy - miny).to_f, 0.0].max, miny].max, maxy].min
          if orient == "h"
            across_max = [across_max, top].min
          else
            along_max = [along_max, top].min
          end
        end
        cap = @settings.fetch(:panel_cap, false) ? true : false
        cap_height = cap ? [member * 1.3, 60.mm.to_f].max : 0.0
        slat_across_max = across_max
        slat_along_max = along_max
        if cap
          if orient == "h"
            slat_across_max = [across_max - cap_height, across_min].max
          else
            slat_along_max = [along_max - cap_height, along_min].max
          end
        end
        span = slat_across_max - across_min
        return [] if span <= 1.0e-9 || pitch <= 1.0e-9
        columns = (((span - member) / pitch).floor + 1)
        columns = 1 if columns < 1
        used = (columns - 1) * pitch + member
        first = across_min + [(span - used) / 2.0, 0.0].max
        cells = []
        columns.times do |column|
          a1 = first + column * pitch
          a2 = [a1 + member, slat_across_max].min
          next if a2 - a1 <= 1.0e-9
          rect = if orient == "h"
                   [[along_min, a1], [slat_along_max, a1], [slat_along_max, a2], [along_min, a2]]
                 else
                   [[a1, along_min], [a2, along_min], [a2, slat_along_max], [a1, slat_along_max]]
                 end
          bounds = polygon_bounds(rect)
          next if bounds[2] < sample_minx || bounds[0] > sample_maxx ||
                  bounds[3] < sample_miny || bounds[1] > sample_maxy
          cells << rect
          break if cells.length >= limit
        end
        if cap && cells.length < limit
          cap_rect = if orient == "h"
                       [[along_min, across_max - cap_height], [along_max, across_max - cap_height],
                        [along_max, across_max], [along_min, across_max]]
                     else
                       [[across_min, along_max - cap_height], [across_max, along_max - cap_height],
                        [across_max, along_max], [across_min, along_max]]
                     end
          bounds = polygon_bounds(cap_rect)
          cells << cap_rect unless bounds[2] < sample_minx || bounds[0] > sample_maxx ||
                                  bounds[3] < sample_miny || bounds[1] > sample_maxy
        end
        @truncated = true if columns > limit
        cells
      end

      def iterator_cells(iterator, bounds, limit, origin_bounds = nil)
        minx, miny, maxx, maxy = bounds
        origin = origin_bounds || bounds
        origin_minx, origin_miny, origin_maxx, origin_maxy = origin
        tile_w = @settings[:tile_w].to_f
        tile_h = @settings[:tile_h].to_f
        grout = @settings[:grout].to_f
        offset_x = @settings.fetch(:offset_x, 0.0).to_f
        offset_y = @settings.fetch(:offset_y, 0.0).to_f
        cells = []
        catch(:preview_cells_full) do
          BogdanDemchenko::TileCrafter.send(iterator, origin_minx, origin_miny, origin_maxx, origin_maxy, tile_w, tile_h, grout,
                               offset_x, offset_y) do |x1, y1, x2, y2, _column, _row|
            next if x2 < minx || x1 > maxx || y2 < miny || y1 > maxy
            cells << [[x1, y1], [x2, y1], [x2, y2], [x1, y2]]
            throw :preview_cells_full if cells.length >= limit
          end
        end
        cells
      end

      def regular_grid_cells(bounds, face_bounds, limit)
        minx, miny, maxx, maxy = bounds
        face_minx, face_miny, _face_maxx, _face_maxy = face_bounds
        width = @settings[:tile_w].to_f
        height = @settings[:tile_h].to_f
        grout = @settings[:grout].to_f
        step_x = width + grout
        step_y = height + grout
        return [] if width <= 0.0 || height <= 0.0 || step_x <= 0.0 || step_y <= 0.0

        phase_x = @settings.fetch(:offset_x, 0.0).to_f % step_x
        phase_y = @settings.fetch(:offset_y, 0.0).to_f % step_y
        start_x = phase_x > 1.0e-6 ? face_minx + phase_x - step_x : face_minx
        start_y = phase_y > 1.0e-6 ? face_miny + phase_y - step_y : face_miny
        locked_bond = %w[diagonal tile_jointed].include?(@settings[:layout].to_s)
        ratio_x = locked_bond ? 0.0 : [[@settings.fetch(:offset_ratio, 0.0).to_f, 0.0].max, 1.0].min
        ratio_y = locked_bond ? 0.0 : [[@settings.fetch(:offset_ratio_y, 0.0).to_f, 0.0].max, 1.0].min
        first_row = [((miny - start_y) / step_y).floor - 1, 0].max
        last_row = ((maxy - start_y) / step_y).ceil + 1
        cells = []
        row = first_row
        while row <= last_row && cells.length < limit
          y = start_y + row * step_y
          fraction_x = (row * ratio_x) % 1.0
          fraction_x = 0.0 if fraction_x > 1.0 - 1.0e-6
          row_start = start_x - width * fraction_x
          first_column = [((minx - row_start) / step_x).floor - 1, 0].max
          last_column = ((maxx - row_start) / step_x).ceil + 1
          column = first_column
          while column <= last_column && cells.length < limit
            x = row_start + column * step_x
            fraction_y = (column * ratio_y) % 1.0
            fraction_y = 0.0 if fraction_y > 1.0 - 1.0e-6
            yy = y - height * fraction_y
            cells << [[x, yy], [x + width, yy], [x + width, yy + height], [x, yy + height]]
            column += 1
          end
          row += 1
        end
        @truncated = true if cells.length >= limit
        cells
      end

      def sampled_bounds(minx, miny, maxx, maxy, layout, limit, loops = nil)
        width = maxx - minx
        height = maxy - miny
        pitch = nominal_pitch(layout)
        estimate = ((width / pitch) + 4.0) * ((height / pitch) + 4.0)
        return [minx, miny, maxx, maxy] if estimate <= limit.to_f

        @truncated = true
        aspect = width / [height, pitch].max
        columns = [Math.sqrt(limit.to_f * [aspect, 0.05].max), 3.0].max
        rows = [limit.to_f / columns, 3.0].max
        sample_width = [width, columns * pitch].min
        sample_height = [height, rows * pitch].min
        # A centred sample is empty for frame/ring faces because the centre is a
        # hole. Score a small set of windows across the bbox and keep the one with
        # the most occupied sample points, so the preview still shows the frame.
        x_centers = [minx + sample_width * 0.5, (minx + maxx) * 0.5,
                     maxx - sample_width * 0.5].uniq
        y_centers = [miny + sample_height * 0.5, (miny + maxy) * 0.5,
                     maxy - sample_height * 0.5].uniq
        candidates = []
        x_centers.each do |center_x|
          y_centers.each do |center_y|
            candidates << [center_x - sample_width * 0.5, center_y - sample_height * 0.5,
                           center_x + sample_width * 0.5, center_y + sample_height * 0.5]
          end
        end
        return candidates.first if !loops || loops.empty?
        best = candidates.first
        best_score = -1
        candidates.each do |candidate|
          score = 0
          5.times do |row|
            5.times do |column|
              x = candidate[0] + (column + 0.5) * sample_width / 5.0
              y = candidate[1] + (row + 0.5) * sample_height / 5.0
              score += 1 if point_inside_loops?([x, y], loops)
            end
          end
          if score > best_score
            best = candidate
            best_score = score
          end
        end
        best
      end

      def nominal_pitch(layout)
        pitch = if BogdanDemchenko::TileCrafter::STONE_TYPES.key?(layout)
                  @settings.fetch(:stone_scale, 250.mm).to_f * 0.45
                elsif BogdanDemchenko::TileCrafter::PANEL_TYPES.key?(layout)
                  if layout == "panel_slat"
                    @settings.fetch(:panel_member_w, 40.mm).to_f +
                      [@settings.fetch(:panel_gap, 20.mm).to_f, 0.0].max
                  else
                    [@settings.fetch(:panel_member_w, 40.mm).to_f,
                     @settings.fetch(:panel_pitch, 60.mm).to_f].max
                  end
                else
                  [@settings[:tile_w].to_f, @settings[:tile_h].to_f].min
                end
        [pitch, 5.mm.to_f].max
      end

      def preview_height
        [@settings.fetch(:depth, 10.mm).to_f + 0.6.mm.to_f, 0.6.mm.to_f].max
      end

      def polygon_bounds(polygon)
        xs = polygon.map { |point| point[0].to_f }
        ys = polygon.map { |point| point[1].to_f }
        [xs.min, ys.min, xs.max, ys.max]
      end

      # A face with many mesh triangles must not turn every preview cell into a
      # full mesh scan. Bucket triangle bounding boxes once, then clip only the
      # spatial candidates for that cell.
      def triangle_bucket_index(bounds_list, minx, miny, maxx, maxy)
        return nil if bounds_list.length < TRIANGLE_BUCKET_THRESHOLD
        width = maxx - minx
        height = maxy - miny
        return nil if width <= 1.0e-9 || height <= 1.0e-9

        divisions = TRIANGLE_BUCKET_DIVISIONS
        step_x = width / divisions.to_f
        step_y = height / divisions.to_f
        buckets = {}
        bounds_list.each_with_index do |bounds, triangle_index|
          ix0 = bucket_coordinate(bounds[0], minx, step_x, divisions)
          ix1 = bucket_coordinate(bounds[2], minx, step_x, divisions)
          iy0 = bucket_coordinate(bounds[1], miny, step_y, divisions)
          iy1 = bucket_coordinate(bounds[3], miny, step_y, divisions)
          iy0.upto(iy1) do |iy|
            ix0.upto(ix1) do |ix|
              (buckets[iy * divisions + ix] ||= []) << triangle_index
            end
          end
        end
        { buckets: buckets, divisions: divisions, minx: minx, miny: miny,
          step_x: step_x, step_y: step_y }
      end

      def bucket_coordinate(value, minimum, step, divisions)
        coordinate = ((value - minimum) / step).floor
        coordinate = 0 if coordinate < 0
        coordinate = divisions - 1 if coordinate >= divisions
        coordinate
      end

      def triangle_candidates(index, bounds, triangle_count)
        return 0...triangle_count unless index

        divisions = index[:divisions]
        ix0 = bucket_coordinate(bounds[0], index[:minx], index[:step_x], divisions)
        ix1 = bucket_coordinate(bounds[2], index[:minx], index[:step_x], divisions)
        iy0 = bucket_coordinate(bounds[1], index[:miny], index[:step_y], divisions)
        iy1 = bucket_coordinate(bounds[3], index[:miny], index[:step_y], divisions)
        seen = {}
        candidates = []
        iy0.upto(iy1) do |iy|
          ix0.upto(ix1) do |ix|
            (index[:buckets][iy * divisions + ix] || []).each do |triangle_index|
              next if seen[triangle_index]
              seen[triangle_index] = true
              candidates << triangle_index
            end
          end
        end
        candidates
      end

      def signed_area(polygon)
        area = 0.0
        polygon.each_with_index do |point, index|
          following = polygon[(index + 1) % polygon.length]
          area += point[0] * following[1] - following[0] * point[1]
        end
        area * 0.5
      end

      def ccw_polygon(polygon)
        signed_area(polygon) < 0.0 ? polygon.reverse : polygon
      end

      def add_fill_polygon(polygon, z, to_world)
        return if polygon.length < 3
        needed = (polygon.length - 2) * 3
        if @fill_points.length + needed > FILL_POINT_CAP
          @truncated = true
          return
        end
        points = polygon.map { |point| local_to_view(point, z, to_world) }
        anchor = points[0]
        triangle_points = []
        (1...(points.length - 1)).each do |index|
          triangle_points.concat([anchor, points[index], points[index + 1]])
          @bounds.add(anchor, points[index], points[index + 1])
        end
        @fill_points.concat(triangle_points)
        rgb = @current_fill_rgb || preview_rgb
        batch = @fill_batches.last
        if batch && batch[0] == rgb
          batch[1].concat(triangle_points)
        else
          @fill_batches << [rgb, triangle_points]
        end
      end

      def add_local_segment(first, second, z, to_world)
        return if segment_count >= SEGMENT_CAP
        a = local_to_view(first, z, to_world)
        b = local_to_view(second, z, to_world)
        return if a.distance(b) <= 1.0e-7
        @line_points << a << b
        @bounds.add(a, b)
      end

      def local_to_view(point, z, to_world)
        # Active-context face positions already include SketchUp's edit transform.
        # Applying model.edit_transform again moves the overlay away from its face.
        Geom::Point3d.new(point[0], point[1], z).transform(to_world)
      end

      def segment_count
        @line_points.length / 2
      end

      # Cut a planned cell edge against the outer loop and every opening. Splitting
      # only the cell edges (instead of drawing clipped mesh fragments) avoids showing
      # the face mesh's invisible diagonal triangulation seams in the preview.
      def clipped_segment_intervals(first, second, loops)
        parameters = [0.0, 1.0]
        loops.each do |loop|
          loop.each_with_index do |point, index|
            following = loop[(index + 1) % loop.length]
            parameter = segment_intersection_parameter(first, second, point, following)
            parameters << parameter if parameter && parameter > 1.0e-8 && parameter < 1.0 - 1.0e-8
          end
        end
        parameters.sort!
        unique = []
        parameters.each do |parameter|
          unique << parameter if unique.empty? || (parameter - unique[-1]).abs > 1.0e-7
        end
        result = []
        (0...(unique.length - 1)).each do |index|
          t0 = unique[index]
          t1 = unique[index + 1]
          next if t1 - t0 <= 1.0e-8
          middle = interpolate2d(first, second, (t0 + t1) * 0.5)
          next unless point_inside_loops?(middle, loops)
          result << [interpolate2d(first, second, t0), interpolate2d(first, second, t1)]
        end
        result
      end

      def segment_intersection_parameter(a, b, c, d)
        rx = b[0] - a[0]
        ry = b[1] - a[1]
        sx = d[0] - c[0]
        sy = d[1] - c[1]
        denominator = rx * sy - ry * sx
        return nil if denominator.abs < 1.0e-10
        qx = c[0] - a[0]
        qy = c[1] - a[1]
        t = (qx * sy - qy * sx) / denominator
        u = (qx * ry - qy * rx) / denominator
        return nil if t < -1.0e-8 || t > 1.0 + 1.0e-8 || u < -1.0e-8 || u > 1.0 + 1.0e-8
        t
      end

      def interpolate2d(a, b, t)
        [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
      end

      def point_inside_loops?(point, loops)
        return false if loops.empty? || !point_inside_polygon?(point, loops[0])
        loops[1..-1].none? { |hole| point_inside_polygon?(point, hole) }
      end

      def point_inside_polygon?(point, polygon)
        x = point[0]
        y = point[1]
        inside = false
        previous = polygon.length - 1
        polygon.each_with_index do |current_point, current|
          previous_point = polygon[previous]
          crosses = (current_point[1] > y) != (previous_point[1] > y)
          if crosses
            x_at_y = (previous_point[0] - current_point[0]) *
                     (y - current_point[1]) /
                     (previous_point[1] - current_point[1]) + current_point[0]
            inside = !inside if x < x_at_y
          end
          previous = current
        end
        inside
      end

      def build_terrain_preview
        faces = selected_preview_faces
        terrain_frame = terrain_preview_frame(faces)
        return unless terrain_frame

        minx = terrain_frame[:minx]
        miny = terrain_frame[:miny]
        maxx = terrain_frame[:maxx]
        maxy = terrain_frame[:maxy]
        to_world = terrain_frame[:to_world]
        regions = terrain_frame[:regions]
        width = maxx - minx
        height = maxy - miny
        extent = [width, height].max
        return if extent <= 1.0e-9

        requested = [[@settings.fetch(:terrain_res, 64).to_i, 8].max, 192].min
        resolution = [requested, TERRAIN_RES_CAP].min
        @truncated = true if requested > resolution
        nx = [(width / extent * resolution).round, 2].max
        ny = [(height / extent * resolution).round, 2].max
        step_x = width / nx.to_f
        step_y = height / ny.to_f
        config = BogdanDemchenko::TileCrafter::TERRAIN_TYPES[@settings[:layout].to_s] ||
                 BogdanDemchenko::TileCrafter::TERRAIN_TYPES["terrain_rolling"]
        shape = config[:shape]
        octaves = [[@settings.fetch(:terrain_octaves, config[:octaves]).to_i, 1].max, 7].min
        persistence = [[@settings.fetch(:terrain_persistence, config[:persistence]).to_f, 0.0].max, 0.9].min
        ridge = [[@settings.fetch(:terrain_ridge, config[:ridge]).to_f, 0.0].max, 1.0].min
        amplitude = [@settings.fetch(:terrain_height, 3.m).to_f, 0.0].max
        feature = [@settings.fetch(:terrain_feature, 8.m).to_f, extent * 0.03, 10.mm.to_f].max
        inverse_feature = 1.0 / feature
        seed = (@settings.fetch(:stone_seed, 0).to_i ^ BogdanDemchenko::TileCrafter::TERRAIN_SALT) & 0x7fffffff
        slope_at = nil
        if config[:slope]
          slope_rng = Random.new(seed ^ 0x5f3759df)
          direction = slope_rng.rand * 2.0 * Math::PI
          magnitude = slope_rng.rand
          slope = magnitude < 0.45 ? 0.0 : ((magnitude - 0.45) / 0.55) * 0.6
          if slope > 1.0e-4
            cosine = Math.cos(direction)
            sine = Math.sin(direction)
            center_x = (minx + maxx) * 0.5
            center_y = (miny + maxy) * 0.5
            slope_at = lambda do |x, y|
              slope * (((x - center_x) * cosine + (y - center_y) * sine) / extent)
            end
          end
        end
        heights = []
        minimum = nil
        maximum = nil
        (0..ny).each do |row|
          y = miny + row * step_y
          line = []
          (0..nx).each do |column|
            x = minx + column * step_x
            value = BogdanDemchenko::TileCrafter.send(:terrain_height01, x, y, shape, octaves,
                                         persistence, ridge, inverse_feature, seed)
            value += slope_at.call(x, y) if slope_at
            minimum = value if minimum.nil? || value < minimum
            maximum = value if maximum.nil? || value > maximum
            line << value
          end
          heights << line
        end
        span = maximum && minimum ? maximum - minimum : 0.0
        normalized_at = lambda do |x, y|
          value = BogdanDemchenko::TileCrafter.send(:terrain_height01, x, y, shape, octaves,
                                       persistence, ridge, inverse_feature, seed)
          value += slope_at.call(x, y) if slope_at
          normalized = span > 1.0e-9 ? (value - minimum) / span : 0.0
          normalized = 0.0 if normalized < 0.0
          normalized = 1.0 if normalized > 1.0
          normalized = 0.0 if shape != :ridged && shape != :grass && normalized < 0.06
          normalized
        end
        point_at = lambda do |x, y|
          normalized = normalized_at.call(x, y)
          Geom::Point3d.new(x, y, amplitude * normalized).transform(to_world)
        end
        add_clipped = lambda do |first, second|
          if regions.empty?
            add_world_segment(point_at.call(first[0], first[1]), point_at.call(second[0], second[1]))
          else
            regions.each do |loops|
              clipped_segment_intervals(first, second, loops).each do |segment|
                add_world_segment(point_at.call(segment[0][0], segment[0][1]),
                                  point_at.call(segment[1][0], segment[1][1]))
              end
            end
          end
        end
        (0..ny).each do |row|
          (0...nx).each do |column|
            y = miny + row * step_y
            x0 = minx + column * step_x
            add_clipped.call([x0, y], [x0 + step_x, y])
          end
        end
        (0..nx).each do |column|
          (0...ny).each do |row|
            x = minx + column * step_x
            y0 = miny + row * step_y
            add_clipped.call([x, y0], [x, y0 + step_y])
          end
        end
        @cell_count = nx * ny
        @message = @truncated ? "Terrain wireframe · sampled for speed" : "Terrain wireframe preview"
      end

      def terrain_preview_frame(faces)
        if faces.empty?
          size = [@settings.fetch(:terrain_size, 20.m).to_f, 1.m.to_f].max
          return { minx: 0.0, miny: 0.0, maxx: size, maxy: size,
                   to_world: Geom::Transformation.new, regions: [] }
        end

        first = faces.first
        normal = first.normal.normalize
        coplanar = faces.all? do |face|
          face.normal.parallel?(normal) &&
            face.vertices.all? { |vertex| vertex.position.distance_to_plane(first.plane).abs < 0.5.mm.to_f }
        end
        unless coplanar
          @message = "Terrain preview requires one face or coplanar adjoining faces"
          return nil
        end
        xaxis = nil
        first.outer_loop.edges.each do |edge|
          vector = edge.vertices[0].position.vector_to(edge.vertices[1].position)
          if vector.length > 1.mm.to_f
            xaxis = vector.normalize
            break
          end
        end
        if xaxis.nil? || xaxis.parallel?(normal)
          reference = Geom::Vector3d.new(0, 0, 1)
          reference = Geom::Vector3d.new(1, 0, 0) if reference.parallel?(normal)
          xaxis = reference.cross(normal).normalize
        end
        yaxis = normal.cross(xaxis).normalize
        xaxis = yaxis.cross(normal).normalize
        origin = Geom::Point3d.new(0, 0, 0).project_to_plane(first.plane)
        to_world = Geom::Transformation.axes(origin, xaxis, yaxis, normal)
        to_local = to_world.inverse
        xs = []
        ys = []
        regions = []
        faces.each do |face|
          outer = face.outer_loop.vertices.map do |vertex|
            point = vertex.position.transform(to_local)
            xs << point.x.to_f
            ys << point.y.to_f
            [point.x.to_f, point.y.to_f]
          end
          holes = []
          face.loops.each do |loop|
          next if (loop.outer? rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", loop == face.outer_loop, $!))
            holes << loop.vertices.map do |vertex|
              point = vertex.position.transform(to_local)
              [point.x.to_f, point.y.to_f]
            end
          end
          regions << [outer] + holes
        end
        return nil if xs.empty? || ys.empty?
        { minx: xs.min, miny: ys.min, maxx: xs.max, maxy: ys.max,
          to_world: to_world, regions: regions }
      rescue StandardError => error
        BogdanDemchenko::TileCrafter.log_error("terrain preview frame", error)
        nil
      end

      def build_curb_preview
        edges = BogdanDemchenko::TileCrafter.send(:gather_curb_edges, @model)
        paths = BogdanDemchenko::TileCrafter.send(:order_edge_paths, edges)
        return if paths.empty?

        unit_length = [@settings[:tile_w].to_f, 50.mm.to_f].max
        joint = [@settings[:grout].to_f, 0.0].max
        width = [@settings[:tile_h].to_f, 20.mm.to_f].max
        side_mode = @settings.fetch(:curb_side, "internal").to_s
        flip = @settings.fetch(:curb_flip, false) ? true : false
        # Selected edge positions are already in active-context drawing coordinates.
        transform = Geom::Transformation.new
        paths.each do |path|
          break if segment_count >= SEGMENT_CAP
          clean = path.each_with_object([]) do |point, result|
            result << point if result.empty? || point.distance(result[-1]) > 1.0e-6
          end
          next if clean.length < 2
          closed = clean.length > 3 && clean.first.distance(clean.last) <= 1.0e-6
          closed_side_sign = nil
          if closed
            area = 0.0
            (0...(clean.length - 1)).each do |index|
              first = clean[index]
              second = clean[index + 1]
              area += first.x * second.y - second.x * first.y
            end
            internal = side_mode != "external"
            # The preview's base side vector is the right-hand side of travel.
            # For a CCW ring the interior is left; for a CW ring it is right.
            closed_side_sign = if area >= 0.0
                                 internal ? -1.0 : 1.0
                               else
                                 internal ? 1.0 : -1.0
                               end
          end
          clean.each_cons(2) do |first, second|
            add_world_segment(first.transform(transform), second.transform(transform))
          end
          total = path_length(clean)
          station = 0.0
          while station < total && @cell_count < CELL_CAP
            piece_end = [station + unit_length, total].min
            piece_length = piece_end - station
            break if piece_length <= 1.0e-7
            # Mark the centre of each unit rather than only its trailing edge.
            # This keeps the planned-piece count accurate even when a line is
            # shorter than one nominal unit (generation still makes a cut unit).
            add_curb_tick(clean, station + piece_length * 0.5, width, transform,
                          side_mode, flip, true, closed_side_sign)
            if piece_end < total - 1.0e-7 && joint > 0.1.mm.to_f
              joint_mid = [piece_end + joint * 0.5, total].min
              add_curb_tick(clean, joint_mid, width, transform, side_mode, flip, false, closed_side_sign)
            end
            station = piece_end + joint
          end
        end
        @truncated = true if @cell_count >= CELL_CAP
        @message = @truncated ? "Curb unit preview · sampled for speed" : "Curb unit preview"
      end

      def path_length(points)
        length = 0.0
        points.each_cons(2) { |first, second| length += first.distance(second) }
        length
      end

      def add_curb_tick(points, distance, width, transform, side_mode = "internal", flip = false, count_piece = false, fixed_side_sign = nil)
        walked = 0.0
        index = 0
        while index < points.length - 1
          first = points[index]
          second = points[index + 1]
          length = first.distance(second)
          if walked + length >= distance
            ratio = length > 1.0e-9 ? (distance - walked) / length : 0.0
            point = Geom.linear_combination(1.0 - ratio, first, ratio, second)
            tangent = first.vector_to(second)
            return if tangent.length <= 1.0e-9
            tangent.normalize!
            reference = Geom::Vector3d.new(0, 0, 1)
            reference = Geom::Vector3d.new(1, 0, 0) if tangent.parallel?(reference)
            side = tangent.cross(reference)
            return if side.length <= 1.0e-9
            side.normalize!
            sign = fixed_side_sign || (side_mode.to_s == "external" ? -1.0 : 1.0)
            # A closed loop's chosen side is already determined by its winding;
            # flip mirrors the curb profile in place there and does not move the
            # body across the boundary. Open paths have no inside, so flip does
            # move the preview tick to the opposite side just like generation.
            sign *= -1.0 if flip && fixed_side_sign.nil?
            side.reverse! if sign < 0.0
            side.length = width
            a = point.transform(transform)
            b = point.offset(side).transform(transform)
            add_world_segment(a, b)
            @cell_count += 1 if count_piece
            return
          end
          walked += length
          index += 1
        end
      end

      def add_world_segment(first, second)
        return if segment_count >= SEGMENT_CAP || first.distance(second) <= 1.0e-7
        @line_points << first << second
        @bounds.add(first, second)
      end

      def rebuild_bounds
        @bounds = Geom::BoundingBox.new
        @line_points.each { |point| @bounds.add(point) }
        @fill_points.each { |point| @bounds.add(point) }
      end
    end

    # Legacy backend. Pushed on the tool stack so disabling preview restores the
    # tool that was active before it (usually Select).
    class PreviewTool
      attr_reader :renderer

      def initialize(renderer)
        @renderer = renderer
        @active = false
        @stacked = false
        @stop_requested = false
      end

      def update_renderer(renderer)
        @renderer = renderer
      end

      def active?
        @active ? true : false
      end

      def stacked?
        @stacked ? true : false
      end

      def activate
        @stop_requested = false
        model = Sketchup.active_model
        return false unless model
        @active = true
        @stacked = true
        view = model.active_view
        view.invalidate if view
        Sketchup.set_status_text("Tile Crafter preview · press Esc to return to the previous tool")
        true
      end

      def deactivate(view)
        @active = false
        @stacked = false
        view.invalidate if view
        BogdanDemchenko::TileCrafter.preview_backend_deactivated(self)
      end

      def suspend(view)
        @active = false
        view.invalidate if view
      end

      def stop_requested!
        @stop_requested = true
        @active = false
      end

      def resume(view)
        if @stop_requested
          @stacked = false
          begin
            tools = Sketchup.active_model.tools
            tools.pop_tool if tools.respond_to?(:pop_tool)
          rescue StandardError => error
            BogdanDemchenko::TileCrafter.log_error("preview tool self-remove", error)
          end
          view.invalidate if view
          return
        end
        @active = true
        @stacked = true
        view.invalidate if view
      end

      def onCancel(reason, _view)
        # SketchUp reports Undo/Redo with reason 2. That callback is a
        # temporary tool interruption, not a user's request to turn live
        # preview off; cancelling here made the next dialog init relaunch a
        # tool the user had never stopped. Esc (reason 0) and an explicit tool
        # switch still end the preview normally.
        if reason.to_i == 2
          begin
            UI.start_timer(0, false) { BogdanDemchenko::TileCrafter.refresh_preview_from_selection }
          rescue StandardError => error
            BogdanDemchenko::TileCrafter.log_error("preview undo refresh", error)
          end
          return
        end

        BogdanDemchenko::TileCrafter.disable_preview(true, "Preview stopped in SketchUp.", true)
      end

      def draw(view)
        @renderer.draw(view)
      end

      def getExtents
        @renderer.bounds
      end
    end

    # Overlay is the modern non-tool backend. Defining it conditionally keeps the
    # same file loadable in SketchUp 2017-2022, where the constant does not exist.
    if defined?(Sketchup::Overlay) # rubocop:disable SketchupSuggestions/Compatibility
      class PreviewOverlay < Sketchup::Overlay
        attr_reader :renderer

        def initialize(renderer)
          super(PREVIEW_OVERLAY_ID, "Tile Crafter Preview")
          self.description = "Live, non-destructive layout preview" if respond_to?(:description=)
          @renderer = renderer
        end

        def update_renderer(renderer)
          @renderer = renderer
        end

        def draw(view)
          @renderer.draw(view)
        end

        def getExtents
          @renderer.bounds
        end

        def start
          BogdanDemchenko::TileCrafter.preview_overlay_started(self)
          model = Sketchup.active_model
          view = model.active_view if model
          view.invalidate if view
        end

        def stop(*_arguments)
          BogdanDemchenko::TileCrafter.preview_overlay_stopped(self)
        end
      end
    end

    def self.preview_active?
      @preview_enabled ? true : false
    end

    # SketchUp calls Overlay#stop both when the user disables an overlay in the
    # native panel and when it is removed from the manager. Keep the renderer
    # attached for the former so re-enabling the same overlay resumes the current
    # preview instead of drawing a stale, detached object.
    def self.preview_overlay_started(overlay)
      return unless overlay == @preview_backend
      @preview_enabled = true
      (@preview_model.active_view.invalidate rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)) if @preview_model
      @bridge.call("setPreviewState", preview_state) if @bridge
    rescue StandardError => error
      BogdanDemchenko::TileCrafter.log_error("preview overlay started", error)
    end

    def self.preview_overlay_stopped(overlay)
      return if @preview_stopping || overlay != @preview_backend
      model = @preview_model
      still_registered = false
      if model && model.respond_to?(:overlays)
        begin
          model.overlays.each { |item| still_registered = true if item.equal?(overlay) }
        rescue StandardError => error
          BogdanDemchenko::TileCrafter.log_error("preview overlay membership", error)
          still_registered = false
        end
      end
      if still_registered # merely disabled; preserve renderer/state for re-enable
        @preview_enabled = false
        state = preview_state.merge("user_disabled" => true)
        @bridge.call("setPreviewState", state) if @bridge
        # A few SketchUp versions call stop before the overlay manager finishes
        # removing an overlay. Re-check on the next UI tick so an actual remove
        # cannot leave a detached renderer behind, while a native disable keeps
        # the cached backend available for re-enable.
        UI.start_timer(0, false) do
          next unless overlay == @preview_backend && @preview_model == model
          registered = false
          begin
            model.overlays.each { |item| registered = true if item.equal?(overlay) }
          rescue StandardError => error
            BogdanDemchenko::TileCrafter.log_error("preview overlay membership recheck", error)
            registered = true # preserve state if membership cannot be queried
          end
          preview_backend_deactivated(overlay, true) unless registered
        end
        return
      end
      preview_backend_deactivated(overlay, true)
    rescue StandardError => error
      BogdanDemchenko::TileCrafter.log_error("preview overlay stopped", error)
    end

    def self.update_preview(json)
      data = json.is_a?(String) ? JSON.parse(json, symbolize_names: true) : json
      raise ArgumentError, "Preview settings are invalid." unless data.is_a?(Hash)

      settings = deep_dup_defaults
      apply_settings_h(settings_to_h(@settings), settings) if @settings
      apply_settings_from(data, settings)
      model = Sketchup.active_model
      raise ArgumentError, "Open a SketchUp model before starting preview." unless model
      disable_preview(false) if @preview_model && @preview_model != model
      @preview_model = model
      @preview_settings = settings
      if @preview_renderer
        @preview_renderer.update(model, settings)
      else
        @preview_renderer = PreviewRenderer.new(model, settings)
      end

      start_preview_backend unless @preview_backend
      @preview_backend.update_renderer(@preview_renderer) if @preview_backend.respond_to?(:update_renderer)
      # Native disable retains the registered overlay. A new dialog request must
      # turn it back on as well as refresh its renderer, or the UI reports a live
      # preview while SketchUp still has drawing disabled.
      if @preview_backend && @preview_backend_kind == :overlay && !@preview_enabled
        @preview_backend.enabled = true
      end
      @preview_enabled = !@preview_backend.nil?
      view = model.active_view
      view.invalidate if view
      state = preview_state
      @bridge.call("setPreviewState", state) if @bridge
      state
    rescue StandardError => error
      BogdanDemchenko::TileCrafter.log_error("update preview", error)
      disable_preview(false)
      state = { "enabled" => false, "error" => "Preview could not start: #{error.message}" }
      @bridge.call("setPreviewState", state) if @bridge
      state
    end

    def self.refresh_preview_from_selection
      return unless @preview_enabled && @preview_renderer && @preview_settings
      model = Sketchup.active_model
      unless model
        disable_preview(true, "Preview stopped because there is no active model.")
        return
      end
      if @preview_model != model
        disable_preview(true, "Preview stopped because the active model changed.")
        return
      end
      @preview_renderer.update(model, @preview_settings)
      view = model.active_view
      view.invalidate if view
      @bridge.call("setPreviewState", preview_state) if @bridge
      nil
    rescue StandardError => error
      BogdanDemchenko::TileCrafter.log_error("refresh preview selection", error)
      nil
    end

    def self.disable_preview(notify = true, message = nil, user_disabled = false)
      backend = @preview_backend
      model = @preview_model
      @preview_stopping = true
      if backend && @preview_backend_kind == :overlay && model && model.respond_to?(:overlays)
        (model.overlays.remove(backend) rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)) if (backend.valid? rescue BogdanDemchenko::TileCrafter.rescue_value("preview backend validity", true, $!))
      elsif backend && @preview_backend_kind == :tool && model && backend.stacked?
        if backend.active?
          # We know the preview is active, so the top stack entry is ours.
          (model.tools.pop_tool rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!))
        else
          # Another native tool is currently above PreviewTool. Mark ours for
          # removal when SketchUp resumes it; never clear the user's tool stack.
          backend.stop_requested! if backend.respond_to?(:stop_requested!)
        end
      end
      @preview_enabled = false
      @preview_backend = nil
      @preview_backend_kind = nil
      @preview_renderer = nil
      @preview_settings = nil
      @preview_model = nil
      (model.active_view.invalidate rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)) if model
      Sketchup.set_status_text("")
      if notify && @bridge
        state = { "enabled" => false, "message" => message }
        state["user_disabled"] = true if user_disabled
        @bridge.call("setPreviewState", state)
      end
      nil
    ensure
      @preview_stopping = false
    end

    def self.preview_backend_deactivated(backend, user_disabled = true)
      return if @preview_stopping || backend != @preview_backend
      model = @preview_model
      @preview_enabled = false
      @preview_backend = nil
      @preview_backend_kind = nil
      @preview_renderer = nil
      @preview_settings = nil
      @preview_model = nil
      (model.active_view.invalidate rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)) if model
      Sketchup.set_status_text("")
      if @bridge
        state = { "enabled" => false,
                  "message" => "Preview stopped in SketchUp." }
        state["user_disabled"] = true if user_disabled
        @bridge.call("setPreviewState", state)
      end
      nil
    rescue StandardError => error
      BogdanDemchenko::TileCrafter.log_error("preview deactivated", error)
      nil
    end

    def self.start_preview_backend
      model = @preview_model
      return unless model && @preview_renderer

      manager = nil
      overlay = nil
      begin
        if defined?(PreviewOverlay) && model.respond_to?(:overlays)
          manager = model.overlays
          stale = []
          manager.each do |item|
            stale << item if (item.overlay_id == PREVIEW_OVERLAY_ID rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", false, $!))
          end
          stale.each { |item| (manager.remove(item) rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)) }
          overlay = PreviewOverlay.new(@preview_renderer)
          # Register the backend reference before adding/enabling it: some hosts
          # invoke Overlay#start during manager.add, and that callback must be
          # associated with the current renderer rather than treated as stale.
          @preview_backend = overlay
          @preview_backend_kind = :overlay
          if manager.add(overlay)
            overlay.enabled = true
            return
          end
          manager.remove(overlay) rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!)
          @preview_backend = nil
          @preview_backend_kind = nil
        end
      rescue StandardError => error
        manager.remove(overlay) rescue BogdanDemchenko::TileCrafter.rescue_value("preview fallback", nil, $!) if manager && overlay
        @preview_backend = nil
        @preview_backend_kind = nil
        BogdanDemchenko::TileCrafter.log_error("start preview overlay", error)
      end

      tool = PreviewTool.new(@preview_renderer)
      @preview_backend = tool
      @preview_backend_kind = :tool
      unless model.tools.push_tool(tool)
        @preview_backend = nil
        @preview_backend_kind = nil
      end
    rescue StandardError => error
      @preview_backend = nil
      @preview_backend_kind = nil
      BogdanDemchenko::TileCrafter.log_error("start preview backend", error)
    end
    private_class_method :start_preview_backend

    def self.preview_state
      message = @preview_renderer ? @preview_renderer.message.to_s : "Live preview"
      if @preview_renderer && @preview_renderer.truncated? && !message.include?("sampled")
        message += " · sampled for speed"
      end
      if @preview_renderer && @preview_renderer.cell_count.to_i > 0
        message += " · #{@preview_renderer.cell_count.to_i} planned pieces"
      end
      if @preview_backend_kind == :tool
        message += " · Esc exits preview on this SketchUp version"
      end
      { "enabled" => @preview_enabled ? true : false,
        "message" => message,
        "backend" => @preview_backend_kind.to_s,
        "pieces" => (@preview_renderer ? @preview_renderer.cell_count.to_i : 0) }
    end
    private_class_method :preview_state
  end
end
