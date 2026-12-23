# frozen_string_literal: true

# Run with load in SketchUp's Ruby console after loading Tile Crafter.
# Tests use a temporary operation which is always aborted.
raise "Run this check inside SketchUp" unless defined?(Sketchup)

tc = BogdanDemchenko::TileCrafter
model = Sketchup.active_model
fixtures = [
  ["narrow shared triangle strip", [
    [[0, 0], [10, 0], [10, 6], [0, 4]],
    [[0, 4], [10, 6], [10, 6.0006], [0, 4.0071]],
    [[0, 4.0071], [10, 6.0006], [10, 10], [0, 10]]
  ], 1, 100.0, 1],
  ["partial shared edge", [
    [[0, 1], [4, 1], [4, 8], [0, 8]],
    [[4, 0], [10, 0], [10, 10], [4, 10]]
  ], 1, 88.0, 1],
  ["separate islands", [
    [[0, 0], [4, 0], [4, 4], [0, 4]],
    [[6, 0], [10, 0], [10, 4], [6, 4]]
  ], 2, 32.0, 2],
  ["opening preserved", [
    [[0, 0], [10, 0], [10, 2], [0, 2]],
    [[0, 8], [10, 8], [10, 10], [0, 10]],
    [[0, 2], [2, 2], [2, 8], [0, 8]],
    [[8, 2], [10, 2], [10, 8], [8, 8]]
  ], 1, 64.0, 2]
]
results = []
started = model.start_operation("Verify cut tile seams", true)
raise "Could not start verification" unless started
begin
  fixtures.each do |label, pieces, expected_faces, expected_area, expected_loops|
    group = tc.send(:build_merged_tile, model.active_entities, pieces, 10.mm,
                    Geom::Transformation.new, nil)
    raise "#{label}: no solid built" unless group

    faces = group.entities.grep(Sketchup::Face).select { |face| face.normal.z > 0.99 }
    area = faces.inject(0.0) { |sum, face| sum + face.area }
    loops = faces.inject(0) { |sum, face| sum + face.loops.length }
    closed = group.entities.grep(Sketchup::Edge).all? { |edge| edge.faces.length == 2 }
    unless faces.length == expected_faces && (area - expected_area).abs < 1.0e-5 &&
           loops == expected_loops && closed
      raise "#{label}: faces=#{faces.length}, area=#{area}, loops=#{loops}, closed=#{closed}"
    end
    results << "#{label}: passed"
  end
ensure
  model.abort_operation
end
puts results.join("\n")
