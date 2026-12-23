# tile_crafter/main.rb
require "sketchup.rb"
require "json"
require "base64"
require "set" # to_set is used in hot paths; Set is only auto-loaded on Ruby >= 3.2
require "digest/sha2"
require "fileutils"

# Vendored dialog bridge — see tile_crafter/support/NOTICE.md for provenance.
Sketchup.require File.join(File.dirname(__FILE__.dup.force_encoding("UTF-8")), "support", "bridge")
# Tile Crafter's drawing-only viewport preview (no model entities are created).
Sketchup.require File.join(File.dirname(__FILE__.dup.force_encoding("UTF-8")), "support", "custom_tile")
Sketchup.require File.join(File.dirname(__FILE__.dup.force_encoding("UTF-8")), "support", "preview")

module BogdanDemchenko
  module TileCrafter

    # Mirrored by scripts/version.rb for source reloads and the dialog identity.
    RELEASE_VERSION = "1.1215.0931"

    # The folder this plugin lives in, resolved once. On Windows `__FILE__` can come
    # back in the system-locale encoding, so a non-ASCII install path (e.g. an accented
    # Windows user name) would break File.join when mixed with UTF-8 strings and the
    # plugin couldn't find its own dialog.html / icons. Forcing UTF-8 makes it robust
    # on Windows; on macOS the path is already UTF-8, so this is a harmless no-op.
    PLUGIN_DIR = File.dirname(__FILE__.dup.force_encoding("UTF-8")).freeze

    DEFAULTS = {
      tile_w:       600.mm,
      tile_h:       600.mm,
      grout:        2.mm,
      grout_fill:   0.0,    # joint fill level 0..0.95 of the depth (default: empty joints — bare substrate at the joint bottom)
      depth:        10.mm,  # 1 cm
      corner_r:     0.mm,   # edge bevel — default square (0); raise for an eased arris (1–3 mm real)
      round_edge:   false,  # ease the edge as a bullnose (rounded) instead of a flat chamfer
      tile_rgb:     [235, 235, 230], # tile colour A
      tile_rgb2:    [196, 98, 52],   # tile colour B (used by checker/alt/random)
      tile_rgb3:    [120, 125, 130], # tile colour C (used by random)
      grout_rgb:    [130, 127, 120], # warm mid-grey — typical cured cement grout (was a dark 90-grey)
      offset_ratio: 0.0,   # X stagger per row (0.5 = running bond)
      offset_ratio_y: 0.0, # Y stagger per column
      layout:       "grid",     # grid | diagonal | herringbone | herringbone90 | basketweave
      color_scheme: "original", # default: tiles keep the face's own material; pick a colour/image to override
      color_var:    0.05,       # LEGACY — the old "shade variation %" slider (removed from the UI); still persisted for old-preset compatibility but no longer drives tile shading (see SHADE_SPREAD / shade_pool)
      shade_count:  1,          # the ONLY shade control: how many distinct shades of each base colour to mix. 1 = single flat colour (default), 2 = bold two-tone, up to 12 = smooth blend. Tiles are split evenly across the shades.
      tile_texture: nil,      # plugin-owned uploaded image key (single scheme only)
      tile_texture_name: nil, # sanitized display name for the uploaded image
      roof_overhang: 40.mm,   # automatic downslope/eave projection for roof coverings
      # Edge finishing is driven by SELECTION, not a flag: the user selects the
      # edges (lines) where the top course should overhang, alongside the faces.
      # edge_trim only chooses the style of that finish on those selected edges.
      edge_trim:    false,      # selected edges → metal trim bar instead of a tile overhang
      stone_scale:  250.mm,     # average stone size (stone layouts only; replaces tile w/h)
      stone_jitter: 0.6,        # stone irregularity 0..1 (0 = blocky, 1 = very irregular)
      stone_seed:   0,          # reshuffle seed for stone layouts (Reshuffle button bumps it)
      relief:       0.0,        # surface relief 0..1 — default flat (0); raise for lippage / rough 3-D stonework
      stone_round:  0.4,        # plan-view corner rounding 0..1 (fillets the footprint; on by default so stones aren't knife-edged — 0 = sharp)
      stone_grass:  false,      # fill stone joints with a raised green "grass" bed
      tex_span:     false,      # spread ONE uploaded image across a region (vs per-tile)
      tex_span_w:   1000.mm,    # width  the image covers before repeating
      tex_span_h:   1000.mm,    # height the image covers before repeating
      offset_x:     0.mm,       # grid start offset X (project units; phase within one pitch)
      offset_y:     0.mm,       # grid start offset Y (project units; phase within one pitch)
      randomize_texture: false, # per-tile random flip/rotate/offset/zoom of an image texture
      flemish_accent: false,    # use colour B on header ends in the Flemish-bond pattern
      custom_tile:  CustomTile::DEFAULT, # user-defined tile shape and interlock (see support/custom_tile.rb); copied per settings hash
      # --- Terrain mode (heightfield landscape) ---
      terrain_res:        64,   # grid cells per side (master RAM/detail knob; 8..192)
      terrain_height:     3.m,  # peak-to-base amplitude (world +Z)
      terrain_feature:    8.m,  # wavelength of the coarsest octave (rolling vs jagged)
      terrain_octaves:    5,    # fBm octaves of detail (1..7)
      terrain_persistence: 0.5, # per-octave amplitude falloff 0..0.9 (craggier when higher)
      terrain_ridge:      0.0,  # blend toward sharp ridged crests 0..1 (fbm style only)
      terrain_size:       20.m, # footprint side for a STANDALONE patch (no face selected)
      terrain_rgb:        [150, 140, 120], # earthy terrain colour
      # --- Wall Panels mode ---
      panel_member_w:   40.mm,   # board/slat/batten/stile face width (or frame face)
      panel_reveal:     3.2.mm,  # gap between boards (shiplap nickel-gap)
      panel_gap:        20.mm,   # clear gap between slats (slat pitch = width + gap)
      panel_pitch:      60.mm,   # on-centre spacing / wave length (3D wave)
      panel_rail_top:   114.mm,  # legacy saved setting; no active shaker profile
      panel_rail_bottom: 191.mm, # legacy saved setting; no active shaker profile
      panel_wainscot_h: 1016.mm, # band height when NOT full-wall
      panel_cols:       3,       # legacy saved setting; no active grid profile
      # panel_orient is intentionally omitted: each panel profile supplies its
      # own orientation unless the dialog/user explicitly saves one.
      panel_fullwall:   true,    # panel the whole face vs a lower wainscot band
      panel_cap:        false,   # add a horizontal cap rail at the band top
      panel_autofit:    true,    # legacy saved setting; no active grid profile
      panel_planks:     true,    # shiplap: random staggered plank lengths
      slat_split:       false,   # slats: split runs >3 m into stock-length butt joints (off = one continuous slat)
      # --- Road Curb mode (precast kerb units swept along a SELECTED LINE) ---
      curb_profile:     "curb_half_battered", # cross-section shape (see CURB_PROFILES)
      curb_batter:      25.mm,   # horizontal set-back of the top-front face (the batter) — FIXED real size
      curb_side:        "internal", # which side of the selected line the kerb body occupies (see CURB_SIDES)
      curb_flip:        false    # mirror the section so the battered road face points the other way
    }.freeze

    SCHEMES = %w[single checker alt_rows random original].freeze
    CONTEXT_TEXTURE_OPTIONS = {
      tex_span: "Spread Image Across Area",
      randomize_texture: "Randomize Texture"
    }.freeze
    # tile_jointed = Jointed Concrete Pavement (road mode): individual poured slabs
    # separated by expansion joints. Rendered by the standard grid engine — a slab is
    # just a big rectangular "tile" and the joint is the grout gap.
    LAYOUTS = %w[grid diagonal herringbone herringbone90 basketweave tile_jointed].freeze

    # Stone (irregular masonry) "layouts". Three engines produce all ten looks:
    #   :voronoi — jittered seeds → Voronoi cells (organic rubble/mosaic/cobble/…)
    #   :rect    — random-height courses split into random-width blocks (ashlar/ledge)
    #   :brick   — running-bond brick courses with jittered corners (imperfect joints)
    # size_mult scales the user's Stone size; joint_mult scales the Grout gap; band
    # keeps seeds in rough rows (coursed); thin = low courses; mix = some big blocks.
    # Web refs: ashlar 75–250 mm, ledge ~25–130 mm; joints dry ~0 / tight ~6 / std ~12 mm.
    STONE_TYPES = {
      "stone_coursed_rubble" => { engine: :voronoi, band: true,  size_mult: 1.0,  joint_mult: 1.0 },
      "stone_mosaic"         => { engine: :voronoi, band: false, size_mult: 0.55, joint_mult: 0.4 },
      "stone_cobble"         => { engine: :voronoi, band: false, size_mult: 0.5,  joint_mult: 1.4, dome: true },
      "stone_fieldstone"     => { engine: :voronoi, band: false, size_mult: 1.7,  joint_mult: 1.1, fill_mult: 0.75, dome: true },
      "stone_castle"         => { engine: :voronoi, band: false, size_mult: 1.3,  joint_mult: 1.0, mix: true, fill_mult: 0.75 },
      "stone_ashlar_random"  => { engine: :rect, hvar: 0.6,  wvar: 0.6, stagger: true, size_mult: 1.0, joint_mult: 0.8 },
      "stone_ashlar_coursed" => { engine: :rect, hvar: 0.0,  wvar: 0.5, stagger: true, size_mult: 1.0, joint_mult: 0.8 },
      "stone_ledge"          => { engine: :rect, hvar: 0.25, wvar: 0.7, stagger: true, size_mult: 0.5, joint_mult: 0.3, thin: true, fill_mult: 0.5 },
      # The dialog's Red Brick profile exposes a real 10 mm mortar joint. Keep the
      # backend multiplier at 1.0 so that value remains 10 mm; the old 4.0 multiplier
      # silently turned it into a 40 mm gap, which made the bricks read like isolated
      # blocks instead of a running-bond brick wall.
      "stone_brick"          => { engine: :brick, size_mult: 0.26, joint_mult: 1.0, aspect: 3.3, hvar: 0.10, wvar: 0.18, corner_jitter: 0.45 },
    }.freeze

    # Polygon TILE patterns the rectangular grid engine can't lay (sheared/rotated
    # cells). They reuse the stone polygon-cell builder (bevel/round/grout/clipping)
    # but are driven by the tile size, not stone_scale, and carry no relief.
    ROOF_TYPES = %w[tile_roof tile_shake tile_slate tile_fishscale tile_barrel tile_diamondslate tile_asphalt tile_standing_seam tile_concrete tile_corrugated tile_roman tile_arch_shingle tile_thatch tile_solar tile_metal_tile].freeze
    PATTERN_TYPES = (%w[chevron pinwheel tile_hexagon tile_diamond tile_octagon tile_hopscotch tile_wood_plank tile_versailles tile_flemish tile_custom] + ROOF_TYPES).freeze

    # Terrain "styles" — each picks a noise SHAPE (the numeric octaves/persistence/ridge
    # the dialog seeds when the style is chosen, then the sliders override). Routed as a
    # layout token (terrain_*) so it slots into the existing layout-keyed dispatch.
    #   :fbm    — smooth fractal hills        :ridged — sharp peaks + V-valleys
    #   :billow — rounded wind-sculpted dunes
    TERRAIN_TYPES = {
      "terrain_rolling"   => { shape: :fbm,    octaves: 4, persistence: 0.45, ridge: 0.0 },
      "terrain_mountains" => { shape: :ridged, octaves: 6, persistence: 0.55, ridge: 0.7 },
      "terrain_dunes"     => { shape: :billow, octaves: 3, persistence: 0.40, ridge: 0.0 },
      # Grassland/meadow: mostly-flat ground that's never dead level — a gentle
      # overall slope (seeded, sometimes near-flat) with sparse rounded bumps.
      "terrain_grassland" => { shape: :grass,  octaves: 2, persistence: 0.5,  ridge: 0.0, slope: true },
    }.freeze
    TERRAIN_TRI_CAP = 40_000  # hard ceiling on terrain triangles (RAM guard); res clamps to fit
    TERRAIN_SALT    = 0x7e44a1 # XOR'd into the shared stone_seed so terrain differs from stone

    # Wall panels: proud decorative cladding members on a vertical wall face. They reuse
    # the polygon-cell builder (tile_stone_face) — every member is a convex rectangle, so
    # build_stone gives it a chamfered/bullnose proud box and openings are clipped for free.
    #   :linear — boards/slats/battens marching one axis (slat, shiplap, board&batten)
    # cfg values are the real-world DEFAULTS the dialog seeds when a profile is picked.
    PANEL_TYPES = {
      "panel_slat"          => { engine: :linear, orient: "v", member: 40.mm,  pitch: 60.mm,  bevel: 1.mm },
      "panel_shiplap"       => { engine: :linear, orient: "h", member: 140.mm, reveal: 3.2.mm, bevel: 1.5.mm, planks: true },
      # 3-D sculpted relief — a continuous heightfield MESH (not discrete boxes), built
      # face-local and projected along the wall normal. relief: picks the height function.
      "panel_wave"          => { engine: :relief, relief: :wave, member: 40.mm, pitch: 180.mm },
    }.freeze
    PANEL_MEMBER_CAP = 400  # hard ceiling on member count per face (RAM guard)
    PANEL_RELIEF_CAP = 40_000 # hard ceiling on relief-mesh triangles per face

    # Road Curb: precast kerb units swept along a SELECTED LINE (edge / arc / edge-chain) — never
    # a face. The layout token routes to build_curb_run (edge-driven), NOT the face tiling engines.
    # The cross-section is a FIXED real-world mm profile (curb_profile_2d) that never scales with
    # the line length; only the number of whole units changes. curb_profile picks the shape.
    CURB_TYPES = { "tile_curb" => { style: :curb } }.freeze
    CURB_PROFILES = %w[curb_half_battered curb_bullnose curb_splay curb_square curb_mountable].freeze
    # Which side of the selected LINE the kerb body occupies. internal (default): the body
    # sits INSIDE — on a closed loop, inside the loop regardless of the direction the edges
    # were drawn (normalized via the loop's signed area), the drawn line becoming the kerb's
    # road-front face. external: the body sits outside — the line is the kerb's back face.
    CURB_SIDES = %w[internal external].freeze
    CURB_UNIT_CAP = 4000 # hard ceiling on total units per run (RAM guard)
    CURB_CLOSE_TOL = 0.1.mm.to_f
    CURB_TOPO_CLOSE_TOL = 1.0e-6 # only an explicitly closed edge ring is treated as closed

    # Keep every cell-producing layout bounded before it can allocate SketchUp
    # geometry. The cap is shared by ordinary, polygon, and stone layouts.
    CELL_CAP = 40_000
    # All face/mesh clipping paths use one area epsilon. Keeping the threshold
    # shared prevents a boundary fragment from surviving one engine and vanishing
    # in another at the same SketchUp modelling scale.
    MIN_GEOMETRY_AREA = 1.mm.to_f * 1.mm.to_f
    class CellBudgetExceeded < StandardError; end
    class CellBuffer < Array
      def initialize(label, limit)
        super()
        @label = label.to_s
        @limit = [limit.to_i, 1].max
      end

      def <<(value)
        if length >= @limit
          raise CellBudgetExceeded, "#{@label} would exceed the #{@limit}-cell safety limit. Increase the tile size or select a smaller area."
        end
        super
      end
    end

    def self.cell_buffer(label, limit = CELL_CAP)
      CellBuffer.new(label, limit)
    end
    private_class_method :cell_buffer

    # Bump when a DEFAULT changes and you want it re-applied once over any stale
    # value already saved in the user's SketchUp prefs. load_settings applies each
    # version's keys exactly once — only the versions ABOVE the user's stored one —
    # so an upgrade can't re-stomp values the user has since tuned by re-running an
    # old migration. v1: grout 0.2 cm + depth 1 cm. v2: 1 mm eased edge (realism).
    PREFS_VERSION    = 7
    MIGRATIONS       = { 1 => %i[grout depth], 2 => %i[corner_r], 3 => [], 4 => %i[stone_round],
                         5 => %i[relief color_var grout_rgb], 6 => [], 7 => [] }.freeze # v7: remove the Road surface mode

    # Fix 3: deep-copy so the DEFAULTS rgb arrays are never mutated.
    def self.deep_dup_defaults
      DEFAULTS.merge(
        tile_rgb:  DEFAULTS[:tile_rgb].dup,
        tile_rgb2: DEFAULTS[:tile_rgb2].dup,
        tile_rgb3: DEFAULTS[:tile_rgb3].dup,
        grout_rgb: DEFAULTS[:grout_rgb].dup,
        terrain_rgb: DEFAULTS[:terrain_rgb].dup,
        custom_tile: CustomTile.copy_default
      )
    end
    private_class_method :deep_dup_defaults

    @settings   = nil unless instance_variable_defined?(:@settings)   # populated by load_settings below
    @last_faces = [] unless instance_variable_defined?(:@last_faces)
    @last_edges = [] unless instance_variable_defined?(:@last_edges)    # edges picked for overhang on the most recent run (for retile)
    @last_group = nil unless instance_variable_defined?(:@last_group)   # tile group from the most recent run (for retile)
    @batches    = [] unless instance_variable_defined?(:@batches)    # [{ model:, ids: Set(entityID), group: }] — one per tiled face-set,
                                                                     # so regenerating a face replaces ITS batch and leaves the rest.
    @dialog     = nil unless instance_variable_defined?(:@dialog)   # live modeless dialog; Reset closes it before saving defaults
    @bridge     = nil unless instance_variable_defined?(:@bridge)   # bridge owned by @dialog; cleared with the dialog lifecycle
    @dialog_texture_key = nil unless instance_variable_defined?(:@dialog_texture_key)
    @batch_index_model    = nil unless instance_variable_defined?(:@batch_index_model)
    @batch_index_hydrated = false unless instance_variable_defined?(:@batch_index_hydrated)
    @batch_history_watcher = nil unless instance_variable_defined?(:@batch_history_watcher)
    @send_init = nil unless instance_variable_defined?(:@send_init)
    @batch_refresh_pending = false unless instance_variable_defined?(:@batch_refresh_pending)
    @preview_enabled = false unless instance_variable_defined?(:@preview_enabled)
    @preview_backend = nil unless instance_variable_defined?(:@preview_backend)
    @preview_backend_kind = nil unless instance_variable_defined?(:@preview_backend_kind)
    @preview_renderer = nil unless instance_variable_defined?(:@preview_renderer)
    @preview_settings = nil unless instance_variable_defined?(:@preview_settings)
    @preview_model = nil unless instance_variable_defined?(:@preview_model)
    @preview_stopping = false unless instance_variable_defined?(:@preview_stopping)
    @context_settings_cache = {} unless instance_variable_defined?(:@context_settings_cache)

    def self.settings; @settings; end

    # Symbols only: SketchUp parses the units and formats every visible length.
    # Numeric dialog transport retains full precision for sliders and presets.
    LENGTH_UNIT_SYMBOLS = %w[in ft mm cm m yd].freeze

    # Registry/attribute namespace. Intentionally kept as the original "HZ_TileMaker"
    # value through the rename to Tile Crafter so existing saved settings, presets, and
    # already-placed tile groups (tagged with this key) stay valid and removable.
    PREF_KEY = "HZ_TileMaker".freeze

    # Above this estimated piece count, confirm before building (heavy / RAM risk).
    GEOMETRY_WARN = 6000

    TEXTURE_EXTENSIONS = %w[.jpg .jpeg .png .bmp .gif .tif .tiff].freeze
    TEXTURE_PREVIEW_EXTENSIONS = %w[.jpg .jpeg .png .bmp .gif].freeze
    TEXTURE_KEY_PATTERN = /\A[0-9a-f]{64}\.(?:jpg|jpeg|png|bmp|gif|tif|tiff)\z/i
    TEXTURE_PBR_SUFFIXES = %w[_normal _n _nor _roughness _rough _r _ao _ambientocclusion _metallic _metalness _m].freeze

    # Texture files are user assets, not extension code. Keep only a content-keyed
    # copy under user data so a saved preset/model can never make the extension probe
    # or load an arbitrary local/UNC path. The source path is accepted only during the
    # explicit file-picker action, then it is discarded.
    def self.texture_store_dir
      if RUBY_PLATFORM =~ /mswin|mingw|cygwin/
        base = ENV["APPDATA"].to_s
        base = Dir.home if base.empty?
      elsif RUBY_PLATFORM =~ /darwin/
        base = File.join(Dir.home, "Library", "Application Support")
      else
        base = Dir.home
      end
      File.join(base, "Tile Crafter", "textures")
    end
    private_class_method :texture_store_dir

    def self.network_path?(path)
      text = path.to_s
      text.start_with?("\\\\", "//") || !!(text =~ /\A[A-Za-z]:[\\\/]{2}/)
    end
    private_class_method :network_path?

    def self.absolute_local_path?(path)
      text = path.to_s
      text.start_with?("/") || !!(text =~ /\A[A-Za-z]:[\\\/]/)
    end
    private_class_method :absolute_local_path?

    def self.local_texture_source(path)
      text = path.to_s
      return nil if text.empty? || text.include?("\0")
      return nil if network_path?(text) || !absolute_local_path?(text)

      real = File.realpath(text)
      return nil if network_path?(real)

      real
    rescue StandardError => e
      TileCrafter.log_error("local_texture_source", e)
      nil
    end
    private_class_method :local_texture_source

    def self.path_within?(path, root)
      candidate = path.to_s.tr("\\", "/")
      boundary = root.to_s.tr("\\", "/").sub(%r{/\z}, "")
      if RUBY_PLATFORM =~ /mswin|mingw|cygwin/
        candidate = candidate.downcase
        boundary = boundary.downcase
      end
      candidate == boundary || candidate.start_with?("#{boundary}/")
    end
    private_class_method :path_within?

    def self.texture_key(value)
      key = value.to_s
      key =~ TEXTURE_KEY_PATTERN ? key.downcase : nil
    end
    private_class_method :texture_key

    def self.owned_texture_path(value)
      key = texture_key(value)
      return nil unless key

      store = texture_store_dir
      return nil unless File.directory?(store)

      # Resolve the store before checking the keyed child. The key grammar below
      # already excludes separators/traversal, so canonical containment keeps
      # persisted paths safe while allowing a legitimate symlinked home or
      # Application Support path to resolve normally.
      real_root = File.realpath(store)
      real = File.realpath(File.join(real_root, key))
      return nil unless path_within?(real, real_root) && File.file?(real)

      real
    rescue StandardError => e
      TileCrafter.log_error("owned_texture_path", e)
      nil
    end
    private_class_method :owned_texture_path

    def self.texture_extension(path)
      ext = File.extname(path.to_s).downcase
      TEXTURE_EXTENSIONS.include?(ext) ? ext : nil
    end
    private_class_method :texture_extension

    def self.safe_texture_label(value)
      label = File.basename(value.to_s.tr("\\", "/"))
      label = label.gsub(/[^A-Za-z0-9._ -]/, "_").strip
      label.empty? ? "Uploaded image" : label[0, 80]
    rescue StandardError => e
      TileCrafter.log_error("safe_texture_label", e)
      "Uploaded image"
    end
    private_class_method :safe_texture_label

    def self.copy_texture_sidecars(source, digest)
      source_stem = File.basename(source, File.extname(source))
      TEXTURE_PBR_SUFFIXES.each do |suffix|
        TEXTURE_EXTENSIONS.each do |ext|
          candidate = local_texture_source(File.join(File.dirname(source), "#{source_stem}#{suffix}#{ext}"))
          next unless candidate && File.file?(candidate)

          target = File.join(texture_store_dir, "#{digest}#{suffix}#{ext}")
          next if File.symlink?(target)
          FileUtils.cp(candidate, target) unless File.file?(target)
          break
        end
      end
    rescue StandardError => e
      # Sidecar PBR maps are optional; the diffuse texture remains usable if one fails.
      TileCrafter.log_error("copy_texture_sidecars", e)
    end
    private_class_method :copy_texture_sidecars

    def self.import_texture(path)
      source = local_texture_source(path)
      ext = texture_extension(source)
      return nil unless source && ext
      raise ArgumentError, "Tile images must be JPG, PNG, BMP, or GIF." unless TEXTURE_PREVIEW_EXTENSIONS.include?(ext)
      raise ArgumentError, "Tile image is too large (maximum 32 MB)." if File.size(source) > TEXTURE_IMPORT_MAX_BYTES

      FileUtils.mkdir_p(texture_store_dir)
      digest = Digest::SHA256.file(source).hexdigest
      key = "#{digest}#{ext}"
      target = File.join(texture_store_dir, key)
      raise "refusing to overwrite a texture link" if File.symlink?(target)
      FileUtils.cp(source, target) unless File.file?(target)
      copy_texture_sidecars(source, digest)
      [key, safe_texture_label(File.basename(source))]
    rescue StandardError => e
      TileCrafter.log_error("import_texture", e)
      raise if e.is_a?(ArgumentError)
      nil
    end
    private_class_method :import_texture

    def self.texture_name_for_settings(settings)
      key = texture_key(settings[:tile_texture])
      return nil unless key && owned_texture_path(key)

      name = settings[:tile_texture_name]
      name.to_s.empty? ? "Uploaded image" : safe_texture_label(name)
    end
    private_class_method :texture_name_for_settings

    # The live selection readout the dialog's Generate button is gated on.
    # Three callers used to build the same JavaScript call by interpolation —
    # including the face AREA, a Float, straight into the source. Through the
    # Bridge all four values cross as JSON.
    def self.push_face_count(model = Sketchup.active_model, has_target = nil)
      bridge = @bridge
      return unless bridge

      has_target = selection_has_generated_target?(model) if has_target.nil?
      bridge.call("setFaceCount",
                  selected_face_count(model),
                  selected_face_area(model),
                  selected_edge_count(model),
                  has_target ? true : false)
      nil
    rescue StandardError => e
      TileCrafter.log_error("push_face_count", e)
      nil
    end

    def self.reset_error_log!
      @logged_errors = {}
    end

    def self.log_error(context, error)
      @logged_errors ||= {}
      key = "#{context}|#{error.class}|#{error.message}"
      count = (@logged_errors[key] = @logged_errors.fetch(key, 0) + 1)
      return nil unless count == 1

      puts "[Tile Crafter] #{context}: #{error.class}: #{error.message}"
      trace = Array(error.backtrace).first(4)
      trace.each { |line| puts "  #{line}" }
      nil
    end

    # Compatibility APIs in SketchUp occasionally differ by host version. Keep
    # those probes best-effort, but make the fallback observable instead of
    # silently swallowing the exception at every call site.
    def self.rescue_value(context, fallback = nil, error = $!)
      log_error(context, error) if error
      fallback
    end

    def self.model_unit_code
      Sketchup.active_model.options["UnitsOptions"]["LengthUnit"].to_i
    rescue StandardError => e
      TileCrafter.log_error("model_unit_code", e)
      2
    end

    def self.to_display(internal, code)
      (internal.to_f / to_internal(1.0, code).to_f).round(12)
    end

    def self.to_internal(display, code)
      # Explicit units keep a numeric payload valid if model units changed while
      # it was queued. User-entered strings use SketchUp's native length parser.
      return "#{strict_number(display, :length)} #{LENGTH_UNIT_SYMBOLS.fetch(code)}".to_l if display.is_a?(Numeric)
      text = display.to_s.strip
      raise ArgumentError, "Enter a length." if text.empty?
      text.to_l
    end

    def self.parse_dialog_length(text)
      text = text.to_s.strip.sub(/\A~\s*/, "")
      raise ArgumentError, "Enter a length." if text.empty?
      length = text.to_l
      value = length.to_f
      raise ArgumentError, "Enter a non-negative length up to 100 m." unless value.finite? && value >= 0 && value <= MAX_SETTING_LENGTH.to_f
      { ok: true, mm: value * 25.4, text: length.to_s }
    rescue ArgumentError => e
      { ok: false, error: e.message }
    end
    private_class_method :parse_dialog_length

    def self.format_dialog_lengths(values)
      raise ArgumentError, "Too many length fields." unless values.is_a?(Hash) && values.length <= 100
      values.each_with_object({}) do |(key, value), formatted|
        mm = strict_number(value, key)
        raise ArgumentError, "Length exceeds the 100 m safety limit." if mm.abs > 100_000
        formatted[key] = { mm: mm, text: mm.mm.to_l.to_s }
      end
    end
    private_class_method :format_dialog_lengths

    def self.unique_material_name(model, base)
      return base unless model.materials[base]
      i = 2
      i += 1 while model.materials["#{base} #{i}"]
      "#{base} #{i}"
    end
    private_class_method :unique_material_name

    # Renderer-neutral PBR hints for SketchUp versions that expose the modern material
    # API (2025+). Every call is feature-detected so SketchUp 2017's Material object keeps
    # the exact diffuse-only behaviour. The attributes are also useful to renderers that
    # inspect extension metadata even when native PBR setters are unavailable.
    def self.material_pbr_profile(name)
      token = name.to_s.downcase
      return { roughness: 0.24, metallic: 0.86 } if token =~ /(standing|corrugat|metal|trim|solarframe|flashing)/
      return { roughness: 0.08, metallic: 0.04 } if token =~ /(solarglass|glass)/
      return { roughness: 0.93, metallic: 0.0 } if token =~ /(grout|mortar|asphalt|terrain|grass)/
      return { roughness: 0.80, metallic: 0.0 } if token =~ /(stone|rock|slate|concrete|curb)/
      return { roughness: 0.58, metallic: 0.0 } if token =~ /(wood|plank|slat|panel|shake|thatch)/
      return { roughness: 0.34, metallic: 0.0 } if token =~ /(tile|ceramic|barrel|roman|roofclay)/
      { roughness: 0.62, metallic: 0.0 }
    end
    private_class_method :material_pbr_profile

    def self.apply_pbr_profile(mat, name = nil)
      return mat unless mat
      profile = material_pbr_profile(name || (mat.display_name rescue TileCrafter.rescue_value("safe fallback", "", $!)))
      begin
        if mat.respond_to?(:roughness_factor=)
          # Dynamic dispatch is intentional: these setters exist only in SketchUp
          # 2025+, while Tile Crafter still supports the Ruby 2.2 / SketchUp 2017
          # host. The respond_to? guards keep the legacy diffuse path untouched.
          mat.public_send(:roughness_factor=, profile[:roughness])
          mat.public_send(:roughness_enabled=, true) if mat.respond_to?(:roughness_enabled=)
        end
        if mat.respond_to?(:metallic_factor=)
          mat.public_send(:metallic_factor=, profile[:metallic])
        elsif mat.respond_to?(:metalness_factor=)
          mat.public_send(:metalness_factor=, profile[:metallic])
        end
        mat.public_send(:metalness_enabled=, true) if mat.respond_to?(:metalness_enabled=)
        mat.public_send(:metallic_enabled=, true) if mat.respond_to?(:metallic_enabled=)
        # Legacy alpha is the only available glass approximation before native PBR;
        # restrict it to dedicated glass materials so shared Tile_HZ assets are untouched.
        if (mat.display_name.to_s.downcase.include?("glass") rescue TileCrafter.rescue_value("safe fallback", false, $!)) && mat.respond_to?(:alpha=)
          mat.alpha = 0.72
        end
        stored_roughness = mat.get_attribute(PREF_KEY, "pbr_roughness", nil)
        stored_metallic  = mat.get_attribute(PREF_KEY, "pbr_metallic", nil)
        mat.set_attribute(PREF_KEY, "pbr_roughness", profile[:roughness]) unless stored_roughness &&
                                                                          (stored_roughness.to_f - profile[:roughness].to_f).abs < 1.0e-6
        mat.set_attribute(PREF_KEY, "pbr_metallic", profile[:metallic]) unless stored_metallic &&
                                                                         (stored_metallic.to_f - profile[:metallic].to_f).abs < 1.0e-6
      rescue StandardError => e
        # PBR is an optional enhancement; legacy diffuse materials remain valid.
        TileCrafter.log_error("apply_pbr_profile", e)
      end
      mat
    end
    private_class_method :apply_pbr_profile

    # If an uploaded diffuse image sits beside conventionally-named maps, attach them
    # on SketchUp versions that support those slots. No new settings or bridge keys are
    # required, and old hosts simply skip this block.
    def self.apply_adjacent_pbr_maps(mat, key)
      # Resolve the uploaded key again here so every sidecar probe stays inside the
      # plugin-owned texture store, even if this helper is called from a future path.
      diffuse_path = owned_texture_path(key)
      return mat unless mat && diffuse_path
      dir  = File.dirname(diffuse_path)
      stem = File.basename(diffuse_path, File.extname(diffuse_path))
      exts = %w[.png .jpg .jpeg .tif .tiff]
      slots = {
        normal_texture:    %w[_normal _n _nor],
        roughness_texture: %w[_roughness _rough _r],
        ao_texture:        %w[_ao _ambientocclusion],
        metallic_texture:  %w[_metallic _metalness _m]
      }
      slots.each do |slot, suffixes|
        setter = "#{slot}=".to_sym
        next unless mat.respond_to?(setter)
        found = nil
        suffixes.each do |suffix|
          exts.each do |ext|
            candidate = File.join(dir, "#{stem}#{suffix}#{ext}")
            if File.exist?(candidate)
              found = candidate
              break
            end
          end
          break if found
        end
        if found
          (mat.send(setter, found) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          enabled = case slot
                    when :metallic_texture then [:metalness_enabled=, :metallic_enabled=]
                    when :normal_texture   then [:normal_enabled=]
                    when :ao_texture       then [:ao_enabled=]
                    when :roughness_texture then [:roughness_enabled=]
                    else []
                    end
          enabled.each { |en| (mat.send(en, true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if mat.respond_to?(en) }
          (mat.set_attribute(PREF_KEY, slot.to_s, found) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        end
      end
      mat
    rescue StandardError => e
      TileCrafter.log_error("apply_adjacent_pbr_maps", e)
      mat
    end
    private_class_method :apply_adjacent_pbr_maps

    def self.material_rgb(mat, fallback)
      c = begin
        mat && mat.color
      rescue StandardError => e
        TileCrafter.log_error("material_rgb.color", e)
        nil
      end
      c ? [c.red, c.green, c.blue] : fallback.map(&:to_i)
    rescue StandardError => e
      TileCrafter.log_error("material_rgb", e)
      fallback.map(&:to_i)
    end
    private_class_method :material_rgb

    def self.scale_rgb(rgb, factor, bias = [0, 0, 0])
      rgb.each_with_index.map { |c, i| [[(c.to_f * factor + bias[i]).round, 0].max, 255].min }
    end
    private_class_method :scale_rgb

    # Separate visible finish, edge body and freshly-cut core. SketchUp's native
    # material is still a single diffuse/PBR asset, so geometry-level separation is
    # the reliable way to expose ceramic biscuit, stone edges and timber end grain.
    def self.piece_finish_materials(model, s, top_mat)
      token = s.fetch(:layout, "grid").to_s
      top_rgb = material_rgb(top_mat, s.fetch(:tile_rgb, [180, 180, 180]))
      if token == "tile_jointed"
        edge_rgb = scale_rgb(top_rgb, 0.95)
        core_rgb = scale_rgb(top_rgb, 0.98)
        names = ["ConcreteEdge_HZ", "ConcreteCore_HZ"]
      elsif STONE_TYPES.key?(token) || %w[tile_slate tile_diamondslate tile_concrete tile_versailles].include?(token)
        edge_rgb = scale_rgb(top_rgb, 0.92, [3, 2, 0])
        core_rgb = scale_rgb(top_rgb, 0.96, [3, 2, 1])
        names = ["StoneEdge_HZ", "StoneCore_HZ"]
      elsif token == "tile_wood_plank" || PANEL_TYPES.key?(token) || %w[tile_shake tile_thatch].include?(token)
        edge_rgb = scale_rgb(top_rgb, 0.72, [10, 5, 0])
        core_rgb = scale_rgb(top_rgb, 0.86, [14, 8, 2])
        names = ["WoodEdge_HZ", "WoodEndGrain_HZ"]
      elsif %w[tile_standing_seam tile_corrugated tile_metal_tile].include?(token)
        edge_rgb = scale_rgb(top_rgb, 0.72)
        core_rgb = scale_rgb(top_rgb, 0.58)
        names = ["MetalEdge_HZ", "MetalCut_HZ"]
      elsif token == "tile_solar"
        edge_rgb = [47, 52, 59]
        core_rgb = [26, 30, 36]
        names = ["SolarFrame_HZ", "SolarBacksheet_HZ"]
      elsif %w[tile_asphalt tile_arch_shingle].include?(token)
        edge_rgb = scale_rgb(top_rgb, 0.70)
        core_rgb = scale_rgb(top_rgb, 0.60)
        names = ["AsphaltEdge_HZ", "AsphaltCore_HZ"]
      elsif ROOF_TYPES.include?(token)
        edge_rgb = scale_rgb(top_rgb, 0.76, [5, 2, 0])
        core_rgb = [151, 104, 77]
        names = ["RoofEdge_HZ", "RoofCore_HZ"]
      else
        edge_rgb = scale_rgb(top_rgb, 0.82, [3, 2, 0])
        # A neutral warm porcelain/ceramic biscuit remains visibly distinct even
        # when the glaze itself is black, saturated or textured.
        core_rgb = [202, 190, 168]
        names = ["TileEdge_HZ", "TileCore_HZ"]
      end
      [get_or_create_material(model, names[0], edge_rgb),
       get_or_create_material(model, names[1], core_rgb)]
    rescue StandardError => e
      TileCrafter.log_error("piece_finish_materials", e)
      [top_mat, top_mat]
    end
    private_class_method :piece_finish_materials

    # Duplicate texture/PBR helpers were removed; the canonical implementations
    # above are used by both the dialog and context-menu paths.

    # Reuse a material only when its colour already matches, so generating a
    # second batch in a different colour does not recolour tiles from earlier
    # runs (which would share the material by name). Otherwise add a new,
    # uniquely-named material.
    def self.get_or_create_material(model, name, rgb)
      rgb  = normalize_rgb(rgb, :material_rgb)
      want = Sketchup::Color.new(*rgb)
      variant_pattern = /\A#{Regexp.escape(name.to_s)} \d+\z/
      # Match the exact base name or its " 2"/" 3" auto-renamed variants only — NOT a
      # longer-prefixed sibling (start_with? wrongly matched "Tile_HZ_B"/"Tile_HZ_C",
      # cross-wiring colour A with B/C). Skip textured materials so a solid-colour
      # lookup never reuses an image material that merely shares its average colour.
      existing = model.materials.find do |m|
        dn = m.display_name
        (dn == name || dn =~ variant_pattern) &&
          m.texture.nil? && m.color &&
          m.color.red == want.red && m.color.green == want.green && m.color.blue == want.blue
      end
      return apply_pbr_profile(existing, name) if existing

      mat = model.materials.add(unique_material_name(model, name))
      mat.color = want
      apply_pbr_profile(mat, name)
    end
    private_class_method :get_or_create_material

    def self.finish_material_name(s)
      token = s.fetch(:layout, "grid").to_s
      return "StoneFinish_HZ" if STONE_TYPES.key?(token)
      return "WoodPlank_HZ" if token == "tile_wood_plank"
      return "PanelFinish_HZ" if PANEL_TYPES.key?(token)
      return "RoofStandingSeam_HZ" if token == "tile_standing_seam"
      return "RoofCorrugatedMetal_HZ" if token == "tile_corrugated"
      return "RoofMetalTile_HZ" if token == "tile_metal_tile"
      return "SolarGlassFinish_HZ" if token == "tile_solar"
      return "RoofAsphalt_HZ" if %w[tile_asphalt tile_arch_shingle].include?(token)
      return "RoofWood_HZ" if %w[tile_shake tile_thatch].include?(token)
      return "RoofSlate_HZ" if %w[tile_slate tile_diamondslate].include?(token)
      return "RoofConcrete_HZ" if token == "tile_concrete"
      return "RoofClay_HZ" if ROOF_TYPES.include?(token)
      "Tile_HZ"
    end
    private_class_method :finish_material_name

    # Tile material: a textured material when the user uploaded a tile image
    # (reused across runs by texture filename to avoid clutter), otherwise the
    # solid colour material. Falls back to colour if the image can't be loaded.
    def self.tile_material(model, s)
      key = texture_key(s[:tile_texture])
      path = key && owned_texture_path(key)
      base_name = finish_material_name(s)
      return get_or_create_material(model, base_name, s[:tile_rgb]) unless path

      # Reuse by the full SOURCE path (stored as an attribute), not just the basename, so
      # two different images that share a filename can't collide. Refresh the reused
      # material's texture size so a tile-dimension change takes effect.
      existing = model.materials.find do |m|
        profile = (m.get_attribute(PREF_KEY, "finish_profile", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        texture_filename = (m.texture.filename.to_s rescue TileCrafter.rescue_value("safe fallback", "", $!))
        same_source = (m.get_attribute(PREF_KEY, "src", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) == key
        same_path = begin
          File.realpath(texture_filename) == path
        rescue StandardError => e
          TileCrafter.log_error("tile_material.source_path", e)
          false
        end
        m.texture && profile.to_s == base_name && (same_source || same_path)
      end
      if existing
        (existing.texture.size = [s[:tile_w], s[:tile_h]] if existing.texture) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
        apply_pbr_profile(existing, base_name)
        apply_adjacent_pbr_maps(existing, key)
        return existing
      end

      mat = model.materials.add(unique_material_name(model, base_name))
      begin
        mat.texture = path
        raise "texture failed to load" unless mat.texture
        mat.texture.size = [s[:tile_w], s[:tile_h]]
        (mat.set_attribute(PREF_KEY, "src", key) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        (mat.set_attribute(PREF_KEY, "finish_profile", base_name) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        apply_pbr_profile(mat, base_name)
        apply_adjacent_pbr_maps(mat, key)
      rescue StandardError => e
        TileCrafter.log_error("tile_material", e)
        (model.materials.remove(mat) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) # don't leak a half-built orphan material
        get_or_create_material(model, base_name, s[:tile_rgb])
      end
    rescue StandardError => e
      TileCrafter.log_error("tile_material", e)
      get_or_create_material(model, (finish_material_name(s) rescue TileCrafter.rescue_value("safe fallback", "Tile_HZ", $!)), s[:tile_rgb])
    end
    private_class_method :tile_material

    # A pool of materials for one base colour: just the colour when variation is
    # 0, otherwise a few brightness-jittered shades (reused across runs by exact
    # colour) for a realistic "no two tiles identical" look.
    def self.color_variants(model, name, rgb, var, n = 7)
      # n <= 1 → the user asked for ONE flat colour: no shade pool at all.
      return [get_or_create_material(model, name, rgb)] if var <= 0.001 || n.to_i <= 1
      # Dedupe by resulting rgb: near-white/black bases clamp several shades to the same
      # value, which would over-weight that shade in the random pick.
      seen = {}; out = []
      # Keep the three channels correlated. Independent RGB noise made pale stone turn
      # pink/green and grey metal turn blue between adjacent pieces. A small seeded
      # warm/cool drift layered over the value ramp is closer to firing, weathering and
      # natural aggregate variation while remaining renderer-neutral.
      tint_amt = var * 18.0
      # Ruby randomizes String#hash between processes. Use a stable FNV-1a seed so
      # reopening SketchUp recreates the same shade RGBs instead of leaking a new
      # variant-material pool on every session.
      name_seed = name.to_s.each_byte.inject(2_166_136_261) do |hash, byte|
        ((hash ^ byte) * 16_777_619) & 0xffffffff
      end
      (0...n).each do |i|
        f   = 1.0 + var * ((i.to_f / (n - 1)) * 2.0 - 1.0) # brightness spread (1-var)..(1+var)
        rng = Random.new((name_seed ^ (i * 2_654_435_761)) & 0x7fffffff)
        warm = rng.rand * 2.0 - 1.0
        tint = [tint_amt * warm, tint_amt * warm * 0.25, -tint_amt * warm * 0.65]
        vrgb = rgb.each_with_index.map do |c, channel|
          [[(c * f + tint[channel]).round, 0].max, 255].min
        end
        next if seen[vrgb]
        seen[vrgb] = true
        out << get_or_create_material(model, "#{name}_#{vrgb.join('_')}", vrgb)
      end
      out
    end
    private_class_method :color_variants

    # ± brightness range the shade pool spans. Fixed on purpose: the user's only
    # colour-variation control is the SHADE COUNT — the count decides how many
    # shades fill this range, not how wide it is. 2 shades → a bold two-tone at
    # ±SHADE_SPREAD; more shades → the same range subdivided into a smoother blend.
    SHADE_SPREAD = 0.15

    # The "Shades" control: a pool of N distinct shades of one base colour. There
    # is no separate "variation" amount — N alone drives it. N = 1 → a single flat
    # colour; N >= 2 → that many shades across the fixed SHADE_SPREAD range. The
    # position-seeded picker spreads tiles evenly over the pool, so N=2 puts roughly
    # half the tiles on each shade, N=5 splits them five ways, etc.
    def self.shade_pool(model, name, rgb, shade_count, spread = SHADE_SPREAD)
      n = [[shade_count.to_i, 1].max, 12].min
      color_variants(model, name, rgb, n <= 1 ? 0.0 : spread.to_f, n)
    end
    private_class_method :shade_pool

    # Variation is material-specific: fired/painted products stay controlled, stone
    # and handmade clay can move farther, and asphalt/metal must not become a patchwork.
    def self.material_variation_spread(layout)
      token = layout.to_s
      return 0.11 if STONE_TYPES.key?(token)
      return 0.09 if token == "tile_barrel" || token == "tile_roman" || token == "tile_roof"
      return 0.07 if token == "tile_wood_plank" || PANEL_TYPES.key?(token)
      return 0.045 if %w[tile_asphalt tile_arch_shingle tile_standing_seam tile_corrugated tile_solar tile_metal_tile].include?(token)
      0.075
    end
    private_class_method :material_variation_spread

    # Returns a lambda (col, row) -> material implementing the colour scheme +
    # optional shade variation. "single" keeps the textured/colour-A material;
    # the others mix colours A/B(/C). Each pick is a random shade of its colour.
    def self.build_tile_picker(model, s)
      scheme = s[:color_scheme] || "original"
      nsh    = [[s.fetch(:shade_count, 1).to_i, 1].max, 12].min # user-set shade count (1 = single flat colour)
      # Deterministic per-tile shade: seed the pick from the tile's (col,row) position
      # (like random_uv) so regenerating an unchanged layout yields identical shading and
      # editing one tile doesn't reshuffle the rest.
      pick   = lambda { |pool, c, r| pool[Random.new(((c.to_i * 73_856_093) ^ (r.to_i * 19_349_663)) & 0x7fffffff).rand(pool.length)] }

      # "original" = each tile keeps its face's existing material; that material is
      # per-face, so tile_face supplies it (this global picker is overridden there).
      return lambda { |_c, _r| nil } if scheme == "original"

      # Uploaded images belong to the tile/stone surface workflow. Keep a chosen
      # tile image in settings when the user visits other modes, but
      # never leak it into those mode-specific materials while their image controls
      # are hidden in the dialog.
      token = s.fetch(:layout, "grid").to_s
      texture_supported = !PANEL_TYPES.key?(token) && !TERRAIN_TYPES.key?(token) &&
                          !ROOF_TYPES.include?(token) &&
                          !%w[tile_curb tile_jointed].include?(token)
      # Single colour with an uploaded image: keep the texture (no jitter).
      if scheme == "single" && texture_supported && owned_texture_path(s[:tile_texture])
        mat = tile_material(model, s)
        return lambda { |_c, _r| mat }
      end

      spread = material_variation_spread(s[:layout])
      base_name = finish_material_name(s)
      a = shade_pool(model, base_name, s[:tile_rgb], nsh, spread)
      case scheme
      when "single"
        lambda { |c, r| pick.call(a, c, r) }
      when "checker"
        b = shade_pool(model, "#{base_name}_B", s[:tile_rgb2], nsh, spread)
        lambda { |c, r| pick.call((c + r).even? ? a : b, c, r) }
      when "alt_rows"
        b = shade_pool(model, "#{base_name}_B", s[:tile_rgb2], nsh, spread)
        lambda { |c, r| pick.call(r.even? ? a : b, c, r) }
      when "random"
        b   = shade_pool(model, "#{base_name}_B", s[:tile_rgb2], nsh, spread)
        cc  = shade_pool(model, "#{base_name}_C", s[:tile_rgb3], nsh, spread)
        all = a + b + cc
        lambda { |c, r| pick.call(all, c, r) }
      else
        lambda { |c, r| pick.call(a, c, r) }
      end
    end
    private_class_method :build_tile_picker

    # Per-tile UV variation so an uploaded image texture stops reading as an
    # obvious repeating grid (every tile an identical copy). Deterministic from
    # the tile's position (kx,ky) so regenerating the same layout is stable, not
    # reshuffled. Returns 4 [u,v] texture coords for the cell corners
    # (bl, br, tr, tl): a random 90° rotation (square tiles only — keeps a
    # non-square tile's aspect), an independent mirror in each axis, and a
    # slightly zoomed crop at a random position. Every coord stays within 0..1,
    # so it never wraps — seam-free even on a non-tileable single-tile photo.
    def self.random_uv(kx, ky, square, directional = false)
      seed = ((kx.to_i * 73_856_093) ^ (ky.to_i * 19_349_663)) & 0x7fffffff
      rng  = Random.new(seed)
      base = [[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]]
      # Grain, brushed metal, roof courses and other directional finishes must never
      # rotate sideways. They still receive a restrained crop, which breaks repetition
      # without invalidating the material's manufacturing direction.
      uv   = directional ? base : base.rotate(square ? rng.rand(4) : rng.rand(2) * 2)
      mh   = directional ? false : rng.rand < 0.5
      mv   = directional ? false : rng.rand < 0.5
      f    = (directional ? 0.90 : 0.80) + rng.rand * (directional ? 0.10 : 0.20)
      ox   = rng.rand * (1.0 - f)      # crop origin within the unused margin (no wrap)
      oy   = rng.rand * (1.0 - f)
      uv.map do |(u, v)|
        u = 1.0 - u if mh
        v = 1.0 - v if mv
        [ox + u * f, oy + v * f]
      end
    end
    private_class_method :random_uv

    # Fix 7: persist settings across SketchUp restarts via the registry/plist.
    def self.save_settings
      s = @settings
      locked_bond = %w[diagonal tile_jointed].include?(s[:layout].to_s)
      %i[tile_w tile_h grout depth roof_overhang corner_r offset_ratio offset_ratio_y color_var grout_fill stone_scale stone_jitter tex_span_w tex_span_h offset_x offset_y relief stone_round terrain_height terrain_feature terrain_size terrain_persistence terrain_ridge panel_member_w panel_reveal panel_gap panel_pitch panel_rail_top panel_rail_bottom panel_wainscot_h curb_batter].each do |k|
        value = locked_bond && %i[offset_ratio offset_ratio_y].include?(k) ? 0.0 : s[k].to_f
        Sketchup.write_default(PREF_KEY, k.to_s, value)
      end
      Sketchup.write_default(PREF_KEY, "curb_profile", s.fetch(:curb_profile, "curb_half_battered").to_s)
      Sketchup.write_default(PREF_KEY, "curb_side", s.fetch(:curb_side, "internal").to_s)
      Sketchup.write_default(PREF_KEY, "curb_flip", s[:curb_flip] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "shade_count", s.fetch(:shade_count, 1).to_i)
      Sketchup.write_default(PREF_KEY, "terrain_res", s.fetch(:terrain_res, 64).to_i)
      Sketchup.write_default(PREF_KEY, "terrain_octaves", s.fetch(:terrain_octaves, 5).to_i)
      Sketchup.write_default(PREF_KEY, "panel_cols", s.fetch(:panel_cols, 3).to_i)
      Sketchup.write_default(PREF_KEY, "panel_fullwall", s[:panel_fullwall] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "panel_cap", s[:panel_cap] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "panel_autofit", s[:panel_autofit] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "panel_planks", s[:panel_planks] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "slat_split", s[:slat_split] ? 1 : 0)
      %i[tile_rgb tile_rgb2 tile_rgb3 grout_rgb terrain_rgb].each do |k|
        Sketchup.write_default(PREF_KEY, k.to_s, s[k].join(","))
      end
      Sketchup.write_default(PREF_KEY, "layout", s[:layout].to_s)
      Sketchup.write_default(PREF_KEY, "color_scheme", s[:color_scheme].to_s)
      panel_orient = s[:panel_orient].to_s
      if s.key?(:panel_orient) && %w[h v].include?(panel_orient)
        Sketchup.write_default(PREF_KEY, "panel_orient", panel_orient)
      end
      # Only a content-keyed filename is persisted. Absolute source paths are never
      # written to preferences, model attributes, or presets.
      Sketchup.write_default(PREF_KEY, "tile_texture", texture_key(s[:tile_texture]).to_s)
      Sketchup.write_default(PREF_KEY, "tile_texture_name", texture_name_for_settings(s).to_s)
      Sketchup.write_default(PREF_KEY, "edge_trim", s[:edge_trim] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "tex_span", s[:tex_span] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "stone_seed", s[:stone_seed].to_i)
      Sketchup.write_default(PREF_KEY, "round_edge", s[:round_edge] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "randomize_texture", s[:randomize_texture] ? 1 : 0)
      Sketchup.write_default(PREF_KEY, "flemish_accent", s[:flemish_accent] ? 1 : 0)
      # Base64 for the same reason as the preset store: SketchUp evals stored strings on read.
      Sketchup.write_default(PREF_KEY, "custom_tile", [CustomTile.normalize(s[:custom_tile]).to_json].pack("m0"))
      Sketchup.write_default(PREF_KEY, "stone_grass", s[:stone_grass] ? 1 : 0)
      # Keep the migration sentinel in sync even when settings are saved before the
      # next load (for example while a modeless dialog is closing).
      Sketchup.write_default(PREF_KEY, "prefs_version", PREFS_VERSION)
    rescue StandardError => e
      # best-effort: a single failed entity / API call must not abort the operation
      TileCrafter.log_error("save_settings", e)
    end
    private_class_method :save_settings

    def self.load_settings
      # Keep the Hash object alive across an extension reload. A modeless dialog
      # captures this object in `s`; replacing the instance would leave its
      # callbacks mutating settings that the generator no longer reads.
      target = @settings.is_a?(Hash) ? @settings : {}
      target.replace(deep_dup_defaults)
      @settings = target
      # Length keys must be rebuilt as Length objects (.to_l interprets the
      # stored float as internal inches); a plain Float lacks #to_mm/#to_inch
      # and would break to_display when the dialog reopens after a restart.
      %i[tile_w tile_h grout depth roof_overhang corner_r stone_scale tex_span_w tex_span_h terrain_height terrain_feature terrain_size panel_member_w panel_reveal panel_gap panel_pitch panel_rail_top panel_rail_bottom panel_wainscot_h curb_batter].each do |k|
        v = Sketchup.read_default(PREF_KEY, k.to_s, nil)
        begin
          @settings[k] = normalize_stored_length(v, k) if v
        rescue ArgumentError => e
          TileCrafter.log_error("load_setting_#{k}", e)
        end
      end
      cp = Sketchup.read_default(PREF_KEY, "curb_profile", nil)
      @settings[:curb_profile] = cp.to_s if cp && CURB_PROFILES.include?(cp.to_s)
      cs = Sketchup.read_default(PREF_KEY, "curb_side", nil)
      @settings[:curb_side] = cs.to_s if cs && CURB_SIDES.include?(cs.to_s)
      cf = Sketchup.read_default(PREF_KEY, "curb_flip", nil)
      @settings[:curb_flip] = cf.to_i != 0 unless cf.nil?
      v = Sketchup.read_default(PREF_KEY, "shade_count", nil)
      @settings[:shade_count] = normalize_preset_integer(v, :shade_count) if v
      v = Sketchup.read_default(PREF_KEY, "panel_cols", nil)
      @settings[:panel_cols] = normalize_preset_integer(v, :panel_cols) if v
      %i[panel_fullwall panel_cap panel_autofit panel_planks slat_split].each do |k|
        v = Sketchup.read_default(PREF_KEY, k.to_s, nil)
        @settings[k] = v.to_i != 0 unless v.nil?
      end
      v = Sketchup.read_default(PREF_KEY, "terrain_persistence", nil)
      @settings[:terrain_persistence] = normalize_preset_number(v, :terrain_persistence) if v
      v = Sketchup.read_default(PREF_KEY, "terrain_ridge", nil)
      @settings[:terrain_ridge] = normalize_preset_number(v, :terrain_ridge) if v
      v = Sketchup.read_default(PREF_KEY, "terrain_res", nil)
      @settings[:terrain_res] = normalize_preset_integer(v, :terrain_res) if v
      v = Sketchup.read_default(PREF_KEY, "terrain_octaves", nil)
      @settings[:terrain_octaves] = normalize_preset_integer(v, :terrain_octaves) if v
      v = Sketchup.read_default(PREF_KEY, "offset_ratio", nil)
      @settings[:offset_ratio] = normalize_preset_number(v, :offset_ratio) if v
      v = Sketchup.read_default(PREF_KEY, "offset_ratio_y", nil)
      @settings[:offset_ratio_y] = normalize_preset_number(v, :offset_ratio_y) if v
      v = Sketchup.read_default(PREF_KEY, "color_var", nil)
      @settings[:color_var] = normalize_preset_number(v, :color_var) if v
      v = Sketchup.read_default(PREF_KEY, "grout_fill", nil)
      @settings[:grout_fill] = normalize_preset_number(v, :grout_fill) if v
      v = Sketchup.read_default(PREF_KEY, "stone_jitter", nil)
      @settings[:stone_jitter] = normalize_preset_number(v, :stone_jitter) if v
      v = Sketchup.read_default(PREF_KEY, "relief", nil)
      @settings[:relief] = normalize_preset_number(v, :relief) if v
      v = Sketchup.read_default(PREF_KEY, "stone_round", nil)
      @settings[:stone_round] = normalize_preset_number(v, :stone_round) if v
      v = Sketchup.read_default(PREF_KEY, "offset_x", nil)
      @settings[:offset_x] = normalize_stored_length(v, :offset_x) if v
      v = Sketchup.read_default(PREF_KEY, "offset_y", nil)
      @settings[:offset_y] = normalize_stored_length(v, :offset_y) if v
      %i[tile_rgb tile_rgb2 tile_rgb3 grout_rgb terrain_rgb].each do |k|
        v = Sketchup.read_default(PREF_KEY, k.to_s, nil)
        if v
          begin
            parts = v.to_s.split(",")
            @settings[k] = normalize_rgb(parts, k) if parts.length == 3
          rescue ArgumentError => e
            TileCrafter.log_error("load_setting_#{k}", e)
          end
        end
      end
      lay = Sketchup.read_default(PREF_KEY, "layout", nil).to_s
      @settings[:layout] = lay if LAYOUTS.include?(lay) || STONE_TYPES.key?(lay) || PATTERN_TYPES.include?(lay) || TERRAIN_TYPES.key?(lay) || PANEL_TYPES.key?(lay) || CURB_TYPES.key?(lay)
      panel_orient = Sketchup.read_default(PREF_KEY, "panel_orient", nil)
      @settings[:panel_orient] = panel_orient.to_s if %w[h v].include?(panel_orient.to_s)
      if %w[diagonal tile_jointed].include?(@settings[:layout].to_s)
        @settings[:offset_ratio] = 0.0
        @settings[:offset_ratio_y] = 0.0
      end
      sch = Sketchup.read_default(PREF_KEY, "color_scheme", nil).to_s
      @settings[:color_scheme] = sch if SCHEMES.include?(sch)
      begin
        tex = Sketchup.read_default(PREF_KEY, "tile_texture", nil).to_s
        tex_name = Sketchup.read_default(PREF_KEY, "tile_texture_name", nil).to_s
      rescue ScriptError, StandardError => e
        # Older builds stored an absolute source path. Do not probe it during migration;
        # discard it and let the user choose the image again.
        TileCrafter.log_error("load_texture_preferences", e)
        tex = ""
        tex_name = ""
      end
      tex_key = texture_key(tex)
      cached_texture = tex_key && owned_texture_path(tex_key)
      if tex_key && !cached_texture
        TileCrafter.log_error("load_texture_preferences", ArgumentError.new("Cached tile image is missing; the image selection was cleared."))
      end
      @settings[:tile_texture] = cached_texture ? tex_key : nil
      @settings[:tile_texture_name] = @settings[:tile_texture] ? safe_texture_label(tex_name) : nil
      et = Sketchup.read_default(PREF_KEY, "edge_trim", nil)
      @settings[:edge_trim] = et.to_i != 0 unless et.nil?
      ts = Sketchup.read_default(PREF_KEY, "tex_span", nil)
      @settings[:tex_span] = ts.to_i != 0 unless ts.nil?
      ss = Sketchup.read_default(PREF_KEY, "stone_seed", nil)
      @settings[:stone_seed] = normalize_preset_integer(ss, :stone_seed) unless ss.nil?
      re = Sketchup.read_default(PREF_KEY, "round_edge", nil)
      @settings[:round_edge] = re.to_i != 0 unless re.nil?
      rt = Sketchup.read_default(PREF_KEY, "randomize_texture", nil)
      @settings[:randomize_texture] = rt.to_i != 0 unless rt.nil?
      fa = Sketchup.read_default(PREF_KEY, "flemish_accent", nil)
      @settings[:flemish_accent] = fa.to_i != 0 unless fa.nil?
      ct = Sketchup.read_default(PREF_KEY, "custom_tile", nil)
      unless ct.nil? || ct.to_s.empty?
        begin
          @settings[:custom_tile] = CustomTile.normalize(ct.to_s.unpack("m0").first)
        rescue ArgumentError => e
          TileCrafter.log_error("load_custom_tile", e)
        end
      end
      gr = Sketchup.read_default(PREF_KEY, "stone_grass", nil)
      @settings[:stone_grass] = gr.to_i != 0 unless gr.nil?

      # One-time defaults migration: re-apply the corrected defaults for each
      # version's keys over any stale value already saved in the user's prefs —
      # only the versions above the stored one, so re-running an old migration
      # can't stomp values the user has since tuned. Then record the new version.
      stored_ver = Sketchup.read_default(PREF_KEY, "prefs_version", 0).to_i
      if stored_ver < PREFS_VERSION
        MIGRATIONS.each do |ver, keys|
          next if ver <= stored_ver
          keys.each do |k|
            v = DEFAULTS[k]
            @settings[k] = v.is_a?(Array) ? v.dup : v
            # RGB defaults persist as "r,g,b" (matching save_settings); scalars as floats.
            Sketchup.write_default(PREF_KEY, k.to_s, v.is_a?(Array) ? v.join(",") : v.to_f)
          end
        end
        # Mark the migration complete. Without this sentinel every dialog reload
        # re-applies the historical defaults and overwrites the user's saved values.
        Sketchup.write_default(PREF_KEY, "prefs_version", PREFS_VERSION)
      end
      lay = Sketchup.read_default(PREF_KEY, "layout", nil).to_s
      @settings[:layout] = lay if LAYOUTS.include?(lay) || STONE_TYPES.key?(lay) || PATTERN_TYPES.include?(lay) || TERRAIN_TYPES.key?(lay) || PANEL_TYPES.key?(lay) || CURB_TYPES.key?(lay)
      if %w[diagonal tile_jointed].include?(@settings[:layout].to_s)
        @settings[:offset_ratio] = 0.0
        @settings[:offset_ratio_y] = 0.0
      end
    rescue ScriptError, StandardError => e
      # Keep whatever already loaded: load_settings mutates @settings in place over a
      # defaults base, so a partial result is still valid. One bad stored key must not
      # wipe every other saved setting. ScriptError covers the SyntaxError that
      # read_default can raise from its internal eval of a stored string.
      TileCrafter.log_error("load_settings", e)
      @settings ||= deep_dup_defaults
    end
    private_class_method :load_settings

    # Parse a dialog payload (JSON, symbolized) into the live settings hash `s`.
    # Shared by Generate and the debounced auto-persist so closing the dialog
    # without pressing Generate doesn't lose tweaks.
    def self.apply_settings_from(data, s)
      raise ArgumentError, "Settings payload must be an object." unless data.is_a?(Hash)

      candidate = s.dup
      # Convert with the unit the values were entered in (echoed from the
      # dialog), so a mid-session unit change can't mis-convert.
      code = (data[:unit_code] || model_unit_code).to_i
      # The debounced persistence path intentionally sends only the fields that
      # changed.  Missing keys must keep the live value; treating them as required
      # made a harmless partial save raise on nil and abort the whole update.
      candidate[:tile_w]       = normalize_input_length(data[:tile_w], code, :tile_w, 1.mm) if data.key?(:tile_w) && !data[:tile_w].nil?
      candidate[:tile_h]       = normalize_input_length(data[:tile_h], code, :tile_h, 1.mm) if data.key?(:tile_h) && !data[:tile_h].nil?
      candidate[:grout]        = normalize_input_length(data[:grout], code, :grout, 0.0) if data.key?(:grout) && !data[:grout].nil?
      candidate[:depth]        = normalize_input_length(data[:depth], code, :depth, 1.mm) if data.key?(:depth) && !data[:depth].nil?
      candidate[:corner_r]     = normalize_input_length(data[:corner_r], 2, :corner_r, 0.0) if data.key?(:corner_r) && !data[:corner_r].nil? # corner radius is in mm
      candidate[:tile_rgb]     = normalize_rgb(data[:tile_rgb], :tile_rgb) if data.key?(:tile_rgb) && !data[:tile_rgb].nil?
      candidate[:tile_rgb2]    = normalize_rgb(data[:tile_rgb2], :tile_rgb2) if data.key?(:tile_rgb2) && !data[:tile_rgb2].nil?
      candidate[:tile_rgb3]    = normalize_rgb(data[:tile_rgb3], :tile_rgb3) if data.key?(:tile_rgb3) && !data[:tile_rgb3].nil?
      candidate[:grout_rgb]    = normalize_rgb(data[:grout_rgb], :grout_rgb) if data.key?(:grout_rgb) && !data[:grout_rgb].nil?
      candidate[:terrain_rgb]  = normalize_rgb(data[:terrain_rgb], :terrain_rgb) if data.key?(:terrain_rgb) && !data[:terrain_rgb].nil?
      candidate[:offset_ratio]   = data.key?(:offset_ratio) ? normalize_preset_number(data[:offset_ratio], :offset_ratio) : candidate[:offset_ratio]
      candidate[:offset_ratio_y] = data.key?(:offset_ratio_y) ? normalize_preset_number(data[:offset_ratio_y], :offset_ratio_y) : candidate[:offset_ratio_y]
      if data.key?(:layout) && !data[:layout].nil?
        lay = data[:layout].to_s
        valid_layout = LAYOUTS.include?(lay) || STONE_TYPES.key?(lay) || PATTERN_TYPES.include?(lay) ||
                       TERRAIN_TYPES.key?(lay) || PANEL_TYPES.key?(lay) || CURB_TYPES.key?(lay)
        candidate[:layout] = lay if valid_layout
      end
      candidate[:panel_member_w]    = normalize_input_length(data[:panel_member_w], code, :panel_member_w, 5.mm) if data[:panel_member_w]
      candidate[:panel_reveal]      = normalize_input_length(data[:panel_reveal], code, :panel_reveal, 0.0) if data.key?(:panel_reveal)
      candidate[:panel_gap]         = normalize_input_length(data[:panel_gap], code, :panel_gap, 0.0) if data.key?(:panel_gap)
      candidate[:panel_pitch]       = normalize_input_length(data[:panel_pitch], code, :panel_pitch, 10.mm) if data[:panel_pitch]
      candidate[:panel_rail_top]    = normalize_input_length(data[:panel_rail_top], code, :panel_rail_top, 20.mm) if data[:panel_rail_top]
      candidate[:panel_rail_bottom] = normalize_input_length(data[:panel_rail_bottom], code, :panel_rail_bottom, 20.mm) if data[:panel_rail_bottom]
      candidate[:panel_wainscot_h]  = normalize_input_length(data[:panel_wainscot_h], code, :panel_wainscot_h, 100.mm) if data[:panel_wainscot_h]
      candidate[:panel_cols]        = normalize_preset_integer(data[:panel_cols], :panel_cols) if data.key?(:panel_cols)
      candidate[:panel_orient]      = (data[:panel_orient].to_s == "h" ? "h" : "v") if data.key?(:panel_orient)
      candidate[:panel_fullwall]    = data[:panel_fullwall] ? true : false if data.key?(:panel_fullwall)
      candidate[:panel_cap]         = data[:panel_cap] ? true : false if data.key?(:panel_cap)
      candidate[:panel_autofit]     = data[:panel_autofit] ? true : false if data.key?(:panel_autofit)
      candidate[:panel_planks]      = data[:panel_planks] ? true : false if data.key?(:panel_planks)
      candidate[:slat_split]        = data[:slat_split] ? true : false if data.key?(:slat_split)
      candidate[:curb_profile]      = data[:curb_profile].to_s if data.key?(:curb_profile) && CURB_PROFILES.include?(data[:curb_profile].to_s)
      candidate[:curb_batter]       = normalize_input_length(data[:curb_batter], code, :curb_batter, 0.0) if data.key?(:curb_batter)
      candidate[:curb_side]         = data[:curb_side].to_s if data.key?(:curb_side) && CURB_SIDES.include?(data[:curb_side].to_s)
      candidate[:curb_flip]         = data[:curb_flip] ? true : false if data.key?(:curb_flip)
      candidate[:stone_scale]       = normalize_input_length(data[:stone_scale], code, :stone_scale, 10.mm) if data[:stone_scale]
      candidate[:terrain_res]       = normalize_preset_integer(data[:terrain_res], :terrain_res) if data.key?(:terrain_res)
      candidate[:terrain_height]    = normalize_input_length(data[:terrain_height], code, :terrain_height, 0.0) if data[:terrain_height]
      candidate[:terrain_feature]   = normalize_input_length(data[:terrain_feature], code, :terrain_feature, 10.mm) if data[:terrain_feature]
      candidate[:terrain_size]      = normalize_input_length(data[:terrain_size], code, :terrain_size, 1.m) if data[:terrain_size]
      candidate[:terrain_octaves]   = normalize_preset_integer(data[:terrain_octaves], :terrain_octaves) if data.key?(:terrain_octaves)
      candidate[:terrain_persistence] = normalize_preset_number(data[:terrain_persistence], :terrain_persistence) if data.key?(:terrain_persistence)
      candidate[:terrain_ridge]     = normalize_preset_number(data[:terrain_ridge], :terrain_ridge) if data.key?(:terrain_ridge)
      candidate[:stone_jitter]      = normalize_preset_number(data[:stone_jitter], :stone_jitter) if data.key?(:stone_jitter)
      candidate[:relief]             = normalize_preset_number(data[:relief], :relief) if data.key?(:relief)
      candidate[:stone_round]       = normalize_preset_number(data[:stone_round], :stone_round) if data.key?(:stone_round)
      candidate[:stone_grass]       = data[:stone_grass] ? true : false if data.key?(:stone_grass)
      candidate[:tex_span]          = data.key?(:tex_span) ? (data[:tex_span] ? true : false) : candidate[:tex_span]
      candidate[:stone_seed]        = normalize_preset_integer(data[:stone_seed], :stone_seed) if data.key?(:stone_seed)
      candidate[:tex_span_w]        = normalize_input_length(data[:tex_span_w], code, :tex_span_w, 1.mm) if data[:tex_span_w]
      candidate[:tex_span_h]        = normalize_input_length(data[:tex_span_h], code, :tex_span_h, 1.mm) if data[:tex_span_h]
      candidate[:offset_x]          = normalize_input_length(data[:offset_x], code, :offset_x, 0.0) if data.key?(:offset_x)
      candidate[:offset_y]          = normalize_input_length(data[:offset_y], code, :offset_y, 0.0) if data.key?(:offset_y)
      candidate[:roof_overhang]     = normalize_input_length(data[:roof_overhang], code, :roof_overhang, 0.0) if data.key?(:roof_overhang)
      sch              = data[:color_scheme].to_s
      candidate[:color_scheme] = data.key?(:color_scheme) ? (SCHEMES.include?(sch) ? sch : "original") : candidate[:color_scheme]
      candidate[:color_var]    = data.key?(:color_var) ? normalize_preset_number(data[:color_var], :color_var) : candidate[:color_var] # UI slider caps at 40%
      candidate[:shade_count]  = normalize_preset_integer(data[:shade_count], :shade_count) if data.key?(:shade_count)
      candidate[:grout_fill]   = normalize_preset_number(data[:grout_fill], :grout_fill) if data.key?(:grout_fill)
      candidate[:edge_trim]    = data.key?(:edge_trim) ? (data[:edge_trim] ? true : false) : candidate[:edge_trim]
      candidate[:round_edge]   = data.key?(:round_edge) ? (data[:round_edge] ? true : false) : candidate[:round_edge]
      candidate[:randomize_texture] = data.key?(:randomize_texture) ? (data[:randomize_texture] ? true : false) : candidate[:randomize_texture]
      candidate[:flemish_accent] = data.key?(:flemish_accent) ? (data[:flemish_accent] ? true : false) : candidate[:flemish_accent]
      candidate[:custom_tile] = CustomTile.normalize(data[:custom_tile]) if data.key?(:custom_tile) && !data[:custom_tile].nil?
      if %w[diagonal tile_jointed].include?(candidate[:layout].to_s)
        candidate[:offset_ratio] = 0.0
        candidate[:offset_ratio_y] = 0.0
      end
      s.replace(candidate)
    end
    private_class_method :apply_settings_from

    # --- Named preset library ------------------------------------------------
    # A preset is a snapshot of the internal settings, stored as a plain Hash so it
    # round-trips through JSON in the registry. Loading one mirrors reset_defaults:
    # replace the live settings and re-init the dialog from the model's current units.
    PRESET_LEN_KEYS  = %i[tile_w tile_h grout depth roof_overhang corner_r stone_scale tex_span_w tex_span_h offset_x offset_y terrain_height terrain_feature terrain_size panel_member_w panel_reveal panel_gap panel_pitch panel_rail_top panel_rail_bottom panel_wainscot_h curb_batter].freeze
    PRESET_NUM_KEYS  = %i[offset_ratio offset_ratio_y color_var grout_fill stone_jitter relief stone_round terrain_persistence terrain_ridge].freeze
    PRESET_INT_KEYS  = %i[shade_count terrain_res terrain_octaves stone_seed panel_cols].freeze
    PRESET_STR_KEYS  = %i[panel_orient curb_profile curb_side].freeze
    PRESET_RGB_KEYS  = %i[tile_rgb tile_rgb2 tile_rgb3 grout_rgb terrain_rgb].freeze
    PRESET_BOOL_KEYS = %i[edge_trim tex_span round_edge randomize_texture flemish_accent stone_grass panel_fullwall panel_cap panel_autofit panel_planks slat_split curb_flip].freeze

    # Keep malformed or hostile persisted/dialog lengths bounded before any geometry
    # generator sees them. One kilometre is well beyond the intended scale while still
    # leaving the cell/triangle caps as the primary protection against large builds.
    # Keep persisted/dialog values within a practical modelling scale.  The old
    # kilometre ceiling let malformed values silently become enormous settings
    # while still bypassing the normal geometry preflight.
    MAX_SETTING_LENGTH = 100.m
    MAX_PRESET_NAME_LENGTH = 60
    TEXTURE_IMPORT_MAX_BYTES = 32 * 1024 * 1024
    PRESET_LENGTH_MIN = {
      tile_w: 1.mm, tile_h: 1.mm, grout: 0.0, depth: 1.mm, roof_overhang: 0.0,
      corner_r: 0.0, stone_scale: 10.mm, tex_span_w: 1.mm, tex_span_h: 1.mm,
      offset_x: 0.0, offset_y: 0.0, terrain_height: 0.0, terrain_feature: 10.mm,
      terrain_size: 1.m, panel_member_w: 5.mm, panel_reveal: 0.0, panel_gap: 0.0,
      panel_pitch: 10.mm, panel_rail_top: 20.mm, panel_rail_bottom: 20.mm,
      panel_wainscot_h: 100.mm, curb_batter: 0.0
    }.freeze
    PRESET_NUMBER_LIMITS = {
      offset_ratio: [0.0, 1.0], offset_ratio_y: [0.0, 1.0], color_var: [0.0, 0.4],
      grout_fill: [0.0, 0.95], stone_jitter: [0.0, 1.0], relief: [0.0, 1.0],
      stone_round: [0.0, 1.0], terrain_persistence: [0.0, 0.9], terrain_ridge: [0.0, 1.0]
    }.freeze
    PRESET_INTEGER_LIMITS = {
      shade_count: [1, 12], terrain_res: [8, 192], terrain_octaves: [1, 7],
      stone_seed: [0, 0x7fffffff], panel_cols: [1, 12]
    }.freeze

    def self.strict_number(value, key)
      number = if value.is_a?(Numeric)
                  value.to_f
                else
                  text = value.to_s.strip
                  raise ArgumentError, "#{key} must be numeric." unless text =~ /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\z/
                  Float(text)
                end
      raise ArgumentError, "#{key} must be finite." unless number.finite?
      number
    end
    private_class_method :strict_number

    def self.normalize_stored_length(value, key)
      number = strict_number(value, key)
      raise ArgumentError, "#{key} exceeds the #{MAX_SETTING_LENGTH.to_f} model-unit safety limit." if number > MAX_SETTING_LENGTH.to_f
      minimum = PRESET_LENGTH_MIN.fetch(key, 0.0).to_f
      [[number, minimum].max, MAX_SETTING_LENGTH.to_f].min.to_l
    end
    private_class_method :normalize_stored_length

    def self.normalize_input_length(value, code, key, minimum = 0.0)
      internal = to_internal(value, code).to_f
      raise ArgumentError, "#{key} must be finite." unless internal.finite?
      internal = [internal, minimum.to_f].max
      raise ArgumentError, "#{key} exceeds the #{MAX_SETTING_LENGTH.to_f} model-unit safety limit." if internal > MAX_SETTING_LENGTH.to_f
      internal.to_l
    end
    private_class_method :normalize_input_length

    def self.normalize_rgb(value, key)
      unless value.is_a?(Array) && value.length == 3
        raise ArgumentError, "#{key} must contain exactly three color channels."
      end
      value.map do |channel|
        begin
          channel = Integer(channel)
        rescue ArgumentError, TypeError
          raise ArgumentError, "#{key} must contain integer channels from 0 to 255."
        end
        unless (0..255).include?(channel)
          raise ArgumentError, "#{key} must contain integer channels from 0 to 255."
        end
        channel
      end
    end
    private_class_method :normalize_rgb

    def self.normalize_preset_length(value, key)
      number = strict_number(value, key)
      raise ArgumentError, "#{key} exceeds the #{MAX_SETTING_LENGTH.to_f} model-unit safety limit." if number > MAX_SETTING_LENGTH.to_f
      minimum = PRESET_LENGTH_MIN.fetch(key, 0.0).to_f
      [[number, minimum].max, MAX_SETTING_LENGTH.to_f].min.to_l
    end
    private_class_method :normalize_preset_length

    def self.normalize_preset_number(value, key)
      number = strict_number(value, key)
      raise ArgumentError, "#{key} must be finite." unless number.finite?
      min, max = PRESET_NUMBER_LIMITS.fetch(key, [-Float::INFINITY, Float::INFINITY])
      [[number, min].max, max].min
    end
    private_class_method :normalize_preset_number

    def self.normalize_preset_integer(value, key)
      number = strict_number(value, key).to_i
      min, max = PRESET_INTEGER_LIMITS.fetch(key, [-2_147_483_648, 2_147_483_647])
      [[number, min].max, max].min
    end
    private_class_method :normalize_preset_integer

    def self.settings_to_h(s)
      h = {}
      (PRESET_LEN_KEYS + PRESET_NUM_KEYS).each { |k| h[k] = s[k].to_f }
      if %w[diagonal tile_jointed].include?(s[:layout].to_s)
        h[:offset_ratio] = 0.0
        h[:offset_ratio_y] = 0.0
      end
      PRESET_INT_KEYS.each { |k| h[k] = s[k].to_i }
      PRESET_STR_KEYS.each { |k| h[k] = s[k].to_s unless s[k].nil? }
      PRESET_RGB_KEYS.each { |k| h[k] = Array(s[k]).map(&:to_i) }
      h[:layout]        = s[:layout].to_s
      h[:color_scheme]  = s[:color_scheme].to_s
      h[:custom_tile]   = CustomTile.normalize(s[:custom_tile])
      h[:tile_texture]  = texture_key(s[:tile_texture])
      h[:tile_texture_name] = texture_name_for_settings(s)
      PRESET_BOOL_KEYS.each { |k| h[k] = s[k] ? true : false }
      h
    end
    private_class_method :settings_to_h

    # JSON snapshot of the settings that built a tiling, stamped onto its group so the
    # dialog's Load button can later restore the exact settings that produced it. This
    # reuses the preset shape (settings_to_h / apply_settings_h), so it round-trips the
    # same way a saved preset does. Entity attributes store the String as-is (unlike
    # Sketchup.read_default, which evals it), so plain JSON is safe here.
    def self.tiling_blob(s)
      settings_to_h(s).to_json
    rescue StandardError => e
      TileCrafter.log_error("tiling_blob", e)
      nil
    end
    private_class_method :tiling_blob

    # Apply a stored preset Hash (symbol keys) back into the live settings `s`.
    def self.apply_settings_h(h, s)
      raise ArgumentError, "Preset payload must be an object." unless h.is_a?(Hash)
      candidate = s.dup
      PRESET_LEN_KEYS.each { |k| candidate[k] = normalize_preset_length(h[k], k) if h.key?(k) }
      PRESET_NUM_KEYS.each { |k| candidate[k] = normalize_preset_number(h[k], k) if h.key?(k) }
      PRESET_INT_KEYS.each { |k| candidate[k] = normalize_preset_integer(h[k], k) if h.key?(k) }
      candidate[:panel_orient] = (h[:panel_orient].to_s == "h" ? "h" : "v") if h.key?(:panel_orient)
      candidate[:curb_profile] = h[:curb_profile].to_s if h.key?(:curb_profile) && CURB_PROFILES.include?(h[:curb_profile].to_s)
      candidate[:curb_side]    = h[:curb_side].to_s if h.key?(:curb_side) && CURB_SIDES.include?(h[:curb_side].to_s)
      PRESET_RGB_KEYS.each { |k| candidate[k] = normalize_rgb(h[k], k) if h.key?(k) }
      candidate[:layout]       = h[:layout].to_s if LAYOUTS.include?(h[:layout].to_s) || STONE_TYPES.key?(h[:layout].to_s) || PATTERN_TYPES.include?(h[:layout].to_s) || TERRAIN_TYPES.key?(h[:layout].to_s) || PANEL_TYPES.key?(h[:layout].to_s) || CURB_TYPES.key?(h[:layout].to_s)
      candidate[:color_scheme] = h[:color_scheme].to_s if SCHEMES.include?(h[:color_scheme].to_s)
      if h.key?(:tile_texture)
        texture_key_value = texture_key(h[:tile_texture])
        # Presets and stamped tilings can outlive an uploaded image. Only accept a
        # key that resolves inside the plugin-owned asset directory; never probe a
        # path supplied by a model or preset.
        candidate[:tile_texture] = texture_key_value && owned_texture_path(texture_key_value) ? texture_key_value : nil
        candidate[:tile_texture_name] = candidate[:tile_texture] ? safe_texture_label(h[:tile_texture_name]) : nil
      end
      PRESET_BOOL_KEYS.each { |k| candidate[k] = h[k] ? true : false if h.key?(k) }
      candidate[:custom_tile] = CustomTile.normalize(h[:custom_tile]) if h.key?(:custom_tile) && !h[:custom_tile].nil?
      if %w[diagonal tile_jointed].include?(candidate[:layout].to_s)
        candidate[:offset_ratio] = 0.0
        candidate[:offset_ratio_y] = 0.0
      end
      s.replace(candidate)
    end
    private_class_method :apply_settings_h

    # The whole preset store: { "Name" => {settings hash, string keys} } from the registry.
    # IMPORTANT: SketchUp evals a stored String on read, so a raw JSON blob (full of
    # double-quotes/braces) round-trips corrupted and JSON.parse then fails — the saved
    # preset silently vanishes. We Base64-encode the JSON so only [A-Za-z0-9+/=] are
    # stored, which survives the eval intact.
    def self.load_presets
      raw = Sketchup.read_default(PREF_KEY, "presets", nil)
      return {} if raw.nil? || raw.to_s.empty?
      raw_text = raw.to_s
      decoded = begin
        raw_text.unpack("m0").first                    # Base64 → JSON (unpack1 needs Ruby 2.4+)
      rescue StandardError => e
        TileCrafter.log_error("load_presets.decode", e)
        nil
      end
      # A legacy plain-JSON registry value can also be valid Base64-looking text.
      # Try both representations before declaring the store corrupt; then discard
      # only malformed preset entries instead of losing every valid sibling.
      data = nil
      [decoded, raw_text].compact.uniq.each do |json|
        begin
          parsed = JSON.parse(json)
          if parsed.is_a?(Hash)
            data = parsed
            break
          end
        rescue StandardError => e
          TileCrafter.log_error("load_presets.parse", e)
        end
      end
      return {} unless data.is_a?(Hash)
      data.each_with_object({}) do |(name, value), clean|
        next unless name.is_a?(String) && !name.strip.empty? && value.is_a?(Hash)
        clean[name] = value
      end
    rescue StandardError => e
      TileCrafter.log_error("load_presets", e)
      {}
    end
    private_class_method :load_presets

    def self.save_presets(store)
      Sketchup.write_default(PREF_KEY, "presets", [store.to_json].pack("m0"))
      true
    rescue StandardError => e
      TileCrafter.log_error("save_presets", e)
      false
    end
    private_class_method :save_presets

    def self.preset_names
      seen = {}
      load_presets.keys.sort_by { |name| [name.to_s.downcase, name.to_s] }.each_with_object([]) do |name, result|
        key = name.to_s.downcase
        next if seen[key]
        seen[key] = true
        result << name
      end
    rescue StandardError => e
      TileCrafter.log_error("preset_names", e)
      []
    end
    private_class_method :preset_names

    # Preset names are presented case-insensitively everywhere. Keep the stored
    # spelling so loading/deleting a preset does not create a second entry just
    # because the user typed a different case in the compact dialog.
    def self.find_preset_name(store, requested)
      name = requested.to_s.strip
      return nil if name.empty?

      store.keys.find { |saved| saved.to_s.casecmp(name).zero? }
    rescue StandardError => e
      TileCrafter.log_error("find_preset_name", e)
      nil
    end
    private_class_method :find_preset_name

    def self.sanitize_preset_name(value)
      name = value.to_s.encode("UTF-8", invalid: :replace, undef: :replace, replace: "?")
      # Preset names are written into JSON, shown in HTML, and used in modal
      # messages. Remove control/format characters rather than allowing a
      # visually empty or direction-changing name to travel through those
      # boundaries.
      name = name.gsub(/[\u0000-\u001F\u007F\u200B-\u200F\u202A-\u202E\u2060\u2066-\u2069\uFEFF]+/, " ")
      name = name.gsub(/\s+/, " ").strip
      return nil if name.empty?
      name[0, MAX_PRESET_NAME_LENGTH].strip
    end
    private_class_method :sanitize_preset_name

    # Summaries use each saved snapshot, converted into the current model's units.
    # Names stay a separate list so older dialog consumers remain compatible.
    def self.preset_metadata(code = model_unit_code)
      load_presets.each_with_object({}) do |(name, raw), result|
        next unless raw.is_a?(Hash)
        begin
          stored = symbolize(raw)
          layout = stored.fetch(:layout, "grid").to_s
          mode = if STONE_TYPES.key?(layout) then "stone"
                 elsif TERRAIN_TYPES.key?(layout) then "terrain"
                 elsif PANEL_TYPES.key?(layout) then "panel"
                 elsif ROOF_TYPES.include?(layout) then "roof"
                 elsif %w[tile_curb tile_jointed].include?(layout) then "road"
                 else "tile"
                 end
          dimensions = case mode
                       when "stone"
                         [stored.fetch(:stone_scale, DEFAULTS[:stone_scale]), stored.fetch(:stone_scale, DEFAULTS[:stone_scale])]
                       when "terrain"
                         [stored.fetch(:terrain_size, DEFAULTS[:terrain_size]), stored.fetch(:terrain_size, DEFAULTS[:terrain_size])]
                       when "panel"
                         [stored.fetch(:panel_member_w, DEFAULTS[:panel_member_w]), stored.fetch(:panel_pitch, DEFAULTS[:panel_pitch])]
                       when "road"
                         [stored.fetch(:tile_w, DEFAULTS[:tile_w]), stored.fetch(:depth, DEFAULTS[:depth])]
                       else
                         [stored.fetch(:tile_w, DEFAULTS[:tile_w]), stored.fetch(:tile_h, DEFAULTS[:tile_h])]
                       end
          result[name] = {
            mode: mode,
            tile_w: to_display(normalize_preset_length(dimensions[0], mode == "stone" ? :stone_scale : (mode == "terrain" ? :terrain_size : (mode == "panel" ? :panel_member_w : :tile_w))), code),
            tile_h: to_display(normalize_preset_length(dimensions[1], mode == "stone" ? :stone_scale : (mode == "terrain" ? :terrain_size : (mode == "panel" ? :panel_pitch : (mode == "road" ? :depth : :tile_h)))), code),
            unit: LENGTH_UNIT_SYMBOLS.fetch(code)
          }
        rescue StandardError => e
          TileCrafter.log_error("preset_metadata", e)
        end
      end
    end
    private_class_method :preset_metadata

    # Shallow string-keys -> symbol-keys (preset inner hashes come back from JSON.parse
    # with string keys; apply_settings_h works in symbols).
    def self.symbolize(h)
      h.each_with_object({}) { |(k, v), o| o[k.to_sym] = v }
    end
    private_class_method :symbolize

    def self.selectable_face?(face)
      return false unless face && (!face.respond_to?(:valid?) || face.valid?)
      return false if face.respond_to?(:hidden?) && face.hidden?
      layer = face.respond_to?(:layer) ? face.layer : nil
      return false if layer && layer.respond_to?(:visible?) && !layer.visible?
      container = face.respond_to?(:parent) ? face.parent : nil
      owner = container && container.respond_to?(:parent) ? container.parent : nil
      seen = {}.compare_by_identity
      while owner && !seen[owner]
        seen[owner] = true
        return false if owner.respond_to?(:hidden?) && owner.hidden?
        return false if owner.respond_to?(:locked?) && owner.locked?
        owner = owner.respond_to?(:parent) ? owner.parent : nil
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("selectable_face", e)
      false
    end
    private_class_method :selectable_face?

    # Edges use the same visibility/locking rules as faces. A hidden or locked
    # edge can still remain in SketchUp's selection set, so counting it would
    # enable Road Curb and would let a selected curve pull in an unusable path.
    def self.selectable_edge?(edge)
      return false unless edge && (!edge.respond_to?(:valid?) || edge.valid?)
      return false if edge.respond_to?(:hidden?) && edge.hidden?
      layer = edge.respond_to?(:layer) ? edge.layer : nil
      return false if layer && layer.respond_to?(:visible?) && !layer.visible?
      container = edge.respond_to?(:parent) ? edge.parent : nil
      owner = container && container.respond_to?(:parent) ? container.parent : nil
      seen = {}.compare_by_identity
      while owner && !seen[owner]
        seen[owner] = true
        return false if owner.respond_to?(:hidden?) && owner.hidden?
        return false if owner.respond_to?(:locked?) && owner.locked?
        owner = owner.respond_to?(:parent) ? owner.parent : nil
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("selectable_edge", e)
      false
    end
    private_class_method :selectable_edge?

    def self.selected_edges(model = Sketchup.active_model)
      direct = model.selection.grep(Sketchup::Edge).select { |edge| selectable_edge?(edge) }
      return direct unless direct.empty?

      # A selected generated group stands for the edges it was built from.
      sources = selected_group_sources(model)
      sources ? sources[:edges].select { |edge| selectable_edge?(edge) } : []
    rescue StandardError => e
      TileCrafter.log_error("selected_edges", e)
      []
    end
    private_class_method :selected_edges

    # Geometry must be created in the same Entities collection that owns the
    # source face/edge.  `model.active_entities` is the edit context, not
    # necessarily the parent context of a selection inside a group/component.
    # Returning nil for a mixed-context selection is deliberate: one destination
    # group cannot preserve two unrelated parent transforms safely.
    def self.entity_container(entity, fallback)
      parent = entity.respond_to?(:parent) ? entity.parent : nil
      return parent if parent && parent.respond_to?(:add_group)

      nested = parent.entities if parent && parent.respond_to?(:entities)
      return nested if nested && nested.respond_to?(:add_group)

      fallback
    rescue StandardError => e
      TileCrafter.log_error("entity_container", e)
      fallback
    end
    private_class_method :entity_container

    def self.common_entity_container(entities, fallback)
      return fallback if entities.empty?

      containers = entities.map { |entity| entity_container(entity, fallback) }
      first = containers.first
      return nil unless containers.all? { |container| container && container.equal?(first) }

      first
    end
    private_class_method :common_entity_container

    def self.selected_faces(model = Sketchup.active_model)
      direct = model.selection.grep(Sketchup::Face).select { |face| selectable_face?(face) }
      return direct unless direct.empty?

      # Selecting a generated "Tiles" group (the normal way to pick a surface to
      # edit) selects no faces. Treat it as the faces it was built from, so
      # Update / Live preview work on it exactly as they do on a face selection.
      sources = selected_group_sources(model)
      sources ? sources[:faces].select { |face| selectable_face?(face) } : []
    rescue StandardError => e
      TileCrafter.log_error("selected_faces", e)
      []
    end
    private_class_method :selected_faces

    def self.selected_face_count(model = Sketchup.active_model)
      selected_faces(model).length
    rescue StandardError => e
      TileCrafter.log_error("selected_face_count", e)
      0
    end

    # Selected EDGE count. Road Curb is line-driven (swept along a selected edge /
    # arc / edge-chain), so the dialog gates its Generate button on this, not faces.
    def self.selected_edge_count(model = Sketchup.active_model)
      selected_edges(model).length
    rescue StandardError => e
      TileCrafter.log_error("selected_edge_count", e)
      0
    end

    def self.entity_persistent_id(entity)
      pid = (entity.persistent_id rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      pid = pid.to_i if pid
      pid && !pid.zero? ? pid : nil
    rescue StandardError => e
      TileCrafter.log_error("entity_persistent_id", e)
      nil
    end
    private_class_method :entity_persistent_id

    def self.entity_persistent_id_set(entities)
      pids = entities.map { |entity| entity_persistent_id(entity) }.compact
      return nil if pids.empty? || pids.length != entities.length
      pids.to_set
    rescue StandardError => e
      TileCrafter.log_error("entity_persistent_id_set", e)
      nil
    end
    private_class_method :entity_persistent_id_set

    def self.group_identity_set(group, key)
      raw = (group.get_attribute(PREF_KEY, key, nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      return nil if raw.nil? || raw.to_s.empty? || raw.to_s == "terrain_standalone"
      values = raw.to_s.split(",").map(&:to_i).reject(&:zero?)
      values.empty? ? nil : values.to_set
    rescue StandardError => e
      TileCrafter.log_error("group_identity_set", e)
      nil
    end
    private_class_method :group_identity_set

    def self.resolve_persistent_entities(model, pids)
      return [] unless pids && model.respond_to?(:find_entity_by_persistent_id)
      pids.map { |pid| (model.find_entity_by_persistent_id(pid) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) }
          .select { |entity| entity && (entity.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
    rescue StandardError => e
      TileCrafter.log_error("resolve_persistent_entities", e)
      []
    end
    private_class_method :resolve_persistent_entities

    # Older batches only stored transient entity IDs.  They are less authoritative
    # than persistent IDs, but scanning the current model lets those batches remain
    # loadable/replacable instead of stacking duplicate geometry after a reload.
    # The fallback is used only when a tagged group has no persistent-ID metadata.
    def self.resolve_entity_ids(model, ids, klass = nil)
      return [] unless ids && !ids.empty?

      wanted = ids.to_set
      found = []
      seen_groups = {}
      seen_definitions = {}
      walk = nil
      walk = lambda do |entities|
        return unless entities

        entities.to_a.each do |entity|
          entity_id = (entity.entityID rescue TileCrafter.rescue_value("resolve_entity_ids entityID", nil, $!))
          if entity_id && wanted.include?(entity_id) && (klass.nil? || entity.is_a?(klass))
            found << entity
          end

          if defined?(Sketchup::Group) && entity.is_a?(Sketchup::Group)
            key = (entity_id || entity.object_id)
            next if seen_groups[key]
            seen_groups[key] = true
            walk.call(entity.entities)
          elsif defined?(Sketchup::ComponentInstance) && entity.is_a?(Sketchup::ComponentInstance)
            definition = (entity.definition rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            next unless definition
            key = (definition.persistent_id rescue TileCrafter.rescue_value("safe fallback", definition.object_id, $!))
            next if seen_definitions[key]
            seen_definitions[key] = true
            walk.call(definition.entities)
          end
        end
      end
      # The model root is the intentional fallback when no edit context is active.
      walk.call(model.entities) # rubocop:disable SketchupSuggestions/ModelEntities
      found.uniq { |entity| entity.object_id }
    rescue StandardError => e
      TileCrafter.log_error("resolve_entity_ids", e)
      []
    end
    private_class_method :resolve_entity_ids

    def self.group_layout(group)
      raw = group.get_attribute(PREF_KEY, "settings", nil)
      return nil if raw.nil? || raw.to_s.empty?

      parsed = JSON.parse(raw.to_s)
      parsed.is_a?(Hash) ? (parsed["layout"] || parsed[:layout]).to_s : nil
    rescue StandardError => e
      TileCrafter.log_error("reading generated group layout", e)
      nil
    end
    private_class_method :group_layout

    # Build the tagged-batch lookup once per dialog/model, not once per selection
    # observer event. Component definitions are visited once even when instanced many
    # times. Persistent IDs hydrate the current-session entity-ID hot path after reopen.
    def self.hydrate_tagged_batch_index(model, force = false)
      return if !force && @batch_index_hydrated && @batch_index_model == model
      batches = []
      seen_groups = {}
      seen_definitions = {}
      walk = nil
      walk = lambda do |entities|
        entities.to_a.each do |entity|
          if entity.is_a?(Sketchup::Group)
            next if seen_groups[entity.entityID]
            seen_groups[entity.entityID] = true
            if (entity.get_attribute(PREF_KEY, "tilemaker", false) rescue TileCrafter.rescue_value("safe fallback", false, $!))
              legacy_raw = (entity.get_attribute(PREF_KEY, "face_ids", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
              if legacy_raw.to_s == "terrain_standalone"
                batches << { model: model, ids: :terrain_standalone, pids: nil,
                             face_pids: nil, edge_pids: nil, edge_ids: nil,
                             kind: :terrain, group: entity }
                walk.call(entity.entities)
                next
              end
              face_pids = group_identity_set(entity, "face_pids")
              edge_pids = group_identity_set(entity, "edge_pids")
              face_ids = group_identity_set(entity, "face_ids")
              edge_ids = group_identity_set(entity, "edge_ids")
              # Very old curb groups stamped the same source IDs in both fields;
              # unlike a face batch, an edge batch is identifiable even when its
              # settings blob is missing. Do not require the newer layout payload
              # just to make an old curb loadable. Also accept the intermediate
              # edge-only stamp used by one pre-PID build.
              curb_legacy = CURB_TYPES.key?(group_layout(entity).to_s) ||
                            (face_ids && edge_ids && face_ids == edge_ids)
              kind = if face_pids
                       :face
                     elsif edge_pids || curb_legacy || (edge_ids && face_ids.nil?)
                       :edge
                     elsif face_ids
                       :face
                     end
              pids = kind == :edge ? (edge_pids || face_pids) : (face_pids || edge_pids)
              stored_ids = kind == :edge ? (edge_ids || face_ids) : (face_ids || edge_ids)
              resolved = pids ? resolve_persistent_entities(model, pids) : []
              ids = resolved.empty? ? stored_ids : resolved.map { |source| source.entityID }.to_set
              unless ids.nil? || ids.empty?
                batches << { model: model, ids: ids, pids: pids,
                             face_pids: face_pids, edge_pids: edge_pids, edge_ids: edge_ids,
                             kind: (kind || :face), legacy: pids.nil?, group: entity }
              end
              # A user can place one generated batch inside another tagged group.
              # Do not let the outer tag hide the inner batch from Load/Regenerate.
              walk.call(entity.entities)
            else
              walk.call(entity.entities)
            end
          elsif entity.is_a?(Sketchup::ComponentInstance)
            definition = (entity.definition rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            next unless definition
            definition_key = (definition.persistent_id rescue TileCrafter.rescue_value("safe fallback", definition.object_id, $!))
            next if seen_definitions[definition_key]
            seen_definitions[definition_key] = true
            walk.call(definition.entities)
          end
        end
      end
      walk.call(model.entities) # rubocop:disable SketchupSuggestions/ModelEntities
      @batches = batches
      @batch_index_model = model
      @batch_index_hydrated = true
    rescue StandardError => e
      TileCrafter.log_error("hydrate_tagged_batch_index", e)
      @batches = [] if @batch_index_model != model
      @batch_index_model = model
      # A partial walk is not a valid index. Keep the current-session entries when
      # possible, but leave hydration false so the next lookup retries instead of
      # permanently treating a failed scan as complete.
      @batch_index_hydrated = false
    end
    private_class_method :hydrate_tagged_batch_index

    # Reconstruct the source selection after an extension reload. The generated
    # group keeps persistent IDs for both the tiled faces and any selected trim
    # edges; relying only on @last_faces/@last_edges loses Retile's target when
    # the Ruby file is re-evaluated.
    def self.restore_last_selection_from_batches(model)
      hydrate_tagged_batch_index(model, true)
      @batches.reverse_each do |batch|
        next unless batch_belongs_to_model?(batch, model)
        next unless (batch[:group].valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))

        if batch[:kind] == :terrain
          # Standalone terrain has no source faces or edges. Its tagged group is
          # the complete regeneration target after an extension reload.
          @last_faces = []
          @last_edges = []
        elsif batch[:kind] == :edge
          edge_keys = batch[:edge_pids] || batch[:pids]
          edges = edge_keys ? resolve_persistent_entities(model, edge_keys) :
                              resolve_entity_ids(model, batch[:edge_ids] || batch[:ids], Sketchup::Edge)
          edges = edges.select { |entity| entity.is_a?(Sketchup::Edge) && (entity.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
          next if edges.empty?
          @last_faces = []
          @last_edges = edges
        else
          face_keys = batch[:face_pids]
          face_keys ||= batch[:pids] if batch[:kind] == :face
          edge_keys = batch[:edge_pids]
          faces = face_keys ? resolve_persistent_entities(model, face_keys) :
                             resolve_entity_ids(model, batch[:ids], Sketchup::Face)
          edges = edge_keys ? resolve_persistent_entities(model, edge_keys) :
                             resolve_entity_ids(model, batch[:edge_ids], Sketchup::Edge)
          faces = faces.select { |entity| entity.is_a?(Sketchup::Face) && (entity.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
          edges = edges.select { |entity| entity.is_a?(Sketchup::Edge) && (entity.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
          next if faces.empty?
          @last_faces = faces
          @last_edges = edges
        end
        @last_group = batch[:group]
        return true
      end
      @last_faces = []
      @last_edges = []
      @last_group = nil
      false
    rescue StandardError => e
      TileCrafter.log_error("restore_last_selection_from_batches", e)
      false
    end
    private_class_method :restore_last_selection_from_batches

    # A process-wide batch registry is shared by all open SketchUp models. Keep
    # legacy entries (created before the model key was added) safe by resolving
    # their owner from the tagged group when possible.
    def self.batch_belongs_to_model?(batch, model)
      owner = batch[:model]
      owner ||= (batch[:group].model rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      owner == model
    rescue StandardError => e
      TileCrafter.log_error("batch_belongs_to_model?", e)
      false
    end
    private_class_method :batch_belongs_to_model?

    # Replace a prior generated group only after the new trial geometry is ready.
    # A failed erase must propagate while the SketchUp operation is still open so
    # the caller can roll back the trial group and preserve the prior batch.
    def self.erase_replaced_group!(group)
      return true unless group
      return true unless group.valid?

      group.erase!
      raise "Could not erase the previous Tile Crafter group." if group.valid?
      true
    end
    private_class_method :erase_replaced_group!

    # Whether the selected faces/edges or generated group identify a live batch.
    # The in-memory registry is the hot path; only an extension reload (or an older
    # unregistered batch) pays for the recursive tagged-group lookup.
    def self.selection_has_generated_target?(model = Sketchup.active_model)
      hydrate_tagged_batch_index(model)
      @batches.reject! do |batch|
        group = batch[:group]
        !(group && (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))) || !batch_belongs_to_model?(batch, model)
      end
      # A tagged group is also a removable surface, even before Load reselects its
      # source faces. Reuse the menu's single-target policy for mixed selections.
      if defined?(Sketchup::Group) && model.selection.any? { |entity| entity.is_a?(Sketchup::Group) }
        return !context_target_group(model).nil?
      end
      faces = selected_faces(model)
      edges = selected_edges(model)
      # A curb is edge-driven even when SketchUp also selects the adjacent road face.
      # Every other generator remains face-first, with edges as the line-only fallback.
      targets = CURB_TYPES.key?(@settings[:layout]) ? gather_curb_edges(model) : (faces.empty? ? edges : faces)
      if targets.empty?
        # A standalone terrain patch deliberately has no source selection, but it is
        # still regenerable during the session that created it.
        return TERRAIN_TYPES.key?(@settings[:layout]) &&
               @batches.any? { |batch| batch[:ids] == :terrain_standalone }
      end
      ids = targets.map(&:entityID).to_set
      pids = entity_persistent_id_set(targets)
      kind = targets.first.is_a?(Sketchup::Edge) ? :edge : :face
      @batches.any? do |batch|
        batch[:kind] == kind &&
          ((pids && batch[:pids] && batch[:pids] == pids) || batch[:ids] == ids)
      end
    rescue StandardError => e
      TileCrafter.log_error("selection_has_generated_target?", e)
      false
    end

    # Undo/Redo can replace a generated group without changing the source selection.
    # Rehydrate once after the history event, then push the resulting target state to
    # the modeless dialog. This keeps SelectionObserver events memory-only.
    def self.on_batch_history_change(model)
      @batch_index_model = model
      @batch_index_hydrated = false
      return if @batch_refresh_pending
      @batch_refresh_pending = true
      UI.start_timer(0, false) do
        begin
          @batch_refresh_pending = false
          if model == Sketchup.active_model
            hydrate_tagged_batch_index(model, true)
            dlg = @dialog
            if dlg && (dlg.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
              has_target = selection_has_generated_target?(model)
              push_face_count(model, has_target)
            end
          end
        rescue StandardError => e
          TileCrafter.log_error("on_batch_history_change", e)
          @batch_refresh_pending = false
        end
      end
    rescue StandardError => e
      TileCrafter.log_error("on_batch_history_change", e)
      @batch_refresh_pending = false
    end

    # Total area of the selected faces, in SketchUp's internal square inches. The
    # dialog uses this (with the tile size) to estimate how many tiles a Generate
    # will build, so its progress bar can fill at a realistic pace.
    def self.selected_face_area(model = Sketchup.active_model)
      selected_faces(model).inject(0.0) { |sum, f| sum + f.area }.round(2)
    rescue StandardError => e
      TileCrafter.log_error("selected_face_area", e)
      0.0
    end

    # Base64 data URL of a plugin-owned tile image, for the dialog's live preview.
    # Skips very large files so execute_script isn't handed a huge string.
    def self.texture_data_url(key)
      path = owned_texture_path(key)
      return nil unless path
      return nil unless TEXTURE_PREVIEW_EXTENSIONS.include?(File.extname(path).downcase)
      return nil if File.size(path) > 6_000_000
      ext  = File.extname(path).downcase.delete(".")
      mime = { "jpg" => "jpeg", "jpeg" => "jpeg", "png" => "png",
               "gif" => "gif", "bmp" => "bmp" }[ext] || "png"
      "data:image/#{mime};base64,#{Base64.strict_encode64(File.binread(path))}"
    rescue StandardError => e
      TileCrafter.log_error("texture_data_url", e)
      nil
    end
    private_class_method :texture_data_url

    # Pushes the live selected-face count to the dialog so the user always sees
    # what Generate will tile (the dialog is modeless — the selection can change
    # while it is open).
    class SelectionWatcher < Sketchup::SelectionObserver
      def initialize(dialog); super(); @dlg = dialog; @pending = false; end
      def push
        return unless @dlg && @dlg.visible?
        return if @pending
        @pending = true
        UI.start_timer(0, false) do
          begin
            @pending = false
            next unless @dlg && @dlg.visible?
            model = Sketchup.active_model
            has_target = BogdanDemchenko::TileCrafter.selection_has_generated_target?(model)
            BogdanDemchenko::TileCrafter.push_face_count(model, has_target)
            BogdanDemchenko::TileCrafter.refresh_preview_from_selection
          rescue StandardError => e
            @pending = false
            TileCrafter.log_error("selection_refresh", e)
          end
        end
      rescue StandardError => e
        @pending = false
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("push", e)
      end
      def onSelectionBulkChange(_sel); push; end
      def onSelectionCleared(_sel);    push; end
      def onSelectionAdded(_sel, _e);  push; end
      def onSelectionRemoved(_sel, _e); push; end
    end

    # Re-syncs the dialog when the model's units change while it is open, so the
    # plugin keeps following the project unit (e.g. switch the project to cm and
    # the fields immediately re-display in cm).
    class UnitsWatcher < Sketchup::OptionsProviderObserver
      def initialize(dialog, &on_change); super(); @dlg = dialog; @on_change = on_change; end
      def onOptionsProviderChanged(_provider, _name)
        return unless @dlg && @dlg.visible?
        @on_change.call
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("onOptionsProviderChanged", e)
      end
    end

    class BatchHistoryWatcher < Sketchup::ModelObserver
      def onTransactionUndo(model)
        BogdanDemchenko::TileCrafter.on_batch_history_change(model)
      end

      def onTransactionRedo(model)
        BogdanDemchenko::TileCrafter.on_batch_history_change(model)
      end
    end

    # HtmlDialog observers are attached to a model, but the dialog itself is
    # application-wide. Rebind them when the user activates another model so
    # selections and undo/redo events cannot keep referring to the old model.
    class ActiveModelWatcher < Sketchup::AppObserver
      def onActivateModel(model)
        BogdanDemchenko::TileCrafter.on_active_model_changed(model)
      rescue StandardError => e
        BogdanDemchenko::TileCrafter.log_error("onActivateModel", e)
      end
      def onNewModel(model)
        BogdanDemchenko::TileCrafter.on_active_model_changed(model)
      rescue StandardError => e
        BogdanDemchenko::TileCrafter.log_error("onNewModel", e)
      end
      def onOpenModel(model)
        BogdanDemchenko::TileCrafter.on_active_model_changed(model)
      rescue StandardError => e
        BogdanDemchenko::TileCrafter.log_error("onOpenModel", e)
      end
    end

    # -------------------------------------------------------------------------
    # HTML Dialog
    # -------------------------------------------------------------------------
    # Remove observers left over from a previous dialog so reopening the modeless
    # dialog can't stack a second SelectionWatcher/UnitsWatcher on the model (the
    # HtmlDialog reuses its window by preferences_key, so the prior set_on_closed may
    # never fire). Safe to call when none are registered.
    def self.detach_dialog_observers
      m = @dlg_model
      if m
        detach_dialog_observer(m.selection, @sel_watcher, "selection")
        detach_dialog_observer(@units_provider, @units_watcher, "units")
        detach_dialog_observer(m, @batch_history_watcher, "history")
      end
    ensure
      @sel_watcher = @units_watcher = @units_provider = @batch_history_watcher = @dlg_model = nil
    end
    private_class_method :detach_dialog_observers

    def self.detach_dialog_observer(provider, observer, label)
      provider.remove_observer(observer) if provider && observer
    rescue StandardError => e
      TileCrafter.log_error("detach #{label} observer", e)
    end
    private_class_method :detach_dialog_observer

    def self.attach_dialog_observers(model, dlg, send_init)
      watcher = SelectionWatcher.new(dlg)
      model.selection.add_observer(watcher)

      units_provider = (model.options["UnitsOptions"] rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      units_watcher  = UnitsWatcher.new(dlg) do
        # Persist the browser's latest edits before rebuilding the payload in a
        # different unit system. Otherwise a unit change can restore the last
        # debounced snapshot and silently discard the field the user just edited.
        bridge = @bridge
        if bridge
          bridge.get("flushPersist").on_done do
            send_init.call(selection_has_generated_target?(Sketchup.active_model))
          end.on_error do |error|
            TileCrafter.log_error("units.flushPersist", StandardError.new(error.to_s))
            send_init.call(selection_has_generated_target?(Sketchup.active_model))
          end
        else
          send_init.call(selection_has_generated_target?(Sketchup.active_model))
        end
      end
      (units_provider.add_observer(units_watcher) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if units_provider
      history_watcher = BatchHistoryWatcher.new
      (model.add_observer(history_watcher) rescue TileCrafter.rescue_value("safe fallback", nil, $!))

      @sel_watcher    = watcher
      @units_watcher  = units_watcher
      @units_provider = units_provider
      @batch_history_watcher = history_watcher
      @dlg_model      = model
    end
    private_class_method :attach_dialog_observers

    def self.on_active_model_changed(model)
      dlg = @dialog
      return unless dlg && (dlg.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      return if @dlg_model == model

      detach_dialog_observers
      hydrate_tagged_batch_index(model, true)
      attach_dialog_observers(model, dlg, @send_init) if @send_init
      if @send_init
        @send_init.call(selection_has_generated_target?(model))
      end
      refresh_preview_from_selection
    rescue StandardError => e
      TileCrafter.log_error("on_active_model_changed", e)
    end

    def self.show_dialog(replace_previous = false)
      # One live browser context only. A second toolbar/menu click must not leave an
      # unobserved stale dialog able to persist or generate with old values.
      disable_preview(false)
      stale_dialog = @dialog
      @force_close.call if @force_close # let set_can_close approve this programmatic close
      @bridge.close if @bridge
      @dialog = nil
      @bridge = nil
      (stale_dialog.close rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if stale_dialog
      detach_dialog_observers # drop any leftover observers from a prior dialog
      model     = Sketchup.active_model
      hydrate_tagged_batch_index(model, true)
      s         = @settings
      html_path = File.join(PLUGIN_DIR, "dialog.html")

      dlg = UI::HtmlDialog.new(
        dialog_title:    "Tile Crafter",
        preferences_key: PREF_KEY,
        scrollable:      true,
        # Keep the modeless inspector above the SketchUp model window while the
        # user picks faces or types in SketchUp's native VCB field. This avoids
        # the panel appearing to disappear behind the main window on focus change.
        style:           UI::HtmlDialog::STYLE_UTILITY,
        width:           352,
        height:          660,
        min_width:       320,
        min_height:      500
      )
      # SketchUp 2017-2018 ignore constructor width/height when a preferences
      # key is present. Apply the compact fallback after construction there.
      if Sketchup.respond_to?(:version) && Sketchup.version.to_i < 2019
        dlg.set_size(352, 660) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      end
      dlg.set_file(html_path)
      @dialog = dlg
      # One Bridge per dialog. Everything Ruby pushes INTO the page now goes
      # through it as JSON rather than as interpolated JavaScript source, and a
      # script error in the page comes back to the Ruby console instead of
      # disappearing.
      @bridge = Bridge.new(dlg)
      # The first init must include the image payload; later unit/count/preset
      # refreshes keep the browser's existing thumbnail unless the texture key changes.
      @dialog_texture_key = :unknown
      # HtmlDialog's native close button can bypass the JavaScript debounce. Keep a
      # small close handshake so the latest browser snapshot is persisted before the
      # window is actually allowed to disappear.
      close_allowed = false
      close_pending = false
      @force_close = lambda { close_allowed = true }
      bridge_for_close = @bridge

      # Replacement is handled per face-set by @batches (see tile_selection_run), so
      # no session-level replace flag is needed here.

      # Read the model's length unit FRESH every time so the dialog always
      # follows the project (cm project → cm, inches → inches, …), even if the
      # unit is changed while this modeless dialog is open.
      has_generated_target = replace_previous ? true : selection_has_generated_target?(model)
      send_init = lambda do |target_state = nil|
        m    = Sketchup.active_model # one fresh handle so unit + counts agree post model-switch
        has_generated_target = target_state.nil? ? selection_has_generated_target?(m) : target_state
        code = model_unit_code
        data = {
          # Also covers a directly selected generated group, exposing Remove.
          # Load restores its source selection before face-based regeneration.
          has_generated_target: has_generated_target ? true : false,
          tile_w:       to_display(s[:tile_w],  code),
          tile_h:       to_display(s[:tile_h],  code),
          grout:        to_display(s[:grout],   code),
          depth:        to_display(s[:depth],   code),
          corner_r:     to_display(s.fetch(:corner_r, 0.0), 2), # numeric edge transport; visible text uses Length#to_s
          tile_rgb:     s[:tile_rgb],
          tile_rgb2:    s.fetch(:tile_rgb2, DEFAULTS[:tile_rgb2]),
          tile_rgb3:    s.fetch(:tile_rgb3, DEFAULTS[:tile_rgb3]),
          terrain_rgb:  s.fetch(:terrain_rgb, DEFAULTS[:terrain_rgb]),
          color_scheme: s.fetch(:color_scheme, "original"),
          color_var:    s.fetch(:color_var, 0.0),
          shade_count:  s.fetch(:shade_count, 1),
          grout_fill:   s.fetch(:grout_fill, 0.0),
          grout_rgb:    s[:grout_rgb],
          offset_ratio:   s.fetch(:offset_ratio, 0.0),
          offset_ratio_y: s.fetch(:offset_ratio_y, 0.0),
          layout:       s.fetch(:layout, "grid"),
          stone_scale:  to_display(s.fetch(:stone_scale, 250.mm), code),
          stone_jitter: s.fetch(:stone_jitter, 0.6),
          stone_seed:   s.fetch(:stone_seed, 0),
          relief:       s.fetch(:relief, 0.0),
          stone_round:  s.fetch(:stone_round, 0.0),
          stone_grass:  s.fetch(:stone_grass, false),
          edge_trim:    s.fetch(:edge_trim, false),
          tex_span:     s.fetch(:tex_span, false),
          tex_span_w:   to_display(s.fetch(:tex_span_w, 1000.mm), code),
          tex_span_h:   to_display(s.fetch(:tex_span_h, 1000.mm), code),
          offset_x:     to_display(s.fetch(:offset_x, 0.0), code),
          offset_y:     to_display(s.fetch(:offset_y, 0.0), code),
          roof_overhang: to_display(s.fetch(:roof_overhang, 40.mm), code),
          round_edge:   s.fetch(:round_edge, false),
          randomize_texture: s.fetch(:randomize_texture, false),
          flemish_accent: s.fetch(:flemish_accent, false),
          custom_tile:    CustomTile.normalize(s[:custom_tile]),
          terrain_res:        s.fetch(:terrain_res, 64),
          terrain_height:     to_display(s.fetch(:terrain_height, 3.m), code),
          terrain_feature:    to_display(s.fetch(:terrain_feature, 8.m), code),
          terrain_octaves:    s.fetch(:terrain_octaves, 5),
          terrain_persistence: s.fetch(:terrain_persistence, 0.5),
          terrain_ridge:      s.fetch(:terrain_ridge, 0.0),
          terrain_size:       to_display(s.fetch(:terrain_size, 20.m), code),
          panel_member_w:     to_display(s.fetch(:panel_member_w, 40.mm), code),
          panel_reveal:       to_display(s.fetch(:panel_reveal, 3.2.mm), code),
          panel_gap:          to_display(s.fetch(:panel_gap, 20.mm), code),
          panel_pitch:        to_display(s.fetch(:panel_pitch, 60.mm), code),
          panel_rail_top:     to_display(s.fetch(:panel_rail_top, 114.mm), code),
          panel_rail_bottom:  to_display(s.fetch(:panel_rail_bottom, 191.mm), code),
          panel_wainscot_h:   to_display(s.fetch(:panel_wainscot_h, 1016.mm), code),
          panel_cols:         s.fetch(:panel_cols, 3),
          panel_orient:       s.key?(:panel_orient) ? s[:panel_orient] : (PANEL_TYPES[s.fetch(:layout, "panel_slat").to_s] || {})[:orient] || "v",
          panel_fullwall:     s.fetch(:panel_fullwall, true),
          panel_cap:          s.fetch(:panel_cap, false),
          panel_autofit:      s.fetch(:panel_autofit, true),
          panel_planks:       s.fetch(:panel_planks, true),
          slat_split:         s.fetch(:slat_split, false),
          curb_profile:       s.fetch(:curb_profile, "curb_half_battered"),
          curb_batter:        to_display(s.fetch(:curb_batter, 25.mm), code),
          curb_side:          s.fetch(:curb_side, "internal"),
          curb_flip:          s.fetch(:curb_flip, false),
          unit:         LENGTH_UNIT_SYMBOLS.fetch(code),
          native_lengths: true,
          unit_code:    code, # echoed back on Generate so conversion matches the display
          # Precise numeric scale for preset/sliders; visible text is native.
          mm_factor:    to_internal(1.0, 2).to_f / to_internal(1.0, code).to_f,
          decimals:     6, # numeric transport only; Length#to_s owns visible precision
          face_count:   selected_face_count(m),
          edge_count:   selected_edge_count(m), # for the line-driven Road Curb Generate gate
          face_area:    selected_face_area(m), # sq inches — for the progress estimate
          tex_name:     texture_name_for_settings(s),
          presets:      preset_names,
          preset_metadata: preset_metadata(code),
          plugin_version: RELEASE_VERSION
        }
        texture_key_value = texture_key(s[:tile_texture])
        if @dialog_texture_key != texture_key_value
          data[:tex_url] = texture_data_url(texture_key_value)
        end
        @bridge.call("init", data)
        @dialog_texture_key = texture_key_value
      end

      @bridge.on("ready") do |_ctx|
        # begin/end (not a bare block rescue) — SketchUp 2017's Ruby 2.2 can't
        # parse rescue directly inside a do...end block.
        begin
          send_init.call
        rescue => e
          # Without this rescue a failure here is silent: init() never runs and
          # the dialog shows stale HTML defaults instead of the real settings.
          TileCrafter.log_error("ready", e)
          UI.messagebox("Tile Crafter could not load settings:\n#{e.message}")
        end
      end

      @bridge.on("parse_length") do |_ctx, text|
        parse_dialog_length(text)
      end
      @bridge.on("format_lengths") do |_ctx, values|
        format_dialog_lengths(values)
      end

      # Reset all controls to defaults (in-place so the captured `s` stays valid).
      @bridge.on("reset_defaults") do |_ctx|
        # begin/end for Ruby 2.2 (SketchUp 2017) — see the "ready" callback above.
        begin
          ans = UI.messagebox("Reset all Tile Crafter settings to their defaults?", MB_YESNO)
          if ans == IDYES
            s.replace(deep_dup_defaults)
            save_settings
            send_init.call(false)
            true
          else
            false
          end
        rescue StandardError => e
          # best-effort: a failure here must not abort, but stay visible in the console
          TileCrafter.log_error("reset_defaults", e)
        end
      end

      # Auto-persist: the dialog pushes its current state (debounced) so closing
      # the window without pressing Generate still keeps the latest tweaks.
      @bridge.on("persist") do |_ctx, json|
        begin
          apply_settings_from(JSON.parse(json, symbolize_names: true), s)
          save_settings
        rescue StandardError => e
          # best-effort: a single failed entity / API call must not abort the operation
          TileCrafter.log_error("show_dialog", e)
        end
      end

      # Keep a Ruby-side acknowledgement for older pages that sent this name in
      # the opposite direction. Current close/unit handshakes use Bridge.get to
      # invoke the JavaScript flushPersist function; this no-op keeps that legacy
      # call harmless and makes the two-way bridge contract explicit.
      @bridge.on("flushPersist") { |_ctx| true }

      push_presets = lambda { |saved_name = nil| @bridge.call("setPresets", preset_names, preset_metadata, saved_name) }

      # The compact form supplies its name inline. The original dialog can still
      # omit it and use the native input box; overwrites retain one confirmation.
      @bridge.on("save_preset") do |_ctx, json, provided_name|
        begin
          # Validate the incoming snapshot without touching the live form.  A
          # declined overwrite must leave the user's current settings unchanged.
          candidate = s.dup
          apply_settings_from(JSON.parse(json, symbolize_names: true), candidate)
          existing = preset_names
          if provided_name.nil?
            res = UI.inputbox(["Preset name:"], [existing.first || "My preset"], "Save Tile Crafter Preset")
            name = res && sanitize_preset_name(res[0])
          else
            name = sanitize_preset_name(provided_name)
          end
          if name && !name.empty?
            matching_name = existing.find { |saved| saved.to_s.casecmp(name.to_s).zero? }
            if matching_name &&
               UI.messagebox("A preset named \"#{matching_name}\" already exists. Overwrite it?", MB_YESNO) != IDYES
              next
            end
            name = matching_name || name
            store = load_presets
            store[name] = settings_to_h(candidate)
            # Confirm the write actually round-tripped (re-read decodes the stored blob)
            # before claiming success — otherwise a silent storage failure would report
            # "saved" while the dropdown stays empty.
            if save_presets(store) && preset_names.any? { |saved| saved.to_s.casecmp(name.to_s).zero? }
              s.replace(candidate)
              save_settings
              push_presets.call(name)
              @bridge.call("showOk", "Preset saved.")
              Sketchup.set_status_text("Tile Crafter: saved preset \"#{name}\".")
            else
              @bridge.call("onError", "Could not save preset \"#{name}\" — settings storage error.")
            end
          end
        rescue StandardError => e
          @bridge.call("onError", "Could not save preset: #{e.message}") if @bridge
        end
      end

      @bridge.on("load_preset") do |_ctx, name|
        begin
          store = load_presets
          saved_name = find_preset_name(store, name)
          h = saved_name && store[saved_name]
          if h
            # A preset is an independent snapshot. Start from the canonical defaults
            # before applying it so an older/partial snapshot cannot inherit unrelated
            # values from the profile that happened to be active immediately before it.
            candidate = deep_dup_defaults
            apply_settings_h(symbolize(h), candidate)
            s.replace(candidate)
            save_settings
            send_init.call(false) # preset values, but no in-model replacement target
            Sketchup.set_status_text("Tile Crafter: loaded preset \"#{saved_name}\".")
          end
        rescue StandardError => e
          @bridge.call("onError", "Could not load preset: #{e.message}") if @bridge
        end
      end

      @bridge.on("delete_preset") do |_ctx, name|
        begin
          nm = name.to_s
          if !nm.empty? &&
             UI.messagebox("Delete preset \"#{nm}\"?", MB_YESNO) == IDYES
            store = load_presets
            saved_name = find_preset_name(store, nm)
            if saved_name && store.delete(saved_name)
              save_presets(store)
              push_presets.call
              Sketchup.set_status_text("Tile Crafter: deleted preset \"#{saved_name}\".")
            end
          end
        rescue StandardError => e
          # best-effort: a single failed entity / API call must not abort the operation
          TileCrafter.log_error("show_dialog", e)
        end
      end

      # Load the settings that built a tiling already in the model and keep that
      # generated group selected so Update can identify it even if it has copies.
      @bridge.on("load_from_selection") do |_ctx, layout|
        # begin/end (not a bare block rescue) for Ruby 2.2 — see the "ready" callback.
        begin
          model = Sketchup.active_model
          grp   = context_target_group(model, layout || s[:layout])
          if grp.nil? || !(grp.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
            @bridge.call("onError", "Select a Tile Crafter tiling in the model — click its tiles, or a face it covers — then press Load.")
          else
            json = (grp.get_attribute(PREF_KEY, "settings", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            if json.nil? || json.to_s.empty?
              @bridge.call("onError", "That tiling was built by an older version with no saved settings. Regenerate it once, then Load will work on it.")
            else
              h = (JSON.parse(json.to_s) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
              if h.is_a?(Hash)
                # Older stamped surfaces may contain only a subset of the current
                # settings schema. Load them independently instead of leaking the
                # dialog's previous profile values into the restored surface.
                candidate = deep_dup_defaults
                apply_settings_h(symbolize(h), candidate)
                s.replace(candidate)
                standalone = (grp.get_attribute(PREF_KEY, "face_ids", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!)).to_s == "terrain_standalone"
                got = select_surface_for_edit(model, grp)
                target_ready = standalone || got > 0
                save_settings
                send_init.call(target_ready)
                note = if standalone
                         "Loaded standalone terrain — tweak and Regenerate to replace it in place."
                       elsif got > 0
                         "Loaded — tweak and Regenerate to replace it in place."
                       else
                         "Settings loaded. Select the face(s) and press Regenerate."
                       end
                @bridge.call("showOk", note)
                Sketchup.set_status_text("Tile Crafter: #{note}")
              else
                @bridge.call("onError", "Could not read the saved settings on that tiling.")
              end
            end
          end
        rescue StandardError => e
          @bridge.call("onError", "Could not load settings: #{e.message}") if @bridge
        end
      end

      # Edit-mode "Remove & restore face": delete the selected generated surface and
      # put its source face(s) back as they were, as one undoable operation.
      @bridge.on("remove_surface") do |_ctx, layout|
        # begin/end (not a bare block rescue) for Ruby 2.2 — see the "ready" callback.
        begin
          model = Sketchup.active_model
          grp = context_target_group(model, layout || s[:layout])
          if grp.nil?
            @bridge.call("onError", "Select a Tile Crafter surface — click its tiles, or a face it covers — then press Remove.")
          else
            result = remove_tile_batches(model, [grp], "Remove Tile Crafter Surface")
            if result
              note = "Surface removed and #{result[1]} face(s) restored. Undo brings it back."
              refresh_preview_from_selection
              @bridge.call("showOk", note)
              Sketchup.set_status_text("Tile Crafter: #{note}")
            end
          end
        rescue StandardError => e
          TileCrafter.log_error("remove_surface", e)
          @bridge.call("onError", "Could not remove the surface: #{e.message}") if @bridge
        end
      end

      # "Use selected face": the outline of one selected face becomes the custom tile.
      @bridge.on("capture_custom_tile") do |_ctx|
        begin
          captured = capture_custom_tile(Sketchup.active_model, s[:custom_tile])
          if captured[:error]
            @bridge.call("onError", captured[:error])
          else
            s[:custom_tile] = captured[:definition]
            s[:layout] = "tile_custom"
            s[:tile_w] = captured[:width].to_l
            s[:tile_h] = captured[:height].to_l
            save_settings
            send_init.call(false)
            note = "Tile shape captured from the selected face."
            note += " Its outline is not convex, so the convex hull was used." if captured[:concave]
            @bridge.call("showOk", note)
            Sketchup.set_status_text("Tile Crafter: #{note}")
          end
        rescue StandardError => e
          TileCrafter.log_error("capture_custom_tile", e)
          @bridge.call("onError", "Could not use the selected face: #{e.message}") if @bridge
        end
      end

      # Drawing-only viewport preview. The payload is parsed into an independent
      # settings snapshot; previewing never mutates the saved settings or the model.
      @bridge.on("preview") do |_ctx, json|
        update_preview(json)
      end

      @bridge.on("preview_off") do |_ctx|
        disable_preview(false)
      end

      # Modeless: do NOT close on Generate — let the user tweak and regenerate.
      @bridge.on("generate") do |_ctx, json|
        begin
          # The committed build replaces the drawing-only preview. Clearing it first
          # also restores the previous native tool on SketchUp 2017–2022.
          disable_preview(false)
          apply_settings_from(JSON.parse(json, symbolize_names: true), s)
          result = tile_selection_run
          if result[:cancelled]
            @bridge.call("onGenerated", "cancelled" => true, "msg" => result[:error] || "Generation cancelled.")
          elsif result[:ok]
            tiles   = result[:tiles].to_i
            faces   = result[:faces].to_i
            skipped = result[:skipped].to_i
            tiled   = faces - skipped
            # Keep the modeless dialog's replacement state in sync with a normal
            # Generate. UnitsWatcher reuses this closure, so a later unit change must
            # not revert a successfully generated target back to the Generate state.
            # A zero-piece warning can occur while tile_selection_run deliberately keeps
            # the prior batch alive. Prefer the backend's actual surviving-target state;
            # terrain/curb results predate that key and are successful only with pieces.
            has_generated_target = if result.key?(:has_generated_target)
                                     result[:has_generated_target] ? true : false
                                   else
                                     tiles > 0
                                   end
            status  = if TERRAIN_TYPES.key?(s[:layout])
                        "Terrain generated · #{tiles} faces" + (faces.zero? ? " (standalone patch)" : "")
                      elsif PANEL_TYPES.key?(s[:layout]) && tiles.zero?
                        "No panels placed — try a larger face, or smaller member width / spacing."
                      elsif PANEL_TYPES.key?(s[:layout])
                        "#{tiled} of #{faces} face(s) panelled · #{tiles} pieces" +
                          (skipped > 0 ? " · #{skipped} skipped" : "")
                      elsif s[:layout].to_s == "tile_jointed" && tiles > 0
                        "#{tiled} of #{faces} face(s) paved - #{tiles} concrete slab(s)" +
                          (skipped > 0 ? " - #{skipped} skipped" : "")
                      elsif CURB_TYPES.key?(s[:layout])
                        # Curb carries faces:0 — must precede the generic zero-tile blame branch.
                        "Road curb generated · #{result.fetch(:curb_units, tiles)} unit(s)" +
                          (result.fetch(:curb_joints, 0).to_i > 0 ? " + #{result[:curb_joints]} joint(s)" : "") +
                          " on #{result[:paths].to_i} path(s)"
                      elsif tiles.zero?
                        if result[:error_detail]
                          # Every face threw — show the real reason instead of
                          # always blaming tile size (which hid the true cause).
                          "No tiles placed — #{skipped} face(s) errored: #{result[:error_detail]}"
                        elsif skipped > 0
                          "No tiles placed — #{skipped} face(s) skipped (degenerate or off-plane)."
                        else
                          "No tiles placed — tiles may be larger than the face, or no tile centre fell inside it."
                        end
                      else
                        mats = result[:materials].to_i
                        "#{tiled} of #{faces} face(s) tiled · #{tiles} tiles" +
                          (skipped > 0 ? " · #{skipped} skipped" : "") +
                          (mats > 0 ? " · #{mats} material#{mats == 1 ? '' : 's'}" : "")
                      end
            Sketchup.set_status_text("Tile Crafter: #{status}")
            # Only a true 0-tile result is a warning (red banner); a partial build with
            # some skipped faces is still a success — its msg already notes the skips.
            @bridge.call("onGenerated", "warn" => tiles.zero?, "msg" => status,
                                        "has_generated_target" => has_generated_target)
          else
            @bridge.call("onError", result[:error])
          end
        rescue => e
          TileCrafter.log_error("generate", e)
          @bridge.call("onError", "Error: #{e.message}") if @bridge
        end
      end

      @bridge.on("close_dialog") do |_ctx|
        disable_preview(false)
        close_allowed = true
        dlg.close
      end

      if dlg.respond_to?(:set_can_close)
        dlg.set_can_close do
          if close_allowed
            true
          elsif close_pending
            false
          else
            close_pending = true
            begin
              request = bridge_for_close.get("flushPersist", true)
              if request
                request.on_done do
                  close_allowed = true
                  close_pending = false
                  dlg.close if @dialog.equal?(dlg)
                end.on_error do |error|
                  TileCrafter.log_error("close_dialog.flushPersist", StandardError.new(error.to_s))
                  close_allowed = true
                  close_pending = false
                  dlg.close if @dialog.equal?(dlg)
                end
              else
                close_allowed = true
                close_pending = false
                dlg.close if @dialog.equal?(dlg)
              end
            rescue StandardError => e
              TileCrafter.log_error("close_dialog.flushPersist", e)
              close_allowed = true
              close_pending = false
              dlg.close if @dialog.equal?(dlg)
            end
            false
          end
        end
      end

      # Custom tile image: pick a file and push it to the preview, or clear it.
      @bridge.on("pick_tile_image") do |_ctx|
        begin
          path = UI.openpanel("Choose a tile image", "",
                              "Image Files|*.jpg;*.jpeg;*.png;*.bmp;*.gif||")
          imported = import_texture(path) if path
          if imported
            s[:tile_texture], s[:tile_texture_name] = imported
            info = { name: imported[1], url: texture_data_url(imported[0]) }
            @bridge.call("setTileImage", info)
            @dialog_texture_key = texture_key(imported[0])
          end
        rescue => e
          TileCrafter.log_error("pick_tile_image", e)
          @bridge.call("onError", "Could not load image: #{e.message}") if @bridge
        end
      end

      @bridge.on("clear_tile_image") do |_ctx|
        s[:tile_texture] = nil
        s[:tile_texture_name] = nil
        @bridge.call("setTileImage", "name" => nil, "url" => nil)
        @dialog_texture_key = nil
      end

      # Live updates while the (modeless) dialog is open: face count + units.
      # The application observer below rebinds this set if the active model changes.
      @send_init = send_init
      attach_dialog_observers(model, dlg, send_init)

      dlg.set_on_closed do
        # An older dialog can finish closing after its replacement has opened; never
        # let that late callback detach the replacement's observers.
        if @dialog.equal?(dlg)
          disable_preview(false)
          @bridge.close if @bridge
          @dialog = nil
          @bridge = nil
          @send_init = nil
          @dialog_texture_key = nil
          detach_dialog_observers
          Sketchup.set_status_text("")
        end
      end

      dlg.show
      # `show` can leave a newly created dialog behind another SketchUp panel;
      # the utility style keeps it topmost after this initial raise as well.
      dlg.bring_to_front rescue TileCrafter.rescue_value("safe fallback", nil, $!)
    end

    # -------------------------------------------------------------------------
    # Entry points
    # -------------------------------------------------------------------------
    def self.tile_selection
      # The dialog is modeless and shows a live face count, so it can open with
      # nothing selected — the user can pick faces (e.g. all 4 walls of a room)
      # while it is open and Generate tiles whatever is selected at that moment.
      if @dialog && (@dialog.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        @dialog.bring_to_front rescue TileCrafter.rescue_value("safe fallback", nil, $!)
        return @dialog
      end
      show_dialog
    end

    # Fix 8: re-select previously tiled faces and reopen the dialog.
    def self.retile
      model = Sketchup.active_model
      # Guard against stale/cross-model entities: @last_faces survives a model switch,
      # and add-ing a face from another model raises (after the selection was cleared).
      alive = @last_faces.select do |f|
        begin
          f.valid? && f.model == model
        rescue StandardError => e
          TileCrafter.log_error("retile.face_probe", e)
          false
        end
      end
      # A Road Curb run leaves @last_faces empty but @last_edges set (the curb LINE), so
      # fall back to the edges — otherwise Retile can never reproduce a curb.
      alive_edges = (@last_edges || []).select { |e| (e.valid? && e.model == model) rescue TileCrafter.rescue_value("safe fallback", false, $!) }
      restored_standalone = false
      if alive.empty? && alive_edges.empty?
        restored = restore_last_selection_from_batches(model)
        restored_standalone = if restored && @last_group
                                @batches.any? do |batch|
                                  batch[:kind] == :terrain && batch[:group].equal?(@last_group)
                                end
                              else
                                false
                              end
        alive = @last_faces.select do |f|
          begin
            f.valid? && f.model == model
          rescue StandardError => e
            TileCrafter.log_error("retile.face_probe", e)
            false
          end
        end
        alive_edges = (@last_edges || []).select { |e| (e.valid? && e.model == model) rescue TileCrafter.rescue_value("safe fallback", false, $!) }
      end
      if alive.empty? && alive_edges.empty? && !restored_standalone
        UI.messagebox("No previous selection available.\nSelect faces (or a line for a road curb) and use 'Tile Selected Faces'.")
        return
      end
      begin
        model.selection.clear
        model.selection.add(alive) unless alive.empty?
        # Restore the picked overhang edges (face tilings) OR the curb line (curb runs), so
        # Retile reproduces the same finish / regenerates the curb in place.
        model.selection.add(alive_edges) unless alive_edges.empty?
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("retile", e)
      end
      show_dialog(true) # replace the previous run's tiles instead of stacking
    end

    # The context menu works on either a generated Tile Crafter group or one of its
    # source faces/edges. Keep this lookup in one place so the menu's validation state
    # and its actions agree about which surface the user right-clicked.
    def self.context_target_group(model = Sketchup.active_model, layout = @settings[:layout])
      selection = model.selection.to_a
      groups = selection.grep(Sketchup::Group)
      # A mixed selection has no single right-click target. Silently choosing
      # the first tagged group can regenerate the wrong surface and replace the
      # user's selection, so leave batch-specific commands disabled instead.
      return nil if groups.length > 1 || (groups.any? && selection.length != groups.length)

      group = find_loadable_group(model, layout)
      return nil unless group.is_a?(Sketchup::Group)
      return nil unless (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      return nil unless (group.get_attribute(PREF_KEY, "tilemaker", false) rescue TileCrafter.rescue_value("safe fallback", false, $!))

      group
    rescue StandardError => e
      TileCrafter.log_error("context_target_group", e)
      nil
    end

    # Read a generated group's exact settings without mutating the live profile. This is
    # deliberately the same preset-shaped payload used by the Load button, so a context
    # click on an older surface cannot accidentally inherit unrelated current settings.
    def self.context_settings_for_group(group)
      return nil unless group && (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      blob = (group.get_attribute(PREF_KEY, "settings", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      return nil if blob.nil? || blob.to_s.empty?

      # Include the Ruby object identity so a reopened model cannot reuse a
      # same-ID entry from a previous model/session. Bound the cache because each
      # edited batch can carry a unique settings blob.
      cache_key = [group.object_id, group.entityID, blob.to_s]
      cached = @context_settings_cache[cache_key]
      return cached.dup if cached

      data = JSON.parse(blob.to_s)
      return nil unless data.is_a?(Hash)

      loaded = deep_dup_defaults
      apply_settings_h(symbolize(data), loaded)
      @context_settings_cache[cache_key] = loaded
      if @context_settings_cache.length > 256
        @context_settings_cache.delete(@context_settings_cache.keys.first)
      end
      loaded.dup
    rescue StandardError => e
      TileCrafter.log_error("context_settings_for_group", e)
      nil
    end

    # These two switches only have meaning when an owned image is active in the Solid
    # tile/stone workflow. Match build_tile_picker's capability gate so a disabled
    # context item never promises an effect that the selected surface cannot render.
    def self.context_texture_supported?(settings)
      return false unless settings
      return false unless settings.fetch(:color_scheme, "original").to_s == "single"
      return false unless owned_texture_path(settings[:tile_texture])

      token = settings.fetch(:layout, "grid").to_s
      return false if PANEL_TYPES.key?(token) || TERRAIN_TYPES.key?(token)
      return false if ROOF_TYPES.include?(token)
      return false if %w[tile_curb tile_jointed].include?(token)

      true
    rescue StandardError => e
      TileCrafter.log_error("context_texture_supported?", e)
      false
    end

    def self.context_option_validation(group, key)
      settings = if group && (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
                   context_settings_for_group(group)
                 else
                   @settings
                 end
      return MF_GRAYED unless context_texture_supported?(settings)

      settings.fetch(key.to_sym, false) ? MF_CHECKED : MF_UNCHECKED
    rescue StandardError => e
      TileCrafter.log_error("context_option_validation", e)
      MF_GRAYED
    end

    # Load the right-clicked surface's settings and select its generated group.
    def self.change_material
      model = Sketchup.active_model
      group = context_target_group(model)
      unless group
        UI.messagebox("Select a Tile Crafter surface first, then choose Change Material.")
        return
      end

      loaded = context_settings_for_group(group)
      unless loaded
        UI.messagebox("That surface has no saved Tile Crafter settings. Open Tile Crafter and regenerate it once before changing its material.")
        return
      end

      # Keep the live profile untouched if the tagged group no longer has a
      # recoverable source face/edge. The context command is allowed to replace
      # settings only after the target has been validated; otherwise a failed
      # orphan-group lookup would silently change the next Generate operation.
      previous_settings = @settings.dup
      @settings.replace(loaded)
      standalone = (group.get_attribute(PREF_KEY, "face_ids", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!)).to_s == "terrain_standalone"
      target_count = select_surface_for_edit(model, group)
      if target_count.zero? && !standalone
        @settings.replace(previous_settings)
        save_settings
        UI.messagebox("Tile Crafter could not recover the source selection for that surface.")
        return
      end

      save_settings
      show_dialog(true)
      Sketchup.set_status_text("Tile Crafter: choose a new material, then Regenerate.")
    rescue StandardError => e
      @settings.replace(previous_settings) if previous_settings && @settings
      TileCrafter.log_error("change_material", e)
      UI.messagebox("Tile Crafter could not open Change Material:\n#{e.message}")
    end

    # Context-menu switches apply immediately to a selected generated surface. If the
    # user right-clicks an ordinary face, they become the persisted defaults for the next
    # build. A failed replacement leaves the selected batch intact and restores the
    # previous live profile, just like a failed Regenerate from the dialog.
    def self.toggle_context_texture_option(key)
      key = key.to_sym
      return unless CONTEXT_TEXTURE_OPTIONS.key?(key)

      previous_settings = @settings && @settings.dup
      model = Sketchup.active_model
      group = context_target_group(model)
      original = group ? context_settings_for_group(group) : nil
      settings = original || @settings || deep_dup_defaults
      unless context_texture_supported?(settings)
        UI.messagebox("Upload an image and choose Solid material before using this option.")
        return
      end

      settings[key] = !settings.fetch(key, false)
      @settings.replace(settings)

      if group
        target_count = select_surface_for_edit(model, group)
        standalone = (group.get_attribute(PREF_KEY, "face_ids", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!)).to_s == "terrain_standalone"
        if target_count.zero? && !standalone
          @settings.replace(previous_settings) if previous_settings
          save_settings
          UI.messagebox("Tile Crafter could not recover the source selection for that surface.")
          return
        end

        result = tile_selection_run
        applied = result[:ok] && result[:tiles].to_i > 0
        unless applied
          @settings.replace(previous_settings) if previous_settings
          save_settings
          detail = result[:error] || result[:error_detail] || "No tiles were placed."
          UI.messagebox("Tile Crafter could not apply #{CONTEXT_TEXTURE_OPTIONS[key].downcase}.\n#{detail}")
          return
        end

        save_settings
        # A live dialog may have unsaved browser state. Reopen it from the now-authoritative
        # generated settings so its checkboxes and Regenerate target are both accurate.
        show_dialog(true) if @dialog && (@dialog.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        state = settings[key] ? "on" : "off"
        Sketchup.set_status_text("Tile Crafter: #{CONTEXT_TEXTURE_OPTIONS[key]} #{state} — surface regenerated.")
      else
        save_settings
        # Keep an already-open modeless dialog honest when the context command changed a
        # default rather than an existing batch.
        show_dialog(false) if @dialog && (@dialog.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        state = settings[key] ? "on" : "off"
        Sketchup.set_status_text("Tile Crafter: #{CONTEXT_TEXTURE_OPTIONS[key]} #{state} for the next surface.")
      end
    rescue StandardError => e
      @settings.replace(previous_settings) if previous_settings && @settings
      TileCrafter.log_error("toggle_context_texture_option", e)
      UI.messagebox("Tile Crafter could not change the texture option:\n#{e.message}")
    end


    # Diagnostic: report the selected face's loop structure so opening geometry can
    # be inspected directly (is the opening an inner loop or a concave outer notch?
    # how many vertices? in a group/component?). Helps debug tiling around openings.
    def self.diagnose_face
      model = Sketchup.active_model
      faces = model.selection.grep(Sketchup::Face)
      return UI.messagebox("Tile Crafter diagnostic: select a face first.") if faces.empty?
      f     = faces.first
      inner = f.loops.reject(&:outer?)
      out   = []
      out << "Version #{RELEASE_VERSION}"
      sel_edges    = model.selection.grep(Sketchup::Edge)
      sel_edge_ids = sel_edges.map(&:entityID).to_set
      diagnostic_face_ids = faces.map(&:entityID).to_set
      out << "Selected edges: #{sel_edges.length}  (each overhangs by tile depth, any face)"
      out << "Loops: #{f.loops.length}  (outer 1, inner #{inner.length})"
      out << "Outer loop vertices: #{f.outer_loop.vertices.length}  (4 = plain rectangle)"
      inner.each_with_index do |lp, i|
        vs = lp.vertices.map(&:position)
        xs = vs.map(&:x); ys = vs.map(&:y); zs = vs.map(&:z)
        w  = (xs.max - xs.min).to_mm.round
        h2 = (ys.max - ys.min).to_mm.round
        d  = (zs.max - zs.min).to_mm.round
        out << "Inner ##{i}: #{lp.vertices.length} verts, world bbox ~#{w}x#{h2}x#{d} mm"
      end
      out << "Face area: #{(f.area * 645.16).round} mm² (1 in² = 645.16 mm²)"
      # The KEY test: does classify_point recognise each opening as a hole? Classify
      # the CENTRE of each inner loop — it must report 'outside'. If it says
      # 'inside', classify_point isn't seeing the hole and the cut logic can't trust
      # it. Also classify a point just inside the outer corner (should be 'inside').
      label = lambda do |cp|
        case cp
        when Sketchup::Face::PointInside     then "inside"
        when Sketchup::Face::PointOutside    then "OUTSIDE"
        when Sketchup::Face::PointOnEdge     then "on-edge"
        when Sketchup::Face::PointOnVertex   then "on-vertex"
        when Sketchup::Face::PointNotOnPlane then "NOT-ON-PLANE"
        else "?#{cp}"
        end
      end
      inner.each_with_index do |lp, i|
        vs = lp.vertices.map(&:position)
        # reduce, not Enumerable#sum — SketchUp 2017's Ruby 2.2 predates #sum.
        c  = Geom::Point3d.new(vs.reduce(0.0) { |s, p| s + p.x } / vs.length,
                               vs.reduce(0.0) { |s, p| s + p.y } / vs.length,
                               vs.reduce(0.0) { |s, p| s + p.z } / vs.length)
        out << "Inner ##{i} CENTRE classify_point = #{label.call(f.classify_point(c))}  (want OUTSIDE)"
      end
      ov = f.outer_loop.vertices.map(&:position)
      oc = Geom::Point3d.new(ov.reduce(0.0) { |s, p| s + p.x } / ov.length,
                             ov.reduce(0.0) { |s, p| s + p.y } / ov.length,
                             ov.reduce(0.0) { |s, p| s + p.z } / ov.length)
      out << "Outer-centroid classify_point = #{label.call(f.classify_point(oc))}"

      # Edge treatment per shared edge, matching the live tiling logic: a SELECTED
      # edge overhangs by tile depth (whatever its corner type); an unselected edge
      # just butts, except an unselected internal/concave corner that "loses" is inset.
      begin
        normal   = f.normal.normalize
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
        diagnostic_layout = @settings ? @settings.fetch(:layout, "grid").to_s : "grid"
        diagnostic_rotated = %w[diagonal herringbone herringbone90].include?(diagnostic_layout)
        if diagnostic_rotated
          angle = diagnostic_layout == "herringbone90" ? -Math::PI / 4.0 : Math::PI / 4.0
          c = Math.cos(angle); sn = Math.sin(angle)
          nx = Geom::Vector3d.new(xaxis.x * c + yaxis.x * sn, xaxis.y * c + yaxis.y * sn, xaxis.z * c + yaxis.z * sn)
          ny = Geom::Vector3d.new(yaxis.x * c - xaxis.x * sn, yaxis.y * c - xaxis.y * sn, yaxis.z * c - xaxis.z * sn)
          xaxis = nx.normalize; yaxis = ny.normalize
        end
        to_local = Geom::Transformation.axes(
          Geom::Point3d.new(0, 0, 0).project_to_plane(f.plane), xaxis, yaxis, normal
        ).inverse
        p2d  = f.outer_loop.vertices.map { |v| v.position.transform(to_local) }
        mnx  = p2d.map(&:x).min; mxx = p2d.map(&:x).max
        mny  = p2d.map(&:y).min; mxy = p2d.map(&:y).max
        etol = [[1.mm.to_f, [mxx - mnx, mxy - mny].min.to_f * 0.25].min, 1.0e-6].max
        out << "--- Shared edges (SELECTED → overhang; else butt / inset) ---"
        nsh = 0
        f.edges.each do |edge|
          ep0  = edge.vertices[0].position; ep1 = edge.vertices[1].position
          # Mirror the live tiling path: a coplanar split is normally ignored, but an
          # explicitly selected split edge remains actionable as an overhang. The
          # geometric fallback also catches walls that are merely butted, so the report
          # must not discard that distinction before it reaches the selected-edge branch.
          selected = sel_edge_ids.include?(edge.entityID)
          has_coplanar = edge.faces.any? { |other| other != f && f.normal.dot(other.normal).abs > 0.99 }
          has_topo_ncp = edge.faces.any? { |other| other != f && f.normal.dot(other.normal).abs <= 0.99 }
          geometric_neighbours = nil
          if has_coplanar && !has_topo_ncp
            geometric_neighbours = nonplanar_neighbours(f, edge, ep0, ep1)
            next if geometric_neighbours.empty? && !selected
          end
          neighbours = geometric_neighbours || nonplanar_neighbours(f, edge, ep0, ep1)
          next if neighbours.empty? && !selected
          rising = neighbours.select { |nf| edge_rises?(f, nf, ep0, ep1) rescue TileCrafter.rescue_value("safe fallback", false, $!) }
          selected_neighbour = rising.find { |nf| diagnostic_face_ids.include?(nf.entityID) }
          adj = selected_neighbour || neighbours.first
          nsh += 1
          rises = !rising.empty? # concave/wall vs external
          if selected_neighbour && adj
            mz = f.normal.z.abs.round(4); az = adj.normal.z.abs.round(4)
            loses = (mz - az).abs > 0.05 ? mz > az :
                    ([f.normal.x.round(6), f.normal.y.round(6), f.normal.z.round(6)] <=>
                     [adj.normal.x.round(6), adj.normal.y.round(6), adj.normal.z.round(6)]) > 0
          else
            loses = false
          end
          v0 = ep0.transform(to_local); v1 = ep1.transform(to_local)
          mx = (v0.x + v1.x) / 2.0; my = (v0.y + v1.y) / 2.0
          frame_label = diagnostic_rotated ? "tiling frame" : "face frame"
          side = if    (mx - mnx).abs < etol then "minx"
                 elsif (mx - mxx).abs < etol then "maxx"
                 elsif (my - mny).abs < etol then "miny"
                 elsif (my - mxy).abs < etol then "maxy"
                 else "oblique" end
          side = "#{side} (#{frame_label})"
          treat = if selected
                    winner = overhang_winner?(f, edge, diagnostic_face_ids)
                    winner ? "SELECTED → overhangs depth @#{side}" : "SELECTED → butt (another selected face wins @#{side})"
                  elsif !rises
                    "unselected external → butt"
                  elsif selected_neighbour
                    loses ? "inset depth+grout @#{side} (if that wall is tiled too)" : "(other face acts)"
                  else
                    "unselected wall is not in the tiling selection → butt"
                  end
          out << "e#{nsh}: #{selected ? 'SELECTED ' : ''}#{rises ? 'concave/wall' : 'external'} #{side} → #{treat}"
        end
        out << "no non-coplanar shared edges" if nsh.zero?
      rescue StandardError => e3
        TileCrafter.log_error("diagnose_face.edge_analysis", e3)
        out << "edge-diag error: #{e3.message}"
      end

      out << "Parent: #{f.parent.class}"
      out << "Material: #{f.material ? f.material.display_name : 'none'}"
      UI.messagebox(out.join("\n"))
    rescue => e
      TileCrafter.log_error("diagnose_face", e)
      UI.messagebox("Tile Crafter diagnostic error: #{e.message}")
    end

    # Erase EVERY tile batch this plugin has made, anywhere in the model (tagged
    # groups, found recursively). Fixes the stacked/ghosting geometry that builds
    # up when the extension is reloaded between runs (reload wipes @last_group, so
    # old tiles are orphaned and the next run piles a new set on top).
    def self.remove_all_tiles
      model   = Sketchup.active_model
      victims = []
      seen    = {}
      seen_definitions = {}
      walk    = nil
      walk = lambda do |ents|
        ents.to_a.each do |e|
          if e.is_a?(Sketchup::Group)
            # Only erase groups carrying OUR tag — never a user/third-party group that
            # merely happens to be named "Tiles" (the old bare-name match did that).
            tagged = (e.get_attribute(PREF_KEY, "tilemaker", false) rescue TileCrafter.rescue_value("safe fallback", false, $!))
            if tagged
              victims << e unless seen[e.entityID]
              seen[e.entityID] = true
            else
              walk.call(e.entities)
            end
          elsif e.is_a?(Sketchup::ComponentInstance)
            definition = (e.definition rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            next unless definition
            definition_key = (definition.persistent_id rescue TileCrafter.rescue_value("safe fallback", definition.object_id, $!))
            next if seen_definitions[definition_key]
            seen_definitions[definition_key] = true
            walk.call(definition.entities) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
          end
        end
      end
      walk.call(model.entities) # rubocop:disable SketchupSuggestions/ModelEntities
      if victims.empty?
        UI.messagebox("Tile Crafter: no tile batches found.")
        return
      end
      answer = UI.messagebox("Remove all #{victims.length} Tile Crafter batch(es) from this model?\n\nThis can be undone once from SketchUp's Edit menu.", MB_YESNO)
      return unless answer == IDYES
      result = remove_tile_batches(model, victims, "Remove Tile Crafter Tiles")
      return unless result
      UI.messagebox("Tile Crafter: removed #{result[0]} tile batch(es) and restored #{result[1]} source face(s).")
    rescue StandardError => e
      TileCrafter.log_error("remove_all_tiles", e)
      UI.messagebox("Tile Crafter cleanup error: #{e.message}")
    end

    # Right-click / menu: remove ONE generated surface — the selected tagged group,
    # or the batch whose source face(s) are selected — and put its source faces back
    # exactly as they were (original front/back materials, metadata cleared).
    def self.remove_selected_tiles
      model = Sketchup.active_model
      group = context_target_group(model)
      unless group
        UI.messagebox("Select a Tile Crafter surface (or the face it was generated on) first, then choose Remove Surface and Restore Face.")
        return
      end
      result = remove_tile_batches(model, [group], "Remove Tile Crafter Surface")
      return unless result
      Sketchup.set_status_text("Tile Crafter: surface removed and #{result[1]} source face(s) restored. Undo brings it back.")
    rescue StandardError => e
      TileCrafter.log_error("remove_selected_tiles", e)
      UI.messagebox("Tile Crafter could not remove that surface:\n#{e.message}")
    end

    # Erase tagged tile groups and restore the source faces they painted, in ONE
    # undoable operation. Returns [groups_removed, faces_restored], or nil if the
    # operation could not start (the user has been told why).
    def self.remove_tile_batches(model, victims, operation_name)
      op_started = model.start_operation(operation_name, true)
      unless op_started
        UI.messagebox("Tile Crafter could not start the cleanup operation. Finish the current SketchUp operation and try again.")
        return nil
      end
      valid = victims.select(&:valid?)
      # Erasing a group can also erase nested surfaces. Compare ownership before
      # and after so every lost owner is accounted for, including nested groups
      # whose sources are outside the erased parent.
      hydrate_tagged_batch_index(model, true)
      unless @batch_index_hydrated && @batch_index_model == model
        raise "Could not verify the Tile Crafter surfaces before removal."
      end
      source_pids = @batches.inject(Set.new) { |pids, batch| pids.merge(batch[:face_pids] || []) }
      # Bulk-erase per owning collection — one erase_entities call beats erase! per group.
      valid.group_by { |g| (g.parent.entities rescue TileCrafter.rescue_value("safe fallback", model.entities, $!)) }.each do |ents, gs| # rubocop:disable SketchupSuggestions/ModelEntities
        begin
          ents.erase_entities(gs)
        rescue StandardError => e
          TileCrafter.log_error("remove_all_tiles.erase_batch", e)
          gs.each do |g|
            next unless g.valid?
            begin
              g.erase!
            rescue StandardError => error
              TileCrafter.log_error("remove_all_tiles.erase", error)
              next
            end
          end
        end
      end
      # A failed erase must not commit source restoration for a group still alive.
      raise "Could not remove every selected Tile Crafter group." if valid.any?(&:valid?)
      n = valid.length
      # Force a fresh scan: copies made since the dialog opened are not necessarily
      # in the cached index. The scan runs after erasure so nested deleted owners
      # cannot keep a source face painted indefinitely.
      hydrate_tagged_batch_index(model, true)
      unless @batch_index_hydrated && @batch_index_model == model
        raise "Could not verify the remaining Tile Crafter surfaces."
      end
      remaining_pids = @batches.inject(Set.new) { |pids, batch| pids.merge(batch[:face_pids] || []) }
      restored = {}
      resolve_persistent_entities(model, source_pids - remaining_pids).each do |entity|
        next unless entity.is_a?(Sketchup::Face) && entity.valid?
        source_key = entity_persistent_id(entity) || entity.entityID
        next if restored[source_key]
        # Legacy batches without persistent IDs are erased, but never used to
        # identify faces for repainting after save/reopen.
        orig_front = entity.get_attribute(PREF_KEY, "orig_mat", nil)
        orig_back = entity.get_attribute(PREF_KEY, "orig_back_mat", nil)
        next if orig_front.nil? && orig_back.nil?
        restore_face_material(entity)
        clear_original_material_metadata(entity)
        restored[source_key] = true
      end
      model.commit_operation
      # Nothing below this point belongs to the SketchUp transaction. If a UI
      # refresh raises after commit, the ensure must not abort a subsequent operation.
      op_started = false
      last_alive = @last_group && (@last_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      unless last_alive
        @last_group = nil
        @last_faces = []
        @last_edges = []
      end
      @batches    = []
      @batch_index_model = model
      @batch_index_hydrated = false # Undo may restore the tagged groups; rehydrate lazily.
      if @dialog && (@dialog.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        push_face_count(model)
      end
      [n, restored.length]
    ensure
      # Abort a transaction left open by an exception (a dangling one corrupts the
      # next undo step). The exception itself propagates to the caller.
      if op_started && model
        @batch_index_hydrated = false
        begin
          model.abort_operation
        rescue StandardError => abort_error
          TileCrafter.log_error("remove_tile_batches.abort", abort_error)
        end
      end
    end
    private_class_method :remove_tile_batches

    # Find a still-present tile group whose hydrated source set matches `ids`.
    # hydrate_tagged_batch_index resolves durable persistent IDs once per dialog/model,
    # so this hot path never recursively scans a large model on each selection event.
    def self.find_tagged_batch_group(model, ids, pids = nil)
      hydrate_tagged_batch_index(model)
      batch = @batches.find do |entry|
        entry[:ids] == ids && batch_belongs_to_model?(entry, model) &&
          ((pids && entry[:pids] == pids) || (entry[:pids].nil? && entry[:legacy]))
      end
      # Defensive operation-boundary refresh: if Undo/Redo occurred while the dialog
      # was closed or before its deferred observer refresh, never stack over the group
      # that history just restored. This scan happens only on a generation lookup miss.
      unless batch
        hydrate_tagged_batch_index(model, true)
        batch = @batches.find do |entry|
          entry[:ids] == ids && batch_belongs_to_model?(entry, model) &&
            ((pids && entry[:pids] == pids) || (entry[:pids].nil? && entry[:legacy]))
        end
      end
      batch && batch[:group]
    rescue StandardError => e
      TileCrafter.log_error("find_tagged_batch_group", e)
      nil
    end
    private_class_method :find_tagged_batch_group

    # Which Tile Crafter tiling should the Load button pull settings FROM, given the
    # current selection? Two ways to point at one: click the tiles themselves (a tagged
    # group is selected), or select a face the tiling covers (match by stored face-ids).
    def self.find_loadable_group(model, layout)
      return selected_surface_group(model) if model.selection.any? { |entity| entity.is_a?(Sketchup::Group) }

      hydrate_tagged_batch_index(model)
      if CURB_TYPES.key?(layout)
        sources = gather_curb_edges(model)
      else
        faces = selected_faces(model)
        sources = faces.empty? ? selected_edges(model) : faces
      end
      return nil if sources.empty?
      kind = sources.first.is_a?(Sketchup::Edge) ? :edge : :face
      want_pids = entity_persistent_id_set(sources)
      want_ids = sources.map(&:entityID).to_set
      entry = @batches.find do |batch|
        next false unless batch_belongs_to_model?(batch, model)
        next false unless batch[:kind] == kind
        if want_pids && batch[:pids]
          (want_pids - batch[:pids]).empty?
        elsif batch[:pids].nil? && batch[:legacy] && batch[:ids].is_a?(Set)
          (want_ids - batch[:ids]).empty?
        else
          false
        end
      end
      entry && entry[:group]
    rescue StandardError => e
      TileCrafter.log_error("find_loadable_group", e)
      nil
    end
    private_class_method :find_loadable_group

    # The live source faces / trim or curb edges a generated group was built from,
    # or nil when the group has none left (standalone terrain, or the source
    # geometry was deleted). Persistent IDs are preferred; legacy entity IDs are
    # the fallback for groups stamped before persistent metadata existed.
    def self.resolve_group_sources(model, grp)
      fi = (grp.get_attribute(PREF_KEY, "face_ids", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      return nil if fi.nil? || fi.to_s == "terrain_standalone"
      legacy_faces = group_identity_set(grp, "face_ids")
      legacy_edges = group_identity_set(grp, "edge_ids")
      face_pids = group_identity_set(grp, "face_pids")
      edge_pids = group_identity_set(grp, "edge_pids")
      if face_pids || edge_pids
        faces = resolve_persistent_entities(model, face_pids).select { |e| e.is_a?(Sketchup::Face) }
        edges = resolve_persistent_entities(model, edge_pids).select { |e| e.is_a?(Sketchup::Edge) }
        primary = face_pids ? faces : edges
      else
        layout = group_layout(grp).to_s
        curb_batch = CURB_TYPES.key?(layout) || (legacy_faces && legacy_edges && legacy_faces == legacy_edges)
        faces = curb_batch ? [] : resolve_entity_ids(model, legacy_faces, Sketchup::Face)
        edges = curb_batch ? resolve_entity_ids(model, legacy_edges || legacy_faces, Sketchup::Edge) :
                            resolve_entity_ids(model, legacy_edges, Sketchup::Edge)
        primary = curb_batch ? edges : faces
      end
      return nil if primary.empty?
      { faces: faces, edges: edges, primary: primary }
    rescue StandardError => e
      TileCrafter.log_error("resolve_group_sources", e)
      nil
    end
    private_class_method :resolve_group_sources

    # Sources of the generated group the user currently has selected (and nothing
    # else selected), without touching the selection. nil for any other selection.
    # This is what lets a clicked "Tiles" group be edited and updated directly,
    # even when its source face lives in another group's edit context.
    def self.selected_group_sources(model = Sketchup.active_model)
      grp = selected_surface_group(model)
      grp ? resolve_group_sources(model, grp) : nil
    rescue StandardError => e
      TileCrafter.log_error("selected_group_sources", e)
      nil
    end
    private_class_method :selected_group_sources

    def self.selected_surface_group(model)
      return nil unless defined?(Sketchup::Group) && model.selection.length == 1

      group = model.selection.first
      return nil unless group.is_a?(Sketchup::Group) && group.valid? && group.get_attribute(PREF_KEY, "tilemaker", false)

      group
    end
    private_class_method :selected_surface_group

    def self.select_surface_for_edit(model, grp)
      sources = resolve_group_sources(model, grp)
      standalone = grp.get_attribute(PREF_KEY, "face_ids", nil).to_s == "terrain_standalone"
      return 0 unless sources || standalone
      return 0 unless select_surface_group(model, grp)

      sources ? sources[:primary].length : 0
    end
    private_class_method :select_surface_for_edit

    def self.select_surface_group(model, group)
      return true if model.selection.to_a == [group]
      previous_selection = model.selection.to_a
      begin
        model.selection.clear
        model.selection.add(group)
        raise "Could not select the Tile Crafter group in the current edit context." unless model.selection.to_a == [group]
      rescue StandardError => e
        begin
          model.selection.clear
          model.selection.add(previous_selection)
        rescue StandardError => rollback_error
          TileCrafter.log_error("select_surface_group.rollback", rollback_error)
        end
        raise e
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("select_surface_group", e)
      false
    end
    private_class_method :select_surface_group

    # Rough count of solids a Generate will build, for the pre-flight heavy-model warning.
    def self.estimate_piece_count(faces, s)
      # Wall panels are 1-D linear runs — the 2-D tile pitch below is
      # meaningless for them, so estimate members directly. round_edge ribs are ~20x the
      # faces of a flat box, so inflate the count when on so the RAM warn still fires.
      if PANEL_TYPES.key?(s[:layout])
        cfg  = PANEL_TYPES[s[:layout]]
        mult = s.fetch(:round_edge, false) ? 3 : 1
        total = 0
        faces.each do |f|
          bb = (f.bounds rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          next unless bb
          dims = [bb.width.to_f, bb.height.to_f, bb.depth.to_f].sort
          span_w = dims[2]; span_h = dims[1] # two largest extents ≈ wall width/height
          if s[:layout] == "panel_wave"
            step = [s.fetch(:panel_pitch, cfg.fetch(:pitch, 180.mm)).to_f / 9.0, 3.mm.to_f].max
            nx = [[(span_w / step).ceil, 4].max, 400].min
            ny = [[(span_h / step).ceil, 4].max, 400].min
            while nx * ny * 2 > PANEL_RELIEF_CAP && (nx > 4 || ny > 4)
              nx = [(nx * 0.85).floor, 4].max
              ny = [(ny * 0.85).floor, 4].max
            end
            # Front relief mesh + back skin/returns; the old member-count estimate
            # understated a dense wave by orders of magnitude.
            total += (nx * ny * 2 * 2) + (nx * 2) + (ny * 2)
            next
          end
          pitch = if s[:layout] == "panel_shiplap"
                    s.fetch(:panel_member_w, 140.mm).to_f + s.fetch(:panel_reveal, 3.2.mm).to_f
                  else
                    [s.fetch(:panel_pitch, 60.mm).to_f, 5.mm.to_f].max
                  end
          horizontal = s.fetch(:panel_orient, cfg[:orient]).to_s == "h"
          run = horizontal ? span_h : span_w
          members = (run / pitch).ceil
          if s[:layout] == "panel_shiplap" && s.fetch(:panel_planks, true)
            # Staggered stock boards average roughly 1.65 m.  Count those butt
            # segments as well as the courses; full-height-board estimates were
            # materially low on tall walls.
            along = horizontal ? span_w : span_h
            members *= [(along / 1.65.m).ceil, 1].max
          end
          total += members
        end
        return total * mult
      end
      area = faces.inject(0.0) { |a, f| a + (f.area.to_f rescue TileCrafter.rescue_value("safe fallback", 0.0, $!)) } # internal sq inches
      return 0 if area <= 0.0
      if STONE_TYPES.key?(s[:layout])
        cfg = STONE_TYPES[s[:layout]] || {}
        sz  = [s.fetch(:stone_scale, 250.mm).to_f * cfg.fetch(:size_mult, 1.0), 12.mm.to_f].max
        (area / (sz * sz)).round
      elsif s[:layout].to_s == "tile_versailles"
        # Twelve pieces cover a 6×6 base-module repeat → average 3 modules/piece.
        p = [s[:tile_w].to_f + s[:grout].to_f, 1.mm.to_f].max
        (area / (3.0 * p * p)).round
      elsif s[:layout].to_s == "tile_flemish"
        # One header + one stretcher cover a 3q-wide strip per course.
        q = [((s[:tile_w].to_f + s[:grout].to_f) / 2.0), 1.mm.to_f].max
        ph = [s[:tile_h].to_f + s[:grout].to_f, 1.mm.to_f].max
        (area / (1.5 * q * ph)).round
      elsif s[:layout].to_s == "tile_barrel"
        module_w = [s[:tile_w].to_f + s[:grout].to_f, 1.mm.to_f].max
        exposure = [[s[:tile_h].to_f * 0.72, s[:tile_h].to_f - 90.mm.to_f].max,
                    s[:tile_h].to_f * 0.84].min
        pitch = module_w * [exposure, 1.mm.to_f].max
        pitch <= 0.0 ? 0 : (area / pitch).round
      elsif s[:layout].to_s == "tile_solar"
        gap = [[s[:grout].to_f, 8.mm.to_f].max, 40.mm.to_f].min
        total = 0
        faces.each do |f|
          bb = (f.bounds rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          next unless bb
          face_area = (f.area.to_f rescue TileCrafter.rescue_value("safe fallback", 0.0, $!))
          pitch = ([s[:tile_w].to_f, 300.mm.to_f].max + gap) *
                  ([s[:tile_h].to_f, 300.mm.to_f].max + gap)
          modules = pitch <= 0.0 ? 0 : (face_area / pitch).round
          # Cost is per face: a selection of many small faces can put every
          # module into the detailed path even when the global area looks cheap.
          total += modules * (modules <= 96 ? 45 : 5)
        end
        total
      elsif %w[tile_shake tile_thatch tile_asphalt tile_arch_shingle].include?(s[:layout].to_s)
        # Roof coverings expose only part of their nominal course height.  The
        # old estimate used tile_h for all of them, undercounting dense thatch.
        exposure = { "tile_shake" => 0.64, "tile_thatch" => 0.38,
                     "tile_asphalt" => 0.52, "tile_arch_shingle" => 0.52 }.fetch(s[:layout].to_s)
        module_w = [s[:tile_w].to_f + s[:grout].to_f, 1.mm.to_f].max
        module_h = [s[:tile_h].to_f * exposure, 1.mm.to_f].max
        (area / (module_w * module_h)).round
      elsif %w[herringbone herringbone90 basketweave].include?(s[:layout].to_s)
        long, short = coordinated_tile_dimensions(s[:tile_w], s[:tile_h])
        tile_area = [long * short, 1.mm.to_f * 1.mm.to_f].max
        (area / tile_area).round
      else
        pitch = (s[:tile_w].to_f + s[:grout].to_f) * (s[:tile_h].to_f + s[:grout].to_f)
        pitch <= 0.0 ? 0 : (area / pitch).round
      end
    rescue StandardError => e
      TileCrafter.log_error("estimate_piece_count", e)
      0
    end
    private_class_method :estimate_piece_count

    # ----------------------------------------------------------------------------
    # Terrain mode: a fractal-noise heightfield → ONE Geom::PolygonMesh → one
    # add_faces_from_mesh call, soften/smoothed into a continuous landscape.
    # ----------------------------------------------------------------------------

    # Cheap deterministic integer hash → [0,1). Used instead of Random.new at every
    # lattice corner: terrain samples FAR more points than the tile path, and a fresh
    # Mersenne-Twister per corner would be a real allocation/GC drag. Pure integer math.
    def self.terrain_hash01(ix, iy, o, seed)
      h = (ix * 73_856_093) ^ (iy * 19_349_663) ^ (o * 83_492_791) ^ seed
      h &= 0xffffffff
      h = (h ^ (h >> 13)) & 0xffffffff
      h = (h * 1_274_126_177) & 0xffffffff
      h = (h ^ (h >> 16)) & 0xffffffff
      h / 4_294_967_296.0
    end
    private_class_method :terrain_hash01

    # One octave of value noise at (x,y) (lattice units), quintic-faded → smooth C2.
    def self.terrain_value2d(x, y, o, seed)
      ix = x.floor; iy = y.floor
      fx = x - ix;  fy = y - iy
      ux = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0)
      uy = fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0)
      v00 = terrain_hash01(ix,     iy,     o, seed)
      v10 = terrain_hash01(ix + 1, iy,     o, seed)
      v01 = terrain_hash01(ix,     iy + 1, o, seed)
      v11 = terrain_hash01(ix + 1, iy + 1, o, seed)
      a = v00 + (v10 - v00) * ux
      b = v01 + (v11 - v01) * ux
      a + (b - a) * uy
    end
    private_class_method :terrain_value2d

    # fBm height at a world point → 0..1. shape picks the per-octave remap; `ridge`
    # blends the smooth (:fbm) style toward sharp ridged crests.
    def self.terrain_height01(wx, wy, shape, octaves, pers, ridge, inv_feat, seed)
      freq = inv_feat; amp = 1.0; sum = 0.0; norm = 0.0
      octaves.times do |o|
        # Rotate each octave by the golden angle and offset it, so the square value-noise
        # lattices never line up — un-rotated octaves leave visible axis-aligned ridges
        # and plateaus (worst on :ridged), the classic value-noise CG tell.
        ang = o * 2.399963
        ca  = Math.cos(ang); sa = Math.sin(ang)
        rx  = (wx * ca - wy * sa) * freq + o * 17.13
        ry  = (wx * sa + wy * ca) * freq + o * 31.7
        n = terrain_value2d(rx, ry, o, seed) # 0..1
        case shape
        when :ridged
          r = 1.0 - (2.0 * n - 1.0).abs; n = r * r
        when :billow
          n = (2.0 * n - 1.0).abs
        when :grass
          # Flatten the lower ~55% of the noise to the baseline and smoothly ease only
          # the higher noise into low domes — a lawn/meadow of sparse rounded bumps on
          # otherwise flat ground (the overall slope is added separately per patch).
          t = (n - 0.55) / 0.45
          t = 0.0 if t < 0.0
          t = 1.0 if t > 1.0
          n = t * t * (3.0 - 2.0 * t)
        else # :fbm
          if ridge > 0.001
            r = 1.0 - (2.0 * n - 1.0).abs
            n = n * (1.0 - ridge) + (r * r) * ridge
          end
        end
        sum += n * amp; norm += amp
        amp *= pers; freq *= 1.97 # non-integer lacunarity: octave lattices can never re-coincide
      end
      norm <= 0.0 ? 0.0 : sum / norm
    end
    private_class_method :terrain_height01

    def self.build_terrain_run(model, faces, s, selected_group = nil)
      op_started = false
      hydrate_tagged_batch_index(model)
      # --- Footprint in a real face-local frame. Selected faces must be coplanar;
      # their triangulated outlines (including inner-loop holes) clip the heightfield.
      # Nothing selected still creates a standalone world-XY square at the origin. ---
      terrain_clip_tris = []
      terrain_clip_bb   = []
      selected_outline  = !faces.empty?
      if faces.empty?
        size = [s.fetch(:terrain_size, 20.m).to_f, 1.m.to_f].max
        minx = 0.0; miny = 0.0; maxx = size; maxy = size; base_z = 0.0
        terrain_normal = Geom::Vector3d.new(0, 0, 1)
        to_world = Geom::Transformation.new
        to_local = to_world.inverse
        curr_key = :terrain_standalone
      else
        first = faces.first
        terrain_normal = first.normal.normalize
        # Follow a real outer edge where possible, so a rotated face does not inherit
        # arbitrary world axes and regenerate with a different noise orientation.
        xaxis = nil
        first.outer_loop.edges.each do |edge|
          ev = edge.vertices[0].position.vector_to(edge.vertices[1].position)
          if ev.length > 1.mm.to_f
            xaxis = ev.normalize
            break
          end
        end
        if xaxis.nil? || xaxis.parallel?(terrain_normal)
          ref = Geom::Vector3d.new(0, 0, 1)
          ref = Geom::Vector3d.new(1, 0, 0) if ref.parallel?(terrain_normal)
          xaxis = ref.cross(terrain_normal).normalize
        end
        yaxis = terrain_normal.cross(xaxis).normalize
        xaxis = yaxis.cross(terrain_normal).normalize
        origin = Geom::Point3d.new(0, 0, 0).project_to_plane(first.plane)
        to_world = Geom::Transformation.axes(origin, xaxis, yaxis, terrain_normal)
        to_local = to_world.inverse

        # One continuous heightfield cannot follow mutually non-coplanar faces without
        # tearing. Fail explicitly instead of silently flattening them into a world bbox.
        coplanar = faces.all? do |f|
          f.normal.parallel?(terrain_normal) &&
            f.vertices.all? { |v| v.position.distance_to_plane(first.plane).abs < 0.5.mm.to_f }
        end
        return { ok: false, error: "Terrain faces must be coplanar. Select one outlined face (holes are supported) or coplanar adjoining faces." } unless coplanar

        xs = []; ys = []
        faces.each do |f|
          (f.outer_loop.vertices.each do |v|
            p = v.position.transform(to_local); xs << p.x.to_f; ys << p.y.to_f
          end rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          begin
            fm = f.mesh
            (1..fm.count_polygons).each do |pi|
              tri = fm.polygon_points_at(pi)
              next unless tri && tri.length == 3
              lt = tri.map { |p| q = p.transform(to_local); [q.x.to_f, q.y.to_f] }
              signed = 0.0
              3.times { |ti| a = lt[ti]; b = lt[(ti + 1) % 3]; signed += a[0] * b[1] - b[0] * a[1] }
              lt.reverse! if signed < 0.0
              terrain_clip_tris << lt
              tx = lt.map { |q| q[0] }; ty = lt.map { |q| q[1] }
              terrain_clip_bb << [tx.min, ty.min, tx.max, ty.max]
            end
          rescue StandardError => e
            # handled by the empty-triangulation guard below
            TileCrafter.log_error("build_terrain_run", e)
          end
        end
        return { ok: false, error: "Could not read the selected face footprint." } if xs.empty? || terrain_clip_tris.empty?
        minx = xs.min; maxx = xs.max; miny = ys.min; maxy = ys.max
        # A selected-face heightfield must sit just above the retained source face;
        # otherwise its valleys are coplanar with that face and flicker in the viewport.
        base_z = 0.1.mm.to_f
        curr_key = faces.map(&:entityID).to_set
      end
      extx = maxx - minx; exty = maxy - miny
      return { ok: false, error: "Terrain footprint is too small — select a larger face or raise Patch size." } if extx < 10.mm.to_f || exty < 10.mm.to_f
      ext = [extx, exty].max

      # --- Grid resolution, clamped DOWN to the triangle cap (degrade gracefully). ---
      res = [[s.fetch(:terrain_res, 64).to_i, 8].max, 192].min
      nx = ny = 0
      loop do
        nx = [(extx / ext * res).round, 1].max
        ny = [(exty / ext * res).round, 1].max
        break if nx * ny * 2 <= TERRAIN_TRI_CAP || res <= 8
        res -= 4
      end
      tris = nx * ny * 2
      if tris > TERRAIN_TRI_CAP
        return { ok: false, error: "Terrain resolution would exceed the #{TERRAIN_TRI_CAP}-triangle safety limit. Lower the Resolution or select a smaller footprint." }
      end
      terrain_progress_total = 4
      report_tile_progress(0, terrain_progress_total, "Terrain grid", 0, tris)

      # --- Noise params: SHAPE from the style token; numbers from the sliders. ---
      cfg      = TERRAIN_TYPES[s[:layout]] || TERRAIN_TYPES["terrain_rolling"]
      shape    = cfg[:shape]
      octaves  = [[s.fetch(:terrain_octaves, cfg[:octaves]).to_i, 1].max, 7].min
      pers     = [[s.fetch(:terrain_persistence, cfg[:persistence]).to_f, 0.0].max, 0.9].min
      ridge    = [[s.fetch(:terrain_ridge, cfg[:ridge]).to_f, 0.0].max, 1.0].min
      amp      = [s.fetch(:terrain_height, 3.m).to_f, 0.0].max
      feat     = [s.fetch(:terrain_feature, 8.m).to_f, ext * 0.03, 10.mm.to_f].max
      inv_feat = 1.0 / feat
      seed     = (s.fetch(:stone_seed, 0).to_i ^ TERRAIN_SALT) & 0x7fffffff
      stepx = extx / nx; stepy = exty / ny
      terrain_clip_buckets = if selected_outline
                               triangle_grid_buckets(terrain_clip_tris, minx, miny, maxx, maxy, nx, ny)
                             end

      # Grassland gets a gentle OVERALL slope so the ground is never dead level: a
      # seeded direction and magnitude — about half the seeds land near-flat (just
      # bumps), the rest tilt the whole field. Added as a fraction of the 0..1 height
      # field (before normalisation), so it scales with the Height slider like the bumps.
      slope_fn = nil
      if cfg[:slope]
        srng = Random.new(seed ^ 0x5f3759df)
        sdir = srng.rand * 2.0 * Math::PI
        smag = srng.rand
        slope01 = smag < 0.45 ? 0.0 : ((smag - 0.45) / 0.55) * 0.6   # ~45% near-flat; else up to 0.6·amp across the patch
        if slope01 > 1.0e-4
          scos = Math.cos(sdir); ssin = Math.sin(sdir)
          cxm = (minx + maxx) * 0.5; cym = (miny + maxy) * 0.5
          slope_fn = lambda { |wx, wy| slope01 * (((wx - cxm) * scos + (wy - cym) * ssin) / ext) }
        end
      end

      op_started = model.start_operation("Generate Terrain", true)
      return { ok: false, error: "Could not start the Terrain operation. Finish the current SketchUp operation and try again." } unless op_started

      destination_entities = common_entity_container(faces, model.active_entities)
      unless destination_entities
        model.abort_operation if op_started
        op_started = false
        return { ok: false, error: "Select terrain faces from one group or edit context at a time." }
      end

      destination_entities = entity_container(selected_group, destination_entities) if selected_group
      # Replace a prior terrain batch with the same footprint so regenerate doesn't stack.
      # Only IDENTIFIED here — erased after the new terrain builds successfully, so a
      # failed regenerate can't destroy the existing patch.
      @batches.reject! { |b| !(b[:group].valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) || !batch_belongs_to_model?(b, model) }
      terrain_pids = curr_key.is_a?(Set) ? entity_persistent_id_set(faces) : nil
      prior = @batches.find { |b| selected_group ? b[:group] == selected_group : b[:ids] == curr_key }
      old_group = if selected_group
                    selected_group
                  elsif prior
                    prior[:group]
                  elsif curr_key == :terrain_standalone
                    # Standalone terrain has no source face IDs. The hydrated
                    # batch index still records the tagged group, so use it as
                    # the replacement target after an extension reload.
                    entry = @batches.find do |batch|
                      batch[:ids] == :terrain_standalone && batch_belongs_to_model?(batch, model)
                    end
                    entry && entry[:group]
                  elsif curr_key.is_a?(Set)
                    (find_tagged_batch_group(model, curr_key, terrain_pids) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
                  end

      mat   = get_or_create_material(model, "Terrain_HZ", s.fetch(:terrain_rgb, DEFAULTS[:terrain_rgb]))
      group = destination_entities.add_group
      group.name = "Terrain"
      group.set_attribute(PREF_KEY, "tilemaker", true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      group.set_attribute(PREF_KEY, "face_ids", (curr_key.is_a?(Set) ? curr_key.to_a.join(",") : "terrain_standalone")) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      group.set_attribute(PREF_KEY, "face_pids", terrain_pids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if terrain_pids
      # Stamp the settings so the dialog's Load button can restore this patch's setup.
      settings_blob = tiling_blob(s)
      (group.set_attribute(PREF_KEY, "settings", settings_blob) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if settings_blob

      Sketchup.set_status_text("Tile Crafter: building terrain…")
      mesh = Geom::PolygonMesh.new((nx + 1) * (ny + 1), nx * ny * 2)
      idx  = Array.new((nx + 1) * (ny + 1))
      weld_tol = 0.01.mm.to_f
      welded_points = {}
      add_welded_point = lambda do |x, y, z|
        key = [(x.to_f / weld_tol).round, (y.to_f / weld_tol).round, (z.to_f / weld_tol).round]
        welded_points[key] ||= mesh.add_point(Geom::Point3d.new(x, y, z).transform(to_world))
      end
      # Pass 1: raw 0..1 heights, tracking the range. Value-noise centres around ~0.5 and
      # never reaches 0, so we normalise the range — the LOWEST point then sits exactly on
      # the face (base_z) instead of the whole terrain floating above it, and the Height
      # setting becomes the true peak-to-valley relief.
      hraw = Array.new((nx + 1) * (ny + 1))
      hmin = nil; hmax = nil
      k = 0
      (0..ny).each do |j|
        wy = miny + j * stepy
        (0..nx).each do |i|
          wx = minx + i * stepx
          h = terrain_height01(wx, wy, shape, octaves, pers, ridge, inv_feat, seed)
          h += slope_fn.call(wx, wy) if slope_fn
          hraw[k] = h
          hmin = h if hmin.nil? || h < hmin
          hmax = h if hmax.nil? || h > hmax
          k += 1
        end
      end
      span = (hmax && hmin) ? (hmax - hmin) : 0.0
      height_norm = lambda do |lx, ly|
        hh = terrain_height01(lx, ly, shape, octaves, pers, ridge, inv_feat, seed)
        hh += slope_fn.call(lx, ly) if slope_fn
        nz = span > 1.0e-9 ? (hh - hmin) / span : 0.0
        nz = 0.0 if nz < 0.0
        nz = 1.0 if nz > 1.0
        nz = 0.0 if shape != :ridged && shape != :grass && nz < 0.06
        nz
      end
      # Pass 2: place the points, lowest valley resting on base_z.
      pts3 = Array.new((nx + 1) * (ny + 1))
      k = 0
      (0..ny).each do |j|
        wy = miny + j * stepy
        (0..nx).each do |i|
          nz = span > 1.0e-9 ? (hraw[k] - hmin) / span : 0.0 # 0..1, min = 0
          # Coalesce the lowest few percent into water-flat valley floors (reads as
          # ponds / dry lake beds instead of noise-everywhere). Not for :ridged
          # (its V-valleys are the point) nor :grass (a flat step would break the tilt).
          nz = 0.0 if shape != :ridged && shape != :grass && nz < 0.06
          pts3[k] = Geom::Point3d.new(minx + i * stepx, wy, base_z + amp * nz).transform(to_world)
          idx[k]  = mesh.add_point(pts3[k])
          k += 1
        end
      end
      stride = nx + 1
      if selected_outline
        # Exact outline/hole clipping: intersect each grid triangle with the selected
        # face's own triangulation. This preserves concave boundaries and inner loops
        # instead of emitting a rectangular XY patch whose corners hang off the face.
        (0...ny).each do |j|
          y0 = miny + j * stepy; y1 = y0 + stepy
          (0...nx).each do |i|
            x0 = minx + i * stepx; x1 = x0 + stepx
            candidates = terrain_clip_buckets && terrain_clip_buckets[j * nx + i]
            unless candidates
              # Defensive fallback if a malformed triangulation prevented indexing.
              cell_bb = [x0, y0, x1, y1]
              candidates = []
              terrain_clip_bb.each_with_index do |bb, ti|
                candidates << ti unless bb[2] < cell_bb[0] || bb[0] > cell_bb[2] || bb[3] < cell_bb[1] || bb[1] > cell_bb[3]
              end
            end
            next if candidates.empty?
            [[[x0, y0], [x1, y0], [x0, y1]], [[x1, y0], [x1, y1], [x0, y1]]].each do |grid_tri|
              candidates.each do |ti|
                frag = (clip_poly_to_convex(grid_tri, terrain_clip_tris[ti]) rescue TileCrafter.rescue_value("safe fallback", [], $!))
                frag = dedupe_poly2d(frag)
                next if frag.length < 3 || poly_area2d(frag) < MIN_GEOMETRY_AREA
                inds = frag.map do |q|
                  z = base_z + amp * height_norm.call(q[0], q[1])
                  add_welded_point.call(q[0], q[1], z)
                end
                mesh.add_polygon(inds)
              end
            end
          end
        end
      else
        (0...ny).each do |j|
          rb = j * stride
          (0...nx).each do |i|
            a = idx[rb + i]; b = idx[rb + i + 1]
            c = idx[rb + stride + i + 1]; d = idx[rb + stride + i]
            mesh.add_polygon(a, b, d)
            mesh.add_polygon(b, c, d)
          end
        end
      end
      # Perimeter skirt: with no thickness the patch reads as a floating paper sheet
      # from any viewpoint below the rim. Drop a short apron from every boundary vertex.
      begin
        skirt_z = base_z - [amp * 0.05, 20.mm.to_f].max
        if selected_outline
          selected_face_ids = faces.map(&:entityID).to_set
          faces.each do |sf|
            # Holes are already excluded by the clipped heightfield.  Skirting every
            # loop would nevertheless build apron walls up courtyard/lightwell holes.
            [sf.outer_loop].each do |loop|
              rim = loop.vertices.map do |v|
                q = v.position.transform(to_local)
                [q.x.to_f, q.y.to_f]
              end
              rim.each_with_index do |qa, ii|
                edge = (loop.edges[ii] rescue TileCrafter.rescue_value("safe fallback", nil, $!))
                # Only the selected region's union boundary gets an apron. An edge
                # shared by two selected coplanar faces is interior and must stay open.
                selected_uses = edge ? edge.faces.count { |adj| selected_face_ids.include?(adj.entityID) } : 1
                next unless selected_uses == 1
                qb = rim[(ii + 1) % rim.length]
                pa = Geom::Point3d.new(qa[0], qa[1], base_z + amp * height_norm.call(qa[0], qa[1])).transform(to_world)
                pb = Geom::Point3d.new(qb[0], qb[1], base_z + amp * height_norm.call(qb[0], qb[1])).transform(to_world)
                lb = Geom::Point3d.new(qb[0], qb[1], skirt_z).transform(to_world)
                la = Geom::Point3d.new(qa[0], qa[1], skirt_z).transform(to_world)
                (mesh.add_polygon(pa, pb, lb, la) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
              end
            end
          end
        else
          rim = []
          (0..nx).each { |i| rim << pts3[i] }
          (1..ny).each { |j| rim << pts3[j * stride + nx] }
          (nx - 1).downto(0) { |i| rim << pts3[ny * stride + i] }
          (ny - 1).downto(1) { |j| rim << pts3[j * stride] }
          rim.each_with_index do |pa, ii|
            pb = rim[(ii + 1) % rim.length]
            next if pa.nil? || pb.nil?
            la = Geom::Point3d.new(pa.x, pa.y, skirt_z)
            lb = Geom::Point3d.new(pb.x, pb.y, skirt_z)
            (mesh.add_polygon(pa, pb, lb, la) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          end
        end
      rescue StandardError => e
        # skirt is cosmetic — never fail the terrain build over it
        TileCrafter.log_error("build_terrain_run", e)
      end
      # AUTO_SOFTEN(4) | SMOOTH_SOFT_EDGES(8) on import, then an explicit pass so EVERY
      # interior edge is soft+smooth — gentle terrain stays a continuous surface, not a
      # faceted grid (AUTO_SOFTEN alone leaves low-dihedral edges hard).
      report_tile_progress(1, terrain_progress_total, "Terrain mesh", 0, tris)
      group.entities.add_faces_from_mesh(mesh, 4 | 8, mat, mat)
      report_tile_progress(2, terrain_progress_total, "Terrain surface", 0, tris)
      group.entities.grep(Sketchup::Edge).each do |e|
        next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
        (e.soft = true; e.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      end
      # --- Slope/elevation painting: one flat colour is the classic CG-heightfield tell.
      # Steep faces (> ~35°) become rock (darkened, desaturated base colour); the top of
      # a tall patch gets snow. Thresholds are dithered per-face so the band edges don't
      # read as hard contour lines. Zero extra geometry — just materials.
      begin
        base_rgb = s.fetch(:terrain_rgb, DEFAULTS[:terrain_rgb])
        avg      = base_rgb.inject(:+) / 3.0
        rock_rgb = base_rgb.map { |c| (((c * 0.6 + avg * 0.4)) * 0.58).round }
        rock_mat = get_or_create_material(model, "TerrainRock_HZ", rock_rgb)
        snowy    = amp > 2.m.to_f
        snow_mat = snowy ? get_or_create_material(model, "TerrainSnow_HZ", [245, 245, 248]) : nil
        inv_amp  = amp > 1.0e-6 ? 1.0 / amp : 0.0
        group.entities.grep(Sketchup::Face).each do |f|
          c  = (f.bounds.center rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          next unless c
          lc = (c.transform(to_local) rescue TileCrafter.rescue_value("safe fallback", c, $!))
          d  = terrain_hash01((lc.x * 0.13).to_i, (lc.y * 0.13).to_i, 3, seed) - 0.5 # ±0.5 dither
          nzv = (f.normal.dot(terrain_normal).abs rescue TileCrafter.rescue_value("safe fallback", 1.0, $!))
          if nzv < 0.82 + d * 0.06                       # slope > ~35° → exposed rock
            f.material = rock_mat; f.back_material = rock_mat
          elsif snowy && (lc.z - base_z) * inv_amp > 0.78 + d * 0.10 # top ~20% → snow
            f.material = snow_mat; f.back_material = snow_mat
          end
        end
      rescue StandardError => e
        # painting is cosmetic — never fail the build over it
        TileCrafter.log_error("build_terrain_run", e)
      end
      report_tile_progress(3, terrain_progress_total, "Terrain finish", 0, tris)
      nfaces = group.entities.grep(Sketchup::Face).length
      Sketchup.set_status_text("")
      if nfaces.zero?
        (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        model.abort_operation if op_started
        op_started = false
        return { ok: false, error: "Terrain produced no geometry — try a larger footprint or height." }
      end
      # Replace the prior batch only NOW, after a successful build.
      group.transformation = selected_group.transformation if selected_group
      erase_replaced_group!(old_group)
      model.commit_operation
      op_started = false
      @batches.delete(prior) if prior
      @batches << { model: model, ids: curr_key, pids: terrain_pids,
                    face_pids: terrain_pids, edge_pids: nil, edge_ids: nil,
                    kind: (curr_key.is_a?(Set) ? :face : :terrain), legacy: terrain_pids.nil?, group: group }
      @last_group = group
      select_surface_group(model, group) if selected_group
      @last_faces = faces.dup
      @last_edges = []
      save_settings
      report_tile_progress(terrain_progress_total, terrain_progress_total, "Terrain committed", nfaces, tris)
      { ok: true, faces: (faces.empty? ? 0 : faces.length), tiles: nfaces,
        skipped: 0, materials: 1, pieces: nfaces }
    rescue StandardError => e
      TileCrafter.log_error("build_terrain_run", e)
      Sketchup.set_status_text("")
      if op_started
        begin
          model.abort_operation
        ensure
          op_started = false
        end
      end
      { ok: false, error: "Terrain error: #{e.message}" }
    ensure
      if op_started && model
        begin
          model.abort_operation
        rescue StandardError => abort_error
          TileCrafter.log_error("build_terrain_run.abort", abort_error)
        end
      end
    end
    private_class_method :build_terrain_run

    # =========================================================================
    # Road Curb — sweep precast kerb units along a SELECTED LINE (edge/curve/chain).
    # LINE-ONLY (never a face). The cross-section is a FIXED real-world mm profile
    # (curb_profile_2d) that NEVER scales with the line length; only the number of
    # whole units changes. Curved/bent lines are handled by arc-length stationing +
    # per-unit frames + mitred joints (sweep_curb_along_path).
    # =========================================================================
    def self.build_curb_run(model, s = @settings, selected_group = nil)
      op_started = false
      hydrate_tagged_batch_index(model)
      edges = gather_curb_edges(model)
      paths = order_edge_paths(edges)
      if paths.empty?
        raw_edges = model.selection.grep(Sketchup::Edge)
        message = if raw_edges.empty?
                    "Select a line (edge) for the road curb — not a face. Click a road edge or a curve, then Regenerate."
                  elsif edges.empty?
                    "The selected lines are hidden or locked. Select visible, unlocked edges, then Regenerate."
                  else
                    "No usable curb path was found. Select a longer connected edge or curve, then Regenerate."
                  end
        return { ok: false, error: message }
      end

      prof = curb_profile_2d(s)
      return { ok: false, error: "Road curb profile is degenerate — check the Curb width / height." } if prof.length < 3
      unit_len = [s[:tile_w].to_f, 50.mm.to_f].max
      joint    = [s[:grout].to_f, 0.0].max
      min_unit = [unit_len * 0.5, 100.mm.to_f].max

      horizontal_path = paths.any? do |pts|
        pts.each_cons(2).any? do |a, b|
          Math.hypot(b.x - a.x, b.y - a.y) > CURB_CLOSE_TOL
        end
      end
      unless horizontal_path
        return { ok: false, error: "Road curb needs a line with horizontal plan direction. Vertical edges cannot be swept as curb runs." }
      end

      # Pre-flight unit-count estimate (RAM guard), mirroring terrain's tri cap.
      estimated_units = paths.inject(0) do |acc, pts|
        len = 0.0
        (1...pts.length).each { |i| len += pts[i].distance(pts[i - 1]) }
        acc + (len / (unit_len + joint)).ceil
      end
      closed_path_count = paths.count do |pts|
        pts.length > 3 && pts.first.distance(pts.last) <= CURB_TOPO_CLOSE_TOL
      end
      estimated_joints = joint > 0.3.mm.to_f ? [estimated_units - paths.length + closed_path_count, 0].max : 0
      estimated_pieces = estimated_units + estimated_joints
      if estimated_pieces > CURB_UNIT_CAP
        return { ok: false, error: "Curb run would exceed the #{CURB_UNIT_CAP}-piece safety limit. Select a shorter line or raise Unit length." }
      end

      # Batch keyed off EDGE ids (not a face set) so a Regenerate on the same line
      # REPLACES the prior curb; identified now, erased only after a good build.
      curr_key = edges.map(&:entityID).to_set
      curb_pids = entity_persistent_id_set(edges)
      destination_entities = common_entity_container(edges, model.active_entities)
      return { ok: false, error: "Select curb edges from one group or edit context at a time." } unless destination_entities
      destination_entities = entity_container(selected_group, destination_entities) if selected_group
      @batches.reject! { |b| !(b[:group].valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) || !batch_belongs_to_model?(b, model) }
      prior     = @batches.find { |b| selected_group ? b[:group] == selected_group : b[:ids] == curr_key }
      old_group = selected_group || (prior ? prior[:group] : (find_tagged_batch_group(model, curr_key, curb_pids) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))

      base_rgb = s.fetch(:tile_rgb, [165, 164, 160])

      # The materials are built INSIDE the operation on purpose. get_or_create_material
      # reaches apply_pbr_profile, which writes mat.set_attribute on both the new and
      # the reused branch; an attribute change outside start_operation records its own
      # bare "Properties" entry on the undo stack instead of joining "Road Curb", and
      # leaves a stray material behind when the build is aborted.
      op_started = model.start_operation("Road Curb", true)
      return { ok: false, error: "Could not start the Road Curb operation. Finish the current SketchUp operation and try again." } unless op_started
      base_mat = get_or_create_material(model, "Curb_HZ", base_rgb)
      mats     = (shade_pool(model, "Curb_HZ", base_rgb, s.fetch(:shade_count, 1)) rescue TileCrafter.rescue_value("safe fallback", [base_mat], $!))
      mats     = [base_mat] if mats.nil? || mats.empty?
      joint_mat = get_or_create_material(model, "CurbJoint_HZ", s.fetch(:grout_rgb, DEFAULTS[:grout_rgb]))

      group      = destination_entities.add_group
      group.name = "Road Curb"
      # Keep the group alive while building (an emptied group auto-deletes — see the
      # tiling engine note); the cpoint is removed before commit.
      keeper = (group.entities.add_cpoint(Geom::Point3d.new(0, 0, 0)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      group.set_attribute(PREF_KEY, "tilemaker", true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      group.set_attribute(PREF_KEY, "face_ids", curr_key.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      group.set_attribute(PREF_KEY, "edge_ids", curr_key.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      group.set_attribute(PREF_KEY, "edge_pids", curb_pids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if curb_pids
      settings_blob = tiling_blob(s)
      (group.set_attribute(PREF_KEY, "settings", settings_blob) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if settings_blob

      flip  = s.fetch(:curb_flip, false) ? true : false
      side  = s.fetch(:curb_side, "internal").to_s == "external" ? "external" : "internal"
      units = 0
      curb_budget = { used: 0, joints: 0 }
      report_tile_progress(0, paths.length, "Curb paths", 0, estimated_pieces)
      paths.each_with_index do |pts, pi|
        Sketchup.set_status_text("Tile Crafter: building curb units on path #{pi + 1} of #{paths.length}…")
        units += sweep_curb_along_path(group.entities, pts, prof, unit_len, joint, min_unit,
                                       flip, side, mats, joint_mat, curb_budget)
        report_tile_progress(pi + 1, paths.length, "Curb paths", units + curb_budget[:joints].to_i, estimated_pieces)
      end
      Sketchup.set_status_text("")

      alive  = (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      kid    = (keeper && (keeper.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))) ? keeper.entityID : nil
      ecount = alive ? group.entities.count { |e| e.entityID != kid } : 0
      (keeper.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if keeper && (keeper.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      empty  = units.zero? || ecount.zero?
      (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if empty && (group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      if empty
        model.abort_operation if op_started
        op_started = false
        return { ok: false, error: "No curb units built — the selected line may be too short for one unit or contains unsupported geometry." }
      end
      # Replace the prior batch only NOW, after a successful build.
      group.transformation = selected_group.transformation if selected_group
      erase_replaced_group!(old_group)
      model.commit_operation
      op_started = false
      @batches.delete(prior) if prior
      @batches << { model: model, ids: curr_key, pids: curb_pids,
                    face_pids: nil, edge_pids: curb_pids, edge_ids: curr_key,
                    kind: :edge, legacy: curb_pids.nil?, group: group }
      @last_group = group
      select_surface_group(model, group) if selected_group
      @last_edges = edges.dup
      @last_faces = []
      save_settings
      report_tile_progress(paths.length, paths.length, "Curb committed", units + curb_budget[:joints].to_i, estimated_pieces)
      { ok: true, faces: 0, tiles: units + curb_budget[:joints].to_i, curb_units: units,
        curb_joints: curb_budget[:joints].to_i, paths: paths.length, skipped: 0,
        materials: mats.length + 1, pieces: ecount }
    rescue StandardError => e
      TileCrafter.log_error("build_curb_run", e)
      Sketchup.set_status_text("")
      if op_started
        begin
          model.abort_operation
        ensure
          op_started = false
        end
      end
      { ok: false, error: "Road curb error: #{e.message}" }
    ensure
      if op_started && model
        begin
          model.abort_operation
        rescue StandardError => abort_error
          TileCrafter.log_error("build_curb_run.abort", abort_error)
        end
      end
    end
    private_class_method :build_curb_run

    # Gather the selected LINE: edges + every sibling edge of a picked arc/Curve
    # (Edge#curve), deduped by entityID. Faces contribute nothing. Zero-length
    # edges are dropped so the path builder never divides by zero.
    def self.gather_curb_edges(model)
      set = {}
      selected_edges(model).each do |e|
        next unless e.length.to_f > 1.0e-6
        set[e.entityID] = e
        c = (e.curve rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        (c.edges rescue TileCrafter.rescue_value("safe fallback", [], $!)).each do |ce|
          set[ce.entityID] = ce if selectable_edge?(ce) && ce.length.to_f > 1.0e-6
        end if c
      end
      set.values
    rescue StandardError => e
      TileCrafter.log_error("gather_curb_edges", e)
      []
    end
    private_class_method :gather_curb_edges

    # Order a set of selected edges into continuous polyline PATHS (Array<Array<Point3d>>).
    # Adjacency is keyed by Vertex#entityID (NEVER a Set of entity objects — SketchUp
    # entities override == but not hash/eql?). Degree-1 vertices start open chains;
    # junctions (degree >= 3) cap chains; all-degree-2 rings become closed loops.
    def self.order_edge_paths(edges)
      return [] if edges.nil? || edges.empty?
      adj   = Hash.new { |h, k| h[k] = [] }
      verts = {}
      edges.each do |e|
        a = (e.start rescue TileCrafter.rescue_value("safe fallback", nil, $!)); b = (e.end rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        next unless a && b
        va = a.entityID; vb = b.entityID
        next if va == vb
        verts[va] = a; verts[vb] = b
        adj[va] << e; adj[vb] << e
      end
      used  = {}
      paths = []
      other = lambda { |e, v| (e.start.entityID == v) ? e.end : e.start }
      walk  = lambda do |start_vid|
        pts = [verts[start_vid].position]
        v = start_vid
        guard = 0
        loop do
          guard += 1
          break if guard > 100_000
          nxt = adj[v].find { |e| !used[e.entityID] }
          break unless nxt
          used[nxt.entityID] = true
          ov = other.call(nxt, v)
          pts << ov.position
          v = ov.entityID
          break if adj[v].length != 2 # dead end or junction → chain stops here
        end
        pts
      end
      # Pass 1: open chains from every non-degree-2 (end/junction) vertex.
      adj.keys.each do |vid|
        next if adj[vid].length == 2
        loop do
          e = adj[vid].find { |ed| !used[ed.entityID] }
          break unless e
          p = walk.call(vid)
          paths << p if p.length >= 2
        end
      end
      # Pass 2: closed loops (all-degree-2 rings) among any still-unused edges.
      edges.each do |e|
        next if used[e.entityID]
        sv = (e.start rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        next unless sv
        p = walk.call(sv.entityID)
        paths << p if p.length >= 2
      end
      paths
    rescue StandardError => e
      TileCrafter.log_error("order_edge_paths", e)
      (edges || []).map { |e| ([e.start.position, e.end.position] rescue TileCrafter.rescue_value("safe fallback", nil, $!)) }.compact
    end
    private_class_method :order_edge_paths

    # Sweep the FIXED curb cross-section along one polyline path, cut into whole
    # unit-length units with joint gaps. A unit spanning a bend is faceted at the
    # interior vertex (sub-sections share the bisector frame → flush mitre). Returns
    # the number of units built. `mats` = per-unit concrete shade variants.
    def self.sweep_curb_along_path(ents, pts, prof2d, unit_len, joint, min_unit, flip, side, mats, joint_mat = nil, budget = nil)
      return 0 if pts.nil? || pts.length < 2
      clean = [pts[0]]
      (1...pts.length).each { |i| clean << pts[i] if pts[i].distance(clean[-1]) > 1.0e-6 }
      return 0 if clean.length < 2
      # A near-touching open chain is still open: only the repeated endpoint emitted
      # by the topological ring walker may change the side semantics and seam layout.
      closed = clean.length > 3 && clean[0].distance(clean[-1]) <= CURB_TOPO_CLOSE_TOL
      # A closed ring's seam is laid one JOINT short with a square cut (see layout_total),
      # so a seam sitting ON a corner vertex pokes its square end through the adjacent
      # run's mitre — worst on internal curbs, whose bodies overlap at convex corners
      # (the walk starts wherever the edge set happened to begin, e.g. a rectangle corner).
      # Rotate the ring to start MID-SEGMENT on its longest side: the seam becomes a plain
      # straight joint and every corner takes the normal mid-unit bisector mitre.
      if closed
        segs = (1...clean.length).map { |i| clean[i].distance(clean[i - 1]) }
        jl   = segs.index(segs.max) + 1
        a = clean[jl - 1]; b = clean[jl]
        mid  = Geom::Point3d.new((a.x + b.x) / 2.0, (a.y + b.y) / 2.0, (a.z + b.z) / 2.0)
        ring = clean[0...-1] # unique vertices; vertex jl-1 → jl is the longest segment
        clean = [mid] + (0...ring.length).map { |k| ring[(jl + k) % ring.length] } + [mid]
      end
      n   = clean.length
      cum = [0.0]
      (1...n).each { |i| cum << cum[-1] + clean[i].distance(clean[i - 1]) }
      total = cum[-1]
      return 0 if total < 1.0.mm.to_f
      up = Geom::Vector3d.new(0, 0, 1)
      # A curb line is meant to be roughly horizontal (up is world Z). A purely-vertical
      # SEGMENT projects to a zero horizontal tangent; fall back to the overall path
      # direction so a vertical jog still builds (instead of silently leaving a bare gap).
      pd     = Geom::Vector3d.new(clean[-1].x - clean[0].x, clean[-1].y - clean[0].y, 0.0)
      path_h = (pd.length > 1.0e-9) ? pd.normalize : nil

      seg_dir = lambda do |j|
        a = clean[j - 1]; b = clean[j]
        v = Geom::Vector3d.new(b.x - a.x, b.y - a.y, b.z - a.z)
        (v.length > 1.0e-9) ? v : nil
      end
      pt_at = lambda do |sv|
        j = 1; j += 1 while j < n && cum[j] < sv - 1.0e-9; j = n - 1 if j > n - 1
        seglen = cum[j] - cum[j - 1]
        t = seglen > 1.0e-9 ? (sv - cum[j - 1]) / seglen : 0.0
        t = 0.0 if t < 0.0; t = 1.0 if t > 1.0
        a = clean[j - 1]; b = clean[j]
        Geom::Point3d.new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
      end
      # Closed ring: the seam now always sits mid-segment (rotated above), so the seam
      # frames' bisector of the LAST and FIRST segments degenerates to the segment
      # direction — a clean square cut on a straight run.
      # --- Curb side (see CURB_SIDES) -------------------------------------------------
      # The raw profile spans x ∈ [0, xmax] along `across` (left of travel): back face ON
      # the line, body to the left — so which side it landed on used to depend on the
      # direction the edges happened to be drawn. Remap the profile's x coordinates:
      #   CLOSED loop — the shoelace signed area tells which way `across` points (CCW loop
      #   → left of travel = inside), so internal/external deterministically mean inside/
      #   outside the loop. The road-front face always ends up facing OUTWARD; `flip`
      #   mirrors the section in place (face turns inward, body STAYS on the chosen side).
      #   OPEN chain — no inside exists: internal translates the body across the line
      #   (the line becomes the road-front face); `flip` mirrors about the line (legacy).
      # x = 0 is always ON the line, so the mitre scale (a·ms below) still stretches the
      # section about the corner point sitting on the bisector plane.
      xmax     = prof2d.map { |p| p[0].to_f }.max
      internal = side.to_s != "external"
      prof = if closed
               area = 0.0
               (0...(n - 1)).each { |i| a = clean[i]; b = clean[i + 1]; area += a.x * b.y - b.x * a.y }
               out_sign = area > 0.0 ? -1.0 : 1.0 # CCW → `across` points inside, so outside is -across
               dir      = internal ? -out_sign : out_sign
               mirror   = (internal != (flip ? true : false))
               prof2d.map { |x, y| [dir * (mirror ? xmax - x : x), y] }
             else
               sign  = flip ? -1.0 : 1.0
               shift = internal ? -xmax : 0.0
               prof2d.map { |x, y| [sign * (x + shift), y] }
             end
      frame_at = lambda do |sv|
        jin = nil; jout = nil
        if sv <= 1.0e-6
          if closed then jin = n - 1; jout = 1 else jout = 1 end
        elsif sv >= total - 1.0e-6
          if closed then jin = n - 1; jout = 1 else jin = n - 1 end
        else
          vk = nil
          (1..n - 2).each { |k| if (sv - cum[k]).abs < 1.0e-6 then vk = k; break end }
          if vk
            jin = vk; jout = vk + 1
          else
            j = 1; j += 1 while j < n && cum[j] < sv - 1.0e-9; j = n - 1 if j > n - 1
            jin = j; jout = j
          end
        end
        din = jin ? seg_dir.call(jin) : nil
        dout = jout ? seg_dir.call(jout) : nil
        hin  = din  ? Geom::Vector3d.new(din.x, din.y, 0.0)  : nil
        hout = dout ? Geom::Vector3d.new(dout.x, dout.y, 0.0) : nil
        hin  = (hin && hin.length > 1.0e-9)   ? hin.normalize  : nil
        hout = (hout && hout.length > 1.0e-9) ? hout.normalize : nil
        # Mitre scale: a section lying on the corner's BISECTOR plane must be stretched
        # across by 1/cos(half-turn) — √2 at a right angle — or the swept solid pinches
        # to a waist at every bend (the section stays unit-width while both runs need
        # full width where they meet the mitre plane). Capped at 4× so a hairpin can't
        # blow the profile out to infinity; straight runs stay at exactly 1.
        mscale = 1.0
        hb = if hin && hout
               b = Geom::Vector3d.new(hin.x + hout.x, hin.y + hout.y, 0.0)
               if b.length > 1.0e-6
                 bn = b.normalize
                 mscale = 1.0 / [bn.dot(hin), 0.25].max
                 bn
               else
                 hin
               end
             else
               hin || hout || path_h
             end
        return nil unless hb
        across = up.cross(hb)
        return nil if across.length < 1.0e-6
        # flip/side are baked into the remapped profile (`prof` above), not the frame.
        [pt_at.call(sv), across.normalize, up, mscale]
      end

      vstations = (1..n - 2).map { |k| cum[k] }
      # Stations of REAL bends (> ~11° horizontal turn) — arc faceting stays below this,
      # so only deliberate corners count. Used to keep unit joints away from corners.
      vsharp = (1..n - 2).select do |k|
        d1 = seg_dir.call(k); d2 = seg_dir.call(k + 1)
        h1 = d1 ? Geom::Vector3d.new(d1.x, d1.y, 0.0) : nil
        h2 = d2 ? Geom::Vector3d.new(d2.x, d2.y, 0.0) : nil
        h1 && h2 && h1.length > 1.0e-9 && h2.length > 1.0e-9 && h1.angle_between(h2) > 0.20
      end.map { |k| cum[k] }
      # A closed ring reserves one real joint at the seam.  When no joint is requested,
      # use the full ring; the old unconditional subtraction left a joint-wide trench.
      layout_total = if closed && joint > 0.3.mm.to_f
                       [total - joint, 1.0.mm.to_f].max
                     else
                       total
                     end
      snapd = [unit_len * 0.35, 200.mm.to_f].min
      built = 0; uidx = 0; u0 = 0.0; guard = 0
      budget ||= { used: 0 }
      consume_unit = lambda do
        budget[:used] += 1
        if budget[:used] > CURB_UNIT_CAP
          raise CellBudgetExceeded, "Curb run would exceed the #{CURB_UNIT_CAP}-piece safety limit. Select a shorter line or raise Unit length."
        end
      end
      while u0 < layout_total - 1.0e-6 && guard < 200_000
        guard += 1
        u1 = u0 + unit_len
        # Keep unit joints clear of corners: a boundary landing within `snapd` of a real
        # bend leaves a thin wedge sliver at the corner. Prefer stretching the unit so the
        # corner sits INSIDE it (mitred mid-unit, like a corner-cut kerb); else shorten.
        sv = vsharp.find { |x| (x - u1).abs < snapd }
        if sv
          if sv + snapd - u0 <= unit_len * 1.4
            u1 = sv + snapd
          elsif sv - snapd - u0 >= [min_unit, 30.mm.to_f].max
            u1 = sv - snapd
          end
        end
        u1 = layout_total if layout_total - u1 - joint < 30.mm.to_f
        if u1 > layout_total - 1.0e-6
          rem = layout_total - u0
          break if rem < 1.0.mm.to_f
          # Build the tail as a short CUT unit (real installs cut the closer, they don't
          # leave a hole) — only a true sliver (< 30 mm) is dropped.
          break if rem < 30.mm.to_f && built > 0
          u1 = layout_total
        end
        subs = [u0]
        vstations.each { |sv2| subs << sv2 if sv2 > u0 + 1.0e-6 && sv2 < u1 - 1.0e-6 }
        subs << u1
        frames = subs.map { |sv2| frame_at.call(sv2) }.compact
        if frames.length >= 2
          mat = mats[uidx % mats.length]
          consume_unit.call
          built += 1 if build_curb_unit(ents, prof, frames, mat)
        end
        # Physical mortar/control-joint insert. It sits about 1 mm below the moulded
        # arris, so the user-selected Joint Color is visible without erasing the real
        # shadow break between rigid precast units.
        if joint_mat && joint > 0.3.mm.to_f && u1 < layout_total - 0.3.mm.to_f
          j1 = [u1 + joint, layout_total].min
          jf = ([u1] + vstations.select { |sv2| sv2 > u1 && sv2 < j1 } + [j1]).map { |sv2| frame_at.call(sv2) }.compact
          if jf.length >= 2
            top_y = prof.map { |q| q[1] }.max.to_f
            recess = [1.mm.to_f, top_y * 0.04].min
            jprof = prof.map { |x, y| [x, y >= top_y - 0.5.mm.to_f ? y - recess : y] }
            consume_unit.call
            if build_curb_unit(ents, jprof, jf, joint_mat)
              budget[:joints] = budget.fetch(:joints, 0) + 1
            end
          end
        end
        uidx += 1
        u0 = u1 + joint
      end
      # Complete the closed ring's reserved seam with the same recessed joint insert
      # used between ordinary units.  It is intentionally not a tile unit, but it is
      # included in the shared piece budget and reported count.
      if closed && joint_mat && joint > 0.3.mm.to_f && layout_total < total - 0.3.mm.to_f
        jf = ([layout_total] + vstations.select { |sv2| sv2 > layout_total && sv2 < total } + [total]).map { |sv2| frame_at.call(sv2) }.compact
        if jf.length >= 2
          top_y = prof.map { |q| q[1] }.max.to_f
          recess = [1.mm.to_f, top_y * 0.04].min
          jprof = prof.map { |x, y| [x, y >= top_y - 0.5.mm.to_f ? y - recess : y] }
          consume_unit.call
          if build_curb_unit(ents, jprof, jf, joint_mat)
            budget[:joints] = budget.fetch(:joints, 0) + 1
          end
        end
      end
      built
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("sweep_curb_along_path", e)
      0
    end
    private_class_method :sweep_curb_along_path

    # Returns a result hash so the modeless dialog can report inline instead of
    # via modal popups: { ok: true, faces:, tiles: } or { ok: false, error: }.
    # Push real build progress into the dialog's loading bar, turning it from a
    # decorative "something is happening" animation into a determinate 1-of-N
    # bar. The build loop blocks SketchUp's main thread, but the HtmlDialog is a
    # separate CEF process — the same reason set_status_text keeps ticking — so
    # these still paint while the run is in progress.
    #
    # Fully guarded: progress reporting must never be able to take down a build
    # that is otherwise working, and a dialog that has been closed mid-build
    # simply stops receiving updates.
    def self.report_tile_progress(done, total, label, pieces = 0, estimated_pieces = nil)
      dlg = @dialog
      return unless dlg && (dlg.visible? rescue TileCrafter.rescue_value("safe fallback", false, $!))

      bridge = @bridge
      return unless bridge

      bridge.call("tcProgress", done.to_i, total.to_i, pieces.to_i,
                  estimated_pieces.nil? ? nil : estimated_pieces.to_i, label.to_s)
    rescue StandardError => e
      TileCrafter.log_error("report_tile_progress", e)
      nil
    end

    def self.tile_selection_run
      # Fresh run, fresh error reporting: log_error only prints the first
      # occurrence of each distinct failure, so clear the seen-set here or a
      # problem reported once would stay silent for the rest of the session.
      reset_error_log!
      @nonplanar_neighbour_cache = {}
      model = Sketchup.active_model
      hydrate_tagged_batch_index(model)
      selected_group = selected_surface_group(model)
      raw_faces = model.selection.grep(Sketchup::Face)
      # A selected generated group is edited in place: rebuild it over the faces it
      # was made from, using the dialog's current settings.
      if raw_faces.empty?
        group_sources = selected_group_sources(model)
        raw_faces = group_sources[:faces] if group_sources
      end
      faces = raw_faces.select { |face| selectable_face?(face) }
      if raw_faces.any? && faces.empty?
        return { ok: false, error: "The selected faces are hidden or locked. Select visible, unlocked faces and try again." }
      end
      # Terrain is generative, not face-tiling: it runs on a selected face's footprint
      # OR (nothing selected) a standalone patch — so it dispatches BEFORE the
      # empty-selection return and the tile-dimension guard below.
      if TERRAIN_TYPES.key?(@settings[:layout])
        if selected_group && faces.empty? && selected_group.get_attribute(PREF_KEY, "face_ids", nil).to_s != "terrain_standalone"
          return { ok: false, error: "The selected surface has no source face for terrain." }
        end
        return build_terrain_run(model, faces, @settings, selected_group)
      end
      # Road Curb is LINE-driven, not face-tiling: it sweeps kerb units along a selected
      # edge/curve/chain and errors if a face (or nothing usable) is selected — so it too
      # dispatches BEFORE the face-selection return and the tile-dimension guard below.
      return build_curb_run(model, @settings, selected_group) if CURB_TYPES.key?(@settings[:layout])
      if faces.empty?
        if !context_target_group(model).nil?
          return { ok: false, error: "The face this surface was built on can no longer be found. Select a face and Generate to build a new surface." }
        end
        if raw_faces.empty? && !model.selection.empty?
          return { ok: false, error: "No selectable faces found — the current selection contains only edges, guides, images, or other non-face entities. Select visible, unlocked faces, then Generate." }
        end
        return { ok: false, error: "Select one or more visible, unlocked faces in the model, then Generate." }
      end

      # Edges selected alongside the faces mark WHERE the top course gets an edge
      # finish (a tile overhang, or a metal trim bar if that option is on). No
      # selected edges → every edge butts. Captured now, from the same selection
      # snapshot as the faces, before start_operation can disturb it.
      sel_edges = selected_edges(model)
      edge_ids  = sel_edges.map(&:entityID).to_set
      destination_entities = common_entity_container(faces, model.active_entities)
      return { ok: false, error: "Select faces from one group or edit context at a time." } unless destination_entities
      destination_entities = entity_container(selected_group, destination_entities) if selected_group

      s = @settings
      return { ok: false, error: "Depth must be at least 1 mm." } if s[:depth] < 1.mm
      # Stone and linear/relief panels have their own dimensional controls. Hidden/stale
      # tile W/H values must not veto those modes.
      needs_tile_dimensions = !STONE_TYPES.key?(s[:layout]) &&
                              !PANEL_TYPES.key?(s[:layout])
      if needs_tile_dimensions && (s[:tile_w] < 1.mm || s[:tile_h] < 1.mm)
        return { ok: false, error: "Tile width and height must each be at least 1 mm." }
      end

      # Pre-flight: a huge piece count can be slow or run SketchUp out of memory — confirm.
      est = estimate_piece_count(faces, s)
      if est > GEOMETRY_WARN
      ans = (UI.messagebox("Tile Crafter will build roughly #{est} pieces — that's heavy and may be slow or run low on memory.\n\nContinue?", MB_YESNO) rescue TileCrafter.rescue_value("safe fallback", IDYES, $!))
        return { ok: false, cancelled: true, error: "Generation cancelled — about #{est} pieces." } if ans == IDNO
      end

      # Fix 1: capture the real result so abort only fires if the op actually opened.
      op_started = model.start_operation("Tile Faces", true)
      return { ok: false, error: "Could not start the Tile Faces operation. Finish the current SketchUp operation and try again." } unless op_started

      # Replace only the batch that tiled THIS exact set of faces. Regenerating a
      # face replaces its own tiles; tiling (or returning to) any other face adds a
      # batch and leaves the rest intact. Prune batches whose group the user deleted.
      # IMPORTANT: the prior batch is only IDENTIFIED here — it is erased AFTER the
      # new build succeeds, so a failed regenerate can't destroy the existing tiles.
      curr_ids = faces.map(&:entityID).to_set
      face_pids = entity_persistent_id_set(faces)
      trim_pids = entity_persistent_id_set(sel_edges)
      @batches.reject! { |b| !(b[:group].valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) || !batch_belongs_to_model?(b, model) }
      prior = @batches.find { |b| selected_group ? b[:group] == selected_group : b[:ids] == curr_ids }
      # After an extension reload @batches is wiped, so `prior` misses a still-present
      # group for this same face set — find it by its stored face-id list too, so a
      # regenerate REPLACES the old tiles instead of stacking a new set.
      old_group = selected_group || (prior ? prior[:group] : (find_tagged_batch_group(model, curr_ids, face_pids) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      overlapping = @batches.any? do |batch|
        batch[:kind] == :face && batch[:ids].is_a?(Set) &&
          batch[:ids] != curr_ids && !(batch[:ids] & curr_ids).empty?
      end
      if overlapping
        # No geometry has been changed yet, but start_operation still needs to
        # be closed before returning or SketchUp will leave the undo stack in a
        # half-open state.
        model.abort_operation if op_started
        op_started = false
        return { ok: false,
                 error: "Selection overlaps an existing Tile Crafter batch. Load the existing surface or remove it before generating this selection." }
      end
      grout_mat = get_or_create_material(model, "Grout_HZ", s[:grout_rgb])
      pick_mat  = build_tile_picker(model, s) # (col,row) -> material (colour scheme)

      tile_group      = destination_entities.add_group
      tile_group.name = "Tiles"
      # SketchUp auto-removes a group the instant it becomes EMPTY. While tiling, stone
      # cells that all fail (degenerate voronoi on a tiny/odd face) erase their own
      # sub-groups, so tile_group can transiently empty out and be DELETED mid-loop —
      # then `ents` is stale for the next face and every later reference raises
      # "reference to deleted Group". A throwaway construction-point keeps the group
      # alive through the build; it's removed before commit (see the empty-check below).
      keeper = (tile_group.entities.add_cpoint(Geom::Point3d.new(0, 0, 0)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      # Tag so "Remove All Tile Crafter Tiles" can find every batch later, even
      # across extension reloads (which wipe @last_group and otherwise orphan old
      # tiles — that orphaned, stacked geometry looks like ghosting/z-fighting).
      tile_group.set_attribute(PREF_KEY, "tilemaker", true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      # Store this batch's face-id set so a regenerate after a reload can find and
      # replace it (see find_tagged_batch_group) instead of stacking a new group.
      tile_group.set_attribute(PREF_KEY, "face_ids", curr_ids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      tile_group.set_attribute(PREF_KEY, "face_pids", face_pids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if face_pids
      tile_group.set_attribute(PREF_KEY, "edge_ids", edge_ids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!) unless edge_ids.empty?
      tile_group.set_attribute(PREF_KEY, "edge_pids", trim_pids.to_a.join(",")) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if trim_pids
      # Also stamp the settings that built it, so the dialog's Load button can restore
      # them and the user can tweak + Regenerate in place (instead of deleting).
      settings_blob = tiling_blob(s)
      (tile_group.set_attribute(PREF_KEY, "settings", settings_blob) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if settings_blob

      # Adjacency is looked up by entityID Set — O(1) per edge instead of an
      # O(n) Array#include? scan — so a pool with stairs (hundreds of faces)
      # stays fast. (A plain Set of faces is unsafe: SketchUp entities override
      # == but not hash/eql?, so Set membership by object can silently miss.)
      face_ids = faces.map(&:entityID).to_set
      ents     = tile_group.entities
      total    = faces.length

      placed    = 0
      skipped   = 0
      zero_faces = []
      first_err = nil
      prog_step = [total / 50, 1].max # cap progress updates (~50) on huge selections
      report_tile_progress(0, total, "Starting face pass", 0, est)
      faces.each_with_index do |f, i|
        if (i % prog_step).zero?
          # The status bar still gets a pre-face heartbeat so a large individual
          # face cannot look frozen while its polygons are being clipped.
          pct = ((i.to_f / total) * 100.0).round
          Sketchup.set_status_text("Tile Crafter: building face #{i + 1} of #{total} (#{pct}%) · #{placed} pieces…")
        end
        n = 0
        # Build each face in a temporary child group. This gives the per-face rollback
        # path an O(1) handle to erase, instead of snapshotting every entity already in
        # the shared destination group before every face (which made large selections
        # quadratic). Explode successful scopes so the committed hierarchy stays the
        # same as older builds. The snapshot remains only as a rare fallback if the host
        # cannot create the temporary group.
        face_scope = nil
        face_ents = ents
        fallback_ids = nil
        begin
          face_scope = (ents.add_group rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          if face_scope
            face_ents = face_scope.entities
          else
            fallback_ids = ents.to_a.map { |entity| entity.entityID }.to_set
          end
          pcfg = PANEL_TYPES[s[:layout]]
          n = if pcfg && pcfg[:engine] == :relief
                tile_relief_panel_face(f, pick_mat, face_ents, s)
              elsif s[:layout] == "panel_slat"
                tile_slat_face(f, pick_mat, grout_mat, face_ents, s) # dedicated: long edges eased, ends square
              elsif STONE_TYPES.key?(s[:layout]) || PATTERN_TYPES.include?(s[:layout]) || PANEL_TYPES.key?(s[:layout])
                tile_stone_face(f, pick_mat, grout_mat, face_ents, s, edge_ids, face_ids)
              else
                tile_face(f, pick_mat, grout_mat, face_ids, edge_ids, face_ents, s)
              end
          placed += n.to_i
        rescue CellBudgetExceeded => e
          # The safety cap is per face.  Skip only the face that exceeded it so a
          # mixed selection can still complete its other, valid faces.
          first_err ||= e
        rescue StandardError => e
          # Skip one problematic face but keep tiling the rest — robust on big, mixed
          # selections. The first error is surfaced so a 0-tile result explains itself.
          TileCrafter.log_error("tile face #{f.entityID}", e)
          first_err ||= e
        ensure
          # If a face raises after creating partial geometry, erase its whole scope so
          # no partial face can be committed. A successful scope is exploded back into
          # the batch group; a failed explode leaves the valid scoped geometry intact.
          if n.to_i.zero?
            if face_scope
              (face_scope.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if (face_scope.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
            elsif fallback_ids
              ents.to_a.each do |entity|
                next if fallback_ids.include?(entity.entityID)
                (entity.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if (entity.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
              end
            end
          elsif face_scope && (face_scope.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
            begin
              face_scope.explode
            rescue StandardError => e
              # Keeping a scoped face is safe; only the hierarchy differs from the
              # normal path, so do not discard valid geometry on an explode failure.
              TileCrafter.log_error("tile_selection_run.face_scope", e)
            end
          end
        end
        if ((i + 1) % prog_step).zero? || i.zero? || i == total - 1
          done = i + 1
          pct = ((done.to_f / total) * 100.0).round
          Sketchup.set_status_text("Tile Crafter: #{done} of #{total} faces (#{pct}%) · #{placed} pieces…")
          # Same throttle as the status bar: ~50 updates on a large selection,
          # plus the first and final face so the browser never shows stale counts.
          # Keep the browser bar below 100% until all finishing/commit checks have
          # succeeded; a later accessory or empty-build failure must not look complete.
          progress_done = done == total ? [total - 1, 0].max : done
          report_tile_progress(progress_done, total, "Face pass", placed, est)
        end
        # A face that got grout-painted but produced NO tiles (degenerate/off-plane, or an
        # error mid-build) would be left permanently grey and falsely reported as done —
        # restore its captured original material and count it as skipped.
        if n.to_i.zero?
          restore_face_material(f)
          clear_original_material_metadata(f)
          zero_faces << f
          skipped += 1
        end
      end
      # A batch owns the whole source set. Replacing it with only the successful
      # faces would delete the old tiles on every skipped/failed face. Roll back
      # the trial batch and source paint together if regeneration is incomplete.
      if skipped > 0 && old_group && (old_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        model.abort_operation if op_started
        op_started = false
        Sketchup.set_status_text("")
        detail = first_err ? " #{first_err.class}: #{first_err.message}" : ""
        return { ok: false, has_generated_target: true,
                 error: "Regeneration stopped: #{skipped} of #{total} face(s) produced no tiles. The previous surface was preserved.#{detail}" }
      end
      if s[:layout].to_s == "tile_barrel" && placed > 0
        Sketchup.set_status_text("Tile Crafter: adding Spanish barrel ridge and hip caps…")
        placed += build_spanish_roof_caps(ents, faces, s, pick_mat)
      elsif ROOF_TYPES.include?(s[:layout].to_s) && placed > 0
        Sketchup.set_status_text("Tile Crafter: adding ridge, hip, and eave finishing…")
        placed += build_generic_roof_accessories(ents, faces, s, pick_mat)
      end
      report_tile_progress([total - 1, 0].max, total, "Finishing surface", placed, est)
      Sketchup.set_status_text("")
      # Discard the group if every face was degenerate and no tiles were placed.
      # Count REAL content (everything but the keeper cpoint); guard against the group
      # having already been auto-deleted. NOTE: Sketchup::Entities has no #empty?.
      alive     = (tile_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      kid       = (keeper && (keeper.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))) ? keeper.entityID : nil
      ent_count = alive ? tile_group.entities.count { |e| e.entityID != kid } : 0
      empty     = ent_count.zero?
      # Drop the keeper now. If real tiles exist the group survives; if not, removing
      # the keeper empties (and auto-deletes) it, so only erase what's still alive.
      (keeper.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if keeper && (keeper.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      (tile_group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if empty && (tile_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      # A failed regenerate must be a true no-op for any still-owned source face.
      # Aborting rolls back grout/backing paint, captured attributes, new materials,
      # and the discarded trial group, preserving the old batch byte-for-byte.
      if empty
        model.abort_operation if op_started
        op_started = false
        surviving_group = (old_group && (old_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))) ? old_group : nil
        # The abort above restores an all-empty first run's captured attributes.
        # There is no prior batch to preserve in this branch, so remove those
        # transient markers after the rollback instead of leaving stale orig_mat
        # metadata that a future repaint could resurrect.
        if surviving_group.nil?
          cleanup_faces = zero_faces.select do |face|
            face.valid? && face.respond_to?(:get_attribute) &&
              (!face.get_attribute(PREF_KEY, "orig_mat").nil? ||
               !face.get_attribute(PREF_KEY, "orig_back_mat").nil?)
          end
          unless cleanup_faces.empty?
            op_started = model.start_operation("Clear Tile Material Data", true)
            raise "Could not start the material metadata cleanup operation." unless op_started
            cleanup_faces.each { |face| clear_original_material_metadata(face) }
            model.commit_operation
            op_started = false
          end
        end
        @last_group = surviving_group if surviving_group
        @last_faces = faces.dup
        @last_edges = sel_edges.dup
        save_settings
        mat_count = model.materials.to_a.count { |material| material.name.to_s.include?("_HZ") } rescue TileCrafter.rescue_value("safe fallback", 0, $!)
        return { ok: true, faces: faces.length, tiles: 0, skipped: skipped,
                 has_generated_target: !surviving_group.nil?,
                 materials: mat_count, pieces: 0,
                 error_detail: (first_err && "#{first_err.class}: #{first_err.message}") }
      end
      # Replace the prior batch only NOW, after a successful build — an empty/failed
      # regenerate keeps the existing tiles instead of silently deleting them.
      unless empty
        tile_group.transformation = selected_group.transformation if selected_group
        erase_replaced_group!(old_group)
      end
      model.commit_operation
      op_started = false
      @batches.delete(prior) if prior
      mat_count = model.materials.to_a.count do |m|
        nm = m.name.to_s
        nm.include?("_HZ")
      end rescue TileCrafter.rescue_value("safe fallback", 0, $!)
      surviving_group = if empty
                          (old_group && (old_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))) ? old_group : nil
                        else
                          tile_group
                        end
      @last_group = surviving_group
      @batches << { model: model, ids: curr_ids, pids: face_pids,
                    face_pids: face_pids, edge_pids: trim_pids, edge_ids: edge_ids,
                    kind: :face, legacy: face_pids.nil?, group: tile_group } unless empty
      @last_faces = faces.dup
      @last_edges = sel_edges.dup
      select_surface_group(model, tile_group) if selected_group && !empty
      save_settings
      report_tile_progress(total, total, "Surface committed", placed, est)
      { ok: true, faces: faces.length, tiles: placed, skipped: skipped,
        has_generated_target: !surviving_group.nil?,
        materials: mat_count, pieces: ent_count,
        error_detail: (first_err && "#{first_err.class}: #{first_err.message}") }
    rescue => e
      TileCrafter.log_error("tile_selection_run", e)
      Sketchup.set_status_text("")
      if op_started
        begin
          model.abort_operation
        ensure
          op_started = false
        end
      end
      { ok: false, error: "Tile Crafter error: #{e.message}" }
    ensure
      if op_started && model
        begin
          model.abort_operation
        rescue StandardError => abort_error
          TileCrafter.log_error("tile_selection_run.abort", abort_error)
        end
      end
    end

    # Clamp the requested edge bevel so it can never swallow the tile or exceed
    # its depth; returns 0.0 when below SketchUp's modelling tolerance (→ plain box).
    def self.clamp_bevel(w, h, depth, bevel)
      b    = bevel.to_f
      # Depth cap is depth − base reveal (0.5 mm): keeps the bevel shoulder at or
      # above the tile base so the side walls never invert. A bevel == this cap
      # just yields a pure frustum (no straight walls), which is still valid.
      maxb = [w / 2.0 - 0.2.mm, h / 2.0 - 0.2.mm, depth.to_f - 0.5.mm].min
      return 0.0 if b < 0.3.mm || maxb <= 0.0
      [b, maxb].min
    end
    private_class_method :clamp_bevel

    # Builds one tile in `ents`. With bevel <= 0 it's a plain box (built exactly as
    # before: a top face extruded down, leaving a 0.5 mm reveal above the grout).
    # With bevel > 0 the four TOP edges are chamfered inward to the base — the
    # "eased edge" of real ceramic/porcelain tiles — built as an explicit shell
    # (4 walls + 4 bevel faces + inset top). `mat` is applied to every face so the
    # chamfer is coloured too. Returns the top face (for material/UV) or nil.
    def self.build_tile(ents, x1, y1, x2, y2, depth, bevel, to_world, mat, segments = 1, side_mat = nil, core_mat = nil, end_mat = nil)
      base_z = 0.5.mm
      d      = depth
      l      = lambda { |px, py, pz| Geom::Point3d.new(px, py, pz).transform(to_world) }
      paint  = lambda { |f| if f; f.material = mat; f.back_material = mat; end }
      side_mat ||= mat
      core_mat ||= side_mat
      end_mat  ||= side_mat
      short_span = [x2 - x1, y2 - y1].min

      if bevel <= 0.0
        top = (ents.add_face(l.call(x1, y1, d), l.call(x2, y1, d),
                             l.call(x2, y2, d), l.call(x1, y2, d)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return nil unless top
        paint.call(top)
        begin
          top.pushpull(-(d - base_z), false)
        rescue StandardError => e
          TileCrafter.log_error("build_tile.pushpull", e)
          (top.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          return nil
        end
        # PushPull inherits the top finish onto every generated face. Repaint only
        # this tile's local shell. `all_connected` crossed shared edges when grout=0,
        # walking into older tiles and replacing their checker/shade materials.
        axis = to_world.zaxis
        side_face = top.valid? && top.edges.any? do |edge|
          edge.faces.any? do |candidate|
            candidate != top &&
              ((candidate.normal.dot(axis).abs < 0.75) rescue TileCrafter.rescue_value("safe fallback", false, $!))
          end
        end
        unless side_face
          (top.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          return nil
        end
        to_local = to_world.inverse
        shell = { top.entityID => top }
        2.times do # top -> walls, then walls -> underside
          shell.values.dup.each do |sf|
            sf.edges.each do |edge|
              edge.faces.each { |adj| shell[adj.entityID] = adj if (adj.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
            end
          end
        end
        tol = 0.05.mm.to_f
        shell.values.each do |f|
          # A coplanar neighbour can share the top edge. Reject any face with a
          # vertex outside this tile's own footprint, while retaining its four
          # walls and underside (whose vertices all lie on/in that footprint).
          next unless f.vertices.all? do |v|
            q = v.position.transform(to_local)
            q.x.to_f >= x1 - tol && q.x.to_f <= x2 + tol &&
              q.y.to_f >= y1 - tol && q.y.to_f <= y2 + tol
          end
          dot = (f.normal.dot(axis) rescue TileCrafter.rescue_value("safe fallback", 0.0, $!))
          local_xs = f.vertices.map { |v| v.position.transform(to_local).x.to_f }
          local_ys = f.vertices.map { |v| v.position.transform(to_local).y.to_f }
          wall_span = [[local_xs.max - local_xs.min, local_ys.max - local_ys.min].max, 0.0].max
          wall_mat = (end_mat && wall_span <= short_span * 1.35) ? end_mat : side_mat
          use = dot < -0.75 ? core_mat : (dot.abs < 0.75 ? wall_mat : mat)
          f.material = use; f.back_material = use
        end rescue TileCrafter.rescue_value("safe fallback", nil, $!)
        return top
      end

      sh   = d - bevel # height where the eased edge begins
      fp   = [[x1, y1], [x2, y1], [x2, y2], [x1, y2]] # full footprint
      segs = [segments.to_i, 1].max
      # Eased-edge profile rings: the footprint inset by `ins` at height `z`. segs=1 is
      # the flat 45° chamfer (one band); segs>1 traces a quarter-round bullnose.
      rings = (0..segs).map do |k|
        th  = (Math::PI / 2.0) * k / segs
        ins = bevel * (1.0 - Math.cos(th))
        zk  = sh + bevel * Math.sin(th)
        [[[x1 + ins, y1 + ins], [x2 - ins, y1 + ins], [x2 - ins, y2 - ins], [x1 + ins, y2 - ins]], zk]
      end

      built = []
      4.times do |i| # straight side walls: base -> shoulder
        a = fp[i]; b = fp[(i + 1) % 4]
        f = (ents.add_face(l.call(a[0], a[1], base_z), l.call(b[0], b[1], base_z),
                           l.call(b[0], b[1], sh),     l.call(a[0], a[1], sh)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        built << f if f
        if f
          f.material = side_mat; f.back_material = side_mat
        end
      end
      segs.times do |k| # profile bands: ring k -> ring k+1
        o0, z0 = rings[k]; o1, z1 = rings[k + 1]
        4.times do |i|
          a = o0[i]; b = o0[(i + 1) % 4]; ia = o1[i]; ib = o1[(i + 1) % 4]
          f = (ents.add_face(l.call(a[0], a[1], z0), l.call(b[0], b[1], z0),
                             l.call(ib[0], ib[1], z1), l.call(ia[0], ia[1], z1)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          built << f if f
          if f
            local_xs = f.vertices.map { |v| v.position.transform(to_world.inverse).x.to_f }
            local_ys = f.vertices.map { |v| v.position.transform(to_world.inverse).y.to_f }
            wall_span = [local_xs.max - local_xs.min, local_ys.max - local_ys.min].max
            wall_mat = (end_mat && wall_span <= short_span * 1.35) ? end_mat : side_mat
            f.material = wall_mat; f.back_material = wall_mat
          end
        end
      end
      # A failed add_face can return nil without raising. Do not let the later top
      # face make a partial shell look like a valid tile; the caller would count it
      # and leave an open/orphaned piece in the face scope.
      # At the bevel cap the shoulder meets the base, so the four straight walls
      # are intentionally degenerate and SketchUp correctly returns nil for them.
      # Only require those walls when they have a real height; the curved/chamfer
      # bands are still mandatory in either case.
      straight_wall_faces = (sh - base_z > 0.01.mm) ? 4 : 0
      expected_shell_faces = straight_wall_faces + (segs * 4)
      if built.length < expected_shell_faces || built.any? { |f| !(f.valid? rescue TileCrafter.rescue_value("build shell face validity", false, $!)) }
        built.each { |bf| (bf.erase! if bf && (bf.valid? rescue TileCrafter.rescue_value("build shell cleanup validity", false, $!))) rescue TileCrafter.rescue_value("safe fallback", nil, $!) }
        return nil
      end
      tp  = rings[segs][0]
      top = (ents.add_face(l.call(tp[0][0], tp[0][1], d), l.call(tp[1][0], tp[1][1], d),
                           l.call(tp[2][0], tp[2][1], d), l.call(tp[3][0], tp[3][1], d)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      unless top && (top.valid? rescue TileCrafter.rescue_value("build shell top validity", false, $!))
        # Inset top failed but the shell faces are already committed — erase them so a
        # failed bevel tile doesn't leave an open-topped orphan shell behind.
        built.each { |bf| (bf.erase! if bf && (bf.valid? rescue TileCrafter.rescue_value("build shell cleanup validity", false, $!))) rescue TileCrafter.rescue_value("safe fallback", nil, $!) }
        return nil
      end
      paint.call(top)
      bottom = (ents.add_face(fp.reverse.map { |q| l.call(q[0], q[1], base_z) }) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      unless bottom && (bottom.valid? rescue TileCrafter.rescue_value("build shell bottom validity", false, $!))
        built.each { |bf| (bf.erase! if bf && (bf.valid? rescue TileCrafter.rescue_value("build shell cleanup validity", false, $!))) rescue TileCrafter.rescue_value("safe fallback", nil, $!) }
        (top.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if top && (top.valid? rescue TileCrafter.rescue_value("build shell top cleanup validity", false, $!))
        return nil
      end
      bottom.material = core_mat; bottom.back_material = core_mat
      top
    end
    private_class_method :build_tile

    # Sutherland–Hodgman clip of a 2-D polygon (array of [x,y] Floats) to an
    # axis-aligned rectangle. Returns the clipped polygon (possibly empty). This
    # CUTS each tile to the face outline so tiles fill right up to every edge —
    # wall borders and door/window openings — instead of being dropped whole.
    def self.clip_to_rect(poly, rx1, ry1, rx2, ry2)
      clip = lambda do |pts, inside, isect|
        return [] if pts.empty?
        res = []; m = pts.length
        m.times do |i|
          a = pts[(i - 1) % m]; b = pts[i]
          ina = inside.call(a); inb = inside.call(b)
          res << isect.call(a, b) if ina != inb
          res << b if inb
        end
        res
      end
      p = poly
      p = clip.call(p, ->(q) { q[0] >= rx1 }, ->(a, b) { t = (rx1 - a[0]) / (b[0] - a[0]); [rx1, a[1] + t * (b[1] - a[1])] })
      p = clip.call(p, ->(q) { q[0] <= rx2 }, ->(a, b) { t = (rx2 - a[0]) / (b[0] - a[0]); [rx2, a[1] + t * (b[1] - a[1])] })
      p = clip.call(p, ->(q) { q[1] >= ry1 }, ->(a, b) { t = (ry1 - a[1]) / (b[1] - a[1]); [a[0] + t * (b[0] - a[0]), ry1] })
      p = clip.call(p, ->(q) { q[1] <= ry2 }, ->(a, b) { t = (ry2 - a[1]) / (b[1] - a[1]); [a[0] + t * (b[0] - a[0]), ry2] })
      p
    end
    private_class_method :clip_to_rect

    # Shoelace area of a 2-D polygon (array of [x,y]).
    def self.poly_area2d(poly)
      return 0.0 if poly.length < 3
      s = 0.0; n = poly.length
      n.times { |i| a = poly[i]; b = poly[(i + 1) % n]; s += a[0] * b[1] - b[0] * a[1] }
      s.abs / 2.0
    end
    private_class_method :poly_area2d

    # Convex hull (CCW) of 2-D points [[x,y],…] via Andrew's monotone chain. Used to
    # recover the outline of a CUT stone whose on-face shape is convex, so it can be
    # beveled like a whole stone. Returns nil if the points are degenerate/collinear.
    def self.convex_hull_2d(pts)
      pts = pts.uniq
      return nil if pts.length < 3
      pts = pts.sort_by { |p| [p[0], p[1]] }
      cross = lambda { |o, a, b| (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]) }
      lower = []
      pts.each do |p|
        lower.pop while lower.length >= 2 && cross.call(lower[-2], lower[-1], p) <= 0.0
        lower << p
      end
      upper = []
      pts.reverse_each do |p|
        upper.pop while upper.length >= 2 && cross.call(upper[-2], upper[-1], p) <= 0.0
        upper << p
      end
      hull = lower[0...-1] + upper[0...-1]
      hull.length >= 3 ? hull : nil
    rescue StandardError => e
      TileCrafter.log_error("convex_hull_2d", e)
      nil
    end
    private_class_method :convex_hull_2d


    # Drops consecutive points closer than ~0.05 mm (incl. wrap-around). Clipping can
    # emit duplicate/near-duplicate vertices when a corner lands on a clip line,
    # which makes add_face fail and silently drops an edge tile.
    def self.dedupe_poly2d(pts, tol = 0.05.mm.to_f)
      out = []
      pts.each do |p|
        last = out.last
        out << p unless last && (p[0] - last[0]).abs < tol && (p[1] - last[1]).abs < tol
      end
      out.shift if out.length > 1 && (out.first[0] - out.last[0]).abs < tol && (out.first[1] - out.last[1]).abs < tol
      out
    end
    private_class_method :dedupe_poly2d

    # Spatially bucket 2-D triangles against an existing regular grid. Both terrain
    # and sculpted panels clip grid triangles to a selected face triangulation; a
    # bucket lookup avoids scanning every source triangle for every grid cell.
    def self.triangle_grid_buckets(tris, minx, miny, maxx, maxy, nx, ny)
      return nil if tris.nil? || tris.empty? || nx.to_i <= 0 || ny.to_i <= 0
      sx = (maxx.to_f - minx.to_f) / nx.to_f
      sy = (maxy.to_f - miny.to_f) / ny.to_f
      return nil if sx <= 1.0e-12 || sy <= 1.0e-12
      buckets = Array.new(nx * ny) { [] }
      tris.each_with_index do |tri, ti|
        tx = tri.map { |q| q[0].to_f }; ty = tri.map { |q| q[1].to_f }
        i0 = ((tx.min - minx) / sx).floor; i1 = ((tx.max - minx) / sx).floor
        j0 = ((ty.min - miny) / sy).floor; j1 = ((ty.max - miny) / sy).floor
        i0 = 0 if i0 < 0; j0 = 0 if j0 < 0
        i1 = nx - 1 if i1 >= nx; j1 = ny - 1 if j1 >= ny
        next if i1 < 0 || j1 < 0 || i0 >= nx || j0 >= ny || i0 > i1 || j0 > j1
        j0.upto(j1) do |j|
          base = j * nx
          i0.upto(i1) { |i| buckets[base + i] << ti }
        end
      end
      buckets
    rescue StandardError => e
      TileCrafter.log_error("triangle_grid_buckets", e)
      nil
    end
    private_class_method :triangle_grid_buckets

    # Builds ONE tile from several sibling pieces that came from cutting a single
    # cell around an opening corner. The pieces are coplanar and edge-adjacent;
    # building them separately and extruding would leave a visible seam (a stray
    # line) where they meet. So: lay all the top faces flat, ERASE the edges shared
    # by two of them (which merges the coplanar faces into one — an L, U or frame),
    # then extrude. No internal seam → no stray line at the opening. Returns true
    # if anything was built.
    # Split a clipped fragment's edges at any other fragment vertices on them.
    # The mesh can then weld both sides of a shared edge even if one triangle
    # ended halfway along the other triangle's edge.
    def self.split_fragment_edges(polygon, vertices, tolerance)
      points = []
      polygon.each_with_index do |a, index|
        b = polygon[(index + 1) % polygon.length]
        dx = b[0] - a[0]; dy = b[1] - a[1]
        length_squared = dx * dx + dy * dy
        margin = tolerance * Math.sqrt(length_squared)
        points << a
        splits = []
        vertices.each do |point|
          px = point[0] - a[0]; py = point[1] - a[1]
          distance = px * dx + py * dy
          next unless distance > margin && distance < length_squared - margin
          next unless (px * dy - py * dx).abs < margin
          splits << [distance, point]
        end
        splits.sort_by(&:first).each { |_, point| points << point }
      end
      dedupe_poly2d(points, tolerance)
    end
    private_class_method :split_fragment_edges

    def self.build_merged_tile(ents, pieces, depth, to_world, mat, uv = nil, soften: false, side_mat: nil, core_mat: nil)
      tolerance = 1.0e-7
      polygons = pieces.map { |piece| dedupe_poly2d(piece, tolerance) }.select { |polygon| polygon.length >= 3 }
      return false if polygons.empty?

      base_z = 0.5.mm
      side_mat ||= mat
      core_mat ||= side_mat
      # Assemble close to the origin at 100× so short but necessary triangle
      # edges survive SketchUp's modeling tolerance. Transform the finished slab
      # back before setting its UVs so callers still use model coordinates.
      scale = 100.0
      origin_x, origin_y = polygons.first.first
      vertices = polygons.flatten(1).uniq
      mesh = Geom::PolygonMesh.new(vertices.length, polygons.length)
      polygons.each do |polygon|
        points = split_fragment_edges(polygon, vertices, tolerance).map do |x, y|
          Geom::Point3d.new((x - origin_x) * scale, (y - origin_y) * scale, depth * scale)
        end
        mesh.add_polygon(points)
      end
      grp = ents.add_group
      es  = grp.entities
      es.fill_from_mesh(mesh, true, 0)
      if es.grep(Sketchup::Face).empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      # Merge coplanar siblings: since every piece is coplanar (all at z=depth), an
      # edge with exactly TWO faces is an internal seam — erase it and the faces
      # fuse. Loop a few times so seams exposed by earlier merges (T-junctions from
      # the per-cell triangle clipping) are also removed; otherwise stray diagonal
      # lines remain on the cut tile.
      5.times do
        seams = es.grep(Sketchup::Edge).select { |e| e.faces.length == 2 }
        break if seams.empty?
        seams.each { |e| (e.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if e.valid? }
      end
      source_faces = es.grep(Sketchup::Face)
      if source_faces.empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      # Face#pushpull can fail without raising on a very thin cut survivor. A
      # truthy top face is not enough: verify that each source face acquired a
      # non-coplanar side face, and remove any partial faces from a failed push.
      # Otherwise the caller counts a flat painted patch as a real tile.
      survivors = []
      source_faces.each do |f|
        next unless f && (f.valid? rescue TileCrafter.rescue_value("nonplanar neighbour validity", false, $!))
        before_ids = es.grep(Sketchup::Face).map { |candidate| candidate.entityID }.to_set
        f.reverse! if f.normal.z < 0.0
        begin
          f.pushpull(-(depth - base_z) * scale, false)
        rescue StandardError => e
          TileCrafter.log_error("build_tile_cell.pushpull", e)
        end
        has_side = f.valid? && f.edges.any? do |edge|
          edge.faces.any? do |adjacent|
            adjacent != f && adjacent.valid? && adjacent.normal.z.abs < 0.75
          end
        end
        if has_side
          survivors << f
        else
          # Only erase faces created by this pushpull attempt. Faces belonging to
          # an earlier successful survivor must remain available to the cell.
          es.grep(Sketchup::Face).each do |candidate|
            next if before_ids.include?(candidate.entityID)
            (candidate.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if candidate.valid?
          end
          (f.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if f.valid?
        end
      end
      if survivors.empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      edges = es.grep(Sketchup::Edge)
      loose_edges = edges.select { |edge| edge.faces.empty? }
      es.erase_entities(loose_edges) unless loose_edges.empty?
      offset = Geom::Transformation.translation([origin_x, origin_y, 0])
      inverse_scale = 1.0 / scale
      es.transform_entities(to_world * offset * Geom::Transformation.scaling(inverse_scale, inverse_scale, inverse_scale), edges - loose_edges)
      axis = to_world.zaxis
      # Fresh boundary cuts expose the product body, not the top finish. Whole-piece
      # callers can pass the normal edge finish; clipped tile/stone callers pass core.
      es.grep(Sketchup::Face).each do |f|
        dot = (f.normal.dot(axis) rescue TileCrafter.rescue_value("safe fallback", 0.0, $!))
        use = dot < -0.75 ? core_mat : (dot.abs < 0.75 ? side_mat : mat)
        f.material = use; f.back_material = use
      end
      # Apply the cell's texture mapping after the final material pass. Face#material=
      # resets texture positioning, so doing this before the boundary-material pass
      # leaves cut tiles with SketchUp's default projection.
      if uv
        survivors.each { |f| (f.position_material(mat, uv, true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if (f.valid? rescue TileCrafter.rescue_value("material survivor validity", false, $!)) }
      end
      # Soften the rounded-corner side facets so a flat-topped (no-bevel) tumbled stone still
      # shades smooth around its corners (same Bevel-tool trick as build_stone). Only when asked.
      if soften
        es.grep(Sketchup::Edge).each do |e|
          next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
          ang = (e.faces[0].normal.angle_between(e.faces[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!))
          (e.soft = true; e.smooth = true) if ang < 0.6
        end
      end
      grp # return the built slab group (truthy) so callers can trough cracks into it;
          # all callers use it only in an `if`/`count += 1 if` context, so still back-compat.
    rescue StandardError => e
      # Erasing seam edges / non-extruded faces above can empty this cell's nested
      # group, which SketchUp then AUTO-DELETES — a following `es.grep` on the now-
      # dead group raises "reference to deleted Entities". Without this rescue that
      # bubbles up to the per-face handler and aborts the WHOLE face on one bad cell
      # (→ "No tiles placed"). Skip just this cell instead, like build_stone does.
      TileCrafter.log_error("build_tile_cell", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_merged_tile

    # True if neighbour face `nf` RISES toward `face`'s tiled (+normal) side across
    # their shared edge — an internal/concave corner, i.e. a "wall". False if it
    # drops away (external/convex — a riser/step). Probes a point just onto `nf`
    # near the edge, so it's robust to nf's overall size/shape (a far centroid can
    # misclassify big or L-shaped neighbours).
    def self.edge_rises?(face, nf, ep0, ep1)
      emid = Geom::Point3d.new((ep0.x + ep1.x) / 2.0, (ep0.y + ep1.y) / 2.0, (ep0.z + ep1.z) / 2.0)
      ed   = ep0.vector_to(ep1)
      dir  = nf.normal.cross(ed)               # in nf's plane, perpendicular to edge
      # Length#< uses SketchUp's modelling tolerance: even zero can compare
      # equal to a tiny epsilon. Compare raw Floats and reject invalid vectors
      # before normalize!/Point3d#offset. A nearby face may meet only the edge's
      # endpoint, with its normal parallel to the edge, giving no probe direction.
      return false unless dir.valid?
      return false if dir.length.to_f < 1.0e-9
      dir.normalize!
      avs  = nf.vertices
      cen  = Geom::Point3d.new(avs.reduce(0.0) { |s, v| s + v.position.x } / avs.length,
                               avs.reduce(0.0) { |s, v| s + v.position.y } / avs.length,
                               avs.reduce(0.0) { |s, v| s + v.position.z } / avs.length)
      dir.reverse! if emid.vector_to(cen).dot(dir) < 0.0 # point into nf's interior
      probe = emid.offset(dir, 1.mm)
      emid.vector_to(probe).dot(face.normal) > 0.0
    end

    # Non-coplanar faces meeting `edge`: its topological neighbours, or — if there
    # are none — faces in the same context geometrically butted against the edge (a
    # wall set against the tile but not merged into one mesh). The second case is
    # what lets wall-detection work when the wall isn't joined to the tiled face.
    def self.nonplanar_neighbours(face, edge, ep0, ep1)
      topo = edge.faces.select { |f| f != face && face.normal.dot(f.normal).abs <= 0.99 }
      return topo unless topo.empty?
      cache = (@nonplanar_neighbour_cache ||= {})
      cache_key = [face.object_id, edge.object_id,
                   ep0.x.to_f, ep0.y.to_f, ep0.z.to_f,
                   ep1.x.to_f, ep1.y.to_f, ep1.z.to_f]
      return cache[cache_key] if cache.key?(cache_key)

      ents = entity_container(face, nil)
      return [] unless ents
      on = [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex]
      edge_vector = ep0.vector_to(ep1)
      edge_length2 = edge_vector.dot(edge_vector)
      return [] if edge_length2 <= 1.0e-12
      edge_length = Math.sqrt(edge_length2)
      distance_tol = [[1.mm.to_f, edge_length * 0.02].min, 1.0e-6].max
      on_segment = lambda do |point|
        rel = ep0.vector_to(point)
        t = rel.dot(edge_vector) / edge_length2
        next false if t < -1.0e-6 || t > 1.0 + 1.0e-6
        projected = Geom::Point3d.new(ep0.x + edge_vector.x * t,
                                      ep0.y + edge_vector.y * t,
                                      ep0.z + edge_vector.z * t)
        point.distance(projected) <= distance_tol
      end
      # A separate wall face may butt against only a short middle section of this
      # edge. Check candidate vertices and a length-scaled sample set instead of
      # requiring the current edge's two endpoints to lie on the candidate face.
      sample_count = [[(edge_length / 100.mm.to_f).ceil, 16].max, 128].min
      samples = (0...sample_count).map do |i|
        t = i.to_f / [sample_count - 1, 1].max
        Geom::Point3d.new(ep0.x + edge_vector.x * t,
                          ep0.y + edge_vector.y * t,
                          ep0.z + edge_vector.z * t)
      end
      result = ents.grep(Sketchup::Face).select do |f|
        next false if f == face || face.normal.dot(f.normal).abs > 0.99
        vertex_hit = (f.vertices.any? { |vertex| on_segment.call(vertex.position) } rescue TileCrafter.rescue_value("safe fallback", false, $!))
        sample_hit = samples.any? { |point| on.include?(f.classify_point(point)) rescue TileCrafter.rescue_value("safe fallback", false, $!) }
        vertex_hit || sample_hit
      end
      cache[cache_key] = result
      cache.delete(cache.keys.first) while cache.length > 2048
      result
    rescue StandardError => e
      TileCrafter.log_error("nonplanar_neighbours", e)
      []
    end

    # When a SELECTED overhang edge is SHARED by two TILED faces (a real corner), only ONE
    # of them should overhang it — otherwise both lips extend past the edge and collide.
    # Pick a single winner so the lip wraps the corner cleanly and the loser butts flush.
    # Winner = the more TOP-facing face (higher |normal.z|: a coping/tread beats a wall, so a
    # box corner's top course wraps DOWN over the sides). Two similarly-tilted faces (e.g. two
    # vertical walls) tie on tilt, so the LARGER face wraps and the shorter return butts;
    # entityID is the final deterministic tie-break. face_ids nil, or no OTHER tiled face on
    # the edge (a free / riser / against-untiled-wall edge) → this face wins by default.
    def self.overhang_winner?(face, edge, face_ids)
      return true unless face_ids && face_ids.length > 1
      rivals = edge.faces.select do |g|
        g != face && face.normal.dot(g.normal).abs <= 0.99 && face_ids.include?(g.entityID)
      end
      if rivals.empty?
        ep0 = edge.vertices[0].position
        ep1 = edge.vertices[1].position
        rivals = nonplanar_neighbours(face, edge, ep0, ep1).select { |g| face_ids.include?(g.entityID) }
      end
      return true if rivals.empty?
      my_z = face.normal.z.abs
      rivals.all? do |g|
        gz = g.normal.z.abs
        if (my_z - gz).abs > 0.01
          my_z > gz                    # more top-facing wins → top course wraps the corner
        else
          fa = (face.area rescue TileCrafter.rescue_value("safe fallback", 0.0, $!)); ga = (g.area rescue TileCrafter.rescue_value("safe fallback", 0.0, $!))
          if (fa - ga).abs > 1.0e-6
            fa > ga                    # two walls → the longer/larger wall wraps
          else
            (entity_persistent_id(face) || face.entityID.to_i) >
              (entity_persistent_id(g) || g.entityID.to_i) # durable final tie-break
          end
        end
      end
    end
    private_class_method :overhang_winner?

    # A metal edge-trim bar along an external edge (p0..p1): tile-height but only a
    # few mm thick past the edge — the slim face of a real metal edge profile
    # (Schluter-style), not a chunky depth×depth block. Top flush with the tile
    # surface (up*depth), running down to the substrate, so it caps the exposed tile
    # edge. `up` = face normal, `out` = in-plane outward direction. Own group.
    def self.build_edge_trim(ents, p0, p1, up, out, depth, mat)
      return nil if p0.distance(p1) < 0.1.mm
      t    = depth.to_f
      w    = [[t * 0.25, 2.mm.to_f].max, 4.mm.to_f].min # visible profile face thickness
      u    = up.normalize;  topv = Geom::Vector3d.new(u.x * t, u.y * t, u.z * t)
      o    = out.normalize; outv = Geom::Vector3d.new(o.x * w, o.y * w, o.z * w)
      a0 = p0.offset(topv); b0 = a0.offset(outv); c0 = p0.offset(outv); d0 = p0
      a1 = p1.offset(topv); b1 = a1.offset(outv); c1 = p1.offset(outv); d1 = p1
      g  = ents.add_group
      e  = g.entities
      fs = []
      fs << e.add_face(a0, b0, c0, d0)   # end cap @ p0
      fs << e.add_face(a1, d1, c1, b1)   # end cap @ p1
      fs << e.add_face(a0, a1, b1, b0)   # top (flush with tile surface)
      fs << e.add_face(b0, b1, c1, c0)   # outer face
      fs << e.add_face(c0, c1, d1, d0)   # bottom
      fs << e.add_face(d0, d1, a1, a0)   # inner face (against the tile edge)
      faces = fs.compact.select { |face| face && (face.valid? rescue TileCrafter.rescue_value("edge trim face validity", false, $!)) }
      if faces.length != 6
        (g.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))            # incomplete bar — don't leave an orphan group
        return nil
      end
      faces.each { |face| face.material = mat; face.back_material = mat }
      g
    rescue StandardError => e
      TileCrafter.log_error("build_edge_trim", e)
      (g.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(g) && g
      nil
    end

    # Inset a convex polygon inward by `d` on every edge (builds the grout gap into the
    # cell, exactly like the stone generators). Auto-orients, so CW or CCW both work.
    def self.inset_convex(poly, d)
      return poly if d <= 1.0e-9 || poly.length < 3
      sa = 0.0; n = poly.length
      n.times { |i| a = poly[i]; b = poly[(i + 1) % n]; sa += a[0] * b[1] - b[0] * a[1] }
      sgn = sa >= 0.0 ? 1.0 : -1.0 # CCW → outward normal (ey,-ex); CW → flip
      out = poly
      n.times do |i|
        a = poly[i]; b = poly[(i + 1) % n]
        ex = b[0] - a[0]; ey = b[1] - a[1]
        len = Math.hypot(ex, ey)
        next if len < 1.0e-9
        nx = (ey / len) * sgn; ny = (-ex / len) * sgn # outward unit normal
        out = clip_halfplane(out, nx, ny, nx * a[0] + ny * a[1] - d)
        return [] if out.length < 3
      end
      out
    end
    private_class_method :inset_convex

    # Conservative maximum uniform inset for a convex polygon. The average of a
    # convex polygon's vertices is inside it; keeping that point inside every shifted
    # edge guarantees the inset ring remains non-empty, including for thin cut cells.
    def self.convex_inset_limit(poly, margin = 0.0)
      return 0.0 if poly.length < 3
      signed = 0.0
      cx = 0.0; cy = 0.0
      n = poly.length
      n.times do |i|
        a = poly[i]; b = poly[(i + 1) % n]
        signed += a[0] * b[1] - b[0] * a[1]
        cx += a[0]; cy += a[1]
      end
      return 0.0 if signed.abs < 1.0e-12
      cx /= n.to_f; cy /= n.to_f
      sgn = signed >= 0.0 ? 1.0 : -1.0
      limit = 1.0 / 0.0
      n.times do |i|
        a = poly[i]; b = poly[(i + 1) % n]
        ex = b[0] - a[0]; ey = b[1] - a[1]
        len = Math.hypot(ex, ey)
        return 0.0 if len < 1.0e-9
        nx = ey / len * sgn; ny = -ex / len * sgn
        distance = nx * a[0] + ny * a[1] - nx * cx - ny * cy
        limit = distance if distance < limit
      end
      [limit - margin.to_f, 0.0].max
    rescue StandardError => e
      TileCrafter.log_error("convex_inset_limit", e)
      0.0
    end
    private_class_method :convex_inset_limit

    # Outset a convex polygon OUTWARD by `d` on every edge (miter joins) — the
    # opposite of inset_convex, which works by clipping and therefore can only
    # shrink. Auto-orients (CW or CCW). Falls back to the original polygon on a
    # degenerate edge or a corner too sharp to miter.
    def self.outset_convex(poly, d)
      return poly if d.to_f <= 1.0e-9 || poly.length < 3

      distance = d.to_f
      n = poly.length
      signed_area = 0.0
      n.times do |i|
        a = poly[i]; b = poly[(i + 1) % n]
        signed_area += a[0].to_f * b[1].to_f - b[0].to_f * a[1].to_f
      end
      return poly if signed_area.abs < 1.0e-12

      # For a CCW polygon the right-hand normal is outward; reverse it for CW.
      sign = signed_area >= 0.0 ? 1.0 : -1.0
      lines = n.times.map do |i|
        a = poly[i]; b = poly[(i + 1) % n]
        ex = b[0].to_f - a[0].to_f
        ey = b[1].to_f - a[1].to_f
        length = Math.hypot(ex, ey)
        raise ArgumentError, "degenerate polygon edge" if length < 1.0e-9
        nx = ey / length * sign
        ny = -ex / length * sign
        # n·p = n·a + d is the edge translated outward by d.
        [a[0].to_f + nx * distance, a[1].to_f + ny * distance, ex, ey]
      end

      result = n.times.map do |i|
        previous = lines[(i - 1) % n]
        current = lines[i]
        ax, ay, adx, ady = previous
        bx, by, bdx, bdy = current
        denominator = adx * bdy - ady * bdx
        raise ArgumentError, "parallel polygon edges" if denominator.abs < 1.0e-9
        wx = bx - ax; wy = by - ay
        t = (wx * bdy - wy * bdx) / denominator
        point = [ax + t * adx, ay + t * ady]
        # A very sharp miter can explode far beyond the source face. Returning the
        # source polygon keeps the joint bed conservative instead of creating a spike.
        raise ArgumentError, "excessive polygon miter" if Math.hypot(point[0] - poly[i][0].to_f,
                                                                       point[1] - poly[i][1].to_f) > distance * 8.0
        point
      end
      result
    rescue StandardError => e
      TileCrafter.log_error("outset_convex", e)
      poly
    end
    private_class_method :outset_convex

    # Polygon tile patterns (chevron, pinwheel) → convex cells in the face frame, the
    # grout already inset. Driven by the tile size; the stone builder does the rest.
    def self.pattern_cells(minx, miny, maxx, maxy, type, s)
      case type.to_s
      when "chevron"         then chevron_cells(minx, miny, maxx, maxy, s)
      when "pinwheel"        then pinwheel_cells(minx, miny, maxx, maxy, s)
      when "tile_hexagon"    then hexagon_cells(minx, miny, maxx, maxy, s)
      when "tile_diamond"    then diamond_cells(minx, miny, maxx, maxy, s)
      when "tile_octagon"    then octagon_cells(minx, miny, maxx, maxy, s)
      when "tile_hopscotch"  then hopscotch_cells(minx, miny, maxx, maxy, s)
      when "tile_wood_plank" then wood_plank_cells(minx, miny, maxx, maxy, s)
      when "tile_versailles" then versailles_cells(minx, miny, maxx, maxy, s)
      when "tile_flemish"    then flemish_cells(minx, miny, maxx, maxy, s)
      when "tile_custom"     then custom_tile_cells(minx, miny, maxx, maxy, s)
      when "tile_roof"       then roof_cells(minx, miny, maxx, maxy, s)
      when "tile_shake"      then shake_cells(minx, miny, maxx, maxy, s)
      when "tile_slate"      then roof_cells(minx, miny, maxx, maxy, s)   # flat rectangular slate = staggered courses
      when "tile_fishscale"  then fishscale_cells(minx, miny, maxx, maxy, s)
      when "tile_barrel"     then barrel_cells(minx, miny, maxx, maxy, s)
      when "tile_diamondslate" then diamond_cells(minx, miny, maxx, maxy, s)
      when "tile_asphalt"    then asphalt_cells(minx, miny, maxx, maxy, s)
      when "tile_standing_seam" then seam_cells(minx, miny, maxx, maxy, s)
      when "tile_concrete"   then roof_cells(minx, miny, maxx, maxy, s)   # CPAC-style interlocking concrete = staggered courses
      when "tile_corrugated" then seam_cells(minx, miny, maxx, maxy, s)   # corrugated sheet = full-height columns, each swept as a low rib
      when "tile_roman"      then barrel_cells(minx, miny, maxx, maxy, s) # pan-and-roll: aligned coursed cells, build_roman adds the roll
      when "tile_arch_shingle" then shake_cells(minx, miny, maxx, maxy, s) # architectural asphalt = random-width laminated tabs
      when "tile_thatch"     then thatch_cells(minx, miny, maxx, maxy, s)
      when "tile_solar"      then solar_cells(minx, miny, maxx, maxy, s)
      when "tile_metal_tile" then barrel_cells(minx, miny, maxx, maxy, s) # pressed steel tile sheet = aligned modules, stepped courses
      else []
      end
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("pattern_cells", e)
      []
    end
    private_class_method :pattern_cells

    # Roof tiles: half-bond staggered courses running up the face (+y = up the slope).
    # Plain rectangular cells; the course tilt is applied per-piece in tile_stone_face
    # (each tile's DOWN-slope edge is raised so it reads as kicking over the course below).
    def self.roof_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      h  = [s[:tile_h].to_f, 20.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      pw = w + joint
      ph = lapped_roof_pitch(s)
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / ph).ceil + 2
      (-1).upto(row_count) do |r|
        y   = miny + r * ph
        off = r.odd? ? pw / 2.0 : 0.0
        k0  = -1; k1 = ((maxx - minx - off) / pw).ceil + 1
        k0.upto(k1) do |k|
          x    = minx + k * pw + off
          # `pw` is the complete pitch. Inset that one pitch cell once so the
          # resulting tile is w wide and the space between adjacent cells is one
          # joint, rather than shrinking the tile and then adding the joint again.
          # The buffered course becomes a short starter with its butt aligned to
          # the eave, rather than projecting a full tile through the front edge.
          butt = [y, miny].max
          cell = inset_convex([[x, butt], [x + pw, butt], [x + pw, y + h], [x, y + h]], joint / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :roof_cells

    # Cedar shakes: like roof_cells but the shingles in each course have IRREGULAR widths
    # (hand-split look) and a random per-course start, so vertical keyways never line up.
    # tile_w = nominal shake width, tile_h = full piece length.
    def self.shake_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      h  = [s[:tile_h].to_f, 20.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      ph = lapped_roof_pitch(s)
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / ph).ceil + 2
      seed = s.fetch(:stone_seed, 0).to_i
      (-1).upto(row_count) do |row|
        y   = miny + row * ph
        rng = Random.new((((row * 2_654_435_761) ^ seed) + 987_654_321) & 0x7fffffff)
        x   = minx - w - rng.rand * w        # random course start
        while x < maxx + w
          cw   = w * (0.6 + rng.rand * 0.7)  # irregular shake width 0.6..1.3 × nominal
          # x advances by the complete pitch, so inset a cw+joint rectangle once;
          # using cw as the raw width made the visible gap 2*joint.
          butt = [y, miny].max
          cell = inset_convex([[x, butt], [x + cw + joint, butt],
                               [x + cw + joint, y + h], [x, y + h]], joint / 2.0)
          cells << cell if cell.length >= 3
          x += cw + joint
        end
      end
      cells
    end
    private_class_method :shake_cells

    # Bundled thatch courses: deep overlapping, irregular tapered bundles with a
    # ragged exposed edge. Still convex polygons, so the normal clipping/build path
    # remains fast and robust on openings and hips.
    def self.thatch_cells(minx, miny, maxx, maxy, s)
      w = [s[:tile_w].to_f, 60.mm.to_f].max
      h = [s[:tile_h].to_f, 120.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      exposure = [h * 0.38 + joint, 35.mm.to_f].max
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / exposure).ceil + 2
      (-2).upto(row_count) do |r|
        rng = Random.new(((r * 2_654_435_761) ^ s.fetch(:stone_seed, 0).to_i ^ 0x74a7c4) & 0x7fffffff)
        y = miny + r * exposure
        x = minx - w - rng.rand * w
        while x < maxx + w
          cw = w * (0.62 + rng.rand * 0.85)
          rag = (rng.rand - 0.5) * h * 0.10
          taper = cw * (rng.rand - 0.5) * 0.16
          # Keep the raw bundle at the complete pitch width, then apply one
          # uniform joint inset. The old cw-wide raw polygon plus the pitch joint
          # left a second joint-sized strip at every bundle boundary.
          pitch_w = cw + joint
          raw = [[x, y + rag], [x + pitch_w, y - rag * 0.45],
                 [x + pitch_w - taper, y + h], [x + taper, y + h]]
          cell = inset_convex(raw, joint / 2.0)
          cells << cell if poly_area2d(cell) > (5.mm.to_f**2)
          x += cw + joint
        end
      end
      cells
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("thatch_cells", e)
      []
    end
    private_class_method :thatch_cells

    # Fish-scale / scalloped shingles: rectangular top, ROUNDED bottom (the exposed,
    # down-slope edge), laid in half-offset courses so the scallops nest. The sampled
    # arc is kept as the outline, then reduced to its convex support before the shared
    # clipping/bevel path. That preserves the rounded edge instead of reducing it to a
    # five-point concave polygon, while keeping every cell valid for convex clipping.
    def self.fishscale_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      h  = [s[:tile_h].to_f, 20.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      pw = w + joint; ph = lapped_roof_pitch(s)
      r  = [pw / 2.0, ph * 0.9, h * 0.9].min        # keep the round inside the course and tile body
      seg = 8
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / ph).ceil + 2
      (-1).upto(row_count) do |ri|
        y   = miny + ri * ph
        off = ri.odd? ? pw / 2.0 : 0.0
        k0  = -1; k1 = ((maxx - minx - off) / pw).ceil + 1
        k0.upto(k1) do |k|
          x  = minx + k * pw + off
          cx = x + pw / 2.0
          poly = []
          # rounded bottom arc, left→right (CCW like the rectangular generators)
          (0..seg).each do |t|
            a = Math::PI + (Math::PI * t / seg)       # PI..2PI
            poly << [cx + r * Math.cos(a), (y + r) + r * Math.sin(a)]
          end
          poly << [x + pw, y + h] << [x, y + h]       # full tile continues beneath the course above
          # The rounded arc is convex, but joining it to a wider rectangular body can
          # create reflex shoulders. The shared cell path intentionally accepts convex
          # outlines only; its convex hull retains the sampled scallop and avoids the
          # old inset_convex pass amputating the arc at those shoulders.
          profile = convex_hull_2d(poly) || poly
          cell = inset_convex(profile, joint / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :fishscale_cells

    # Traditional Spanish / Mission barrel modules. Each module owns one convex cover
    # centred between two pan troughs. Courses overlap by roughly 28% of the tile length,
    # rather than leaving a horizontal grout strip between independent cylinders.
    # tile_w + grout = cover-to-cover module pitch; tile_h = actual tile length.
    def self.barrel_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      h  = [s[:tile_h].to_f, 20.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      pw = w + joint
      ph = [[h * 0.72, h - 90.mm.to_f].max, h * 0.84].min
      ph = [ph, 20.mm.to_f].max
      cells = cell_buffer("Pattern cells")
      # Begin at the eave-side bound so the first course has a real exposed butt;
      # the final course is naturally clipped at the ridge.
      r0 = 0; r1 = ((maxy - miny) / ph).ceil + 1
      k0 = -1; k1 = ((maxx - minx) / pw).ceil + 1
      r0.upto(r1) do |ri|
        y = miny + ri * ph
        k0.upto(k1) do |k|
          x = minx + k * pw
          cells << [[x, y], [x + pw, y], [x + pw, y + h], [x, y + h]]
        end
      end
      cells
    end
    private_class_method :barrel_cells

    # Asphalt 3-tab shingles: courses of TABS (tile_w = one tab) separated by a thin
    # keyway slit, each course offset by half a tab so the slits alternate — the classic
    # 3-tab look. The keyway (grout) is deliberately narrow; courses butt tight.
    def self.asphalt_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      h  = [s[:tile_h].to_f, 20.mm.to_f].max
      slit = [s[:grout].to_f, 0.0].max
      pw = w + slit; ph = lapped_roof_pitch(s)
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / ph).ceil + 2
      (-1).upto(row_count) do |r|
        y   = miny + r * ph
        off = r.odd? ? pw / 2.0 : 0.0
        k0  = -1; k1 = ((maxx - minx - off) / pw).ceil + 1
        k0.upto(k1) do |k|
          x    = minx + k * pw + off
          butt = [y, miny].max
          cell = inset_convex([[x, butt], [x + pw, butt], [x + pw, y + h], [x, y + h]], slit / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :asphalt_cells

    # Standing-seam metal: one long panel per column, running the full face height
    # (eave to ridge, no courses). tile_w = panel width; the gap between columns is
    # where the raised seam would stand. Panels are thin and dead flat.
    def self.seam_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 50.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      pw = w + joint
      cells = cell_buffer("Pattern cells")
      k0 = -1; k1 = ((maxx - minx) / pw).ceil + 1
      k0.upto(k1) do |k|
        x    = minx + k * pw
        cell = inset_convex([[x, miny], [x + pw, miny], [x + pw, maxy], [x, maxy]], joint / 2.0)
        cells << cell if cell.length >= 3
      end
      cells
    end
    private_class_method :seam_cells

    # Photovoltaic modules are aligned rigid rectangles with a consistent frame gap;
    # they do not use the overlapping barrel-tile course pitch.
    def self.solar_cells(minx, miny, maxx, maxy, s)
      w = [s[:tile_w].to_f, 300.mm.to_f].max
      h = [s[:tile_h].to_f, 300.mm.to_f].max
      gap = [[s[:grout].to_f, 8.mm.to_f].max, 40.mm.to_f].min
      pw = w + gap; ph = h + gap
      cells = cell_buffer("Pattern cells")
      i0 = -1; i1 = ((maxx - minx) / pw).ceil + 1
      j0 = -1; j1 = ((maxy - miny) / ph).ceil + 1
      j0.upto(j1) do |j|
        i0.upto(i1) do |i|
          x = minx + i * pw; y = miny + j * ph
          cells << [[x, y], [x + w, y], [x + w, y + h], [x, y + h]]
        end
      end
      cells
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("solar_cells", e)
      []
    end
    private_class_method :solar_cells

    # Flat-top* hexagon tiling (pointy-top: a vertex points up, flats left/right). tile_w =
    # flat-to-flat width. Offset rows, grout pre-inset. Cells are convex → build_stone box.
    def self.hexagon_cells(minx, miny, maxx, maxy, s)
      w  = [s[:tile_w].to_f, 20.mm.to_f].max
      r  = w / Math.sqrt(3.0)            # circumradius = side
      hw = w / 2.0                       # = r*sqrt(3)/2
      pw = w                             # column pitch
      ph = 1.5 * r                       # row pitch
      joint = [s[:grout].to_f, 0.0].max
      cells = cell_buffer("Pattern cells")
      j0 = -2; j1 = ((maxy - miny) / ph).ceil + 2
      i0 = -2; i1 = ((maxx - minx) / pw).ceil + 2
      j0.upto(j1) do |j|
        cy = miny + j * ph
        shift = j.odd? ? pw / 2.0 : 0.0
        i0.upto(i1) do |i|
          cx = minx + i * pw + shift
          poly = [[cx + hw, cy + r / 2.0], [cx, cy + r], [cx - hw, cy + r / 2.0],
                  [cx - hw, cy - r / 2.0], [cx, cy - r], [cx + hw, cy - r / 2.0]]
          cell = inset_convex(poly, joint / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :hexagon_cells

    # 45°-rotated squares (diamonds), edge-to-edge. tile_w = square side.
    def self.diamond_cells(minx, miny, maxx, maxy, s)
      side = [s[:tile_w].to_f, 20.mm.to_f].max
      h    = side / Math.sqrt(2.0)       # half-diagonal
      p2   = 2.0 * h
      joint = [s[:grout].to_f, 0.0].max
      cells = cell_buffer("Pattern cells")
      j0 = -2; j1 = ((maxy - miny) / h).ceil + 2
      i0 = -2; i1 = ((maxx - minx) / p2).ceil + 2
      j0.upto(j1) do |j|
        cy = miny + j * h
        xshift = j.odd? ? h : 0.0
        i0.upto(i1) do |i|
          cx = minx + i * p2 + xshift
          poly = [[cx + h, cy], [cx, cy + h], [cx - h, cy], [cx, cy - h]]
          cell = inset_convex(poly, joint / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :diamond_cells

    # Octagon-and-dot (4.8.8): octagons on a square lattice, a small 45° dot square filling
    # each gap. tile_w = octagon flat-to-flat F.
    def self.octagon_cells(minx, miny, maxx, maxy, s)
      f = [s[:tile_w].to_f, 30.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      a  = f / (1.0 + Math.sqrt(2.0))    # octagon side
      ha = a / 2.0; hf = f / 2.0
      p  = f                             # octagons abut; the joint comes from the per-cell inset only
      dh = (f - a) / 2.0                 # dot half-diagonal (fills the gap exactly)
      cells = cell_buffer("Pattern cells")
      i0 = -1; i1 = ((maxx - minx) / p).ceil + 1
      j0 = -1; j1 = ((maxy - miny) / p).ceil + 1
      j0.upto(j1) do |j|
        cy = miny + j * p
        i0.upto(i1) do |i|
          cx = minx + i * p
          oct = [[cx - ha, cy - hf], [cx + ha, cy - hf], [cx + hf, cy - ha], [cx + hf, cy + ha],
                 [cx + ha, cy + hf], [cx - ha, cy + hf], [cx - hf, cy + ha], [cx - hf, cy - ha]]
          c1 = inset_convex(oct, joint / 2.0)
          cells << c1 if c1.length >= 3
          gx = cx + p / 2.0; gy = cy + p / 2.0
          dot = [[gx + dh, gy], [gx, gy + dh], [gx - dh, gy], [gx, gy - dh]]
          c2 = inset_convex(dot, joint / 2.0)
          cells << c2 if c2.length >= 3
        end
      end
      cells
    end
    private_class_method :octagon_cells

    # Hopscotch / two-square Pythagorean tiling. tile_w = large square; tile_h = small
    # square (falls back to half the large when unset/too close). Orthogonal lattice
    # u=(a,b), v=(-b,a); large + small square per lattice point.
    def self.hopscotch_cells(minx, miny, maxx, maxy, s)
      a = [s[:tile_w].to_f, 30.mm.to_f].max
      b = s[:tile_h].to_f
      b = a * 0.5 if b >= a * 0.95 || b < a * 0.2
      joint = [s[:grout].to_f, 0.0].max
      mag2 = a * a + b * b
      width = maxx - minx
      height = maxy - miny
      corners = [[0.0, 0.0], [width, 0.0], [width, height], [0.0, height]]
      isc = corners.map { |c| (c[0] * a + c[1] * b) / mag2 }
      jsc = corners.map { |c| (-c[0] * b + c[1] * a) / mag2 }
      i0 = isc.min.floor - 1; i1 = isc.max.ceil + 1
      j0 = jsc.min.floor - 1; j1 = jsc.max.ceil + 1
      cells = cell_buffer("Pattern cells")
      i0.upto(i1) do |i|
        j0.upto(j1) do |j|
          bx = minx + i * a - j * b; by = miny + i * b + j * a
          lg = inset_convex([[bx, by], [bx + a, by], [bx + a, by + a], [bx, by + a]], joint / 2.0)
          cells << lg if lg.length >= 3
          sx = bx + a; sy = by
          sm = inset_convex([[sx, sy], [sx + b, sy], [sx + b, sy + b], [sx, sy + b]], joint / 2.0)
          cells << sm if sm.length >= 3
        end
      end
      cells
    end
    private_class_method :hopscotch_cells

    # Versailles / French pattern. The real kit uses four coordinated sizes:
    # 1×1, 1×2, 2×2 and 2×3 modules (commonly 8×8, 8×16, 16×16, 16×24).
    # This 12-piece motif covers exactly a 6×6 repeat and wraps across its
    # staggered edges without overlaps or four-way joint intersections.
    def self.versailles_cells(minx, miny, maxx, maxy, s)
      base  = [s[:tile_w].to_f, 20.mm.to_f].max
      joint = [[s[:grout].to_f, 0.0].max, base * 0.2].min
      p     = base + joint
      step  = 6.0 * p
      motif = [
        [0, 0, 2, 2], [2, 1, 4, 3], [4, 1, 6, 4],
        [0, 2, 1, 4], [1, 2, 2, 3], [1, 3, 3, 5],
        [3, 3, 4, 4], [3, 4, 5, 5], [5, 4, 7, 6],
        [1, 5, 2, 6], [2, 5, 5, 7], [5, 6, 6, 7]
      ].freeze
      cells = cell_buffer("Pattern cells")
      i0 = -2; i1 = ((maxx - minx) / step).ceil + 2
      j0 = -2; j1 = ((maxy - miny) / step).ceil + 2
      i0.upto(i1) do |i|
        ox = minx + i * step
        j0.upto(j1) do |j|
          oy = miny + j * step
          motif.each do |x0, y0, x1, y1|
            poly = [[ox + x0 * p, oy + y0 * p], [ox + x1 * p, oy + y0 * p],
                    [ox + x1 * p, oy + y1 * p], [ox + x0 * p, oy + y1 * p]]
            cell = inset_convex(poly, joint / 2.0)
            cells << cell if cell.length >= 3
          end
        end
      end
      cells
    end
    private_class_method :versailles_cells

    # True Flemish bond: each course alternates one header and one stretcher.
    # The next course shifts by half the repeat, centring every header over the
    # stretcher below. A 215 mm stretcher with a 10 mm joint derives a standard
    # 102.5 mm exposed header face from the coordinated masonry dimensions.
    def self.flemish_cells(minx, miny, maxx, maxy, s)
      stretcher = [s[:tile_w].to_f, 40.mm.to_f].max
      height    = [s[:tile_h].to_f, 20.mm.to_f].max
      joint     = [[s[:grout].to_f, 0.0].max, [stretcher, height].min * 0.35].min
      q         = (stretcher + joint) / 2.0
      course    = height + joint
      repeat_x  = 3.0 * q
      cells     = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / course).ceil + 2
      (-1).upto(row_count) do |row|
        y0 = miny + row * course
        phase = row.odd? ? 1.5 * q : 0.0
        k0 = -1
        k1 = ((maxx - minx - phase) / repeat_x).ceil + 1
        k0.upto(k1) do |k|
          x0 = minx + phase + k * repeat_x
          [[x0, x0 + q], [x0 + q, x0 + 3.0 * q]].each do |xa, xb|
            poly = [[xa, y0], [xb, y0], [xb, y0 + course], [xa, y0 + course]]
            cell = inset_convex(poly, joint / 2.0)
            cells << cell if cell.length >= 3
          end
        end
      end
      cells
    end
    private_class_method :flemish_cells

    # User-defined tile: the shape, row stagger and interlock come from the
    # custom_tile Hash (support/custom_tile.rb); tile_w/tile_h give the real tile size
    # and the grout gap is the clear distance kept between every pair of neighbours.
    def self.custom_tile_cells(minx, miny, maxx, maxy, s)
      definition = CustomTile.normalize(s[:custom_tile])
      w = [s[:tile_w].to_f, 5.mm.to_f].max
      h = [s[:tile_h].to_f, 5.mm.to_f].max
      cells = cell_buffer("Pattern cells")
      CustomTile.cells(definition, minx, miny, maxx, maxy, w, h, [s[:grout].to_f, 0.0].max,
                       s.fetch(:offset_ratio, 0.0).to_f, cells)
    end
    private_class_method :custom_tile_cells

    # Reads the outline of ONE selected face as a custom tile: the face's real width
    # and height become the tile size, its shape is stored as a 0..1 outline. The
    # outline is measured in the face's own plane with "up" taken from the model's Z
    # (or Y for a face lying flat), so a tile drawn on a wall or on the ground reads
    # the same way up. The tile engine lays convex cells, so a concave outline is
    # reduced to its convex hull and `concave` says so.
    def self.capture_custom_tile(model, current)
      faces = model.selection.grep(Sketchup::Face)
      return { error: "Select the face that is shaped like one tile, then press Use selected face." } if faces.empty?
      return { error: "Select just one face: the outline of a single tile." } if faces.length > 1

      face = faces.first
      normal = face.normal
      across = if normal.z.abs > 0.999
                 Geom::Vector3d.new(1, 0, 0)
               else
                 Geom::Vector3d.new(0, 0, 1).cross(normal).normalize
               end
      up = normal.cross(across).normalize
      flat = face.outer_loop.vertices.map do |vertex|
        position = vertex.position
        [position.x * across.x + position.y * across.y + position.z * across.z,
         position.x * up.x + position.y * up.y + position.z * up.z]
      end
      min_u = flat.map(&:first).min
      max_u = flat.map(&:first).max
      min_v = flat.map(&:last).min
      max_v = flat.map(&:last).max
      width = max_u - min_u
      height = max_v - min_v
      if width < 1.mm.to_f || height < 1.mm.to_f
        return { error: "That face is too small to use as a tile." }
      end

      unit = flat.map { |u, v| [(u - min_u) / width, (v - min_v) / height] }
      hull = CustomTile.convex_hull(unit) || []
      return { error: "That face has no usable outline." } if hull.length < 3

      # Judged by area before thinning: extra vertices along a straight edge, or a fine
      # circle, are still convex; only a notch makes the hull larger than the face.
      shoelace = lambda do |loop_points|
        loop_points.each_index.inject(0.0) do |total, i|
          a = loop_points[i]
          b = loop_points[(i + 1) % loop_points.length]
          total + a[0] * b[1] - b[0] * a[1]
        end.abs / 2.0
      end
      concave = shoelace.call(hull) > shoelace.call(unit) * 1.001
      if hull.length > CustomTile::POINT_LIMIT
        count = hull.length
        hull = (0...CustomTile::POINT_LIMIT).map { |i| hull[(i * count / CustomTile::POINT_LIMIT.to_f).floor] }
      end
      definition = CustomTile.normalize(CustomTile.normalize(current).merge(shape: "polygon", points: hull))
      { definition: definition, width: width, height: height, concave: concave }
    rescue StandardError => e
      TileCrafter.log_error("capture_custom_tile", e)
      { error: "Could not read that face: #{e.message}" }
    end
    private_class_method :capture_custom_tile

    # Wood plank: long rectangles in courses with a seeded random per-row stagger.
    # tile_w = plank length, tile_h = plank width; stone_seed re-rolls the stagger.
    def self.wood_plank_cells(minx, miny, maxx, maxy, s)
      l    = [s[:tile_w].to_f, 50.mm.to_f].max
      wd   = [s[:tile_h].to_f, 20.mm.to_f].max
      g    = [s[:grout].to_f, 0.0].max
      seed = s.fetch(:stone_seed, 0).to_i
      # Plank course stagger. offset_ratio 0 → the natural RANDOM offset per row (the default
      # wood-floor look); >0 → a regular cumulative bond (½ = running, ⅓ = third), shifting
      # each successive course by that fraction of the plank pitch.
      bond  = [[s.fetch(:offset_ratio, 0.0).to_f, 0.0].max, 1.0].min
      pitch = l + g
      ph    = wd + g
      cells = cell_buffer("Pattern cells")
      row_count = ((maxy - miny) / ph).ceil + 2
      prev_off = nil
      0.upto(row_count) do |row|
        j = row - 1
        y = miny + j * ph
        xoff = if bond > 0.0
                 (row * bond * pitch) % pitch
               else
                 # Random offsets, but NEVER near the previous row's — two butt joints
                 # within ~15% of a plank of each other form the "H-joint" no floor
                 # installer allows. Re-roll (deterministically) until clear.
                 rng = Random.new(((row * 2_654_435_761) ^ seed) & 0x7fffffff)
                 o = rng.rand * 0.33 * l
                 if prev_off
                   guard = 0
                   while (o - prev_off).abs < 0.15 * l && guard < 8
                     o = rng.rand * 0.33 * l
                     guard += 1
                   end
                   o = (prev_off + 0.165 * l) % (0.33 * l) if (o - prev_off).abs < 0.15 * l
                 end
                 o
               end
        prev_off = xoff
        x = minx - xoff - l
        while x < maxx + l
          # Cell spans the full pitch (plank + joint); one g/2 inset per side leaves
          # a plank of l x wd with a single joint g between neighbours.
          xr = x + l + g
          cell = inset_convex([[x, y], [xr, y], [xr, y + wd + g], [x, y + wd + g]], g / 2.0)
          cells << cell if cell.length >= 3
          x = xr
        end
      end
      cells
    end
    private_class_method :wood_plank_cells

    # True chevron: planks with VERTICAL left/right edges and 45° slanted top/bottom, so
    # mirrored columns meet flush along vertical seams in a continuous V (unlike
    # herringbone's interlock). `tile_w` = arm width (horizontal half-period), `tile_h`
    # = course height.
    def self.chevron_cells(minx, miny, maxx, maxy, s)
      aw    = [s[:tile_w].to_f, 20.mm.to_f].max
      vh    = [s[:tile_h].to_f, 20.mm.to_f].max
      joint = [s[:grout].to_f, 0.0].max
      cells = cell_buffer("Pattern cells")
      k0 = -1; k1 = ((maxx - minx) / aw).ceil + 1
      r0 = (-aw / vh).floor - 1; r1 = ((maxy - miny) / vh).ceil + 1
      k0.upto(k1) do |k|
        xk   = minx + k * aw; xk1 = xk + aw
        s_k  = k.even? ? 1.0 : -1.0
        boff = k.even? ? 0.0 : vh # the V: odd arms start one course higher
        r0.upto(r1) do |r|
          b    = miny + r * vh + boff
          poly = [[xk, b], [xk1, b + s_k * vh], [xk1, b + s_k * vh + vh], [xk, b + vh]]
          cell = inset_convex(poly, joint / 2.0)
          cells << cell if cell.length >= 3
        end
      end
      cells
    end
    private_class_method :chevron_cells

    # Pinwheel: a square 3b×3b block of four 2b×b bricks pinwheeled around a b×b centre
    # (b = tile_w/2; tile_h is unused so the block always closes).
    def self.pinwheel_cells(minx, miny, maxx, maxy, s)
      l     = [s[:tile_w].to_f, 40.mm.to_f].max
      b     = l / 2.0
      p     = 3.0 * b
      joint = [s[:grout].to_f, 0.0].max
      rects = [[0.0, 0.0, 2.0 * b, b], [2.0 * b, 0.0, 3.0 * b, 2.0 * b],
               [b, 2.0 * b, 3.0 * b, 3.0 * b], [0.0, b, b, 3.0 * b],
               [b, b, 2.0 * b, 2.0 * b]]
      cells = cell_buffer("Pattern cells")
      i0 = -1; i1 = ((maxx - minx) / p).ceil + 1
      j0 = -1; j1 = ((maxy - miny) / p).ceil + 1
      i0.upto(i1) do |i|
        ox = minx + i * p
        j0.upto(j1) do |j|
          oy = miny + j * p
          rects.each do |rx0, ry0, rx1, ry1|
            poly = [[ox + rx0, oy + ry0], [ox + rx1, oy + ry0], [ox + rx1, oy + ry1], [ox + rx0, oy + ry1]]
            cell = inset_convex(poly, joint / 2.0)
            cells << cell if cell.length >= 3
          end
        end
      end
      cells
    end
    private_class_method :pinwheel_cells

    # Wall-panel members → convex rectangles (CCW) in the face frame. Each becomes a proud
    # chamfered/bullnose box via build_stone (or a flat box). Coverage band (wainscot) is
    # applied here; openings are clipped downstream by tile_stone_face's face_tris.
    def self.panel_cells(minx, miny, maxx, maxy, type, s)
      cfg      = PANEL_TYPES[type] || PANEL_TYPES["panel_slat"]
      fullwall = s.fetch(:panel_fullwall, true) ? true : false
      wainscot = [s.fetch(:panel_wainscot_h, maxy - miny).to_f, 0.0].max
      # Wainscot height is measured up from the lower edge of the selected face.
      # Keep the band inside the face so a stale/oversized preference cannot create
      # geometry above the selected boundary.
      band_top = fullwall ? maxy : [[miny + wainscot, miny].max, maxy].min
      cap = s.fetch(:panel_cap, false) ? true : false
      cap_height = cap ? [s.fetch(:panel_member_w, cfg[:member]).to_f * 1.3, 60.mm.to_f].max : 0.0
      # The cap rail is an additional member. Reserve one slot in the shared
      # member buffer so enabling it cannot overflow a full 400-member wall.
      member_limit = PANEL_MEMBER_CAP - (cap ? 1 : 0)
      # Keep the last course below the cap's bottom edge. Appending a full-width
      # cap over a member that already reaches `band_top` creates coplanar tops
      # and a z-fight along the entire rail.
      member_band_top = [band_top - cap_height, miny].max
      member_cells = panel_linear_cells(minx, miny, maxx, member_band_top, type, cfg, s,
                                        cell_buffer("Panel members", member_limit))
      # Detach from the reserved member buffer before appending the optional cap;
      # otherwise its lower 399-member limit would reject the reserved 400th slot.
      cells = member_cells.to_a
      # Optional horizontal cap rail along the top edge of the panelled face.
      if cap
        y0 = member_band_top
        cells << [[minx, y0], [maxx, y0], [maxx, band_top], [minx, band_top]]
      end
      cells
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("panel_cells", e)
      []
    end
    private_class_method :panel_cells

    # Linear profiles: boards/slats/battens marching one axis (slat, shiplap, board&batten).
    def self.panel_linear_cells(minx, miny, maxx, maxy, type, cfg, s, cells = nil)
      cells ||= cell_buffer("Panel members", PANEL_MEMBER_CAP)
      member = [s.fetch(:panel_member_w, cfg[:member]).to_f, 5.mm.to_f].max
      orient = s.fetch(:panel_orient, cfg[:orient]).to_s
      seed   = s.fetch(:stone_seed, 0).to_i
      r2p    = lambda { |x1, y1, x2, y2| [[x1, y1], [x2, y1], [x2, y2], [x1, y2]] }
      pitch  = if type == "panel_shiplap"
                 member + [s.fetch(:panel_reveal, cfg.fetch(:reveal, 3.2.mm)).to_f, 0.0].max
               else
                 [s.fetch(:panel_pitch, cfg.fetch(:pitch, 60.mm)).to_f, member + 1.mm.to_f].max
               end
      planks = cfg[:planks] && (s.fetch(:panel_planks, true) ? true : false)
      if orient == "h"
        y = miny; row = 0
        while y < maxy - 1.mm.to_f
          yt = [y + member, maxy].min
          if planks
            rng = Random.new(((row * 2_654_435_761) ^ seed) & 0x7fffffff)
            xx  = minx - rng.rand * 1.2.m.to_f # stagger course start so butt-joints offset
            while xx < maxx - 1.mm.to_f
              pw = (0.9 + rng.rand * 1.5) * 1.m.to_f
              xr = xx + pw
              xr = maxx if xr > maxx - 80.mm.to_f # snap the last board to the edge — no sliver/gap
              x1 = [xx, minx].max; x2 = [xr, maxx].min
              cells << r2p.call(x1, y, x2, yt) if (x2 - x1) > 1.mm.to_f # keep edge boards (no drop)
              xx = xr + 4.mm.to_f
            end
          else
            cells << r2p.call(minx, y, maxx, yt)
          end
          y += pitch; row += 1
        end
      else # vertical members
        x = minx
        col = 0
        while x < maxx - 1.mm.to_f
          xr = [x + member, maxx].min
          if planks
            rng = Random.new(((col * 2_654_435_761) ^ seed) & 0x7fffffff)
            yy = miny - rng.rand * 1.2.m.to_f
            while yy < maxy - 1.mm.to_f
              ph = (0.9 + rng.rand * 1.5) * 1.m.to_f
              yr = yy + ph
              yr = maxy if yr > maxy - 80.mm.to_f
              y1 = [yy, miny].max; y2 = [yr, maxy].min
              cells << r2p.call(x, y1, xr, y2) if (y2 - y1) > 1.mm.to_f
              yy = yr + 4.mm.to_f
            end
          else
            cells << r2p.call(x, miny, xr, maxy)
          end
          x += pitch; col += 1
        end
      end
      cells
    end
    private_class_method :panel_linear_cells

    # Half-plane clip: keep the part of `poly` where a*x + b*y <= c. Carves a Voronoi
    # cell out of a rectangle one perpendicular-bisector at a time.
    def self.clip_halfplane(poly, a, b, c)
      return [] if poly.empty?
      res = []; n = poly.length
      n.times do |i|
        p = poly[i]; q = poly[(i + 1) % n]
        dp = a * p[0] + b * p[1] - c
        dq = a * q[0] + b * q[1] - c
        res << p if dp <= 0.0
        if (dp <= 0.0) != (dq <= 0.0)
          t = dp / (dp - dq)
          res << [p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])]
        end
      end
      res
    end
    private_class_method :clip_halfplane

    # Sutherland–Hodgman clip of `subject` to a CONVEX, CCW `clip` polygon — the stone
    # equivalent of clip_to_rect, cutting a face triangle to the part inside one cell.
    def self.clip_poly_to_convex(subject, clip)
      out = subject
      n   = clip.length
      n.times do |i|
        a = clip[i]; b = clip[(i + 1) % n]
        ex = b[0] - a[0]; ey = b[1] - a[1]
        side = lambda { |p| ex * (p[1] - a[1]) - ey * (p[0] - a[0]) } # >= 0 → inside (CCW)
        m = out.length
        break if m.zero?
        res = []
        m.times do |k|
          p = out[(k - 1) % m]; q = out[k]
          dp = side.call(p); dq = side.call(q)
          if (dp >= 0.0) != (dq >= 0.0)
            t = dp / (dp - dq)
            res << [p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])]
          end
          res << q if dq >= 0.0
        end
        out = res
      end
      out
    end
    private_class_method :clip_poly_to_convex

    # Original face material, captured durably so the "original" scheme is idempotent
    # across re-runs (mirrors the inline logic in tile_face).
    def self.captured_original_material(face)
      stored = (face.get_attribute(PREF_KEY, "orig_mat", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      back_stored = (face.get_attribute(PREF_KEY, "orig_back_mat", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      if back_stored.nil?
        # First capture preserves a genuinely different back material. For legacy
        # faces that already have orig_mat but no back attribute, the original back
        # is unrecoverable after older builds painted both sides; retain their former
        # front-material fallback instead of capturing our grout as the "original".
        back_name = if stored.nil?
                      back_mat = face.back_material
                      back_mat ? back_mat.name : ""
                    else
                      stored.to_s
                    end
        (face.set_attribute(PREF_KEY, "orig_back_mat", back_name) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      end
      if stored.nil?
        om = face.material
        (face.set_attribute(PREF_KEY, "orig_mat", (om ? om.name : "")) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        om
      elsif stored.to_s.empty?
        nil
      else
        m = (face.model.materials[stored] rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return m if m
        # The captured material was purged/renamed: re-capture from the face's CURRENT
        # material (unless it's our own grout, which would lock in grey) and re-tag.
        cur = face.material
        cur = nil if cur && (cur.display_name.to_s.start_with?("Grout_HZ") rescue TileCrafter.rescue_value("safe fallback", false, $!))
        (face.set_attribute(PREF_KEY, "orig_mat", (cur ? cur.name : "")) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        cur
      end
    end
    private_class_method :captured_original_material

    # Put a face's captured original material back (used when a face was grout-painted but
    # produced no tiles, so it isn't left permanently grey). No-op if never captured.
    def self.restore_face_material(face)
      return unless face && (face.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      stored = (face.get_attribute(PREF_KEY, "orig_mat", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      back_stored = (face.get_attribute(PREF_KEY, "orig_back_mat", nil) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      return if stored.nil? && back_stored.nil?
      # Older batches only stored orig_mat and intentionally fall back to that value
      # for both sides; new batches restore front and back independently.
      back_stored = stored if back_stored.nil?
      front_mat = stored.nil? || stored.to_s.empty? ? nil : (face.model.materials[stored] rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      back_mat  = back_stored.nil? || back_stored.to_s.empty? ? nil : (face.model.materials[back_stored] rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      face.material = front_mat
      face.back_material = back_mat
    rescue StandardError => e
      # best-effort: a single failed entity / API call must not abort the operation
      TileCrafter.log_error("restore_face_material", e)
    end
    private_class_method :restore_face_material

    # Once no generated batch owns a source face, its captured baseline must not
    # outlive cleanup: a later user repaint becomes the new Original-scheme baseline.
    def self.clear_original_material_metadata(face)
      return unless face && (face.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!))
      ["orig_mat", "orig_back_mat"].each do |key|
        if face.respond_to?(:delete_attribute)
          face.delete_attribute(PREF_KEY, key)
        elsif face.respond_to?(:set_attribute)
          # SketchUp versions without Entity#delete_attribute remove a value when
          # it is overwritten with nil.  Keep this compatibility path quiet on
          # lightweight test/dummy entities that expose neither API.
          face.set_attribute(PREF_KEY, key, nil)
        end
      end
    rescue StandardError => e
      # best-effort: metadata cleanup must not abort the enclosing model operation
      TileCrafter.log_error("clear_original_material_metadata", e)
    end
    private_class_method :clear_original_material_metadata

    # Build the stone cell polygons (2-D, face frame) for a bbox + stone type.
    def self.stone_cells(minx, miny, maxx, maxy, type, s, over_nx = 0.0, over_px = 0.0, over_ny = 0.0, over_py = 0.0)
      cfg    = STONE_TYPES[type] || STONE_TYPES["stone_coursed_rubble"]
      scale  = s.fetch(:stone_scale, 250.mm).to_f * cfg.fetch(:size_mult, 1.0)
      scale  = 20.mm.to_f if scale < 20.mm.to_f
      joint  = s[:grout].to_f * cfg.fetch(:joint_mult, 1.0)
      # Voronoi masonry needs a visible mortar line: mosaic's 0.4 joint_mult with the
      # default grout gives sub-mm joints that vanish at viewing distance.
      joint  = [joint, 3.mm.to_f].max if cfg[:engine] != :rect && cfg[:engine] != :brick
      jitter = [[s.fetch(:stone_jitter, 0.6).to_f, 0.0].max, 1.0].min
      # Use only the explicit seed so identical face shapes keep identical coursing
      # when moved to a different model origin.
      seed   = s.fetch(:stone_seed, 0).to_i & 0x7fffffff
      case cfg[:engine]
      when :rect  then stone_rect_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed, over_nx, over_px, over_ny, over_py)
      when :brick then stone_brick_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed, over_nx, over_px, over_ny, over_py)
      else             stone_voronoi_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed)
      end
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("stone_cells", e)
      []
    end
    private_class_method :stone_cells

    # Voronoi stones: jittered grid of seeds; each cell = a big rect clipped by the
    # perpendicular bisector to every nearby seed, inset by joint/2 so the mortar gap
    # is built straight into the cell.
    def self.stone_voronoi_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed)
      rng  = Random.new(seed)
      pad  = scale
      width = maxx - minx
      height = maxy - miny
      gx0 = -1; gx1 = (width / scale).ceil
      gy0 = -1; gy1 = (height / scale).ceil
      band = cfg[:band] ? 0.22 : 1.0 # coursed → little vertical jitter (rough rows)
      # Real rubble mixes SIZES: occasionally skip a seed (its neighbours grow into the
      # gap → a double-size stone) or drop a second seed nearby (→ a pair of small
      # snecks). One-seed-per-cell yields the uniform stone size that reads generated.
      p_skip = cfg[:mix] ? 0.18 : 0.10
      seeds = cell_buffer("Stone seeds", CELL_CAP)
      gy0.upto(gy1) do |gy|
        gx0.upto(gx1) do |gx|
          r_mix = rng.rand
          cx = minx + (gx + 0.5) * scale + (rng.rand - 0.5) * scale * jitter
          cy = miny + (gy + 0.5) * scale + (rng.rand - 0.5) * scale * jitter * band
          next if r_mix < p_skip
          seeds << [cx, cy]
          if r_mix > 1.0 - 0.12
            ang = rng.rand * Math::PI * 2.0
            seeds << [cx + Math.cos(ang) * scale * 0.35, cy + Math.sin(ang) * scale * 0.35 * band]
          end
        end
      end
      # Spatial hash: Voronoi neighbours are local, so bucket the seeds by grid cell
      # and only test seeds within reach. Turns the O(N^2) all-pairs clip into O(N*k).
      buckets = {}
      bkey = lambda { |x, y| [(x / scale).floor, (y / scale).floor] }
      seeds.each { |q| (buckets[bkey.call(q[0], q[1])] ||= []) << q }
      reach = 3 # bucket radius that fully covers the `near` cut-off (2.2*scale)
      minp  = 4.mm.to_f * 4.mm.to_f
      near  = (2.2 * scale) * (2.2 * scale)
      # Straight bisector edges meeting in clean 3-way junctions are the Voronoi
      # fingerprint — real rubble edges WANDER. Bend each long edge at its midpoint by
      # a small deterministic amount. The bend is always OUTWARD from the cell: an
      # inward midpoint would make the polygon concave, while clip_poly_to_convex and
      # build_stone intentionally require convex cells. Amplitude ≤ joint*0.35 per
      # side, so even when the two sides of a joint bend toward each other ≥30% of the
      # mortar gap survives (slight width variation along a joint is realistic).
      wavy = lambda do |poly|
        signed = 0.0
        poly.each_with_index do |a, i|
          b = poly[(i + 1) % poly.length]
          signed += a[0] * b[1] - b[0] * a[1]
        end
        winding = signed >= 0.0 ? 1.0 : -1.0
        out = []
        n = poly.length
        n.times do |i|
          a = poly[i]; b = poly[(i + 1) % n]
          out << a
          ex = b[0] - a[0]; ey = b[1] - a[1]
          elen = Math.sqrt(ex * ex + ey * ey)
          next if elen < scale * 0.35
          mx = (a[0] + b[0]) / 2.0; my = (a[1] + b[1]) / 2.0
          h  = (((((mx - minx) * 7.0).to_i * 73_856_093) ^
                 (((my - miny) * 7.0).to_i * 19_349_663) ^ seed) & 0x7fffffff)
          amp = [joint * 0.35, 2.mm.to_f, elen * 0.04].min
          d   = ((h % 1001) / 1000.0) * amp
          # Right of a CCW edge (left of a CW edge) is the exterior.
          nx  = (ey / elen) * winding
          ny  = (-ex / elen) * winding
          out << [mx + nx * d, my + ny * d]
        end
        # A very acute Voronoi corner can still reject an otherwise tiny outward
        # perturbation. Keep the original convex cell in that rare case rather than
        # passing a concave outline to the convex clip/build path.
        convex = out.length >= 3 && out.each_with_index.all? do |a, i|
          b = out[(i + 1) % out.length]; c = out[(i + 2) % out.length]
          turn = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
          turn * winding >= -1.0e-9
        end
        convex ? out : poly
      end
      cells = cell_buffer("Stone cells", CELL_CAP)
      seeds.each do |p|
        px = p[0]; py = p[1]
        next if px < minx - pad || px > maxx + pad || py < miny - pad || py > maxy + pad
        clip_cell = lambda do |near2, rch|
          poly = [[minx - pad, miny - pad], [maxx + pad, miny - pad],
                  [maxx + pad, maxy + pad], [minx - pad, maxy + pad]]
          bx, by = bkey.call(px, py)
          (bx - rch).upto(bx + rch) do |ix|
            (by - rch).upto(by + rch) do |iy|
              bucket = buckets[[ix, iy]]
              next unless bucket
              bucket.each do |q|
                next if q.equal?(p)
                dx = q[0] - px; dy = q[1] - py
                d2 = dx * dx + dy * dy
                next if d2 < 1.0e-9 || d2 > near2
                len  = Math.sqrt(d2); nx = dx / len; ny = dy / len
                midx = (px + q[0]) / 2.0; midy = (py + q[1]) / 2.0
                poly = clip_halfplane(poly, nx, ny, nx * midx + ny * midy - joint / 2.0)
                return poly if poly.length < 3
              end
            end
          end
          poly
        end
        poly = clip_cell.call(near, reach)
        if poly.length >= 3
          # Overlap guard: the `near` cut-off only tests seeds within 2.2*scale. Around a
          # skipped-seed void a cell can grow PAST that radius, missing the bisector to the
          # stone facing it across the void — the two then overlap (stones on top of each
          # other). Any seed q can only cut this cell if |q-p| < 2*rmax, so when the cell
          # outgrew the cut-off, re-clip it once with the reach widened to its actual size.
          rmax2 = poly.map { |v| (v[0] - px)**2 + (v[1] - py)**2 }.max
          if rmax2 * 4.0 > near
            d = 2.0 * Math.sqrt(rmax2) + joint
            poly = clip_cell.call(d * d, (d / scale).ceil + 1)
          end
        end
        next unless poly.length >= 3 && poly_area2d(poly) >= minp
        poly = wavy.call(poly)
        cells << poly if poly.length >= 3
      end
      cells
    end
    private_class_method :stone_voronoi_cells

    # Ashlar/ledge stones: random-height courses, each split into random-width blocks,
    # staggered between courses; every block inset by joint/2.
    def self.stone_rect_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed, over_nx = 0.0, over_px = 0.0, over_ny = 0.0, over_py = 0.0)
      rng     = Random.new(seed)
      h0      = (cfg[:thin] ? scale * 0.45 : scale * 0.7)
      h0      = 30.mm.to_f if h0 < 30.mm.to_f
      hvar    = cfg.fetch(:hvar, 0.4) * jitter
      wvar    = cfg.fetch(:wvar, 0.5) * jitter
      stagger = cfg.fetch(:stagger, true)
      wmin    = 40.mm.to_f
      cells   = cell_buffer("Stone cells", CELL_CAP)
      # On a selected edge the boundary blocks fill the overhang skirt; their bbox clamp is
      # relaxed by the per-side overhang (0 elsewhere → unchanged). The bottom course (row 0)
      # drops to miny-over_ny so a selected bottom edge overhangs too.
      ytop = maxy + over_py
      y = miny; row = 0
      while y < ytop
        h  = h0 * (1.0 + hvar * (rng.rand * 2.0 - 1.0))
        h  = 20.mm.to_f if h < 20.mm.to_f
        yt = [y + h, ytop].min
        yb = (over_ny > 0.0 && y <= miny + 1.mm.to_f) ? (miny - over_ny) : y
        x  = minx - (stagger && row.odd? ? scale * 0.5 : 0.0)
        while x < maxx + over_px
          w   = (scale * 1.4) * (1.0 + wvar * (rng.rand * 2.0 - 1.0))
          w   = wmin if w < wmin
          xr  = [x + w, maxx + over_px].min
          cx1 = [x, minx - over_nx].max + joint / 2.0; cy1 = yb + joint / 2.0
          cx2 = xr - joint / 2.0;                      cy2 = yt - joint / 2.0
          cells << [[cx1, cy1], [cx2, cy1], [cx2, cy2], [cx1, cy2]] if cx2 - cx1 > 1.mm.to_f && cy2 - cy1 > 1.mm.to_f
          x += w
        end
        y = yt
        row += 1
      end
      cells
    end
    private_class_method :stone_rect_cells


    # Red-brick running bond with IMPERFECT (hand-laid) joints: uniform-ish bricks
    # (~215×65 mm UK standard, ~10 mm mortar), half-lap stagger — but every corner is
    # nudged a little so the mortar lines wander and vary in width instead of being a
    # perfect grid. Bricks stay convex quads, so they still take the edge bevel/round.
    def self.stone_brick_cells(minx, miny, maxx, maxy, scale, joint, jitter, cfg, seed, over_nx = 0.0, over_px = 0.0, over_ny = 0.0, over_py = 0.0)
      rng   = Random.new(seed)
      bh    = [scale, 10.mm.to_f].max                  # brick (course) height
      bw    = bh * cfg.fetch(:aspect, 3.3)             # brick length
      hj    = cfg.fetch(:hvar, 0.10) * jitter
      wj    = cfg.fetch(:wvar, 0.18) * jitter
      cj    = cfg.fetch(:corner_jitter, 0.45) * jitter * [joint * 0.5, 1.mm.to_f].max # corner wander (< joint/2)
      half  = joint / 2.0
      r     = lambda { rng.rand * 2.0 - 1.0 }
      cells = cell_buffer("Stone cells", CELL_CAP)
      # Boundary bricks fill the selected-edge overhang skirt; clamps relax by the per-side
      # overhang (0 elsewhere → unchanged). Bottom course (row 0) drops to miny-over_ny.
      ytop = maxy + over_py
      y = miny; row = 0
      while y < ytop
        h  = [bh * (1.0 + hj * r.call), 8.mm.to_f].max
        yt = [y + h, ytop].min
        yb = (over_ny > 0.0 && y <= miny + 1.mm.to_f) ? (miny - over_ny) : y
        x  = minx - bw * (row.odd? ? 0.5 : 0.0) - bw * 0.12 * jitter * rng.rand # half-lap + course wander
        while x < maxx + over_px
          w  = [bw * (1.0 + wj * r.call), 14.mm.to_f].max
          xr = x + w
          lx = [x, minx - over_nx].max; rx = [xr, maxx + over_px].min
          bl = [lx + half + cj * r.call, yb + half + cj * r.call]
          br = [rx - half + cj * r.call, yb + half + cj * r.call]
          tr = [rx - half + cj * r.call, yt - half + cj * r.call]
          tl = [lx + half + cj * r.call, yt - half + cj * r.call]
          cells << [bl, br, tr, tl] if (br[0] - bl[0]) > 4.mm.to_f && (tl[1] - bl[1]) > 4.mm.to_f
          x += w
        end
        y += h; row += 1
      end
      cells
    end
    private_class_method :stone_brick_cells

    # One beveled stone from a CONVEX cell polygon: straight walls up to the shoulder,
    # then a chamfer ring in to a miter-inset top — the stone analogue of build_tile's
    # eased edge. Returns false (after cleaning up) on a too-large bevel or a corner too
    # sharp to miter, so the caller can fall back to a flat stone.
    def self.add_polygon_faces(entities, points)
      face = (entities.add_face(points) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      return [face] if face
      return [] if points.nil? || points.length < 3

      made = []
      (1...(points.length - 1)).each do |i|
        tri = (entities.add_face(points[0], points[i], points[i + 1]) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        unless tri
          made.each { |f| (f.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) }
          return []
        end
        made << tri
      end
      made
    end
    private_class_method :add_polygon_faces

    # Physical detail limits, shared by the rectangular and polygon engines.
    # Layout alone cannot identify porcelain vs ceramic; both use the restrained
    # manufactured-tile family. User-selected zero relief/rounding stays zero.
    def self.surface_detail(layout, depth, short_span)
      d = [depth.to_f, 0.0].max
      span = [short_span.to_f, 0.0].max
      case layout.to_s
      when "stone_brick", "tile_flemish"
        radius, relief = 3.mm.to_f, 2.mm.to_f
      when "tile_wood_plank"
        radius, relief = 0.8.mm.to_f, 1.mm.to_f
      when "tile_jointed"
        radius, relief = 2.mm.to_f, 1.mm.to_f
      when "stone_cobble", "stone_fieldstone"
        radius, relief = span * 0.20, 8.mm.to_f
      else
        if STONE_TYPES.key?(layout.to_s)
          radius, relief = [span * 0.06, 12.mm.to_f].min, 4.mm.to_f
        elsif layout.to_s == "tile_versailles"
          radius, relief = 3.mm.to_f, 2.mm.to_f
        else
          radius, relief = 1.5.mm.to_f, 1.mm.to_f
        end
      end
      { radius: [radius, span * 0.20].min,
        relief: [relief, d * 0.35].min }
    end
    private_class_method :surface_detail

    def self.surface_joint_height(depth, fill, bevel)
      d = [depth.to_f, 0.0].max
      # Keep mortar below the shoulder even on thin stock / oversized bevels.
      [[d * [[fill.to_f, 0.0].max, 0.95].min,
        d - [bevel.to_f, 0.0].max - 0.3.mm.to_f].min, 0.0].max
    end
    private_class_method :surface_joint_height

    def self.build_stone(ents, poly, depth, bevel, to_world, mat, uv = nil, segments = 1, topz = nil,
                         soften: false, dome: 0.0, faceted: false, side_mat: nil, core_mat: nil, end_mat: nil)
      base_z = 0.5.mm.to_f
      d      = depth.to_f
      requested_bev = bevel.to_f
      n = poly.length
      return false if n < 3
      # A requested bevel still means "build this stone" even when the cell is too
      # narrow for a chamfer. In that case the safe result is a flat stone, not an
      # inverted/self-intersecting top shell.
      return false if requested_bev <= 0.0 && topz.nil?
      polygon_bevel_cap = convex_inset_limit(poly, 0.2.mm.to_f)
      bev    = [requested_bev, d - base_z - 0.3.mm.to_f, polygon_bevel_cap].min
      bev    = 0.0 if bev < 0.3.mm.to_f # below tolerance → no chamfer (but still build, for relief)
      # Per-vertex inward miter (only needed for the chamfer); reject corners too sharp
      # to miter so they fall back to a flat build.
      miter = Array.new(n, [0.0, 0.0])
      if bev > 0.0
        nrm = []
        signed = 0.0
        n.times do |i|
          a = poly[i]; b = poly[(i + 1) % n]
          signed += a[0] * b[1] - b[0] * a[1]
        end
        winding = signed >= 0.0 ? 1.0 : -1.0
        n.times do |i|
          a = poly[i]; b = poly[(i + 1) % n]
          ex = b[0] - a[0]; ey = b[1] - a[1]; l = Math.sqrt(ex * ex + ey * ey)
          return false if l < 1.0e-9
          nrm << [-(ey / l) * winding, (ex / l) * winding]
        end
        n.times do |i|
          np = nrm[(i - 1) % n]; nn = nrm[i]
          denom = 1.0 + np[0] * nn[0] + np[1] * nn[1]
          return false if denom < 0.2
          miter[i] = [(np[0] + nn[0]) / denom, (np[1] + nn[1]) / denom]
        end
      end
      # Per-vertex TOP height: a relief plane (tilt + lift) or flat `d`. The caller keeps
      # the plane at or above `d`, so the top face stays planar and the bevel still fits.
      # Sample the relief plane at the TOP-ring (inset) XY so the top stays exactly on the
      # plane (coplanar top face) and the rough-top boundary meets the bevel band with no seam.
      ti   = bev > 0.0 ? bev : 0.0
      tz   = (0...n).map { |i| topz ? topz.call(poly[i][0] + ti * miter[i][0], poly[i][1] + ti * miter[i][1]) : d }
      segs = bev > 0.0 ? [segments.to_i, 1].max : 0
      # Eased-edge profile rings as 3-D points; each vertex runs from its own shoulder
      # (tz-bev) up to its own top (tz), so a tilted/lifted top carries the bevel with it.
      rings =
        if segs.zero?
          [(0...n).map { |i| [poly[i][0], poly[i][1], tz[i]] }] # flat top, no chamfer
        else
          (0..segs).map do |k|
            th   = (Math::PI / 2.0) * k / segs
            ins  = bev * (1.0 - Math.cos(th))
            frac = Math.sin(th)
            (0...n).map { |i| [poly[i][0] + ins * miter[i][0], poly[i][1] + ins * miter[i][1], (tz[i] - bev) + bev * frac] }
          end
        end
      top_ring = rings[-1]
      return false if poly_area2d(top_ring) < (2.mm.to_f * 2.mm.to_f)
      l3    = lambda { |q, z| Geom::Point3d.new(q[0], q[1], z).transform(to_world) } # 2-D pt + z
      l3w   = lambda { |q| Geom::Point3d.new(q[0], q[1], q[2]).transform(to_world) }  # 3-D ring pt
      paint = lambda { |f| if f; f.material = mat; f.back_material = mat; end }
      side_mat ||= mat
      core_mat ||= side_mat
      short_span = [poly.map { |q| q[0] }.max - poly.map { |q| q[0] }.min,
                    poly.map { |q| q[1] }.max - poly.map { |q| q[1] }.min].min
      grp   = ents.add_group
      es    = grp.entities
      r0    = rings[0] # shoulder (or the top itself when there's no chamfer)
      n.times do |i| # straight side walls: base -> shoulder
        a = poly[i]; b = poly[(i + 1) % n]; sa = r0[i]; sb = r0[(i + 1) % n]
        side_faces = add_polygon_faces(es, [l3.call(a, base_z), l3.call(b, base_z), l3w.call(sb), l3w.call(sa)])
        edge_len = Math.hypot(b[0] - a[0], b[1] - a[1])
        wall_mat = (end_mat && edge_len <= short_span * 1.35) ? end_mat : side_mat
        side_faces.each { |sf| sf.material = wall_mat; sf.back_material = wall_mat }
      end
      (rings.length - 1).times do |k| # profile bands: ring k -> ring k+1
        o0 = rings[k]; o1 = rings[k + 1]
        n.times do |i|
          a = o0[i]; b = o0[(i + 1) % n]; ia = o1[i]; ib = o1[(i + 1) % n]
          band_faces = add_polygon_faces(es, [l3w.call(a), l3w.call(b), l3w.call(ib), l3w.call(ia)])
          edge_len = Math.hypot(b[0] - a[0], b[1] - a[1])
          wall_mat = (end_mat && edge_len <= short_span * 1.35) ? end_mat : side_mat
          band_faces.each { |f| f.material = wall_mat; f.back_material = wall_mat }
        end
      end
      uv_faces = []
      if dome.to_f > 0.3.mm.to_f
        # Domed top (cobbles/fieldstone): a flat — even tilted — top facet reads as cut
        # flagstone. Raise an inset ring by `dome` and cap it, softening only the dome's
        # own edges so it shades as one rounded surface while the walls stay crisp.
        dcx = top_ring.inject(0.0) { |a, q| a + q[0] } / n
        dcy = top_ring.inject(0.0) { |a, q| a + q[1] } / n
        # Irregular inner ring + faceted crown. A uniform inset ring with one planar cap
        # made every cobble look vacuum-inflated; deterministic per-vertex shifts read as
        # fractured stone without adding a dense displacement mesh.
        dr  = top_ring.each_with_index.map do |q, i|
          seedv = (((q[0] * 100.0).to_i * 73_856_093) ^ ((q[1] * 100.0).to_i * 19_349_663) ^ (i * 83_492_791)) & 0x7fffffff
          rr = Random.new(seedv)
          sc = 0.36 + rr.rand * 0.18
          [dcx + (q[0] - dcx) * sc, dcy + (q[1] - dcy) * sc, q[2] + dome.to_f * (0.68 + rr.rand * 0.34)]
        end
        dome_ids = []
        n.times do |i|
          a = top_ring[i]; b = top_ring[(i + 1) % n]; ia = dr[i]; ib = dr[(i + 1) % n]
          dome_faces = add_polygon_faces(es, [l3w.call(a), l3w.call(b), l3w.call(ib), l3w.call(ia)])
          dome_faces.each do |f|
            paint.call(f)
            dome_ids << f.entityID
            uv_faces << f
          end
        end
        cz = dr.inject(0.0) { |sum, q| sum + q[2] } / dr.length + dome.to_f * 0.16
        centre = [dcx + dome.to_f * 0.06, dcy - dome.to_f * 0.04, cz]
        topf = nil
        n.times do |i|
          tf = (es.add_face(l3w.call(dr[i]), l3w.call(dr[(i + 1) % n]), l3w.call(centre)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          paint.call(tf)
          if tf
            dome_ids << tf.entityID
            uv_faces << tf
          end
          topf ||= tf
        end
        es.grep(Sketchup::Edge).each do |e|
          fs = (e.faces rescue TileCrafter.rescue_value("safe fallback", [], $!))
          next unless fs.length == 2 && fs.all? { |ff| dome_ids.include?(ff.entityID) }
          (e.soft = true; e.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
        end
      elsif faceted && n >= 3
        cx = top_ring.inject(0.0) { |sum, q| sum + q[0] } / n
        cy = top_ring.inject(0.0) { |sum, q| sum + q[1] } / n
        cz = top_ring.inject(0.0) { |sum, q| sum + q[2] } / n + [[d * 0.025, 0.35.mm.to_f].max, 1.8.mm.to_f].min
        topf = nil
        n.times do |i|
          tf = (es.add_face(l3w.call(top_ring[i]), l3w.call(top_ring[(i + 1) % n]), l3w.call([cx, cy, cz])) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          paint.call(tf)
          uv_faces << tf if tf
          topf ||= tf
        end
      else
        top_faces = add_polygon_faces(es, top_ring.map { |q| l3w.call(q) })
        top_faces.each { |f| paint.call(f); uv_faces << f }
        topf = top_faces.first
      end
      bottom_faces = add_polygon_faces(es, poly.reverse.map { |q| l3.call(q, base_z) })
      bottom_faces.each { |bottom| bottom.material = core_mat; bottom.back_material = core_mat }
      if topf.nil?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) # erase! returns true — must not become this method's return value
        return false
      end
      # A domed/faceted crown consists of many non-coplanar faces. Give every
      # visible facet the same project-wide mapping instead of mapping only the
      # first triangle and leaving all others at SketchUp's per-face defaults.
      if uv
        uv_faces.each { |uf| (uf.position_material(mat, uv, true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if (uf.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
      end
      # Borrowed from the standalone Bevel tool (soften_interior_edges): with rounded plan
      # corners the vertical arc facets — and a bullnose top's bands — meet at shallow angles.
      # Soften+smooth those so the round shades as ONE smooth surface, while genuine sharp
      # corners (walls meeting at a large angle) and flat chamfers stay crisp. Only when asked.
      if soften
        es.grep(Sketchup::Edge).each do |e|
          next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
          ang = (e.faces[0].normal.angle_between(e.faces[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!))
          (e.soft = true; e.smooth = true) if ang < 0.6 # < ~34deg -> a facet of a round, not a real corner
        end
      end
      faces = es.grep(Sketchup::Face)
      edges = es.grep(Sketchup::Edge)
      unless faces.any? && edges.any? && edges.all? { |edge| edge.faces.length == 2 }
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_stone", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_stone

    # Clip the already face-trimmed fragments of one barrel module to a convex
    # profile band. Keeping the clipping in 2-D means hip, ridge, verge and opening
    # cuts retain the curved profile instead of falling back to a flat slab.
    def self.spanish_band_fragments(pieces, band)
      pieces.each_with_object([]) do |piece, fragments|
        fragment = (clip_poly_to_convex(piece, band) rescue TileCrafter.rescue_value("safe fallback", [], $!))
        fragment = dedupe_poly2d(fragment)
        fragments << fragment if fragment.length >= 3 && poly_area2d(fragment) >= MIN_GEOMETRY_AREA
      end
    end
    private_class_method :spanish_band_fragments

    # Add a curved/profiled patch as triangles. A tapered barrel is a ruled,
    # slightly twisted surface, so triangulation is intentional: SketchUp faces
    # remain planar while smoothing makes the facets shade as one fired-clay shell.
    def self.spanish_add_surface(entities, pieces, band, to_world, material, height_at)
      made = 0
      roof_normal = to_world.zaxis
      spanish_band_fragments(pieces, band).each do |fragment|
        anchor = fragment.first
        (1...(fragment.length - 1)).each do |index|
          triangle = [anchor, fragment[index], fragment[index + 1]].map do |x, y|
            Geom::Point3d.new(x, y, height_at.call(x, y)).transform(to_world)
          end
          face = (entities.add_face(triangle) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          next unless face

          # Face-mesh triangles are not guaranteed to arrive with one winding.
          # Normalize every shell patch toward the selected roof face; otherwise
          # adjacent normals oppose each other and SketchUp cannot smooth their
          # shared edge, which exposes every triangulation line.
          face.reverse! if face.normal.dot(roof_normal) < 0.0
          face.material = material
          face.back_material = material
          made += 1
        end
      end
      made
    end
    private_class_method :spanish_add_surface

    # Visible X intervals where a horizontal course-butt line crosses the clipped
    # module. These intervals let eave and course ends receive real clay thickness,
    # including partial tiles cut by hips and verges.
    def self.spanish_intervals_at_y(pieces, y_value, x_min, x_max)
      tolerance = 0.2.mm.to_f
      intervals = []
      pieces.each do |piece|
        crossings = []
        piece.length.times do |index|
          first = piece[index]
          second = piece[(index + 1) % piece.length]
          y1 = first[1]; y2 = second[1]
          if (y1 - y_value).abs <= tolerance && (y2 - y_value).abs <= tolerance
            crossings << first[0] << second[0]
          elsif (y1 <= y_value && y2 >= y_value) || (y2 <= y_value && y1 >= y_value)
            next if (y2 - y1).abs < 1.0e-9

            ratio = (y_value - y1) / (y2 - y1)
            crossings << first[0] + ((second[0] - first[0]) * ratio)
          end
        end
        next if crossings.length < 2

        left = [crossings.min, x_min].max
        right = [crossings.max, x_max].min
        intervals << [left, right] if right - left > tolerance
      end
      intervals.sort_by!(&:first)
      intervals.each_with_object([]) do |interval, merged|
        if merged.empty? || interval[0] > merged[-1][1] + tolerance
          merged << interval.dup
        else
          merged[-1][1] = [merged[-1][1], interval[1]].max
        end
      end
    end
    private_class_method :spanish_intervals_at_y

    def self.spanish_add_butt_faces(entities, pieces, x_min, x_max, y_value, shell,
                                    to_world, material, height_at)
      made = 0
      spanish_intervals_at_y(pieces, y_value + 0.1.mm.to_f, x_min, x_max).each do |left, right|
        top_left = height_at.call(left, y_value)
        top_right = height_at.call(right, y_value)
        bottom_left = [top_left - shell, 0.5.mm.to_f].max
        bottom_right = [top_right - shell, 0.5.mm.to_f].max
        points = [[left, y_value, bottom_left], [right, y_value, bottom_right],
                  [right, y_value, top_right], [left, y_value, top_left]].map do |x, y, z|
          Geom::Point3d.new(x, y, z).transform(to_world)
        end
        face = (entities.add_face(points) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        next unless face

        # All exposed course butts face downslope. Consistent winding lets their
        # coplanar band seams be hidden as one clean clay cross-section.
        face.reverse! if face.normal.dot(to_world.yaxis) > 0.0
        face.material = material
        face.back_material = material
        made += 1
      end
      made
    end
    private_class_method :spanish_add_butt_faces

    # Cross-sections are sampled in normalized tile coordinates. Thin coverings
    # retain their stock thickness; profile height is independent of that stock.
    LAPPED_ROOF_TYPES = %w[tile_roof tile_shake tile_slate tile_fishscale tile_concrete tile_asphalt tile_arch_shingle].freeze

    # Exposure is independent of the lateral keyway. These are modelling defaults,
    # not installation specifications. Slate retains 15% headlap over two courses.
    def self.lapped_roof_pitch(settings)
      ratio = { "tile_slate" => 0.425, "tile_shake" => 0.42,
                "tile_asphalt" => 0.52, "tile_arch_shingle" => 0.52 }.fetch(settings[:layout].to_s, 0.70)
      [settings[:tile_h].to_f, 20.mm.to_f].max * ratio
    end
    private_class_method :lapped_roof_pitch

    def self.roof_stock_at(layout, depth, y, y1, y2)
      return [depth, 0.7.mm.to_f].min if %w[tile_corrugated tile_metal_tile].include?(layout)
      return depth unless layout == "tile_shake"
      u = [[(y - y1) / [y2 - y1, 1.0e-9].max, 0.0].max, 1.0].min
      depth * (1.0 - 0.8 * u)
    end
    private_class_method :roof_stock_at

    # Adjacent courses have identical slopes. Their separation must exceed the
    # stock plus the worst cross-section and weathering difference, even where
    # staggered tiles of different widths meet. Clipped pieces retain this plane.
    def self.lapped_roof_top(cell, settings, index, relief, seed)
      x1, x2 = cell.map(&:first).minmax
      y2 = cell.map(&:last).max
      depth = settings[:depth].to_f
      layout = settings[:layout].to_s
      amp = [[relief.to_f, 0.0].max, 1.0].min * [depth * 0.15, 1.mm.to_f].min
      shape = roof_section(layout, [settings[:tile_w].to_f, 20.mm.to_f].max, depth).map(&:last).max
      clearance = [depth * 0.02, 0.2.mm.to_f].min
      slope = (depth + shape + 3.0 * amp + clearance) / lapped_roof_pitch(settings)
      rng = Random.new(((index * 2_654_435_761 + 777) ^ seed) & 0x7fffffff)
      lift = rng.rand * amp
      gx = (rng.rand * 2.0 - 1.0) * amp / [(x2 - x1) / 2.0, 1.mm.to_f].max
      lambda { |x, y| depth + amp + lift + (y2 - y) * slope + gx * (x - (x1 + x2) / 2.0) }
    end
    private_class_method :lapped_roof_top

    def self.roof_section(layout, width, depth)
      amplitude = [width * 0.16, 35.mm.to_f].min
      segments = %w[tile_corrugated tile_roman tile_concrete tile_metal_tile tile_thatch].include?(layout) ? 24 : 8
      (0..segments).map do |i|
        u = i.to_f / segments
        z = case layout
            when "tile_corrugated" then amplitude * 0.5 * (1.0 - Math.cos(2.0 * Math::PI * u))
            when "tile_roman" then u < 0.55 ? amplitude * 0.12 * Math.sin(Math::PI * u / 0.55)**2 : amplitude * Math.sin(Math::PI * (u - 0.55) / 0.45)
            when "tile_concrete" then amplitude * 0.65 * Math.sin(2.0 * Math::PI * u)**2
            when "tile_metal_tile" then amplitude * 0.6 * (1.0 - Math.cos(2.0 * Math::PI * u))
            when "tile_thatch" then [depth * 0.12, 6.mm.to_f].min * Math.sin(6.0 * Math::PI * u)**2
            when "tile_shake" then [depth * 0.08, 1.5.mm.to_f].min * Math.sin(4.0 * Math::PI * u)**2
            when "tile_roof", "tile_fishscale" then [depth * 0.18, 3.mm.to_f].min * Math.sin(Math::PI * u)
            else 0.0
            end
        [u, z]
      end
    end
    private_class_method :roof_section

    # Build a continuous clipped shell, closing only its exposed perimeter.
    # Shared triangulation edges never receive internal walls.
    def self.build_profiled_roof(ents, cell, pieces, depth, to_world, mat, layout, topz)
      x1, x2 = cell.map(&:first).minmax
      y1, y2 = cell.map(&:last).minmax
      return false if x2 - x1 < 1.mm.to_f || pieces.empty?
      grp = ents.add_group
      es = grp.entities
      section = roof_section(layout, x2 - x1, depth.to_f)
      base = topz || lambda { |_x, _y| depth.to_f }
      section.each_cons(2) do |a, b|
        left = x1 + a[0] * (x2 - x1)
        right = x1 + b[0] * (x2 - x1)
        height = lambda { |x, y| base.call(x, y) + a[1] + (b[1] - a[1]) * (x - left) / (right - left) }
        spanish_add_surface(es, pieces, [[left, y1], [right, y1], [right, y2], [left, y2]], to_world, mat, height)
      end
      tops = es.grep(Sketchup::Face)
      if tops.empty?
        grp.erase!
        return false
      end
      borders = es.grep(Sketchup::Edge).select { |edge| edge.faces.length == 1 }.map { |edge| [edge.start.position, edge.end.position] }
      down = to_world.zaxis.reverse
      local = to_world.inverse
      bottom = lambda do |point|
        stock = roof_stock_at(layout, depth.to_f, point.transform(local).y, y1, y2)
        point.offset(down, stock)
      end
      underside = tops.map { |face| face.vertices.map { |v| bottom.call(v.position) }.reverse }
      underside.each { |points| add_polygon_faces(es, points).each { |f| f.material = mat; f.back_material = mat } }
      borders.each do |a, b|
        add_polygon_faces(es, [a, b, bottom.call(b), bottom.call(a)]).each { |f| f.material = mat; f.back_material = mat }
      end
      es.grep(Sketchup::Edge).each do |edge|
        next unless edge.faces.length == 2
        if edge.faces[0].normal.angle_between(edge.faces[1].normal) < 0.35
          edge.soft = true
          edge.smooth = true
        end
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_profiled_roof", e)
      grp.erase! if grp && grp.valid?
      false
    end
    private_class_method :build_profiled_roof

    # One authentic Spanish/Mission module: a tapered convex COVER over two
    # concave PAN halves, with a raised lower butt and real headlap. `pieces` are
    # the module fragments clipped to the selected face, so every boundary piece
    # remains profiled at hips, ridges, eaves and openings.
    def self.build_spanish_barrel(ents, cell, pieces, depth, to_world, mat, seed = 0, relief = 0.0)
      xs = cell.map { |point| point[0] }
      ys = cell.map { |point| point[1] }
      x1 = xs.min; x2 = xs.max; y1 = ys.min; y2 = ys.max
      pitch = x2 - x1
      length = y2 - y1
      return false if pitch < 40.mm.to_f || length < 80.mm.to_f || pieces.empty?

      weather = [[relief.to_f, 0.0].max, 1.0].min
      random = Random.new(((seed.to_i + 1) * 2_654_435_761 + 0x6d2b79f5) & 0x7fffffff)
      center_shift = (random.rand * 2.0 - 1.0) * weather * 1.5.mm.to_f
      width_scale = 1.0 + ((random.rand * 2.0 - 1.0) * weather * 0.025)
      rise_scale = 1.0 + ((random.rand * 2.0 - 1.0) * weather * 0.06)

      center_x = ((x1 + x2) / 2.0) + center_shift
      cover_butt = pitch * 0.62 * width_scale
      cover_head = pitch * 0.52 * width_scale
      shell = [[depth.to_f * 0.42, 3.mm.to_f].max, 8.mm.to_f].min
      base = [depth.to_f * 0.24, 2.mm.to_f].max
      butt_lift = shell * (0.85 + weather * 0.2)
      # Adaptive facet count: at the default ~180 mm pitch, 16 equal-angle facets read
      # round without an impractical face count — but a scaled-up barrel (feature use,
      # close-ups) shows its polygon at 12–16, so widen with pitch up to 36.
      facets = [[(pitch / 15.mm.to_f).round, 16].max, 36].min

      half_width_at = lambda do |y_value|
        ratio = [[(y_value - y1) / length, 0.0].max, 1.0].min
        ((cover_butt + ((cover_head - cover_butt) * ratio)) / 2.0)
      end
      lap_at = lambda do |y_value|
        ratio = [[(y_value - y1) / length, 0.0].max, 1.0].min
        butt_lift * (1.0 - ratio)
      end
      cover_height = lambda do |x_value, y_value|
        half_width = [half_width_at.call(y_value), 1.mm.to_f].max
        normalized = [[(x_value - center_x) / half_width, -1.0].max, 1.0].min
        arch = Math.sqrt([1.0 - (normalized * normalized), 0.0].max)
        base + shell + lap_at.call(y_value) + (half_width * 0.96 * rise_scale * arch)
      end

      group = ents.add_group
      entities = group.entities
      made = 0

      # Shallow concave pans sit below the cover edges and meet at each module
      # boundary. Adjacent modules therefore form one continuous drainage trough.
      pan_specs = []
      pan_segments = facets >= 24 ? 5 : 3 # scaled-up barrels: smoother concave troughs too
      [[x1, -1.0], [x2, 1.0]].each do |trough_x, side|
        pan_segments.times do |segment|
          fraction0 = segment / pan_segments.to_f
          fraction1 = (segment + 1) / pan_segments.to_f
          edge_at = lambda do |y_value|
            center_x + (side * half_width_at.call(y_value))
          end
          x_at = lambda do |fraction, y_value|
            edge = edge_at.call(y_value)
            side < 0.0 ? trough_x + ((edge - trough_x) * fraction) :
                         edge + ((trough_x - edge) * fraction)
          end
          band = [[x_at.call(fraction0, y1), y1], [x_at.call(fraction1, y1), y1],
                  [x_at.call(fraction1, y2), y2], [x_at.call(fraction0, y2), y2]]
          height_at = lambda do |x_value, y_value|
            edge = edge_at.call(y_value)
            span = [side < 0.0 ? edge - trough_x : trough_x - edge, 1.mm.to_f].max
            fraction = side < 0.0 ? (x_value - trough_x) / span : (trough_x - x_value) / span
            fraction = [[fraction, 0.0].max, 1.0].min
            trough_height = base + (lap_at.call(y_value) * 0.42)
            # The former independent pan-rise formula put the pan rim above the
            # barrel edge by 5–9 mm. That left intersecting/broken-looking bands.
            # Interpolate to the cover's exact edge height so both shells share
            # one continuous boundary at every point along the tapered tile.
            rim_height = cover_height.call(edge, y_value)
            trough_height + ((rim_height - trough_height) * fraction * fraction)
          end
          made += spanish_add_surface(entities, pieces, band, to_world, mat, height_at)
          pan_specs << [band[0][0], band[1][0], height_at]
        end
      end

      # The tapered convex cover bridges the two pan rims. Sample the semicircle
      # at equal ANGLES rather than equal X distances; equal-X sampling bunches
      # narrow faces at the crown and leaves visibly flat shoulders.
      cover_specs = []
      facets.times do |segment|
        normalized0 = -Math.cos(Math::PI * segment / facets.to_f)
        normalized1 = -Math.cos(Math::PI * (segment + 1) / facets.to_f)
        x_at = lambda do |normalized, y_value|
          center_x + (half_width_at.call(y_value) * normalized)
        end
        band = [[x_at.call(normalized0, y1), y1], [x_at.call(normalized1, y1), y1],
                [x_at.call(normalized1, y2), y2], [x_at.call(normalized0, y2), y2]]
        made += spanish_add_surface(entities, pieces, band, to_world, mat, cover_height)
        cover_specs << [band[0][0], band[1][0], cover_height]
      end

      # Both course ends can be visible at clipped ridge/eave boundaries.  Cap the
      # downslope butt and the headlap end so hips, verges, and ridge cuts retain
      # real fired-clay thickness instead of ending as paper-thin surfaces.
      (pan_specs + cover_specs).each do |left, right, height_at|
        [y1, y2].uniq.each do |butt_y|
          made += spanish_add_butt_faces(entities, pieces, [left, right].min, [left, right].max,
                                         butt_y, shell, to_world, mat, height_at)
        end
      end

      # Hide only internal shell tessellation. Real perimeters and course butts
      # have one surface face (or a vertical thickness face) and remain crisp.
      # Classifying by orientation is durable even when SketchUp merges/splits
      # faces and changes the entity IDs collected during construction.
      roof_normal = to_world.zaxis
      entities.grep(Sketchup::Edge).each do |edge|
        # begin/end wrapper (not a bare block-level rescue): SketchUp 2017 ships
        # Ruby 2.2, which cannot PARSE rescue directly inside a do…end block
        # (added in Ruby 2.6) — the bare form broke the whole extension there.
        begin
          adjacent = (edge.faces rescue TileCrafter.rescue_value("safe fallback", [], $!))
          next unless adjacent.length == 2

          roof_dots = adjacent.map { |face| face.normal.dot(roof_normal) }
          shell_pair = roof_dots.all? { |dot| dot > 0.02 }
          butt_pair = roof_dots.all? { |dot| dot.abs <= 0.02 } &&
                      (adjacent[0].normal.angle_between(adjacent[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!)) < 0.02
          next unless shell_pair || butt_pair

          edge.soft = true
          edge.smooth = true
        rescue StandardError => e
          TileCrafter.log_error("build_spanish_barrel", e)
          next
        end
      end

      if made.zero? || entities.grep(Sketchup::Face).empty?
        (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_spanish_barrel", e)
      (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(group) && group
      false
    end
    private_class_method :build_spanish_barrel

    # Compare a face's interior vertices with the shared edge line. Ridge and hip
    # faces fall away from the edge; valley faces rise away from it.
    def self.spanish_face_falls_from_edge?(face, edge)
      start_point = edge.vertices[0].position
      end_point = edge.vertices[1].position
      axis = start_point.vector_to(end_point)
      axis_length2 = axis.dot(axis)
      return false if axis_length2 < 1.0e-12

      edge_ids = edge.vertices.map(&:entityID)
      deltas = face.vertices.reject { |vertex| edge_ids.include?(vertex.entityID) }.map do |vertex|
        point = vertex.position
        ratio = start_point.vector_to(point).dot(axis) / axis_length2
        ratio = [[ratio, 0.0].max, 1.0].min
        edge_z = start_point.z + ((end_point.z - start_point.z) * ratio)
        point.z - edge_z
      end
      return false if deltas.empty?

      (deltas.inject(0.0, :+) / deltas.length) < -1.mm.to_f
    rescue StandardError => e
      TileCrafter.log_error("spanish_face_falls_from_edge?", e)
      false
    end
    private_class_method :spanish_face_falls_from_edge?

    def self.spanish_cap_edge?(edge, pair)
      return false unless pair.length == 2

      first, second = pair
      return false if first.normal.z.abs < 0.08 || second.normal.z.abs < 0.08
      return false if first.normal.dot(second.normal).abs > 0.995

      spanish_face_falls_from_edge?(first, edge) && spanish_face_falls_from_edge?(second, edge)
    rescue StandardError => e
      TileCrafter.log_error("spanish_cap_edge?", e)
      false
    end
    private_class_method :spanish_cap_edge?

    # One tapered half-round ridge/hip unit. The downslope butt is wider and
    # taller than the head, so the next unit can overlap it without coplanar
    # z-fighting. This is the same nesting used by real mission cap tiles.
    def self.build_spanish_cap_unit(entities, start_point, end_point, side, up,
                                    radius, height, base_lift, material, shell)
      axis = start_point.vector_to(end_point)
      return false if axis.length < 1.mm.to_f

      axis.normalize!
      facets = 10
      butt_radius = radius
      head_radius = radius * 0.90
      butt_height = height
      head_height = height * 0.88
      butt = []
      head = []
      (0..facets).each do |index|
        angle = Math::PI * index / facets.to_f
        cosine = Math.cos(angle)
        sine = Math.sin(angle)
        butt << start_point.offset(side, butt_radius * cosine)
                           .offset(up, base_lift + shell + (butt_height * sine))
        head << end_point.offset(side, head_radius * cosine)
                         .offset(up, base_lift + (head_height * sine))
      end

      group = entities.add_group
      group.name = "Spanish Barrel Cap"
      cap_entities = group.entities
      smooth_ids = []
      facets.times do |index|
        triangles = [[butt[index], head[index], head[index + 1]],
                     [butt[index], head[index + 1], butt[index + 1]]]
        triangles.each do |triangle|
          face = (cap_entities.add_face(triangle) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          next unless face

          face.material = material
          face.back_material = material
          smooth_ids << face.entityID
        end
      end
      [butt, head.reverse].each do |profile|
        face = (cap_entities.add_face(profile) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        if face
          face.material = material
          face.back_material = material
        end
      end
      underside = (cap_entities.add_face(butt.first, butt.last, head.last, head.first) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      if underside
        underside.material = material
        underside.back_material = material
      end

      cap_entities.grep(Sketchup::Edge).each do |edge|
        # begin/end wrapper — bare rescue in a do…end block needs Ruby 2.6+; SketchUp
        # 2017 (Ruby 2.2) fails to PARSE it and the extension never loads.
        begin
          adjacent = (edge.faces rescue TileCrafter.rescue_value("safe fallback", [], $!))
          next unless adjacent.length == 2 && adjacent.any? { |face| smooth_ids.include?(face.entityID) }

          angle = (adjacent[0].normal.angle_between(adjacent[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!))
          next unless angle < 0.75

          edge.soft = true
          edge.smooth = true
        rescue StandardError => e
          TileCrafter.log_error("build_spanish_cap_unit", e)
          next
        end
      end
      return true unless cap_entities.grep(Sketchup::Face).empty?

      (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      false
    rescue StandardError => e
      TileCrafter.log_error("build_spanish_cap_unit", e)
      (group.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(group) && group
      false
    end
    private_class_method :build_spanish_cap_unit

    # Add overlapping mission caps along every convex shared roof edge in the
    # selected face set. Valleys are deliberately excluded by the fall-away test.
    def self.build_spanish_roof_caps(ents, faces, settings, pick_mat)
      face_ids = faces.map(&:entityID).to_set
      seen_edges = Set.new
      pitch = [settings[:tile_w].to_f + settings[:grout].to_f, 80.mm.to_f].max
      radius = pitch * 0.47
      height = radius * 0.72
      exposure = [[settings[:tile_h].to_f * 0.66, 180.mm.to_f].max, 340.mm.to_f].min
      overlap = exposure * 0.16
      shell = [[settings[:depth].to_f * 0.42, 3.mm.to_f].max, 8.mm.to_f].min
      base_lift = [settings[:depth].to_f * 0.72, 8.mm.to_f].max
      built = 0
      original_scheme = settings.fetch(:color_scheme, "original").to_s == "original"

      faces.each do |face|
        face.edges.each do |edge|
          next if seen_edges.include?(edge.entityID)

          seen_edges.add(edge.entityID)
          pair = edge.faces.select { |candidate| face_ids.include?(candidate.entityID) }
          next unless spanish_cap_edge?(edge, pair)

          run_start = edge.vertices[0].position
          run_end = edge.vertices[1].position
          if run_start.z > run_end.z + 0.5.mm.to_f
            run_start, run_end = run_end, run_start
          end
          axis = run_start.vector_to(run_end)
          run_length = axis.length
          next if run_length < 40.mm.to_f

          axis.normalize!
          normal_sum = Geom::Vector3d.new(pair[0].normal.x + pair[1].normal.x,
                                          pair[0].normal.y + pair[1].normal.y,
                                          pair[0].normal.z + pair[1].normal.z)
          next unless normal_sum.valid?

          normal_sum.reverse! if normal_sum.z < 0.0
          normal_sum.normalize!
          side = axis.cross(normal_sum)
          next unless side.valid?

          side.normalize!
          station = 0.0
          unit_index = 0
          while station < run_length - 1.mm.to_f
            finish = [station + exposure + overlap, run_length].min
            break if finish - station < 20.mm.to_f

            start_point = run_start.offset(axis, station)
            end_point = run_start.offset(axis, finish)
            material = if original_scheme
                         captured_original_material(pair[0])
                       else
                         pick_mat.call(edge.entityID + unit_index, unit_index)
                       end
            if build_spanish_cap_unit(ents, start_point, end_point, side, normal_sum,
                                      radius, height, base_lift, material, shell)
              built += 1
            end
            station += exposure
            unit_index += 1
          end
        end
      end
      built
    rescue StandardError => e
      TileCrafter.log_error("build_spanish_roof_caps", e)
      built || 0
    end
    private_class_method :build_spanish_roof_caps

    def self.build_swept_roof_profile(ents, p0, p1, side, up, profile, mat, name)
      axis = p0.vector_to(p1)
      return false if axis.length < 5.mm.to_f || profile.length < 3
      grp = ents.add_group
      grp.name = name
      es = grp.entities
      sections = [p0, p1].map { |o| profile.map { |a, u| o.offset(side, a).offset(up, u) } }
      paint = lambda do |f|
        if f
          f.material = mat; f.back_material = mat
        end
      end
      n = profile.length
      paint.call((es.add_face(sections[0]) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      paint.call((es.add_face(sections[1].reverse) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      n.times do |i|
        paint.call((es.add_face(sections[0][i], sections[0][(i + 1) % n],
                                sections[1][(i + 1) % n], sections[1][i]) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      end
      return true unless es.grep(Sketchup::Face).empty?
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      false
    rescue StandardError => e
      TileCrafter.log_error("build_swept_roof_profile", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_swept_roof_profile

    def self.roof_face_rises_from_edge?(face, edge)
      a = edge.vertices[0].position; b = edge.vertices[1].position
      axis = a.vector_to(b); len2 = axis.dot(axis)
      return false if len2 < 1.0e-12
      ids = edge.vertices.map(&:entityID)
      ds = face.vertices.reject { |v| ids.include?(v.entityID) }.map do |v|
        p = v.position
        t = [[a.vector_to(p).dot(axis) / len2, 0.0].max, 1.0].min
        ez = a.z + (b.z - a.z) * t
        p.z - ez
      end
      !ds.empty? && ds.inject(0.0, :+) / ds.length > 1.mm.to_f
    rescue StandardError => e
      TileCrafter.log_error("roof_face_rises_from_edge?", e)
      false
    end
    private_class_method :roof_face_rises_from_edge?

    # Non-barrel roof finishing: folded ridge/hip covers on convex shared edges and
    # slim eave drip flashing on exposed low edges. This is deliberately low-entity
    # geometry (one prism per edge), suitable even for large sheet/shingle roofs.
    def self.build_generic_roof_accessories(ents, faces, settings, pick_mat)
      ids = faces.map(&:entityID).to_set
      seen = Set.new
      depth = [settings[:depth].to_f, 1.mm.to_f].max
      built = 0
      original_scheme = settings.fetch(:color_scheme, "original").to_s == "original"
      faces.each do |face|
        next if face.normal.z.abs < 0.08
        face.edges.each do |edge|
          next if seen.include?(edge.entityID)
          seen.add(edge.entityID)
          pair = edge.faces.select { |f| ids.include?(f.entityID) }
          p0 = edge.vertices[0].position; p1 = edge.vertices[1].position
          next if p0.distance(p1) < 20.mm.to_f
          if pair.length == 2 && spanish_cap_edge?(edge, pair)
            up = Geom::Vector3d.new(pair[0].normal.x + pair[1].normal.x,
                                    pair[0].normal.y + pair[1].normal.y,
                                    pair[0].normal.z + pair[1].normal.z)
            next unless up.valid? && up.length > 1.0e-9
            up.reverse! if up.z < 0.0
            up.normalize!
            axis = p0.vector_to(p1).normalize
            side = axis.cross(up)
            next unless side.valid? && side.length > 1.0e-9
            side.normalize!
            half = [[settings[:tile_w].to_f * 0.18, 45.mm.to_f].max, 160.mm.to_f].min
            rise = [[depth * 1.3, 18.mm.to_f].max, 65.mm.to_f].min
            lift = [depth * 0.72, 5.mm.to_f].max
            mat = original_scheme ? captured_original_material(pair[0]) : pick_mat.call(edge.entityID, 0)
            apply_pbr_profile(mat, settings[:layout].to_s) unless original_scheme
            profile = [[-half, lift], [0.0, lift + rise], [half, lift],
                       [half * 0.76, lift - depth * 0.22], [-half * 0.76, lift - depth * 0.22]]
            built += 1 if build_swept_roof_profile(ents, p0, p1, side, up, profile, mat, "Roof Ridge / Hip Cap")
          elsif pair.length == 1 && roof_face_rises_from_edge?(face, edge)
            up = face.normal.normalize
            axis = p0.vector_to(p1).normalize
            side = axis.cross(up)
            next unless side.valid? && side.length > 1.0e-9
            side.normalize!
            verts = face.vertices.map(&:position)
            cen = Geom::Point3d.new(verts.inject(0.0) { |t, p| t + p.x } / verts.length,
                                    verts.inject(0.0) { |t, p| t + p.y } / verts.length,
                                    verts.inject(0.0) { |t, p| t + p.z } / verts.length)
            mid = Geom::Point3d.new((p0.x + p1.x) / 2.0, (p0.y + p1.y) / 2.0, (p0.z + p1.z) / 2.0)
            side.reverse! if mid.vector_to(cen).dot(side) > 0.0
            fw = [[depth * 1.2, 15.mm.to_f].max, 45.mm.to_f].min
            fh = [[depth * 0.7, 6.mm.to_f].max, 24.mm.to_f].min
            fmat = get_or_create_material(face.model, "RoofFlashing_HZ", [92, 98, 103])
            flash_top = depth * 0.30
            flash_bottom = [flash_top - fh, 0.5.mm.to_f].max
            profile = [[-3.mm.to_f, flash_top], [fw, flash_top],
                       [fw, flash_bottom], [-3.mm.to_f, flash_bottom]]
            built += 1 if build_swept_roof_profile(ents, p0, p1, side, up, profile, fmat, "Roof Eave Drip Flashing")
          end
        end
      end
      built
    rescue StandardError => e
      TileCrafter.log_error("build_generic_roof_accessories", e)
      built || 0
    end
    private_class_method :build_generic_roof_accessories

    # One half-cylinder sweep used by corrugated sheet. Spanish barrel tiles use
    # build_spanish_barrel above, which includes pans, taper, headlap and cut pieces.
    # bbox gives the width (across-slope → the arch) and the course length (up-slope → the
    # sweep). Straight side walls run from the roof face up to the spring line at `depth`,
    # then a semicircular arch of radius = half-width caps it. End caps close both ends and
    # a flat underside makes it a watertight solid. Arch facets are smoothed so it shades as
    # one round surface. Falls back (returns false) on any failure so the caller can flat-fill.
    # zscale squashes the arch: 1.0 = true half-cylinder (Spanish barrel), ~0.45 = the
    # low rib of corrugated sheet (rib height ≈ 0.45 * half the rib pitch).
    def self.build_barrel(ents, cell, depth, to_world, mat, facets = 12, zscale = 1.0)
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      x1 = xs.min; x2 = xs.max; y1 = ys.min; y2 = ys.max
      w  = x2 - x1
      return false if w < 3.mm.to_f || (y2 - y1) < 3.mm.to_f
      rad  = w / 2.0
      xc   = (x1 + x2) / 2.0
      base = [depth.to_f, 1.mm.to_f].max            # spring line (top of the straight walls)
      l3   = lambda { |x, y, z| Geom::Point3d.new(x, y, z).transform(to_world) }
      paint = lambda { |f| if f; f.material = mat; f.back_material = mat; end }
      # Arch profile points across the width, angle 0..PI (x2 side → x1 side, peak at centre).
      arc = (0..facets).map do |k|
        a = Math::PI * k / facets
        [xc + rad * Math.cos(a), base + rad * Math.sin(a) * zscale]  # [x, z]
      end
      grp = ents.add_group
      es  = grp.entities
      arch_ids = []
      # Arch quads swept from y1 to y2.
      facets.times do |k|
        ax, az = arc[k]; bx, bz = arc[k + 1]
        f = (es.add_face(l3.call(ax, y1, az), l3.call(bx, y1, bz), l3.call(bx, y2, bz), l3.call(ax, y2, az)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        paint.call(f); arch_ids << f.entityID if f
      end
      # Straight side walls (x1 and x2) from the face (z=0) up to the spring line.
      [[x1, 0], [x2, 0]].each do |sx, _|
        f = (es.add_face(l3.call(sx, y1, 0), l3.call(sx, y2, 0), l3.call(sx, y2, base), l3.call(sx, y1, base)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        paint.call(f)
      end
      # End caps at y1 and y2: the silo profile (rectangle + semicircle).
      [y1, y2].each do |yy|
        pts = [l3.call(x1, yy, 0), l3.call(x2, yy, 0)]
        arc.each { |px, pz| pts << l3.call(px, yy, pz) }  # a=0 (x2) .. a=PI (x1)
        paint.call((es.add_face(pts) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      end
      # Flat underside so the cover is a closed solid.
      paint.call((es.add_face(l3.call(x1, y1, 0), l3.call(x2, y1, 0), l3.call(x2, y2, 0), l3.call(x1, y2, 0)) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      # Smooth the arch seams (and their meeting with the caps) so it reads as one round.
      es.grep(Sketchup::Edge).each do |e|
        fs = (e.faces rescue TileCrafter.rescue_value("safe fallback", [], $!))
        next unless fs.length == 2
        (e.soft = true; e.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if fs.any? { |ff| arch_ids.include?(ff.entityID) } &&
                                                       (fs[0].normal.angle_between(fs[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!)) < 0.9
      end
      if es.grep(Sketchup::Face).empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_barrel", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_barrel

    # Roman / S-tile: pan-and-roll. Each coursed cell gets a thin flat PAN slab across
    # its full footprint plus a low ROLL (squashed half-cylinder, ~48% of the width)
    # along its LEFT edge. barrel_cells' aligned columns line the rolls up down-slope,
    # so adjacent tiles read as roll-covers-pan-edge — the classic S-tile profile.
    def self.build_roman(ents, cell, depth, to_world, mat, facets = 10)
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      x1 = xs.min; x2 = xs.max; y1 = ys.min; y2 = ys.max
      w  = x2 - x1
      return false if w < 6.mm.to_f || (y2 - y1) < 6.mm.to_f
      pan = [depth.to_f * 0.5, 1.mm.to_f].max # flat pan thickness (roll springs from its top)
      rad = w * 0.24                          # roll half-width → roll covers ~48% of the tile
      xc  = x1 + rad
      l3  = lambda { |x, y, z| Geom::Point3d.new(x, y, z).transform(to_world) }
      grp = ents.add_group
      es  = grp.entities
      paint = lambda { |f| if f; f.material = mat; f.back_material = mat; end }
      # Pan slab: bottom, top and 4 side walls.
      paint.call((es.add_face(l3.call(x1, y1, 0), l3.call(x2, y1, 0), l3.call(x2, y2, 0), l3.call(x1, y2, 0)) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      paint.call((es.add_face(l3.call(x1, y1, pan), l3.call(x2, y1, pan), l3.call(x2, y2, pan), l3.call(x1, y2, pan)) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      [[x1, x1], [x2, x2]].each do |sx, _|
        paint.call((es.add_face(l3.call(sx, y1, 0), l3.call(sx, y2, 0), l3.call(sx, y2, pan), l3.call(sx, y1, pan)) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      end
      [y1, y2].each do |yy|
        paint.call((es.add_face(l3.call(x1, yy, 0), l3.call(x2, yy, 0), l3.call(x2, yy, pan), l3.call(x1, yy, pan)) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      end
      # Roll: squashed arch swept y1..y2 on the pan top, plus semi-elliptical end caps.
      arc = (0..facets).map do |k|
        a = Math::PI * k / facets
        [xc + rad * Math.cos(a), pan + rad * Math.sin(a) * 0.8]
      end
      arch_ids = []
      facets.times do |k|
        ax, az = arc[k]; bx, bz = arc[k + 1]
        f = (es.add_face(l3.call(ax, y1, az), l3.call(bx, y1, bz), l3.call(bx, y2, bz), l3.call(ax, y2, az)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        paint.call(f); arch_ids << f.entityID if f
      end
      [y1, y2].each do |yy|
        paint.call((es.add_face(arc.map { |px, pz| l3.call(px, yy, pz) }) rescue TileCrafter.rescue_value("safe fallback", nil, $!)))
      end
      es.grep(Sketchup::Edge).each do |e|
        fs = (e.faces rescue TileCrafter.rescue_value("safe fallback", [], $!))
        next unless fs.length == 2
        (e.soft = true; e.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!) if fs.any? { |ff| arch_ids.include?(ff.entityID) } &&
                                                       (fs[0].normal.angle_between(fs[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!)) < 0.9
      end
      if es.grep(Sketchup::Face).empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_roman", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_roman

    # One slat: a cross-section profile (eased on its two LONG edges only) extruded along
    # the slat length, so the ends are SQUARE cuts — unlike build_stone which eases all four
    # top edges (rounding the ends too). `a1..a2` = width span, `l1..l2` = length span;
    # orient "v" → length runs +Y, "h" → +X. round_edge → quarter-round arcs, else a chamfer.
    def self.build_slat_bar(ents, a1, a2, l1, l2, depth, bevel, round_edge, orient, to_world, mat,
                            edge_mat = nil, end_mat = nil)
      base = 0.5.mm.to_f
      d    = [depth.to_f, base + 1.mm.to_f].max
      w    = a2 - a1
      b    = [bevel.to_f, w / 2.0 - 0.3.mm.to_f, d - base - 0.3.mm.to_f].min
      b    = 0.0 if b < 0.3.mm.to_f
      prof = [[a1, base], [a2, base]] # bottom edge (at the wall)
      if b <= 0.0
        prof << [a2, d] << [a1, d]    # square top, no easing
      elsif round_edge
        segs = 5
        prof << [a2, d - b]
        (1..segs).each { |i| t = (i.to_f / segs) * (Math::PI / 2.0); prof << [a2 - b + b * Math.cos(t), d - b + b * Math.sin(t)] }
        (0..segs).each { |i| t = (Math::PI / 2.0) + (i.to_f / segs) * (Math::PI / 2.0); prof << [a1 + b + b * Math.cos(t), d - b + b * Math.sin(t)] }
      else
        prof << [a2, d - b] << [a2 - b, d] << [a1 + b, d] << [a1, d - b] # flat chamfer on the two long edges
      end
      mk = (orient == "h") ? lambda { |a, l, z| Geom::Point3d.new(l, a, z).transform(to_world) }
                           : lambda { |a, l, z| Geom::Point3d.new(a, l, z).transform(to_world) }
      grp   = ents.add_group
      es    = grp.entities
      edge_mat ||= mat
      end_mat  ||= edge_mat
      n = prof.length
      [l1, l2].each do |ll|
        ef = (es.add_face(prof.map { |p| mk.call(p[0], ll, p[1]) }) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        if ef
          ef.material = end_mat; ef.back_material = end_mat
        end
      end
      n.times do |i|
        p = prof[i]; q = prof[(i + 1) % n]
        sf = (es.add_face(mk.call(p[0], l1, p[1]), mk.call(q[0], l1, q[1]),
                          mk.call(q[0], l2, q[1]), mk.call(p[0], l2, p[1])) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        if sf
          # Upper profile bands are the finished face; walls/underside show edge stock.
          use = [p[1], q[1]].min >= d - b - 0.2.mm.to_f ? mat : edge_mat
          sf.material = use; sf.back_material = use
        end
      end
      # Soften only the gentle arc transitions (the rounded edge), keeping the box corners crisp.
      if round_edge
        es.grep(Sketchup::Edge).each do |e|
          next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
          a = (e.faces[0].normal.angle_between(e.faces[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!))
          (e.soft = true; e.smooth = true) if a < 0.7 # < ~40°
        end
      end
      if es.grep(Sketchup::Face).empty?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) # erase! returns true — must not become this method's return value
        false
      else
        true
      end
    rescue StandardError => e
      TileCrafter.log_error("build_slat_bar", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) # don't leave a partial orphan bar group behind
      false
    end
    private_class_method :build_slat_bar

    # Small local-frame prism used for physical seams, shiplap laps and solar frames.
    # Keeping these details in nested groups prevents them from merging into the host
    # panel and lets SketchUp instance/erase them cheaply with the parent batch.
    def self.build_local_box(ents, x1, y1, x2, y2, z0, z1, to_world, top_mat, side_mat = nil)
      return false if x2 - x1 < 0.2.mm.to_f || y2 - y1 < 0.2.mm.to_f || z1 - z0 < 0.1.mm.to_f
      side_mat ||= top_mat
      p = lambda { |x, y, z| Geom::Point3d.new(x, y, z).transform(to_world) }
      b = [p.call(x1, y1, z0), p.call(x2, y1, z0), p.call(x2, y2, z0), p.call(x1, y2, z0)]
      t = [p.call(x1, y1, z1), p.call(x2, y1, z1), p.call(x2, y2, z1), p.call(x1, y2, z1)]
      faces = []
      faces << (ents.add_face(t) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      faces << (ents.add_face(b.reverse) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      4.times { |i| faces << (ents.add_face(b[i], b[(i + 1) % 4], t[(i + 1) % 4], t[i]) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) }
      return false if faces.compact.length < 6
      faces.compact.each_with_index do |f, i|
        use = i.zero? ? top_mat : side_mat
        f.material = use; f.back_material = use
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_local_box", e)
      false
    end
    private_class_method :build_local_box

    def self.build_standing_seam_rib(ents, cell, depth, to_world, mat, edge_mat, joint)
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      # The seam belongs in the centre of the joint gap.  With zero joint this
      # collapses to the panel edge, preserving the original zero-gap behaviour.
      x = xs.max + joint.to_f / 2.0
      rw = [[joint.to_f * 0.72, 12.mm.to_f].max, 28.mm.to_f].min
      rh = [[depth.to_f * 1.8, 18.mm.to_f].max, 42.mm.to_f].min
      grp = ents.add_group
      grp.name = "Standing Seam Rib"
      ok = build_local_box(grp.entities, x - rw / 2.0, ys.min, x + rw / 2.0, ys.max,
                           depth.to_f * 0.65, depth.to_f + rh, to_world, mat, edge_mat)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) unless ok
      ok
    rescue StandardError => e
      TileCrafter.log_error("build_standing_seam_rib", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_standing_seam_rib

    # Rear tongue/rabbet bridging most of the reveal. The front board remains separate,
    # leaving a narrow shadow line while closing the implausible view straight to the wall.
    def self.build_shiplap_lap(ents, cell, depth, reveal, orient, to_world, _mat, edge_mat,
                               face_limit = nil, face_tris = nil)
      return false if reveal.to_f < 0.5.mm.to_f
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      lip = [reveal.to_f * 0.78, 8.mm.to_f].min
      horizontal = orient.to_s == "h"
      if horizontal
        finish = face_limit ? [ys.max + lip, face_limit.to_f].min : ys.max + lip
        return false if finish - ys.max < 0.2.mm.to_f
        rect = [[xs.min, ys.max], [xs.max, ys.max], [xs.max, finish], [xs.min, finish]]
      else
        finish = face_limit ? [xs.max + lip, face_limit.to_f].min : xs.max + lip
        return false if finish - xs.max < 0.2.mm.to_f
        rect = [[xs.max, ys.min], [finish, ys.min], [finish, ys.max], [xs.max, ys.max]]
      end
      if face_tris && !face_tris.empty?
        wanted = poly_area2d(rect)
        covered = face_tris.inject(0.0) do |sum, tri|
          sum + poly_area2d(clip_poly_to_convex(tri, rect))
        end
        # Do not let a full board's rear lip cross a sloped boundary or an opening.
        return false if covered < wanted - MIN_GEOMETRY_AREA
      end
      grp = ents.add_group
      grp.name = "Shiplap Rabbet"
      ok = build_local_box(grp.entities,
                           rect.map { |q| q[0] }.min, rect.map { |q| q[1] }.min,
                           rect.map { |q| q[0] }.max, rect.map { |q| q[1] }.max,
                           0.5.mm.to_f, [depth.to_f * 0.46, 3.mm.to_f].max,
                           to_world, edge_mat, edge_mat)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) unless ok
      ok
    rescue StandardError => e
      TileCrafter.log_error("build_shiplap_lap", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_shiplap_lap

    # Lightweight solar build: one closed glass module, an aluminium perimeter frame,
    # and (at Hero-sized counts) a physical cell matrix. Cell detail automatically
    # degrades for large arrays to protect SketchUp's entity count.
    def self.build_solar_details(ents, cell, depth, to_world, frame_mat, cell_mat, glass_mat, detailed)
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      x1 = xs.min; x2 = xs.max; y1 = ys.min; y2 = ys.max
      w = x2 - x1; h = y2 - y1
      return false if w < 40.mm.to_f || h < 40.mm.to_f
      grp = ents.add_group
      grp.name = "Solar Module Details"
      es = grp.entities
      fw = [[w, h].min * 0.025, 12.mm.to_f].max
      fw = [fw, 32.mm.to_f].min
      z0 = depth.to_f + 0.25.mm.to_f
      z1 = z0 + [depth.to_f * 0.28, 5.mm.to_f].max
      build_local_box(es, x1, y1, x2, y1 + fw, z0, z1, to_world, frame_mat, frame_mat)
      build_local_box(es, x1, y2 - fw, x2, y2, z0, z1, to_world, frame_mat, frame_mat)
      build_local_box(es, x1, y1 + fw, x1 + fw, y2 - fw, z0, z1, to_world, frame_mat, frame_mat)
      build_local_box(es, x2 - fw, y1 + fw, x2, y2 - fw, z0, z1, to_world, frame_mat, frame_mat)
      if detailed
        cols = w > h ? 8 : 6
        rows = w > h ? 4 : 8
        gap = [[fw * 0.22, 1.5.mm.to_f].max, 5.mm.to_f].min
        ix1 = x1 + fw + gap; ix2 = x2 - fw - gap
        iy1 = y1 + fw + gap; iy2 = y2 - fw - gap
        cw = (ix2 - ix1) / cols.to_f; ch = (iy2 - iy1) / rows.to_f
        rows.times do |r|
          cols.times do |c|
            pad = [gap * 0.45, [cw, ch].min * 0.08].min
            build_local_box(es, ix1 + c * cw + pad, iy1 + r * ch + pad,
                            ix1 + (c + 1) * cw - pad, iy1 + (r + 1) * ch - pad,
                            z0 + 0.15.mm.to_f, z0 + 0.45.mm.to_f, to_world, cell_mat, cell_mat)
          end
        end
      end
      # A single cover face gives modern PBR hosts a glass highlight above the cells.
      gf = (es.add_face(Geom::Point3d.new(x1 + fw, y1 + fw, z1 + 0.2.mm.to_f).transform(to_world),
                        Geom::Point3d.new(x2 - fw, y1 + fw, z1 + 0.2.mm.to_f).transform(to_world),
                        Geom::Point3d.new(x2 - fw, y2 - fw, z1 + 0.2.mm.to_f).transform(to_world),
                        Geom::Point3d.new(x1 + fw, y2 - fw, z1 + 0.2.mm.to_f).transform(to_world)) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      if gf
        gf.material = glass_mat; gf.back_material = glass_mat
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_solar_details", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_solar_details

    # The FIXED road-curb cross-section as 2-D [across, up] points (internal inches),
    # built purely from mm settings — it NEVER reads the line length, so a 1 m and a
    # 100 m line get byte-identical sections. across: 0 = back (footway), +w = road
    # front; up: 0 = road level, h = top. curb_profile picks the shape. Winding is
    # irrelevant (add_face orients faces itself; both sides painted).
    def self.curb_profile_2d(s)
      w   = [s[:tile_h].to_f, 20.mm.to_f].max            # curb width (top of section)
      h   = [s[:depth].to_f, 20.mm.to_f].max             # curb height
      bat = [[s.fetch(:curb_batter, 25.mm).to_f, 0.0].max, 0.6 * w].min
      # Cap the arris by the top width REMAINING after the batter set-back too, so the
      # top-front point (w - bat - arris) can never cross behind the back face (x < 0) and
      # self-intersect the section — reachable at max batter (0.6w) + large arris on a tall
      # thin curb. 0.9·(w-bat) keeps w-bat-arris ≥ 0.1·(w-bat) > 0.
      arcap = [(bat > 1.0e-6 ? bat : 0.4 * w), 0.4 * h, 0.9 * [w - bat, 0.0].max].min
      ar  = [[s.fetch(:corner_r, 6.mm).to_f, 0.0].max, arcap].min
      fv  = 0.55 * h                                      # front vertical portion below the batter foot
      # Real precast kerbs are arrised on EVERY top edge (a mould detail that stops the
      # concrete spalling), not just the road-front — ease the back-top corner too.
      back_top = lambda do |ba|
        (ba > 0.3.mm.to_f) ? [[0.0, 0.0], [0.0, h - ba], [ba, h]] : [[0.0, 0.0], [0.0, h]]
      end
      half_batt = lambda do
        lb = Math.hypot(bat, h - fv); lb = 1.0e-6 if lb < 1.0e-6
        ax = (ar > 0.3.mm.to_f) ? ar : 0.0
        top_x = w - bat - ax # front-top corner x (> 0 by the arcap clamp)
        # Bound the back-top arris by the remaining top width too, so at max batter+arris it
        # can't overrun the front-top point and reverse the top edge (self-intersection).
        back_top.call([ax * 0.6, 5.mm.to_f, 0.4 * top_x].min) +
          [[top_x, h],
           [w - bat + ax * bat / lb, h - ax * (h - fv) / lb], [w, fv], [w, 0.0]]
      end
      case s.fetch(:curb_profile, "curb_half_battered").to_s
      when "curb_bullnose"
        r = [(ar > 0.3.mm.to_f ? ar : 0.2 * w), 0.5 * [w, h].min].min
        pts = [[0.0, 0.0], [0.0, h], [w - r, h]]
        (1..5).each { |i| t = (i.to_f / 5.0) * (Math::PI / 2.0); pts << [w - r + r * Math.sin(t), h - r + r * Math.cos(t)] }
        pts << [w, 0.0]; pts
      when "curb_splay"
        c = [(ar > 0.3.mm.to_f ? ar : 0.4 * h), 0.9 * w, 0.9 * h].min
        back_top.call([c * 0.25, 5.mm.to_f].min) + [[w - c, h], [w, h - c], [w, 0.0]]
      when "curb_square"
        c  = [ar, 0.4 * w, 0.4 * h].min
        bt = back_top.call([c * 0.6, 5.mm.to_f].min)
        (c > 0.3.mm.to_f) ? bt + [[w - c, h], [w, h - c], [w, 0.0]]
                          : bt + [[w, h], [w, 0.0]]
      when "curb_mountable"
        # Low roll-over kerb: a gentle CONVEX drive-over face (not a single straight ramp that
        # read as a machined wedge). Sweep a quarter-ellipse from the flat top to the front foot.
        b   = [[bat, 0.0].max, 0.85 * w].min; b = 0.5 * w if b < 1.0e-6
        fh  = 0.25 * h                                     # height of the front foot the curve lands on
        seg = 6
        pts = [[0.0, 0.0], [0.0, h]]
        (0..seg).each { |i| t = (i.to_f / seg) * (Math::PI / 2.0); pts << [w - b + b * Math.sin(t), fh + (h - fh) * Math.cos(t)] }
        pts << [w, 0.0]; pts
      when "curb_half_battered"
        half_batt.call
      else
        TileCrafter.log_error("curb_profile_2d", ArgumentError.new("Unknown curb profile: #{s.fetch(:curb_profile, nil)}"))
        []
      end
    rescue StandardError => e
      TileCrafter.log_error("curb_profile_2d", e)
      []
    end
    private_class_method :curb_profile_2d

    # Loft the fixed curb section through a run of frames (one straight prism per
    # consecutive frame pair; a multi-frame run is a faceted unit that bends at each
    # interior frame). Frame = [origin(Point3d), across(unit Vector3d), up(unit)]. End
    # caps only at the two ends → the whole unit is one closed solid. Same robustness
    # discipline as build_stone: own group, guarded add_face, erase + false on failure.
    def self.build_curb_unit(ents, prof2d, frames, mat)
      return false if frames.nil? || frames.length < 2 || prof2d.length < 3
      grp = ents.add_group
      es  = grp.entities
      paint = lambda { |f| if f; f.material = mat; f.back_material = mat; end }
      m = prof2d.length
      # `ms` is the frame's mitre scale (see frame_at): sections on a bend's bisector
      # plane are stretched across so the curb keeps constant width through the corner.
      secs = frames.map { |o, ax, up, ms| ms ||= 1.0; prof2d.map { |a, u| o.offset(ax, a * ms).offset(up, u) } }
      (0...(secs.length - 1)).each do |k|
        sa = secs[k]; sb = secs[k + 1]
        m.times do |i|
          a1 = sa[i]; a2 = sa[(i + 1) % m]; b2 = sb[(i + 1) % m]; b1 = sb[i]
          side_faces = add_polygon_faces(es, [a1, a2, b2, b1])
          side_faces.each { |f| paint.call(f) }
        end
      end
      add_polygon_faces(es, secs[0]).each { |f| paint.call(f) }   # start cap
      add_polygon_faces(es, secs[-1]).each { |f| paint.call(f) }  # end cap
      faces = es.grep(Sketchup::Face)
      edges = es.grep(Sketchup::Edge)
      unless faces.any? && edges.any? && edges.all? { |edge| edge.faces.length == 2 }
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return false
      end
      # Soften only gentle facets (a bullnose arc) so it shades smooth; crisp corners stay.
      es.grep(Sketchup::Edge).each do |e|
        next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
        ang = (e.faces[0].normal.angle_between(e.faces[1].normal) rescue TileCrafter.rescue_value("safe fallback", Math::PI, $!))
        (e.soft = true; e.smooth = true) if ang < 0.35
      end
      true
    rescue StandardError => e
      TileCrafter.log_error("build_curb_unit", e)
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if defined?(grp) && grp
      false
    end
    private_class_method :build_curb_unit

    # Slat panel engine: proud slats whose long edges are eased (chamfer/bullnose) but whose
    # ENDS stay square. Clips each slat column to the face (openings/outline) and builds a
    # bar per piece via build_slat_bar. Optional top cap rail.
    def self.tile_slat_face(face, pick_mat, grout_mat, ents, s)
      count    = 0
      normal   = face.normal.normalize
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
      proj_origin = Geom::Point3d.new(0, 0, 0).project_to_plane(face.plane)
      to_world    = Geom::Transformation.axes(proj_origin, xaxis, yaxis, normal)
      to_local    = to_world.inverse
      pts2d = face.outer_loop.vertices.map { |v| v.position.transform(to_local) }
      minx = pts2d.map(&:x).min.to_f; maxx = pts2d.map(&:x).max.to_f
      miny = pts2d.map(&:y).min.to_f; maxy = pts2d.map(&:y).max.to_f

      face_tris = []
      begin
        mesh = face.mesh
        (1..mesh.count_polygons).each do |pi|
          tri = mesh.polygon_points_at(pi)
          next unless tri && tri.length == 3
          face_tris << tri.map { |p| q = p.transform(to_local); [q.x.to_f, q.y.to_f] }
        end
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("tile_slat_face", e)
      end
      return 0 if face_tris.empty?
      tri_bb = face_tris.map { |t| xs = t.map { |q| q[0] }; ys = t.map { |q| q[1] }; [xs.min, ys.min, xs.max, ys.max] }
      min_area = MIN_GEOMETRY_AREA

      member = [s.fetch(:panel_member_w, 40.mm).to_f, 5.mm.to_f].max
      gap    = [s.fetch(:panel_gap, 20.mm).to_f, 0.0].max     # clear space between slats
      pitch  = member + gap                                   # on-centre spacing
      orient = s.fetch(:panel_orient, "v").to_s
      depth  = [s.fetch(:depth, 19.mm).to_f, 2.mm.to_f].max
      bevel  = [s.fetch(:corner_r, 0.0).to_f, 0.0].max
      round_e = true # slat long edges are ALWAYS rounded (bullnose) by the bevel amount
      cap    = s.fetch(:panel_cap, false) ? true : false

      orig_mat = captured_original_material(face)
      (face.material = grout_mat; face.back_material = grout_mat) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      tpick = (s.fetch(:color_scheme, "original") == "original") ? lambda { |_c, _r| orig_mat } : pick_mat

      r2p = lambda { |x1, y1, x2, y2| [[x1, y1], [x2, y1], [x2, y2], [x1, y2]] }
      across_min, across_max = (orient == "h") ? [miny, maxy] : [minx, maxx]
      along_min,  along_max  = (orient == "h") ? [minx, maxx] : [miny, maxy]

      # A non-full-wall slat panel is a lower wainscot band. In the local frame Y
      # is the wall's vertical axis, so horizontal slats clip their across span and
      # vertical slats clip their along span at the same measured height.
      unless s.fetch(:panel_fullwall, true)
        wainscot_top = [[miny + [s.fetch(:panel_wainscot_h, maxy - miny).to_f, 0.0].max, miny].max, maxy].min
        if orient == "h"
          across_max = [across_max, wainscot_top].min
        else
          along_max = [along_max, wainscot_top].min
        end
      end

      # The cap occupies a real rail band. Stop the slat field at its bottom
      # edge so the rail does not sit coplanar with the last full-height slat.
      cap_height = cap ? [member * 1.3, 60.mm.to_f].max : 0.0
      slat_across_max = across_max
      slat_along_max  = along_max
      if cap
        if orient == "h"
          slat_across_max = [across_max - cap_height, across_min].max
        else
          slat_along_max = [along_max - cap_height, along_min].max
        end
      end

      # Lay out whole, equal-width slats and centre them so the first and last
      # slat are the same width as the rest (no leftover sliver at the far edge).
      span  = slat_across_max - across_min
      ncols = (((span - member) / pitch).floor + 1)
      ncols = 1 if ncols < 1
      used  = (ncols - 1) * pitch + member
      a0    = across_min + [(span - used) / 2.0, 0.0].max

      col = 0
      # Keep the dedicated slat path under the same per-face member budget as
      # the shared panel-cell path. A tiny pitch on a large wall must not
      # allocate thousands of SketchUp bars before the global safety guard sees it.
      member_budget = PANEL_MEMBER_CAP - (cap ? 1 : 0)
      if ncols > member_budget
        raise CellBudgetExceeded,
              "Panel slats would exceed the #{PANEL_MEMBER_CAP}-member safety limit. Increase the slat gap or select a smaller face."
      end
      while col < ncols
        a   = a0 + col * pitch
        aa1 = [a, across_min].max
        aa2 = [a + member, slat_across_max].min
        if (aa2 - aa1) < 3.mm.to_f
          col += 1; next
        end
        # Manufacturing tolerance: real battens vary ~±0.5 mm in width and sit up to
        # ~±0.6 mm differently proud of the wall — exactly the variation that catches
        # grazing light. Machine-identical slats are what reads CG.
        trng  = Random.new(((col * 2_654_435_761) ^ (s.fetch(:stone_seed, 0).to_i * 97)) & 0x7fffffff)
        if (aa2 - aa1) > 10.mm.to_f
          aa2 = [[aa2 + (trng.rand - 0.5) * 1.mm.to_f, aa1 + 3.mm.to_f].max, slat_across_max].min
        end
        d_col = depth + (trng.rand - 0.5) * 1.2.mm.to_f
        rect = (orient == "h") ? r2p.call(along_min, aa1, slat_along_max, aa2) : r2p.call(aa1, along_min, aa2, slat_along_max)
        cxs = rect.map { |p| p[0] }; cys = rect.map { |p| p[1] }
        cminx = cxs.min; cmaxx = cxs.max; cminy = cys.min; cmaxy = cys.max

        # Clip this slat column to every face triangle and collect the
        # along-length spans it covers. A triangulated rectangle splits a slat
        # at its diagonal into two pieces, so we gather all spans first.
        ivals = []
        face_tris.each_with_index do |t, ti|
          bb = tri_bb[ti]
          next if bb[2] < cminx || bb[0] > cmaxx || bb[3] < cminy || bb[1] > cmaxy
          pc = clip_poly_to_convex(t, rect)
          next unless pc.length >= 3 && poly_area2d(pc) >= min_area
          pxs = pc.map { |p| p[0] }; pys = pc.map { |p| p[1] }
          ivals << ((orient == "h") ? [pxs.min, pxs.max] : [pys.min, pys.max])
        end
        if ivals.empty?
          col += 1; next
        end

        # Merge touching / overlapping spans so the triangulation split rejoins
        # into ONE continuous bar (no seam line across the panel). Genuine gaps
        # (openings cut into the face) remain as separate bars.
        ivals.sort_by! { |iv| iv[0] }
        merged = [ivals[0].dup]
        ivals[1..-1].each do |iv|
          if iv[0] <= merged[-1][1] + 1.mm.to_f
            merged[-1][1] = iv[1] if iv[1] > merged[-1][1]
          else
            merged << iv.dup
          end
        end

        mat = tpick.call(col, 0)
        edge_mat, end_mat = piece_finish_materials(face.model, s, mat)
        split_stock = s.fetch(:slat_split, false)   # off → one continuous slat (no butt joints)
        merged.each do |l1, l2|
          next if (l2 - l1) < 8.mm.to_f
          # Timber comes in 2.4–3.6 m stock: split runs longer than ~3 m into segments
          # with a 2 mm butt joint, the first joint offset per column so the joints
          # don't line up across the wall. A 6 m continuous batten reads fake — but this
          # is opt-in (slat_split); off by default so a slat is one continuous piece.
          if split_stock && (l2 - l1) > 3.m.to_f
            seg0 = l1 + 1.2.m.to_f + trng.rand * 1.2.m.to_f # first (offset) segment
            a1s  = l1
            while a1s < l2
              a2s = a1s == l1 ? seg0 : [a1s + 2.4.m.to_f + trng.rand * 0.9.m.to_f, l2].min
              a2s = l2 if l2 - a2s < 0.5.m.to_f # no stub ends
              count += 1 if build_slat_bar(ents, aa1, aa2, a1s, a2s, d_col, bevel, round_e,
                                           orient, to_world, mat, edge_mat, end_mat)
              a1s = a2s + 2.mm.to_f
            end
          else
            count += 1 if build_slat_bar(ents, aa1, aa2, l1, l2, d_col, bevel, round_e,
                                         orient, to_world, mat, edge_mat, end_mat)
          end
        end
        col += 1
      end

      if cap
        ch = [member * 1.3, 60.mm.to_f].max
        cmat = tpick.call(0, 0)
        cedge, cend = piece_finish_materials(face.model, s, cmat)
        # The cap is a horizontal rail in the panel plane for both slat layouts.
        # For horizontal slats, across is Y and along is X; for vertical slats,
        # across is X and along is Y. Keep the rail at the far edge of across.
        cap_a1, cap_a2 = if orient == "h"
                           [across_max - ch, across_max] # local Y strip
                         else
                           [along_max - ch, along_max]   # local Y strip
                         end
        cap_l1, cap_l2 = if orient == "h"
                           [along_min, along_max]        # local X run
                         else
                           [across_min, across_max]      # local X run
                         end
        # Clip the rail exactly like a slat.  A full-width cap must not bridge a
        # window/door opening or a courtyard hole merely because its bounding box does.
        cap_rect = r2p.call(cap_l1, cap_a1, cap_l2, cap_a2)
        cap_intervals = []
        face_tris.each_with_index do |t, ti|
          bb = tri_bb[ti]
          next if bb[2] < cap_l1 || bb[0] > cap_l2 || bb[3] < cap_a1 || bb[1] > cap_a2
          pc = clip_poly_to_convex(t, cap_rect)
          next unless pc.length >= 3 && poly_area2d(pc) >= min_area
          pxs = pc.map { |p| p[0] }
          cap_intervals << [pxs.min, pxs.max]
        end
        cap_intervals.sort_by! { |iv| iv[0] }
        if cap_intervals.any?
          merged_caps = [cap_intervals[0].dup]
          cap_intervals[1..-1].each do |iv|
            if iv[0] <= merged_caps[-1][1] + 1.mm.to_f
              merged_caps[-1][1] = iv[1] if iv[1] > merged_caps[-1][1]
            else
              merged_caps << iv.dup
            end
          end
          cap_depth = depth + 0.5.mm.to_f
          merged_caps.each do |l1, l2|
            next if (l2 - l1) < 8.mm.to_f
            count += 1 if build_slat_bar(ents, cap_a1, cap_a2, l1, l2,
                                         cap_depth, bevel, round_e, "h", to_world, cmat, cedge, cend)
          end
        end
      end
      count
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("tile_slat_face", e)
      count
    end
    private_class_method :tile_slat_face

    # 3-D sculpted relief panel: a continuous heightfield MESH over the face, projected
    # along the wall normal (so the relief stands proud and the troughs sit on the wall).
    # Reuses the terrain mesh approach (one add_faces_from_mesh + soften) but in the FACE's
    # local frame. Returns the face count placed (0 if nothing built).
    def self.tile_relief_panel_face(face, pick_mat, ents, s)
      cfg = PANEL_TYPES[s[:layout].to_s] || {}
      # --- local frame (same as tile_stone_face) so it builds on any face orientation ---
      normal   = face.normal.normalize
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
      proj_origin = Geom::Point3d.new(0, 0, 0).project_to_plane(face.plane)
      to_world    = Geom::Transformation.axes(proj_origin, xaxis, yaxis, normal)
      to_local    = to_world.inverse

      pts2d = face.outer_loop.vertices.map { |v| v.position.transform(to_local) }
      minx  = pts2d.map(&:x).min.to_f; maxx = pts2d.map(&:x).max.to_f
      miny  = pts2d.map(&:y).min.to_f; maxy = pts2d.map(&:y).max.to_f

      extx  = maxx - minx; exty = maxy - miny
      return 0 if extx < 10.mm.to_f || exty < 10.mm.to_f

      # 3D-wave panel: a meandering ridged heightfield.
      depth  = [s.fetch(:depth, 19.mm).to_f, 1.mm.to_f].max          # relief amplitude
      surface_lift = 0.1.mm.to_f
      wlen   = [s.fetch(:panel_pitch, cfg.fetch(:pitch, 180.mm)).to_f, 12.mm.to_f].max
      orient = s.fetch(:panel_orient, "v").to_s
      relief_kind = (cfg[:relief] || :wave)
      seed   = (s.fetch(:stone_seed, 0).to_i ^ 0x3dada7) & 0x7fffffff

      # Grid: ~9 samples per wavelength for a smooth curve, clamped to the triangle cap.
      step = [wlen / 9.0, 3.mm.to_f].max
      nx = [[(extx / step).ceil, 4].max, 400].min
      ny = [[(exty / step).ceil, 4].max, 400].min
      while nx * ny * 2 > PANEL_RELIEF_CAP && (nx > 4 || ny > 4)
        nx = [(nx * 0.85).floor, 4].max
        ny = [(ny * 0.85).floor, 4].max
      end
      sx = extx / nx; sy = exty / ny

      # Height function (0..depth), lowest = on the wall. :wave = meandering ridges.
      hfun = relief_height_fn(relief_kind, depth, wlen, orient, seed)

      # Skip the per-cell outline clip only for a TRUE axis-aligned rectangle (all 4
      # vertices sit on the local bbox corners). A 4-vertex trapezoid/parallelogram/rotated
      # panel is NOT a bbox rectangle — it must still be clipped or the relief mesh overhangs
      # the real outline. (Counting 4 vertices alone let non-rectangles through.)
      simple = begin
        tol = 1.mm.to_f
        face.loops.length == 1 && pts2d.length == 4 &&
          pts2d.all? { |p| (p.x.to_f - minx).abs < tol || (p.x.to_f - maxx).abs < tol } &&
          pts2d.all? { |p| (p.y.to_f - miny).abs < tol || (p.y.to_f - maxy).abs < tol }
      rescue StandardError => e
        TileCrafter.log_error("tile_relief_panel_face", e)
        false
      end

      # Reuse the face triangulation for both exact front clipping and the back skin.
      # Every triangle is wound CCW in this local frame for clip_poly_to_convex.
      fmesh = face.mesh
      panel_clip_tris = []
      unless simple
        (1..fmesh.count_polygons).each do |pi|
          tri = fmesh.polygon_points_at(pi)
          next unless tri && tri.length == 3
          local_tri = tri.map do |wp|
            q = wp.transform(to_local)
            [q.x.to_f, q.y.to_f]
          end
          signed = 0.0
          3.times do |ti|
            a = local_tri[ti]; b = local_tri[(ti + 1) % 3]
            signed += a[0] * b[1] - b[0] * a[1]
          end
          local_tri.reverse! if signed < 0.0
          panel_clip_tris << local_tri
        end
        return 0 if panel_clip_tris.empty?
      end
      panel_clip_buckets = simple ? nil : triangle_grid_buckets(panel_clip_tris, minx, miny, maxx, maxy, nx, ny)

      original_scheme = s.fetch(:color_scheme, "original").to_s == "original"
      mat  = original_scheme ? captured_original_material(face) : (pick_mat.call(0, 0) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
      grp  = ents.add_group
      es   = grp.entities
      mesh = Geom::PolygonMesh.new((nx + 1) * (ny + 1), nx * ny * 2)
      weld_tol = 0.01.mm.to_f
      welded_points = {}
      add_welded_point = lambda do |x, y, z|
        key = [(x.to_f / weld_tol).round, (y.to_f / weld_tol).round, (z.to_f / weld_tol).round]
        welded_points[key] ||= mesh.add_point(Geom::Point3d.new(x, y, z).transform(to_world))
      end
      relief_polygons = 0
      add_relief_polygon = lambda do |*points|
        relief_polygons += 1
        if relief_polygons > PANEL_RELIEF_CAP
          raise CellBudgetExceeded, "Panel relief would exceed the #{PANEL_RELIEF_CAP}-triangle safety limit. Increase the wave length or select a smaller face."
        end
        mesh.add_polygon(*points)
      end
      if simple
        idx = Array.new((nx + 1) * (ny + 1))
        k = 0
        (0..ny).each do |j|
          ly = miny + j * sy
          (0..nx).each do |i|
            lx = minx + i * sx
            idx[k] = mesh.add_point(Geom::Point3d.new(lx, ly, surface_lift + hfun.call(lx, ly)).transform(to_world))
            k += 1
          end
        end
        stride = nx + 1
        (0...ny).each do |j|
          (0...nx).each do |i|
            a = idx[j * stride + i]; b = idx[j * stride + i + 1]
            c = idx[(j + 1) * stride + i + 1]; d = idx[(j + 1) * stride + i]
            add_relief_polygon.call(a, b, d)
            add_relief_polygon.call(b, c, d)
          end
        end
      else
        # Clip each grid triangle to the exact selected-face triangulation. This makes
        # the front share its true outer/hole boundary with the return faces instead of
        # a cell-centre staircase that overhung or stopped short.
        (0...ny).each do |j|
          y0 = miny + j * sy; y1 = y0 + sy
          (0...nx).each do |i|
            x0 = minx + i * sx; x1 = x0 + sx
            candidates = panel_clip_buckets && panel_clip_buckets[j * nx + i]
            candidates ||= (0...panel_clip_tris.length).to_a
            next if candidates.empty?
            [[[x0, y0], [x1, y0], [x0, y1]],
             [[x1, y0], [x1, y1], [x0, y1]]].each do |grid_tri|
              candidates.each do |ti|
                frag = dedupe_poly2d(clip_poly_to_convex(grid_tri, panel_clip_tris[ti]))
                next if frag.length < 3 || poly_area2d(frag) < MIN_GEOMETRY_AREA
                inds = frag.map do |q|
                  add_welded_point.call(q[0], q[1], surface_lift + hfun.call(q[0], q[1]))
                end
                add_relief_polygon.call(*inds)
              end
            end
          end
        end
      end
      es.add_faces_from_mesh(mesh, 4 | 8, mat, mat)
      es.grep(Sketchup::Edge).each do |e|
        next unless (e.faces.length == 2 rescue TileCrafter.rescue_value("safe fallback", false, $!))
        (e.soft = true; e.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)
      end
      # Close the relief into a manufacturable panel: triangulated back skin plus
      # perimeter/opening returns. Previously the wave was a paper-thin open surface,
      # conspicuous at every edge and invalid as a solid for downstream workflows.
      begin
        edge_mat, core_mat = piece_finish_materials(face.model, s, mat)
        # Lift the front very slightly above the source plane so troughs never
        # z-fight with the retained face; keep the back behind it for a closed shell.
        back_z = surface_lift - 0.35.mm.to_f
        (1..fmesh.count_polygons).each do |pi|
          tri = fmesh.polygon_points_at(pi)
          next unless tri && tri.length == 3
          pts = tri.reverse.map do |wp|
            q = wp.transform(to_local)
            Geom::Point3d.new(q.x, q.y, back_z).transform(to_world)
          end
          bf = (es.add_face(pts) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
          if bf
            bf.material = core_mat; bf.back_material = core_mat
          end
        end
        face.loops.each do |loop|
          verts = loop.vertices.map { |v| v.position.transform(to_local) }
          verts.each_with_index do |a, i|
            b = verts[(i + 1) % verts.length]
            pa0 = Geom::Point3d.new(a.x, a.y, back_z).transform(to_world)
            pb0 = Geom::Point3d.new(b.x, b.y, back_z).transform(to_world)
            pb1 = Geom::Point3d.new(b.x, b.y, surface_lift + hfun.call(b.x, b.y)).transform(to_world)
            pa1 = Geom::Point3d.new(a.x, a.y, surface_lift + hfun.call(a.x, a.y)).transform(to_world)
            rf = (es.add_face(pa0, pb0, pb1, pa1) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            if rf
              rf.material = edge_mat; rf.back_material = edge_mat
            end
          end
        end
      rescue StandardError => e
        # Returns are a realism enhancement; preserve the successfully-built front.
        TileCrafter.log_error("tile_relief_panel_face", e)
      end
      nfaces = es.grep(Sketchup::Face).length
      if nfaces.zero?
        (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        return 0
      end
      nfaces
    rescue CellBudgetExceeded
      raise
    rescue StandardError => e
      TileCrafter.log_error("tile_relief_panel_face", e)
      0
    end
    private_class_method :tile_relief_panel_face

    # Returns a lambda (lx,ly) -> height in [0,depth] for a named relief profile.
    def self.relief_height_fn(_kind, depth, wlen, orient, seed)
      tau = 2.0 * Math::PI
      # Seeded phase shift so two wave walls in a model (or a Reshuffle) don't share
      # an identical, obviously-repeated pattern.
      p0 = ((seed.to_i % 997) / 997.0) * tau
      # :wave — meandering ridges. For "v" orientation the ridges run horizontally (height
      # varies up the wall); "h" swaps the axes so ridges run vertically.
      lambda do |lx, ly|
        u, v = (orient == "h") ? [lx, ly] : [ly, lx]
        phase = p0 + tau * (u / wlen) + 1.15 * Math.sin(tau * v / (wlen * 3.4)) + 0.5 * Math.sin(tau * u / (wlen * 6.0))
        depth * 0.5 * (1.0 + Math.sin(phase))
      end
    end
    private_class_method :relief_height_fn

    # A point strictly inside a (possibly concave, holed) planar face, in the face
    # frame: the centroid of the largest triangle of the face's own triangulation.
    # Returns [nil, nil] if the face has no usable triangle.
    def self.joint_patch_sample(face, to_local)
      mesh = face.mesh
      best = nil
      best_area = 0.0
      (1..mesh.count_polygons).each do |pi|
        tri = mesh.polygon_points_at(pi)
        next unless tri && tri.length == 3
        q = tri.map { |p| lp = p.transform(to_local); [lp.x.to_f, lp.y.to_f] }
        area = poly_area2d(q)
        next unless area > best_area
        best_area = area
        best = q
      end
      return [nil, nil] unless best
      [(best[0][0] + best[1][0] + best[2][0]) / 3.0, (best[0][1] + best[1][1] + best[2][1]) / 3.0]
    rescue StandardError => e
      TileCrafter.log_error("joint_patch_sample", e)
      [nil, nil]
    end
    private_class_method :joint_patch_sample

    # A face's own triangulation in the face frame ([[x,y]×3] + bounding boxes).
    # SketchUp's mesh already excludes every opening — inner-loop holes AND notches
    # cut into the outer loop — so clipping against it is the one uniform face test.
    def self.face_triangles2d(face, to_local)
      tris = []
      mesh = face.mesh
      (1..mesh.count_polygons).each do |pi|
        tri = mesh.polygon_points_at(pi)
        next unless tri && tri.length == 3
        points = tri.map { |p| lp = p.transform(to_local); [lp.x.to_f, lp.y.to_f] }
        a, b, c = points
        twice_area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
        # SketchUp may triangulate collinear vertices along the source boundary.
        next if twice_area.abs <= 1.0e-8
        tris << points
      end
      bbs = tris.map { |t| xs = t.map { |q| q[0] }; ys = t.map { |q| q[1] }; [xs.min, ys.min, xs.max, ys.max] }
      [tris, bbs]
    end
    private_class_method :face_triangles2d

    # A convex joint-bed cell cut into one convex piece per face triangle it
    # overlaps. Pieces never cross a triangle edge, so adding them to the
    # triangulated sheet always splits it cleanly; cells off the face yield [].
    def self.joint_cell_pieces(cell, tris, bbs)
      # clip_poly_to_convex keeps the LEFT side of each clip edge, so the clip
      # polygon must be counter-clockwise; some pattern generators emit CW cells.
      signed = 0.0
      cell.each_with_index { |a, i| b = cell[(i + 1) % cell.length]; signed += a[0] * b[1] - b[0] * a[1] }
      cell = cell.reverse if signed < 0.0
      xs = cell.map { |q| q[0] }; ys = cell.map { |q| q[1] }
      cminx = xs.min; cmaxx = xs.max; cminy = ys.min; cmaxy = ys.max
      pieces = []
      tris.each_with_index do |t, i|
        bb = bbs[i]
        next if bb[2] < cminx || bb[0] > cmaxx || bb[3] < cminy || bb[1] > cmaxy
        pc = clip_poly_to_convex(t, cell)
        next unless pc && pc.length >= 3
        # Clipping emits near-coincident points, which add_face rejects
        # ("Duplicate points in array"), silently leaving the tile as grout.
        pc = dedupe_poly2d(pc)
        pieces << pc if pc.length >= 3 && poly_area2d(pc) >= MIN_GEOMETRY_AREA
      end
      pieces
    end
    private_class_method :joint_cell_pieces

    # Stone equivalent of tile_face: lay irregular stones over one face. Reuses the
    # face triangulation + build_merged_tile path, so stones are cut to the face
    # outline and around openings exactly like cut tiles. Returns the stones placed.
    # Raised joint bed: extrude the joint NETWORK between `cells` (2-D tile/stone
    # footprints in the face frame) up to `height`, painted with `mat`. This is what
    # makes joints read as real: grout/mortar filled nearly flush with the surface
    # instead of tiles standing as proud boxes over the bare substrate.
    # `tuft` > 0 lifts the bed's top vertices by a random 0..tuft and softens edges —
    # the grass look; 0 leaves a crisp flat grout/mortar line.
    # `over` sets how the bed meets the tile/stone walls. POSITIVE tucks the bed that
    # far UNDER them (walls hidden inside the solids, no z-fighting — right for grout,
    # which is fully concealed). NEGATIVE stands the bed |over| CLEAR of them — NO
    # overlapping geometry at all. That's required for grass: a renderer (D5 etc.)
    # scatters blades from every face of the material, so any bed area tucked under a
    # stone sprouts blades up THROUGH the stone.
    def self.build_joint_bed(ents, face, pts2d, cells, to_world, to_local, normal, height, tuft, over, mat, ripple = 0.0)
      return if cells.empty? || height < 0.3.mm.to_f
      # A cell whose offset degenerates falls back to its outline (worst case for the
      # tuck-under mode: a coincident wall, hidden inside the solid).
      gcells = cells.map do |c|
        g = ((over >= 0.0 ? inset_convex(c, over) : outset_convex(c, -over)) rescue TileCrafter.rescue_value("safe fallback", [], $!))
        g.length >= 3 ? g : c
      end
      # Stone cells run well past the face bbox (voronoi pad = one stone size). Cells
      # entirely outside the face can only ever be erased again — skip them up front
      # so they don't split the sheet just to leave debris at the borders.
      fminx = pts2d.map(&:x).min.to_f; fmaxx = pts2d.map(&:x).max.to_f
      fminy = pts2d.map(&:y).min.to_f; fmaxy = pts2d.map(&:y).max.to_f
      gcells = gcells.select do |c|
        xs = c.map { |q| q[0] }; ys = c.map { |q| q[1] }
        xs.max >= fminx && xs.min <= fmaxx && ys.max >= fminy && ys.min <= fmaxy
      end
      return if gcells.empty?
      # The sheet sits a hair ABOVE the original face (which stays untouched behind
      # the build), so the bed's bottom never z-fights the painted face below it.
      lz  = 0.3.mm.to_f
      grp = ents.add_group
      ge  = grp.entities
      w3  = lambda { |x, y, z| Geom::Point3d.new(x, y, z).transform(to_world) }
      # The sheet is the face's OWN triangulation, which already excludes every
      # opening — inner-loop holes AND door notches in the outer loop. (A sheet built
      # from the outer loop spanned them, and its joint strips were extruded into
      # grout bars across doorways and windows.) Each cell is then cut into it one
      # triangle at a time: add_face never intersects new edges with existing ones,
      # so only convex-in-convex cuts split the sheet reliably.
      tris2d, tri_bbs = face_triangles2d(face, to_local)
      tris2d.each do |t|
        (ge.add_face(t.map { |q| w3.call(q[0], q[1], lz) }) rescue TileCrafter.rescue_value("joint bed sheet", nil, $!))
      end
      base = !ge.grep(Sketchup::Face).empty?
      if base
        outer2d = pts2d.map { |p| [p.x.to_f, p.y.to_f] }
        holes2d = face.loops.reject(&:outer?).map { |lp| lp.vertices.map { |v| q = v.position.transform(to_local); [q.x.to_f, q.y.to_f] } }
        gcells.each do |c|
          joint_cell_pieces(c, tris2d, tri_bbs).each do |pc|
            (ge.add_face(pc.map { |q| w3.call(q[0], q[1], lz) }) rescue TileCrafter.rescue_value("joint bed cell", nil, $!))
          end
        end
        cbb   = gcells.map { |c| xs = c.map { |q| q[0] }; ys = c.map { |q| q[1] }; [xs.min, ys.min, xs.max, ys.max] }
        # Spatial hash over the cell bboxes: a grid face-set can carry thousands of
        # cells, and testing every patch against every cell is O(N²) — bucket instead.
        bs = cbb.inject(0.0) { |t, bb| t + [bb[2] - bb[0], bb[3] - bb[1]].max } / cbb.length
        bs = 10.mm.to_f if bs < 10.mm.to_f
        buckets = {}
        cbb.each_with_index do |bb, i|
          (bb[0] / bs).floor.upto((bb[2] / bs).floor) do |ix|
            (bb[1] / bs).floor.upto((bb[3] / bs).floor) { |iy| (buckets[[ix, iy]] ||= []) << i }
          end
        end
        # Correct (concave-capable) ray-cast point-in-polygon.
        in_poly = lambda do |px, py, poly|
          inside = false; n = poly.length; j = n - 1
          n.times do |i|
            xi = poly[i][0]; yi = poly[i][1]; xj = poly[j][0]; yj = poly[j][1]
            inside = !inside if ((yi > py) != (yj > py)) && (px < (xj - xi) * (py - yi) / (yj - yi) + xi)
            j = i
          end
          inside
        end
        # Cell vs joint, per sheet piece, judged at a point strictly INSIDE the piece
        # (a vertex average can fall in a tile for an L-shaped joint piece, or in an
        # opening). Pieces inside a cell are tile footprints → erase; the rest is joint.
        ge.grep(Sketchup::Face).each do |f|
          sx, sy = joint_patch_sample(f, to_local)
          if sx.nil?
            vs = f.vertices
            sx = vs.inject(0.0) { |t, v| t + v.position.transform(to_local).x } / vs.length
            sy = vs.inject(0.0) { |t, v| t + v.position.transform(to_local).y } / vs.length
          end
          off_face = !in_poly.call(sx, sy, outer2d) || holes2d.any? { |hole| in_poly.call(sx, sy, hole) }
          is_cell = !off_face && (buckets[[(sx / bs).floor, (sy / bs).floor]] || []).any? do |i|
            bb = cbb[i]
            sx >= bb[0] && sx <= bb[2] && sy >= bb[1] && sy <= bb[3] && in_poly.call(sx, sy, gcells[i])
          end
          (f.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if off_face || is_cell
        end
        # The triangulated sheet leaves the joint network split along the triangle
        # diagonals. Erasing an edge between two coplanar joint pieces merges them, so
        # the bed is extruded as one body instead of leaving walls inside the grout.
        ge.grep(Sketchup::Edge).each do |e|
          next unless e.valid?
          fs = e.faces
          next unless fs.length == 2 && fs[0].normal.parallel?(fs[1].normal)
          (e.erase! rescue TileCrafter.rescue_value("joint bed merge", nil, $!))
        end
        keep = ge.grep(Sketchup::Face).select(&:valid?)
        # Extrude each joint patch into a solid bed (same direction the tiles rose; sign
        # the push by the patch normal vs the face normal so it always goes up).
        keep.each do |f|
          next unless f.valid?
          dir = (f.normal % normal) >= 0 ? height : -height
          (f.pushpull(dir) rescue TileCrafter.rescue_value("safe fallback", nil, $!))
        end
        if tuft > 1.0e-6
          # Tuft: lift the TOP vertices by a small, deterministic, upward-only random
          # amount so blades stand at varying heights instead of a slab.
          verts = []; vecs = []
          ge.grep(Sketchup::Vertex).each do |v|
            lp = v.position.transform(to_local)
            next if lp.z.to_f < height * 0.5 # skip base / side-bottom vertices
            r = Random.new((((lp.x.to_f * 7.0).to_i * 73_856_093) ^ ((lp.y.to_f * 7.0).to_i * 19_349_663)) & 0x7fffffff)
            a = r.rand * tuft
            verts << v; vecs << Geom::Vector3d.new(normal.x * a, normal.y * a, normal.z * a)
          end
          (ge.transform_by_vectors(verts, vecs) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) unless verts.empty?
        elsif ripple > 1.0e-6
          # Grout/mortar ripple: dip the TOP vertices by a small, deterministic,
          # DOWNWARD-only random amount. A pushpulled bed is optically flat — one
          # razor-straight specular line down every joint is the strongest "CG floor"
          # tell; real grout is tooled slightly concave and never dead level. Edges
          # stay crisp (no soften) so the joint lines keep their definition.
          verts = []; vecs = []
          ge.grep(Sketchup::Vertex).each do |v|
            lp = v.position.transform(to_local)
            next if lp.z.to_f < height * 0.5 # skip base / side-bottom vertices
            r = Random.new((((lp.x.to_f * 7.0).to_i * 73_856_093) ^ ((lp.y.to_f * 7.0).to_i * 19_349_663)) & 0x7fffffff)
            a = -(r.rand * ripple)
            verts << v; vecs << Geom::Vector3d.new(normal.x * a, normal.y * a, normal.z * a)
          end
          (ge.transform_by_vectors(verts, vecs) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) unless verts.empty?
        end
        # Erasing a face leaves its border EDGES behind — without this sweep every
        # erased out-of-face patch / cell footprint survived as a wireframe cell
        # outline on the substrate (the "extra grout" ring around the build).
        ge.grep(Sketchup::Edge).each { |e| (e.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if e.valid? && (e.faces.length.zero? rescue TileCrafter.rescue_value("safe fallback", false, $!)) }
        # `mat` may be an ARRAY of shade variants: real grout/mortar mottles from water
        # and cure variation, so each joint patch takes a deterministic per-position
        # shade instead of one flat colour across the whole bed.
        mats = mat.is_a?(Array) ? mat : [mat]
        ge.grep(Sketchup::Face).each do |f|
          m = mats[0]
          if mats.length > 1
            c = (f.bounds.center rescue TileCrafter.rescue_value("safe fallback", nil, $!))
            m = mats[((((c.x.to_f * 7).to_i * 73_856_093) ^ ((c.y.to_f * 7).to_i * 19_349_663)) & 0x7fffffff) % mats.length] if c
          end
          f.material = m; f.back_material = m
        end
        # Grass reads as one organic mass with everything softened; a grout/mortar bed
        # keeps crisp edges so the joint lines stay sharp.
        ge.grep(Sketchup::Edge).each { |ed| (ed.soft = true; ed.smooth = true) rescue TileCrafter.rescue_value("safe fallback", nil, $!) } if tuft > 1.0e-6
      end
      (grp.erase! rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if (ge.grep(Sketchup::Face).empty? rescue TileCrafter.rescue_value("safe fallback", true, $!))
    rescue StandardError => e
      # best-effort: a single failed entity / API call must not abort the operation
      TileCrafter.log_error("build_joint_bed", e)
    end
    private_class_method :build_joint_bed

    # Fillet the corners of a convex 2-D cell polygon in PLAN (the stone/tile footprint),
    # so extruded pieces read as tumbled/weathered instead of knife-edged. Each vertex is
    # replaced by a true CIRCULAR-ARC fillet tangent to both edges (the 2-D form of the
    # standalone Bevel tool's arc_row): cut back along each edge by `radius`, clamped to half
    # the adjacent edge so neighbouring fillets never overlap; a near-straight corner falls
    # back to a quadratic Bezier. Winding and convexity are preserved, so the result still
    # feeds clip_poly_to_convex and build_stone unchanged. `segs` = arc samples per corner.
    def self.round_poly_corners(poly, radius, segs = 4)
      n = poly.length
      return poly if n < 3 || radius <= 1.0e-6
      segs = [[segs.to_i, 1].max, 8].min
      out = []
      n.times do |i|
        a = poly[(i - 1) % n]; c = poly[i]; b = poly[(i + 1) % n]
        u1x = a[0] - c[0]; u1y = a[1] - c[1]; l1 = Math.hypot(u1x, u1y)
        u2x = b[0] - c[0]; u2y = b[1] - c[1]; l2 = Math.hypot(u2x, u2y)
        if l1 < 1.0e-6 || l2 < 1.0e-6
          out << c; next
        end
        u1x /= l1; u1y /= l1; u2x /= l2; u2y /= l2
        cut = [radius, l1 * 0.5, l2 * 0.5].min
        p1  = [c[0] + u1x * cut, c[1] + u1y * cut]
        p2  = [c[0] + u2x * cut, c[1] + u2y * cut]
        arc = arc_points_2d(p1, [-u1y, u1x], p2, [-u2y, u2x], segs)
        if arc
          out.concat(arc)
        else # near-straight / degenerate corner — quadratic-Bezier keeps it smooth
          (0..segs).each do |k|
            t = k.to_f / segs; mt = 1.0 - t
            out << [mt * mt * p1[0] + 2.0 * mt * t * c[0] + t * t * p2[0],
                    mt * mt * p1[1] + 2.0 * mt * t * c[1] + t * t * p2[1]]
          end
        end
      end
      dedupe_poly2d(out)
    rescue StandardError => e
      TileCrafter.log_error("round_poly_corners", e)
      poly
    end
    private_class_method :round_poly_corners

    # Sample a circular arc from p1 to p2 tangent to both edges: the centre is where the
    # perpendiculars to each edge (n1 at p1, n2 at p2) intersect (equal tangent lengths ->
    # a genuine incircle of the corner). Returns segs+1 points, or nil if degenerate.
    def self.arc_points_2d(p1, n1, p2, n2, segs)
      den = n1[0] * n2[1] - n1[1] * n2[0]
      return nil if den.abs < 1.0e-9
      t  = ((p2[0] - p1[0]) * n2[1] - (p2[1] - p1[1]) * n2[0]) / den
      cx = p1[0] + t * n1[0]; cy = p1[1] + t * n1[1]
      ax = p1[0] - cx; ay = p1[1] - cy
      r  = Math.hypot(ax, ay)
      return nil if r < 1.0e-9
      a0 = Math.atan2(ay, ax)
      da = Math.atan2(p2[1] - cy, p2[0] - cx) - a0
      da -= 2.0 * Math::PI while da >  Math::PI
      da += 2.0 * Math::PI while da < -Math::PI
      return nil if da.abs < 1.0e-6
      (0..segs).map do |k|
        ang = a0 + da * k / segs
        [cx + r * Math.cos(ang), cy + r * Math.sin(ang)]
      end
    rescue StandardError => e
      TileCrafter.log_error("arc_points_2d", e)
      nil
    end
    private_class_method :arc_points_2d

    def self.tile_stone_face(face, pick_mat, grout_mat, ents, s = @settings, edge_ids = nil, face_ids = nil)
      count    = 0
      relief_seed = s.fetch(:stone_seed, 0).to_i & 0x7fffffff
      normal   = face.normal.normalize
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
      proj_origin = Geom::Point3d.new(0, 0, 0).project_to_plane(face.plane)
      to_world    = Geom::Transformation.axes(proj_origin, xaxis, yaxis, normal)
      to_local    = to_world.inverse

      pts2d = face.outer_loop.vertices.map { |v| v.position.transform(to_local) }
      minx  = pts2d.map(&:x).min.to_f; maxx = pts2d.map(&:x).max.to_f
      miny  = pts2d.map(&:y).min.to_f; maxy = pts2d.map(&:y).max.to_f

      loop_area2 = 0.0
      pts2d.each_with_index do |a, i|
        b = pts2d[(i + 1) % pts2d.length]
        loop_area2 += a.x * b.y - b.x * a.y
      end
      outward_sign = loop_area2 >= 0.0 ? 1.0 : -1.0
      loop_edge_directions = {}
      (face.loops rescue TileCrafter.rescue_value("safe fallback", [face.outer_loop], $!)).each do |boundary_loop|
        loop_vertices = boundary_loop.vertices
        loop_edges = (boundary_loop.edges rescue TileCrafter.rescue_value("safe fallback", [], $!))
        next unless loop_vertices.length >= 3 && loop_edges.length == loop_vertices.length
        signed = 0.0
        loop_vertices.each_with_index do |a, i|
          b = loop_vertices[(i + 1) % loop_vertices.length]
          pa = a.position.transform(to_local); pb = b.position.transform(to_local)
          signed += pa.x * pb.y - pb.x * pa.y
        end
        loop_sign = signed >= 0.0 ? 1.0 : -1.0
        # The sign must point AWAY from the face material. That is the polygon's own
        # outward side for the outer loop, but the INWARD side (into the opening) for
        # a hole loop, whose material lies outside it. Using the winding alone pointed
        # every hole edge's lip into the wall, overlapping real triangles and dropping
        # the tiles around niches and windows.
        loop_sign = -loop_sign unless boundary_loop.outer?
        loop_edges.each_with_index do |boundary_edge, i|
          a = loop_vertices[i]; b = loop_vertices[(i + 1) % loop_vertices.length]
          loop_edge_directions[boundary_edge.entityID] = [a.entityID, b.entityID, loop_sign]
        end
      end

      face_tris = []
      begin
        mesh = face.mesh
        (1..mesh.count_polygons).each do |pi|
          tri = mesh.polygon_points_at(pi)
          next unless tri && tri.length == 3
          face_tris << tri.map { |p| q = p.transform(to_local); [q.x.to_f, q.y.to_f] }
        end
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("tile_stone_face", e)
      end
      return 0 if face_tris.empty?

      # --- Selected-edge overhang (cell engine) ---
      # The top course extends one tile depth past every SELECTED edge, so a stone / brick /
      # pattern surface can wrap an outside wall corner (or step nosing) exactly like the grid
      # Tiles engine already does. A skirt strip is appended to the clip triangulation for each
      # selected edge, so the boundary pieces build past the edge; the per-side overhang is also
      # handed to the rect/brick generators (which clamp to the face bbox) so their edge pieces
      # fill the skirt too. Naturally-extending cells (Voronoi, geometric patterns) already run
      # past the bbox, so the skirt alone carries them over. A whole shared edge is selected once
      # (same entityID on both faces), so both abutting faces overhang and wrap the corner.
      over_nx = over_px = over_ny = over_py = 0.0
      inf = 1.0 / 0.0
      nx_lo = ny_lo = px_lo = py_lo = inf
      nx_hi = ny_hi = px_hi = py_hi = -inf
      eff_minx = minx; eff_maxx = maxx; eff_miny = miny; eff_maxy = maxy
      inset = s[:depth].to_f + s[:grout].to_f
      oblique = []
      oblique_edges = []
      wall_insets = []
      roof_projection = ROOF_TYPES.include?(s[:layout].to_s) ? s.fetch(:roof_overhang, 40.mm).to_f : 0.0
      # Inspect every edge so unselected rising walls still receive the collision
      # inset; selected edges and roof eaves add overhangs inside this pass.
      if face.edges && !face.edges.empty?
        etol = [[1.mm.to_f, [maxx - minx, maxy - miny].min.to_f * 0.25].min, 1.0e-6].max
        face.edges.each do |edge|
          selected = edge_ids && edge_ids.include?(edge.entityID)
          edge_vertices = edge.vertices
          edge_v0_id = edge_vertices[0].entityID
          edge_v1_id = edge_vertices[1].entityID
          ep0 = edge_vertices[0].position
          ep1 = edge_vertices[1].position
          edge_direction = loop_edge_directions[edge.entityID]
          edge_sign = edge_direction ? edge_direction[2] : outward_sign
          if edge_direction && edge_v0_id == edge_direction[1] && edge_v1_id == edge_direction[0]
            ep0, ep1 = ep1, ep0
            edge_v0_id, edge_v1_id = edge_v1_id, edge_v0_id
          end
          a = ep0.transform(to_local)
          b = ep1.transform(to_local)
          ax = a.x.to_f; ay = a.y.to_f; bx = b.x.to_f; by = b.y.to_f
          auto_eave = roof_projection > 0.0 &&
                      (ay - miny).abs < etol * 2.0 && (by - miny).abs < etol * 2.0
          if selected || auto_eave
            od = ROOF_TYPES.include?(s[:layout].to_s) ? roof_projection : s[:depth].to_f
            next if od <= 0.0
            # Shared corner edge → only the winning face overhangs; the loser butts.
            next unless overhang_winner?(face, edge, face_ids)
            mx = (ax + bx) / 2.0; my = (ay + by) / 2.0
            ex0 = [ax, bx].min; ex1 = [ax, bx].max
            ey0 = [ay, by].min; ey1 = [ay, by].max
            if (mx - minx).abs < etol
              over_nx = [over_nx, od].max
              nx_lo = [nx_lo, ey0].min; nx_hi = [nx_hi, ey1].max
              face_tris << [[minx - od, ey0], [minx, ey0], [minx, ey1]] <<
                           [[minx - od, ey0], [minx, ey1], [minx - od, ey1]]
            elsif (mx - maxx).abs < etol
              over_px = [over_px, od].max
              px_lo = [px_lo, ey0].min; px_hi = [px_hi, ey1].max
              face_tris << [[maxx, ey0], [maxx + od, ey0], [maxx + od, ey1]] <<
                           [[maxx, ey0], [maxx + od, ey1], [maxx, ey1]]
            elsif (my - miny).abs < etol
              over_ny = [over_ny, od].max
              ny_lo = [ny_lo, ex0].min; ny_hi = [ny_hi, ex1].max
              face_tris << [[ex0, miny - od], [ex1, miny - od], [ex1, miny]] <<
                           [[ex0, miny - od], [ex1, miny], [ex0, miny]]
            elsif (my - maxy).abs < etol
              over_py = [over_py, od].max
              py_lo = [py_lo, ex0].min; py_hi = [py_hi, ex1].max
              face_tris << [[ex0, maxy], [ex1, maxy], [ex1, maxy + od]] <<
                           [[ex0, maxy], [ex1, maxy + od], [ex0, maxy + od]]
            else
              # Non-bbox selected edges need a real edge-aligned skirt. The old
              # stone/pattern path only handled the four bbox sides, so diagonal
              # selections silently stopped at the face outline.
              ev_x = bx - ax; ev_y = by - ay
              length = Math.sqrt(ev_x * ev_x + ev_y * ev_y)
              if length > 1.0e-9
                ox = edge_sign * ev_y / length
                oy = -edge_sign * ev_x / length
                vx0 = ax; vy0 = ay; vx1 = bx; vy1 = by
                oblique << [[vx0, vy0], [vx1, vy1],
                            [vx1 + ox * od, vy1 + oy * od],
                            [vx0 + ox * od, vy0 + oy * od]]
                oblique_edges << [edge_v0_id, edge_v1_id,
                                  [vx0, vy0], [vx1, vy1], ox, oy, edge_sign, od]
              end
            end
            next
          end

          # Unselected rising walls are collision boundaries. Pull this face back
          # by depth + grout so perpendicular stone slabs cannot intersect at an
          # internal corner. Oblique walls use a half-plane instead of a bbox side.
          next unless face_ids && face_ids.length > 1
          neighbours = nonplanar_neighbours(face, edge, ep0, ep1)
          rising = neighbours.select { |nf| edge_rises?(face, nf, ep0, ep1) rescue TileCrafter.rescue_value("safe fallback", false, $!) }
          next if rising.empty?
          nf = rising.find { |x| face_ids && face_ids.include?(x.entityID) }
          next unless nf
          my_z = face.normal.z.abs.round(4)
          az = nf.normal.z.abs.round(4)
          loses = if (my_z - az).abs > 0.05
                    my_z > az
                  else
                    n = face.normal; an = nf.normal
                    ([n.x.round(6), n.y.round(6), n.z.round(6)] <=>
                     [an.x.round(6), an.y.round(6), an.z.round(6)]) > 0
                  end
          next unless loses
          mx = (ax + bx) / 2.0; my = (ay + by) / 2.0
          if (mx - minx).abs < etol
            eff_minx = [eff_minx, [minx + inset, (minx + maxx) / 2.0].min].max
          elsif (mx - maxx).abs < etol
            eff_maxx = [eff_maxx, [maxx - inset, (minx + maxx) / 2.0].max].min
          elsif (my - miny).abs < etol
            eff_miny = [eff_miny, [miny + inset, (miny + maxy) / 2.0].min].max
          elsif (my - maxy).abs < etol
            eff_maxy = [eff_maxy, [maxy - inset, (miny + maxy) / 2.0].max].min
          else
            ev_x = bx - ax; ev_y = by - ay
            length = Math.sqrt(ev_x * ev_x + ev_y * ev_y)
            if length > 1.0e-9
              nx = edge_sign * ev_y / length
              ny = -edge_sign * ev_x / length
              wall_insets << [nx, ny, nx * mx + ny * my - inset]
            end
          end
        end
        # Convert the axis-aligned losing-wall bounds into the same clip list as
        # oblique walls. This keeps the inset active for stone/pattern cells too;
        # merely changing the planning bbox would still let a clipped cell occupy
        # the original collision strip.
        wall_insets << [-1.0, 0.0, -eff_minx] if eff_minx > minx + 1.0e-9
        wall_insets << [1.0, 0.0, eff_maxx] if eff_maxx < maxx - 1.0e-9
        wall_insets << [0.0, -1.0, -eff_miny] if eff_miny > miny + 1.0e-9
        wall_insets << [0.0, 1.0, eff_maxy] if eff_maxy < maxy - 1.0e-9
        # Split non-bbox skirts into triangles for the same face clipping path as
        # axis-aligned skirts. At convex selected corners, fill the wedge between
        # the two offset edges so the overhang does not look notched.
        oblique.each do |quad|
          face_tris << [quad[0], quad[1], quad[2]]
          face_tris << [quad[0], quad[2], quad[3]]
        end
        unless oblique_edges.empty?
          oblique_at_vertex = {}
          oblique_edges.each do |record|
            oblique_at_vertex[record[0]] ||= []
            oblique_at_vertex[record[0]] << [record, record[2]]
            oblique_at_vertex[record[1]] ||= []
            oblique_at_vertex[record[1]] << [record, record[3]]
          end
          oblique_at_vertex.each do |vertex_id, incident|
            next unless incident.length == 2
            record_a, vertex = incident[0]
            record_b, _other_vertex = incident[1]
            next unless record_a[6].to_f.to_i == record_b[6].to_f.to_i
            other_a = record_a[0] == vertex_id ? record_a[3] : record_a[2]
            other_b = record_b[0] == vertex_id ? record_b[3] : record_b[2]
            d1x = other_a[0] - vertex[0]; d1y = other_a[1] - vertex[1]
            d2x = other_b[0] - vertex[0]; d2y = other_b[1] - vertex[1]
            l1 = Math.hypot(d1x, d1y); l2 = Math.hypot(d2x, d2y)
            next if l1 <= 1.0e-9 || l2 <= 1.0e-9
            turn = d1x * d2y - d1y * d2x
            next unless turn * record_a[6].to_f < -1.0e-9
            dd = [record_a[7].to_f, record_b[7].to_f].min
            p1 = [vertex[0] + record_a[4] * dd, vertex[1] + record_a[5] * dd]
            p2 = [vertex[0] + record_b[4] * dd, vertex[1] + record_b[5] * dd]
            denom = d1x * d2y - d1y * d2x
            next if denom.abs <= 1.0e-9
            wx = p2[0] - p1[0]; wy = p2[1] - p1[1]
            along = (wx * d2y - wy * d2x) / denom
            miter = [p1[0] + along * d1x, p1[1] + along * d1y]
            next if Math.hypot(miter[0] - vertex[0], miter[1] - vertex[1]) > dd * 4.0
            face_tris << [p1, miter, p2] if poly_area2d([p1, miter, p2]) > 1.0e-12
          end
        end
        # Fill a corner only when both adjacent skirts really reach it. A
        # partial/L-shaped edge selection must not invent an outer corner patch.
        mt = etol
        if over_nx > 0 && over_ny > 0 && nx_lo <= miny + mt && ny_lo <= minx + mt
          face_tris << [[minx - over_nx, miny - over_ny], [minx, miny - over_ny], [minx, miny]] <<
                       [[minx - over_nx, miny - over_ny], [minx, miny], [minx - over_nx, miny]]
        end
        if over_px > 0 && over_ny > 0 && px_lo <= miny + mt && ny_hi >= maxx - mt
          face_tris << [[maxx, miny - over_ny], [maxx + over_px, miny - over_ny], [maxx + over_px, miny]] <<
                       [[maxx, miny - over_ny], [maxx + over_px, miny], [maxx, miny]]
        end
        if over_nx > 0 && over_py > 0 && nx_hi >= maxy - mt && py_lo <= minx + mt
          face_tris << [[minx - over_nx, maxy], [minx, maxy], [minx, maxy + over_py]] <<
                       [[minx - over_nx, maxy], [minx, maxy + over_py], [minx - over_nx, maxy + over_py]]
        end
        if over_px > 0 && over_py > 0 && px_hi >= maxy - mt && py_hi >= maxx - mt
          face_tris << [[maxx, maxy], [maxx + over_px, maxy], [maxx + over_px, maxy + over_py]] <<
                       [[maxx, maxy], [maxx + over_px, maxy + over_py], [maxx, maxy + over_py]]
        end
      end

      # Per-triangle 2-D bounds so the cell loop can bbox-reject triangles that can't
      # overlap a given cell, instead of running the convex clip on every triangle.
      tri_bb = face_tris.map do |t|
        xs = t.map { |q| q[0] }; ys = t.map { |q| q[1] }
        [xs.min, ys.min, xs.max, ys.max]
      end
      # A detailed selected face can carry tens of thousands of triangulation
      # triangles. Do not intersect every stone against every triangle: index
      # ordinary triangles by bbox and keep only unusually large triangles in a
      # small fallback list. The cap on cells remains the geometry budget; this
      # bucket is the corresponding time/memory guard for cells × triangles.
      tri_extent = [maxx - minx, maxy - miny].max.to_f
      tri_span = tri_bb.inject(0.0) do |sum, bb|
        sum + [bb[2] - bb[0], bb[3] - bb[1]].max.to_f
      end / [tri_bb.length, 1].max
      tri_bucket_size = [tri_span, tri_extent / 128.0, 10.mm.to_f].max
      tri_buckets = {}
      large_triangles = []
      tri_bb.each_with_index do |bb, ti|
        ix0 = (bb[0] / tri_bucket_size).floor
        ix1 = (bb[2] / tri_bucket_size).floor
        iy0 = (bb[1] / tri_bucket_size).floor
        iy1 = (bb[3] / tri_bucket_size).floor
        bucket_count = (ix1 - ix0 + 1) * (iy1 - iy0 + 1)
        if bucket_count > 256
          large_triangles << ti
          next
        end
        ix0.upto(ix1) do |ix|
          iy0.upto(iy1) do |iy|
            (tri_buckets[[ix, iy]] ||= []) << ti
          end
        end
      end
      triangle_candidates = lambda do |x0, y0, x1, y1|
        candidates = large_triangles.dup
        seen = {}
        ix0 = (x0 / tri_bucket_size).floor
        ix1 = (x1 / tri_bucket_size).floor
        iy0 = (y0 / tri_bucket_size).floor
        iy1 = (y1 / tri_bucket_size).floor
        ix0.upto(ix1) do |ix|
          iy0.upto(iy1) do |iy|
            (tri_buckets[[ix, iy]] || []).each do |ti|
              next if seen[ti]
              seen[ti] = true
              candidates << ti
            end
          end
        end
        candidates
      end

      depth    = s[:depth]
      min_area = MIN_GEOMETRY_AREA
      tex_span = s.fetch(:tex_span, false)
      uv_span  = nil
      if tex_span
        sw = [s.fetch(:tex_span_w, 1000.mm).to_f, 1.mm.to_f].max
        sh = [s.fetch(:tex_span_h, 1000.mm).to_f, 1.mm.to_f].max
        uv_span = [
          Geom::Point3d.new(minx, miny, depth).transform(to_world),           Geom::Point3d.new(0, 0, 0),
          Geom::Point3d.new(minx + sw, miny, depth).transform(to_world),      Geom::Point3d.new(1, 0, 0),
          Geom::Point3d.new(minx + sw, miny + sh, depth).transform(to_world), Geom::Point3d.new(1, 1, 0),
          Geom::Point3d.new(minx, miny + sh, depth).transform(to_world),      Geom::Point3d.new(0, 1, 0)
        ]
      end
      # Wood floors have a dark shadow line between boards, not cement grout: with the
      # UNTOUCHED default grout grey, the plank layout auto-swaps to a deep brown-black
      # (same precedent as grass swapping the default to green).
      if s[:layout].to_s == "tile_wood_plank" && s.fetch(:grout_rgb, nil) == DEFAULTS[:grout_rgb]
        grout_mat = get_or_create_material(face.model, "PlankGap_HZ", [35, 30, 25])
      end
      orig_mat = captured_original_material(face)
      # Grass joints: keep the face's OWN material behind the raised green grass bed
      # (see tile_face). Any other fill paints the face grout so joints read as grouted.
      face_base = s.fetch(:stone_grass, false) ? orig_mat : grout_mat
      face.material = face_base; face.back_material = face_base
      tpick = (s.fetch(:color_scheme, "original") == "original") ? lambda { |_c, _r| orig_mat } : pick_mat

      bevel      = s.fetch(:corner_r, 0.0)
      round_segs = s.fetch(:round_edge, false) ? 4 : 1 # circular bullnose or planar chamfer
      is_pattern = PATTERN_TYPES.include?(s[:layout].to_s)
      is_panel   = PANEL_TYPES.key?(s[:layout].to_s)
      is_roof    = ROOF_TYPES.include?(s[:layout].to_s)
      is_barrel  = s[:layout].to_s == "tile_barrel"
      # Corrugated sheet: full-height columns swept as LOW ribs (squashed barrels).
      is_corr    = s[:layout].to_s == "tile_corrugated"
      # Roman S-tile: coursed cells built as pan + roll (own builder, no course kick).
      is_roman   = s[:layout].to_s == "tile_roman"
      # Solar array: dead-flat glass panels in an aligned grid — no course kick either.
      is_solar   = s[:layout].to_s == "tile_solar"
      # Standing-seam panels are dead flat full-height sheets — no course tilt.
      is_roof    = false if s[:layout].to_s == "tile_standing_seam"
      is_seam    = s[:layout].to_s == "tile_standing_seam"
      # Slat edges: the Edge bevel just SOFTENS the corners by that radius (bullnose) —
      # never a sharp 45° chamfer (flat-topped trapezoid) and never forced to a knife-edge
      # half-round (which collapsed the top to a point). Round edge = smoother bullnose.
      if s[:layout].to_s == "panel_slat" && bevel.to_f > 0.3.mm.to_f
        round_segs = s.fetch(:round_edge, false) ? 8 : 4
      end
      # Panels are flat; stone AND polygon tile patterns take relief. For patterns it is
      # the subtle handmade lift/tilt (lippage) — scaled well below the stone amount.
      relief     = is_panel ? 0.0 : [[s.fetch(:relief, 0.0).to_f, 0.0].max, 1.0].min
      plan_minx = minx; plan_miny = miny; plan_maxx = maxx; plan_maxy = maxy
      # Include oblique skirts (and bbox skirts) in the cell-generation envelope.
      # Without this, clipping knew about an overhang triangle but no stone/pattern
      # cell was ever planned in that outside strip.
      face_tris.each do |triangle|
        triangle.each do |point|
          px = point[0].to_f; py = point[1].to_f
          plan_minx = px if px < plan_minx; plan_maxx = px if px > plan_maxx
          plan_miny = py if py < plan_miny; plan_maxy = py if py > plan_maxy
        end
      end
      cells = if is_panel
                panel_cells(plan_minx, plan_miny, plan_maxx, plan_maxy, s[:layout].to_s, s)
              elsif is_pattern
                pattern_cells(plan_minx, plan_miny, plan_maxx, plan_maxy,
                              s[:layout].to_s, s)
              else
                # The expanded plan bounds already include all axis skirts. Passing
                # zero side extensions avoids applying those same reaches twice in
                # the rect/brick generators.
                stone_cells(plan_minx, plan_miny, plan_maxx, plan_maxy, s[:layout].to_s, s)
              end
      # Optional plan-view corner rounding: fillet each cell's sharp footprint corners so
      # stones/patterns read as tumbled instead of knife-edged (the extruded solid keeps its
      # eased top edge on top of the rounded outline). Skipped for panels (crisp architectural
      # members). Radius scales with the piece size; round_poly_corners clamps per corner so
      # fillets never overlap on small cells. Rounding the cells here (not per-built-stone)
      # keeps the grout joints matching the rounded stones.
      rnd = is_panel ? 0.0 : [[s.fetch(:stone_round, 0.0).to_f, 0.0].max, 1.0].min
      # A custom tile's outline already carries its own curves; filleting every vertex
      # of a 26-point finger would only multiply the geometry.
      if s[:layout].to_s == "tile_custom" &&
         CustomTile::SELF_ROUNDED.include?(CustomTile.normalize(s[:custom_tile])[:shape])
        rnd = 0.0
      end
      if rnd > 0.001 && !cells.empty?
        rseg = 3 + (rnd * 3).round
        cells = cells.map do |c|
          next c if c.length < 3
          span = [c.map(&:first).max - c.map(&:first).min,
                  c.map(&:last).max - c.map(&:last).min].min
          radius = surface_detail(s[:layout], depth, span)[:radius] * rnd
          round_poly_corners(c, radius, rseg)
        end
      end
      total_cells = cells.length
      prog_every  = [total_cells / 40, 1].max # ~40 live status-bar updates per face
      flemish_header_mats = if s[:layout].to_s == "tile_flemish" && s.fetch(:flemish_accent, false)
                              shade_pool(face.model, "FlemishHeader_HZ", s.fetch(:tile_rgb2, [112, 62, 48]),
                                         s.fetch(:shade_count, 1))
                            else
                              []
                            end
      cells.each_with_index do |cell, ci|
        # Live per-piece progress in SketchUp's status bar (it DOES repaint mid-build,
        # unlike the frozen HTML dialog). Shows the true one-by-one build count.
        if (ci % prog_every).zero?
          pct = total_cells.zero? ? 100 : (ci * 100 / total_cells)
          Sketchup.set_status_text("Tile Crafter: building piece #{ci + 1} of #{total_cells} (#{pct}%)…")
        end
        next if cell.length < 3
        cell_area = poly_area2d(cell)
        cxs = cell.map { |q| q[0] }; cys = cell.map { |q| q[1] }
        cminx = cxs.min; cmaxx = cxs.max; cminy = cys.min; cmaxy = cys.max
        pieces = []
        triangle_candidates.call(cminx, cminy, cmaxx, cmaxy).each do |ti|
          t = face_tris[ti]
          bb = tri_bb[ti]
          next if bb[2] < cminx || bb[0] > cmaxx || bb[3] < cminy || bb[1] > cmaxy
          pc = clip_poly_to_convex(t, cell)
          wall_insets.each do |a, b, c|
            pc = clip_halfplane(pc, a, b, c)
            break if pc.empty?
          end
          pieces << pc if pc.length >= 3 && poly_area2d(pc) >= min_area
        end
        covered = pieces.inject(0.0) { |a, p| a + poly_area2d(p) }
        next if covered < min_area
        # Real col/row from the cell's POSITION (not the bare index ci) so checker/alt_rows
        # schemes actually alternate across stones, and the per-stone shade is position-stable.
        spitch = if is_panel
                   [s.fetch(:panel_member_w, 40.mm).to_f, 10.mm.to_f].max
                 elsif is_pattern
                   [[s[:tile_w].to_f, s[:tile_h].to_f].min, 10.mm.to_f].max
                 else
                   [s.fetch(:stone_scale, 250.mm).to_f, 10.mm.to_f].max
                 end
        scol = ((cell.inject(0.0) { |a, p| a + p[0] } / cell.length) / spitch).round
        srow = ((cell.inject(0.0) { |a, p| a + p[1] } / cell.length) / spitch).round
        mat = tpick.call(scol, srow)
        # Octagon-and-dot (4.8.8) is DEFINED by its contrasting dots (cabochons in a
        # plain field) — small dot cells take tile colour B in the single/original schemes.
        # Detect the dot by AREA, not vertex count: plan-corner rounding (on by default)
        # turns the 4-vertex dot into a ~16-vertex blob, so `cell.length <= 4` silently
        # missed it and the dots rendered as field colour. The dot is ≈0.17·tile_w² and the
        # octagon ≈0.83·tile_w², so a 0.35 threshold sits cleanly between them (and still
        # separates a rounded dot, whose area only shrinks).
        if s[:layout].to_s == "tile_octagon" &&
           cell_area < (s[:tile_w].to_f**2) * 0.35 &&
           %w[single original].include?(s.fetch(:color_scheme, "original").to_s)
          mat = get_or_create_material(face.model, "TileDot_HZ", s.fetch(:tile_rgb2, [40, 40, 45]).map(&:to_i))
        end
        # Optional traditional Flemish treatment: header ends use colour B while
        # stretchers keep the selected scheme/material. Headers are the narrow cells
        # (roughly half a stretcher); detect from coordinated geometry after insetting.
        if s[:layout].to_s == "tile_flemish" && s.fetch(:flemish_accent, false) &&
           (cmaxx - cminx) < s[:tile_w].to_f * 0.75
          mat = flemish_header_mats[Random.new(((scol * 73_856_093) ^ (srow * 19_349_663) ^ 0x51e2) & 0x7fffffff).rand(flemish_header_mats.length)] unless flemish_header_mats.empty?
        end
        profile_name = is_solar ? "SolarGlass_HZ" : s[:layout].to_s
      protected_original = s.fetch(:color_scheme, "original").to_s == "original" &&
                             orig_mat && mat == orig_mat
        apply_pbr_profile(mat, profile_name) unless protected_original
        edge_mat, core_mat = piece_finish_materials(face.model, s, mat)
        end_mat = if s[:layout].to_s == "tile_wood_plank" || PANEL_TYPES.key?(s[:layout].to_s) ||
                     %w[tile_shake tile_thatch].include?(s[:layout].to_s)
                    core_mat
                  end
        textured = !(mat.texture.nil? rescue TileCrafter.rescue_value("safe fallback", true, $!))
        uvp = nil
        if textured
          if uv_span
            uvp = uv_span
          else
            # Polygon/stone layouts bypass tile_face, so give them the same explicit
            # per-piece mapping and Randomize Texture contract. Mapping to the full
            # source cell also keeps cut pieces aligned with the uncut original.
            coords = if s.fetch(:randomize_texture, false)
                       square = ((cmaxx - cminx) - (cmaxy - cminy)).abs < 1.mm.to_f
                       directional = s[:layout].to_s == "tile_wood_plank" ||
                                     PANEL_TYPES.key?(s[:layout].to_s) ||
                                     ROOF_TYPES.include?(s[:layout].to_s)
                       random_uv((cminx * 1000.0).round, (cminy * 1000.0).round,
                                 square, directional)
                     else
                       [[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]]
                     end
            uvp = [
              Geom::Point3d.new(cminx, cminy, depth).transform(to_world), Geom::Point3d.new(coords[0][0], coords[0][1], 0),
              Geom::Point3d.new(cmaxx, cminy, depth).transform(to_world), Geom::Point3d.new(coords[1][0], coords[1][1], 0),
              Geom::Point3d.new(cmaxx, cmaxy, depth).transform(to_world), Geom::Point3d.new(coords[2][0], coords[2][1], 0),
              Geom::Point3d.new(cminx, cmaxy, depth).transform(to_world), Geom::Point3d.new(coords[3][0], coords[3][1], 0)
            ]
          end
        end

        # Surface relief: lift each stone and tilt its top by a deterministic per-stone
        # amount (stable across regen). `topz` is a PLANE kept at/above `depth`, so the
        # top stays planar and the bevel still fits; `d_use` is the flat-build height.
        topz = nil; d_use = depth
        if relief > 0.001
          rr   = Random.new(((ci * 2_654_435_761 + 12_345) ^ relief_seed) & 0x7fffffff)
          dd   = depth.to_f
          amp  = relief * surface_detail(s[:layout], dd, [cmaxx - cminx, cmaxy - cminy].min)[:relief]
          cx2  = cell.inject(0.0) { |a, p| a + p[0] } / cell.length
          cy2  = cell.inject(0.0) { |a, p| a + p[1] } / cell.length
          rad  = cell.map { |p| Math.hypot(p[0] - cx2, p[1] - cy2) }.max
          rad  = 1.mm.to_f if rad < 1.mm.to_f # only a divide-by-zero guard; keep the true (small) radius so tilt isn't muted
          tmag = rr.rand * amp * 0.5            # tilt rise across the radius
          lift = tmag + rr.rand * amp * 0.5     # base lift (>= tmag so the plane stays >= depth)
          ang  = rr.rand * 2.0 * Math::PI
          gx   = Math.cos(ang) * tmag / rad
          gy   = Math.sin(ang) * tmag / rad
          base = dd + lift
          topz  = lambda { |x, y| base + gx * (x - cx2) + gy * (y - cy2) }
        d_use = (base.to_l rescue TileCrafter.rescue_value("safe fallback", depth, $!))      # concave (flat) cut stones just get the height
          # Rotation jitter for PATTERN tiles (stone shapes are already irregular):
          # swing a fully-covered interior cell around its centre, grout-capped like
          # the grid tiles (corner travel ≤ grout/4, and ≤ the bed inset), so the
          # joint lines wander like a hand-laid floor. Boundary cells stay straight.
          if is_pattern && covered >= cell_area - min_area
            rdisp = relief * [s[:grout].to_f * 0.25, 0.5.mm.to_f].min # continuous, joint-bounded swing
            if rdisp > 1.0e-6 &&
               cminx > minx + rdisp && cmaxx < maxx - rdisp &&
               cminy > miny + rdisp && cmaxy < maxy - rdisp
              rot  = (rr.rand * 2.0 - 1.0) * (rdisp / rad)
              cosr = Math.cos(rot); sinr = Math.sin(rot)
              cell = cell.map { |px, py| dx = px - cx2; dy = py - cy2; [cx2 + dx * cosr - dy * sinr, cy2 + dx * sinr + dy * cosr] }
            end
          end
        end

        # Roof tiles: a FIXED course tilt (not the random relief jitter) — the top plane
        # rises toward the cell's down-slope (miny) edge so every tile reads as kicking
        # out over the course below, like lapped clay tiles. Overrides any relief tilt.
        if LAPPED_ROOF_TYPES.include?(s[:layout].to_s)
          topz = lapped_roof_top(cell, s, ci, relief, relief_seed)
          d_use = topz.call(cminx, cminy).to_l
        elsif is_roof && !is_barrel && !is_corr && !is_roman && !is_solar
          dd_r   = depth.to_f
          half_r = [(cmaxy - cminy) / 2.0, 1.mm.to_f].max
          halfx  = [(cmaxx - cminx) / 2.0, 1.mm.to_f].max
          rise   = [dd_r * 0.9, half_r * 0.5].min
          # Relief = weathering: a random per-tile lift + slight sideways tilt on top of the
          # fixed down-slope kick, so a hand-laid / aged roof isn't dead flat course-to-course.
          lift_w = 0.0; gx_w = 0.0
          if relief > 0.001
            rw   = Random.new(((ci * 2_654_435_761 + 777) ^ relief_seed) & 0x7fffffff)
            ampw = relief * [dd_r * 0.6, 4.mm.to_f].min
            lift_w = rw.rand * ampw
            gx_w   = (rw.rand * 2.0 - 1.0) * ampw / halfx
          end
          base_r = dd_r + rise + lift_w
          cxr    = (cminx + cmaxx) / 2.0
          topz   = lambda { |x, y| base_r - (y - cminy) * (rise / (2.0 * half_r)) + gx_w * (x - cxr) }
        d_use  = (base_r.to_l rescue TileCrafter.rescue_value("safe fallback", depth, $!))
        end

        # Bevel/round (and relief): a whole convex cell uses its outline directly; a CUT
        # cell still convex (a straight boundary cut) goes via its convex hull. A concave
        # cut, or no bevel+no relief, falls back to a flat (height-only) build_merged_tile.
        built = false
        if is_barrel
          # Mission barrel never falls back to a flat boundary tile: clipped pieces
          # keep the same pan-and-cover profile used by whole interior modules.
          built = build_spanish_barrel(ents, cell, pieces, depth, to_world, mat, ci, relief)
        elsif is_roof && !is_solar
          built = build_profiled_roof(ents, cell, pieces, depth, to_world, mat, s[:layout].to_s, topz)
        elsif bevel.to_f > 0.3.mm.to_f || relief > 0.001 || is_roof
          if covered >= cell_area - min_area
            shape = cell
          else
            hull  = convex_hull_2d(pieces.flatten(1))
            shape = (hull && (poly_area2d(hull) - covered).abs <= [min_area, covered * 0.02].max) ? hull : nil
          end
          # Cobbles/fieldstone read as cut flagstone with a flat (even tilted) top — dome
          # them. Amount scales with the stone size, capped so big fieldstones stay low.
          scfg     = STONE_TYPES[s[:layout].to_s] || {}
          dome_amt = scfg[:dome] ? [0.10 * [cmaxx - cminx, cmaxy - cminy].min, depth.to_f * 0.5, 8.mm.to_f].min : 0.0
          side_finish = covered >= cell_area - min_area ? edge_mat : core_mat
          stone_facet = STONE_TYPES.key?(s[:layout].to_s) && s[:layout].to_s != "stone_brick" && dome_amt <= 0.3.mm.to_f &&
                        relief > 0.08 && (mat.texture.nil? rescue TileCrafter.rescue_value("safe fallback", true, $!))
          built = build_stone(ents, shape, depth, bevel, to_world, mat, uvp, round_segs, topz,
                              soften: rnd > 0.001, dome: dome_amt, faceted: stone_facet,
                              side_mat: side_finish, core_mat: core_mat, end_mat: end_mat) if shape
        end
        if built
          if covered >= cell_area - min_area
            if is_seam
              apply_pbr_profile(mat, "StandingSeam_HZ") unless protected_original
              build_standing_seam_rib(ents, cell, depth, to_world, mat, edge_mat, s[:grout])
            elsif is_solar
              frame_mat = get_or_create_material(face.model, "SolarFrame_HZ", [72, 78, 86])
              cell_mat  = get_or_create_material(face.model, "SolarCell_HZ", [16, 35, 55])
              glass_mat = get_or_create_material(face.model, "SolarGlass_HZ", [44, 67, 82])
              detailed  = total_cells <= 96
              build_solar_details(ents, cell, depth, to_world, frame_mat, cell_mat, glass_mat, detailed)
            elsif s[:layout].to_s == "panel_shiplap"
              reveal = s.fetch(:panel_reveal, 3.2.mm).to_f
              orient = s.fetch(:panel_orient, "h").to_s
              limit = orient == "h" ? maxy : maxx
              build_shiplap_lap(ents, cell, depth, reveal, orient, to_world, mat, edge_mat, limit, face_tris)
            end
          end
          count += 1
        elsif !is_barrel && build_merged_tile(ents, pieces, d_use, to_world, mat, uvp,
                                               soften: rnd > 0.001,
                                               side_mat: (covered >= cell_area - min_area ? edge_mat : core_mat),
                                               core_mat: core_mat)
          if covered >= cell_area - min_area
            if is_seam
              apply_pbr_profile(mat, "StandingSeam_HZ") unless protected_original
              build_standing_seam_rib(ents, cell, depth, to_world, mat, edge_mat, s[:grout])
            elsif is_solar
              frame_mat = get_or_create_material(face.model, "SolarFrame_HZ", [72, 78, 86])
              cell_mat  = get_or_create_material(face.model, "SolarCell_HZ", [16, 35, 55])
              glass_mat = get_or_create_material(face.model, "SolarGlass_HZ", [44, 67, 82])
              detailed  = total_cells <= 96
              build_solar_details(ents, cell, depth, to_world, frame_mat, cell_mat, glass_mat, detailed)
            elsif s[:layout].to_s == "panel_shiplap"
              orient = s.fetch(:panel_orient, "h").to_s
              limit = orient == "h" ? maxy : maxx
              build_shiplap_lap(ents, cell, depth, s.fetch(:panel_reveal, 3.2.mm),
                                 orient, to_world, mat, edge_mat, limit, face_tris)
            end
          end
          count += 1
        end
      end

      # Joint fill (see build_joint_bed). Grass REPLACES the grout with a raised tufted
      # bed (it follows the Grout Color). Otherwise the joints are filled to `grout_fill`
      # of the depth with a crisp grout/mortar bed — real joints are grouted nearly
      # flush, not left as empty chasms down to the substrate. Panels keep their reveals
      # open (they are meant to read as gaps, not grouted joints).
      if count > 0 && !is_panel && !is_roof && !is_seam && s[:grout].to_f > 0.5.mm.to_f
        over = [s[:grout].to_f * 0.5, 0.8.mm.to_f].max
        # Cut the joint footprints at the same corner insets as the stones, or a
        # cell reaching into an inside corner covers (un-grouts) the corner joint.
        unless wall_insets.empty?
          cells = cells.map do |c|
            wall_insets.each { |a, b, cc| c = clip_halfplane(c, a, b, cc) }
            c
          end.select { |c| c.length >= 3 && poly_area2d(c) >= min_area }
        end
        if s.fetch(:stone_grass, false)
          # Grass joints sit ALMOST level with the stone/tile tops (like real grass
          # pavers) and never above them: base bed at 80% depth, blades rising to
          # ~0.5 mm below the surface.
          gh   = [depth.to_f * 0.8, 2.mm.to_f].max
          gh   = [gh, [depth.to_f - 0.5.mm.to_f, 1.mm.to_f].max].min
          tuft = [depth.to_f - 0.5.mm.to_f - gh, 0.0].max
          # Grass stands CLEAR of the stone walls (negative over) — overlapping bed
          # area under a stone would sprout render-grass up through it.
          clear = [s[:grout].to_f * 0.15, 0.3.mm.to_f].min
          build_joint_bed(ents, face, pts2d, cells, to_world, to_local, normal, gh, tuft, -clear, grout_mat)
        else
          fill = [[s.fetch(:grout_fill, 0.0).to_f, 0.0].max, 0.95].min
          # Per-type mortar depth: 0.85 flush is right for ashlar/brick/tile, but rough
          # masonry is pointed deeper (shadowed joints) and ledgestone is near-dry-laid.
          fill *= (STONE_TYPES[s[:layout].to_s] || {}).fetch(:fill_mult, 1.0)
          if fill > 0.01
            # Fill stops at the bevel shoulder, where real grout meets an eased edge.
            gh = surface_joint_height(depth, fill, bevel)
            # Mortar gets a heavier trowel ripple than tile grout, and a set of subtle
            # shade variants so the bed mottles like cured cement instead of one flat RGB.
            # Base the variants on grout_mat's ACTUAL colour (it may have been auto-
            # swapped, e.g. the wood-plank dark gap), not the raw setting.
            rip   = STONE_TYPES.key?(s[:layout].to_s) ? 0.4.mm.to_f : 0.25.mm.to_f
            gbase = ([grout_mat.color.red, grout_mat.color.green, grout_mat.color.blue] rescue TileCrafter.rescue_value("safe fallback", s[:grout_rgb], $!))
            gmats = (color_variants(face.model, "Grout_HZ", gbase, 0.06, 5) rescue TileCrafter.rescue_value("safe fallback", [grout_mat], $!))
            build_joint_bed(ents, face, pts2d, cells, to_world, to_local, normal, gh, 0.0, over, gmats, rip)
          end
        end
      end
      count
    end
    private_class_method :tile_stone_face

    # -------------------------------------------------------------------------
    # Tile a single face. Returns the number of tiles placed.
    # Fix 6: accepts shared `ents` instead of creating its own group per face.
    # -------------------------------------------------------------------------
    def self.tile_face(face, pick_mat, grout_mat, face_ids, edge_ids, ents, s = @settings)
      count = 0

      normal   = face.normal.normalize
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

      # Layout (pattern geometry). Diagonal and 45° herringbone just rotate the
      # tiling frame 45°; the rest of the math is shared.
      layout = s.fetch(:layout, "grid").to_s
      if layout == "diagonal" || layout == "herringbone" || layout == "herringbone90"
        angle = layout == "herringbone90" ? -Math::PI / 4.0 : Math::PI / 4.0
        c = Math.cos(angle); sn = Math.sin(angle)
        nx = Geom::Vector3d.new(xaxis.x * c + yaxis.x * sn, xaxis.y * c + yaxis.y * sn, xaxis.z * c + yaxis.z * sn)
        ny = Geom::Vector3d.new(yaxis.x * c - xaxis.x * sn, yaxis.y * c - xaxis.y * sn, yaxis.z * c - xaxis.z * sn)
        xaxis = nx.normalize; yaxis = ny.normalize
      end

      proj_origin = Geom::Point3d.new(0, 0, 0).project_to_plane(face.plane)
      to_world    = Geom::Transformation.axes(proj_origin, xaxis, yaxis, normal)
      to_local    = to_world.inverse

      pts2d = face.outer_loop.vertices.map { |v| v.position.transform(to_local) }
      minx  = pts2d.map(&:x).min;  maxx = pts2d.map(&:x).max
      miny  = pts2d.map(&:y).min;  maxy = pts2d.map(&:y).max
      loop_area2 = 0.0
      pts2d.each_with_index do |a, i|
        b = pts2d[(i + 1) % pts2d.length]
        loop_area2 += a.x * b.y - b.x * a.y
      end
      # For a simple outer loop, the right-hand normal is outward for a CCW loop
      # and the left-hand normal is outward for a CW loop. This remains correct on
      # concave faces and does not depend on a centroid that may land in a notch.
      outward_sign = loop_area2 >= 0.0 ? 1.0 : -1.0
      loop_edge_directions = {}
      (face.loops rescue TileCrafter.rescue_value("safe fallback", [face.outer_loop], $!)).each do |boundary_loop|
        loop_vertices = boundary_loop.vertices
        loop_edges = (boundary_loop.edges rescue TileCrafter.rescue_value("safe fallback", [], $!))
        next unless loop_vertices.length >= 3 && loop_edges.length == loop_vertices.length
        signed = 0.0
        loop_vertices.each_with_index do |a, i|
          b = loop_vertices[(i + 1) % loop_vertices.length]
          pa = a.position.transform(to_local); pb = b.position.transform(to_local)
          signed += pa.x * pb.y - pb.x * pa.y
        end
        loop_sign = signed >= 0.0 ? 1.0 : -1.0
        # The sign must point AWAY from the face material. That is the polygon's own
        # outward side for the outer loop, but the INWARD side (into the opening) for
        # a hole loop, whose material lies outside it. Using the winding alone pointed
        # every hole edge's lip into the wall, overlapping real triangles and dropping
        # the tiles around niches and windows.
        loop_sign = -loop_sign unless boundary_loop.outer?
        loop_edges.each_with_index do |boundary_edge, i|
          a = loop_vertices[i]; b = loop_vertices[(i + 1) % loop_vertices.length]
          loop_edge_directions[boundary_edge.entityID] = [a.entityID, b.entityID, loop_sign]
        end
      end


      # 2-D outlines (plain Float inches) used to CLIP each tile to the real face
      # shape in place_tile, so tiles are cut to fit every edge (wall borders AND
      # door/window openings) instead of being dropped whole. outer2d = boundary
      # (may be concave, e.g. a door notch to the floor); inner2d = enclosed holes
      # (windows). Inner loops are #loops minus the outer (Loop#outer? flags it);
      # Sketchup::Face has no #inner_loops.
      # Use SketchUp's OWN triangulation of the face (face.mesh) — it already
      # excludes EVERY opening, whether a concave notch in the outer loop OR a true
      # inner-loop hole (window/niche). Clipping these convex triangles to each cell
      # is the single, uniform way to cut tiles around any opening: a cell over an
      # opening simply has no triangle there, so no tile (and no bridging/fins/tabs).
      face_tris = []
      begin
        mesh = face.mesh
        (1..mesh.count_polygons).each do |pi|
          tri = mesh.polygon_points_at(pi)
          next unless tri && tri.length == 3
          face_tris << tri.map { |p| q = p.transform(to_local); [q.x.to_f, q.y.to_f] }
        end
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("tile_face", e)
      end

      step_x = s[:tile_w] + s[:grout]
      step_y = s[:tile_h] + s[:grout]
      depth  = s[:depth]
      relief_seed = s.fetch(:stone_seed, 0).to_i & 0x7fffffff

      # Texture span: one uploaded image spread across a tex_span_w × tex_span_h region
      # (repeating past it) instead of mapped per-tile — the SAME affine UV for every
      # tile, so the grout lines just cut through one continuous image.
      tex_span = s.fetch(:tex_span, false)
      uv_span  = nil
      if tex_span
        sw = [s.fetch(:tex_span_w, 1000.mm).to_f, 1.mm.to_f].max
        sh = [s.fetch(:tex_span_h, 1000.mm).to_f, 1.mm.to_f].max
        uv_span = [
          Geom::Point3d.new(minx, miny, depth).transform(to_world),           Geom::Point3d.new(0, 0, 0),
          Geom::Point3d.new(minx + sw, miny, depth).transform(to_world),      Geom::Point3d.new(1, 0, 0),
          Geom::Point3d.new(minx + sw, miny + sh, depth).transform(to_world), Geom::Point3d.new(1, 1, 0),
          Geom::Point3d.new(minx, miny + sh, depth).transform(to_world),      Geom::Point3d.new(0, 1, 0)
        ]
      end

      eff_minx = minx
      eff_maxx = maxx
      eff_miny = miny
      eff_maxy = maxy
      # On very small faces a fixed 1 mm tolerance can put one edge within the
      # tolerance of both bbox sides. Scale it down with the face so side detection
      # remains unambiguous while retaining the normal 1 mm modeling tolerance.
      tol      = [[1.mm.to_f, [maxx - minx, maxy - miny].min.to_f * 0.25].min, 1.0e-6].max
      min_tile = 0.01.mm   # below SketchUp tolerance add_face fails
      inset    = depth + s[:grout]
      # Per-side overhang: a TOP-facing face (treads, coping) extends its edge tiles
      # `depth` past EVERY edge the user SELECTED — whatever that edge's corner type
      # (external riser, free edge, or concave/wall) — so the top course overhangs
      # like real step / pool nosing exactly where the lines were drawn. The outward
      # direction comes from which bbox side the edge lies on. Merged into the edge
      # tile (a "skirt" added to the clip) so there's no separate sliver. Unselected
      # edges butt; an unselected internal wall corner is inset so perpendicular
      # tiled slabs don't intersect.
      cap_nx = cap_px = cap_ny = cap_py = 0.0
      skirts        = []
      oblique       = []   # edge-aligned overhang quads for layouts that rotate the frame
      oblique_edges = []   # selected oblique edges, retained for convex corner mitres
      wall_insets   = []   # oblique half-planes for unselected rising walls
      trim_edges    = []   # selected external edges (world p0,p1) to cap with a metal trim bar
      want_trim     = s.fetch(:edge_trim, false)     # selected edges → metal trim vs tile overhang
      # Per-side overhang reach (perpendicular span each side's skirt covers) so the
      # corner mitre only fills a corner that BOTH adjacent skirts actually reach.
      inf   = 1.0 / 0.0
      nx_lo = ny_lo = px_lo = py_lo =  inf
      nx_hi = ny_hi = px_hi = py_hi = -inf

      face.edges.each do |edge|
        selected_edge = edge_ids && edge_ids.include?(edge.entityID)
        # Only selected edges and other tiled faces can change the boundary.
        next unless selected_edge || (face_ids && face_ids.length > 1)

        edge_vertices = edge.vertices
        edge_v0_id = edge_vertices[0].entityID
        edge_v1_id = edge_vertices[1].entityID
        ep0   = edge_vertices[0].position
        ep1   = edge_vertices[1].position
        edge_direction = loop_edge_directions[edge.entityID]
        edge_sign = edge_direction ? edge_direction[2] : outward_sign
        if edge_direction && edge_vertices[0].entityID == edge_direction[1] &&
           edge_vertices[1].entityID == edge_direction[0]
          ep0, ep1 = ep1, ep0
          edge_v0_id, edge_v1_id = edge_v1_id, edge_v0_id
        end
        v0    = ep0.transform(to_local)
        v1    = ep1.transform(to_local)
        mid_x = (v0.x + v1.x) / 2.0
        mid_y = (v0.y + v1.y) / 2.0

        # A coplanar neighbour with no non-coplanar one usually means the edge is
        # interior to the tiled surface (the face is merely split here). Keep an
        # explicitly selected split edge actionable, and probe for a separate
        # geometric butt before discarding an unselected edge.
        has_coplanar = edge.faces.any? { |f| f != face && face.normal.dot(f.normal).abs > 0.99 }
        has_topo_ncp = edge.faces.any? { |f| f != face && face.normal.dot(f.normal).abs <= 0.99 }
        geometric_neighbours = nil
        if has_coplanar && !has_topo_ncp
          geometric_neighbours = nonplanar_neighbours(face, edge, ep0, ep1)
          next if geometric_neighbours.empty? && !selected_edge
        end

        # SELECTED edge → it overhangs, full stop, on ANY face orientation: floors,
        # treads and coping, but ALSO walls / columns that stick out. The user drew the
        # line to say "overhang here", so honour it whatever the corner type — outward is
        # away from the face interior (which bbox side the edge sits on, or the oblique
        # perpendicular). "Metal edge trim" swaps the lip for a nosing bar; never inset.
        # (Pick only open/convex edges — a line against another face overhangs into it.)
        if selected_edge
          # A SELECTED edge shared by two tiled faces is a corner: only ONE face overhangs it
          # (the winner) so the lip wraps cleanly instead of two lips colliding; the loser
          # butts flush. overhang_winner? picks the more top-facing face, else the larger one.
          next unless overhang_winner?(face, edge, face_ids)
          if want_trim
            trim_edges << [ep0, ep1, edge_sign]
          else
            d   = depth
            ex0 = [v0.x, v1.x].min.to_f; ex1 = [v0.x, v1.x].max.to_f
            ey0 = [v0.y, v1.y].min.to_f; ey1 = [v0.y, v1.y].max.to_f
            if (mid_x - minx).abs < tol
              cap_nx = d; skirts << [(minx - d).to_f, ey0, minx.to_f, ey1]
              nx_lo = [nx_lo, ey0].min; nx_hi = [nx_hi, ey1].max
            elsif (mid_x - maxx).abs < tol
              cap_px = d; skirts << [maxx.to_f, ey0, (maxx + d).to_f, ey1]
              px_lo = [px_lo, ey0].min; px_hi = [px_hi, ey1].max
            elsif (mid_y - miny).abs < tol
              cap_ny = d; skirts << [ex0, (miny - d).to_f, ex1, miny.to_f]
              ny_lo = [ny_lo, ex0].min; ny_hi = [ny_hi, ex1].max
            elsif (mid_y - maxy).abs < tol
              cap_py = d; skirts << [ex0, maxy.to_f, ex1, (maxy + d).to_f]
              py_lo = [py_lo, ex0].min; py_hi = [py_hi, ex1].max
            else
              # Edge not aligned to a bbox side: the face frame can be rotated or the
              # selected boundary can be oblique, so the axis-aligned skirts above never
              # fire. Build the overhang as a strip along the ACTUAL edge, offset outward
              # by `d`; convex corner joins are added below.
              ev_x = (v1.x - v0.x).to_f; ev_y = (v1.y - v0.y).to_f
              pl   = Math.sqrt(ev_x * ev_x + ev_y * ev_y)
              if pl > 1.0e-9
                dd = depth.to_f
                ox = edge_sign * ev_y / pl
                oy = -edge_sign * ev_x / pl                             # unit outward normal
                vx0 = v0.x.to_f; vy0 = v0.y.to_f; vx1 = v1.x.to_f; vy1 = v1.y.to_f
                oblique << [[vx0, vy0], [vx1, vy1],
                            [vx1 + ox * dd, vy1 + oy * dd], [vx0 + ox * dd, vy0 + oy * dd]]
                oblique_edges << [edge_v0_id, edge_v1_id,
                                  [vx0, vy0], [vx1, vy1], ox, oy, edge_sign]
              end
            end
          end
          next
        end

        # UNSELECTED edge: nothing to overhang. The only treatment is a wall-collision
        # inset — at an internal/concave corner where a tiled wall RISES and this face
        # "loses", pull this face in so the two perpendicular tiled slabs don't
        # intersect. External/free edges just butt.
        nbrs   = geometric_neighbours || nonplanar_neighbours(face, edge, ep0, ep1)
        rising = nbrs.select { |nf| edge_rises?(face, nf, ep0, ep1) }
        next if rising.empty?
        nf = rising.find { |x| face_ids && face_ids.include?(x.entityID) }
        next unless nf
        my_z = face.normal.z.abs.round(4)
        az   = nf.normal.z.abs.round(4)
        loses = if (my_z - az).abs > 0.05
                  my_z > az
                else
                  # Array has no #> (not Comparable) — compare via #<=>.
                  n = face.normal; an = nf.normal
                  ([n.x.round(6), n.y.round(6), n.z.round(6)] <=>
                   [an.x.round(6), an.y.round(6), an.z.round(6)]) > 0
                end
        next unless loses
        # Clamp each inset at the face centre so two opposing wall insets can never
        # cross (crossing inverted eff bounds and silently emptied a narrow strip —
        # worse as tile depth grew, since inset = depth + grout).
        if (mid_x - minx).abs < tol
          eff_minx = [eff_minx, [minx + inset, (minx + maxx) / 2.0].min].max
        elsif (mid_x - maxx).abs < tol
          eff_maxx = [eff_maxx, [maxx - inset, (minx + maxx) / 2.0].max].min
        elsif (mid_y - miny).abs < tol
          eff_miny = [eff_miny, [miny + inset, (miny + maxy) / 2.0].min].max
        elsif (mid_y - maxy).abs < tol
          eff_maxy = [eff_maxy, [maxy - inset, (miny + maxy) / 2.0].max].min
        else
          # Any edge that is not aligned to the local bbox needs an oblique
          # half-plane, regardless of the selected layout. This matters for a
          # diagonal wall edge on grid, 90-degree herringbone, basketweave, or
          # jointed slabs as well as for the rotated layouts.
          ev_x = (v1.x - v0.x).to_f; ev_y = (v1.y - v0.y).to_f
          pl   = Math.sqrt(ev_x * ev_x + ev_y * ev_y)
          if pl > 1.0e-9
            nx = edge_sign * ev_y / pl
            ny = -edge_sign * ev_x / pl
            wall_insets << [nx, ny, nx * mid_x.to_f + ny * mid_y.to_f - inset.to_f]
          end
        end
      end
      # Turn the axis-aligned losing-wall insets into clip half-planes, as the stone
      # engine does. eff_* alone only narrowed the planning bounds, and the placement
      # envelope below is re-grown to every face triangle (for skirts), so at an
      # inside corner both walls' tiles ran into the corner, overlapping, with no
      # grout joint between them.
      wall_insets << [-1.0, 0.0, -eff_minx.to_f] if eff_minx > minx + 1.0e-9
      wall_insets << [1.0, 0.0, eff_maxx.to_f] if eff_maxx < maxx - 1.0e-9
      wall_insets << [0.0, -1.0, -eff_miny.to_f] if eff_miny > miny + 1.0e-9
      wall_insets << [0.0, 1.0, eff_maxy.to_f] if eff_maxy < maxy - 1.0e-9
      # Add the overhang strips to the clip triangulation so the extended edge
      # tiles build past the edge as one continuous tile (no separate sliver).
      skirts.each do |r|
        face_tris << [[r[0], r[1]], [r[2], r[1]], [r[2], r[3]]]
        face_tris << [[r[0], r[1]], [r[2], r[3]], [r[0], r[3]]]
      end
      # Oblique overhang quads (non-bbox edges) — split each into two triangles.
      oblique.each do |q|
        face_tris << [q[0], q[1], q[2]]
        face_tris << [q[0], q[2], q[3]]
      end

      # At a convex vertex where two oblique selected edges meet, each strip ends at
      # its own offset point and leaves the outer wedge between those points empty.
      # Join the two offset lines with a miter triangle. Concave vertices are skipped:
      # their strips overlap by design, so adding the same triangle would double-cover
      # the notch and inflate the covered-area calculation.
      unless oblique_edges.empty?
        oblique_at_vertex = {}
        oblique_edges.each do |record|
          oblique_at_vertex[record[0]] ||= []
          oblique_at_vertex[record[0]] << [record, record[2]]
          oblique_at_vertex[record[1]] ||= []
          oblique_at_vertex[record[1]] << [record, record[3]]
        end
        oblique_at_vertex.each do |vertex_id, incident|
          next unless incident.length == 2
          first, second = incident
          record_a, vertex = first
          record_b, _other_vertex = second
          next unless record_a[6].to_f.to_i == record_b[6].to_f.to_i
          other_a = record_a[0] == vertex_id ? record_a[3] : record_a[2]
          other_b = record_b[0] == vertex_id ? record_b[3] : record_b[2]
          d1x = other_a[0].to_f - vertex[0].to_f
          d1y = other_a[1].to_f - vertex[1].to_f
          d2x = other_b[0].to_f - vertex[0].to_f
          d2y = other_b[1].to_f - vertex[1].to_f
          l1 = Math.hypot(d1x, d1y); l2 = Math.hypot(d2x, d2y)
          next if l1 <= 1.0e-9 || l2 <= 1.0e-9
          turn = d1x * d2y - d1y * d2x
          next unless turn * record_a[6].to_f < -1.0e-9

          dd = depth.to_f
          p1 = [vertex[0].to_f + record_a[4].to_f * dd,
                vertex[1].to_f + record_a[5].to_f * dd]
          p2 = [vertex[0].to_f + record_b[4].to_f * dd,
                vertex[1].to_f + record_b[5].to_f * dd]
          denom = d1x * d2y - d1y * d2x
          next if denom.abs <= 1.0e-9
          wx = p2[0] - p1[0]; wy = p2[1] - p1[1]
          along = (wx * d2y - wy * d2x) / denom
          miter = [p1[0] + along * d1x, p1[1] + along * d1y]
          next if Math.hypot(miter[0] - vertex[0].to_f, miter[1] - vertex[1].to_f) > dd * 4.0
          next if ((miter[0] - vertex[0].to_f) * record_a[4].to_f +
                   (miter[1] - vertex[1].to_f) * record_a[5].to_f) < dd - 1.0e-6
          next if ((miter[0] - vertex[0].to_f) * record_b[4].to_f +
                   (miter[1] - vertex[1].to_f) * record_b[5].to_f) < dd - 1.0e-6
          next if poly_area2d([p1, miter, p2]) <= 1.0e-12
          face_tris << [p1, miter, p2]
        end
      end

      # Mitre the overhang corners. Each strip only covers its own side, so where two
      # perpendicular selected edges meet, the d×d OUTER corner square is covered by
      # neither strip — leaving the lip notched ("cut off") at the corner. Fill that
      # square so the overhang wraps cleanly around every two-sided corner.
      # A mitre square can overlap a partial skirt at a rare split/rounded
      # corner. Subtract all existing skirt rectangles before triangulating the
      # square so face_tris remains an area partition, not an overlapping sum.
      subtract_rect = lambda do |rect, cutters|
        pending = [rect]
        cutters.each do |cut|
          next_pending = []
          pending.each do |piece|
            px0, py0, px1, py1 = piece
            qx0, qy0, qx1, qy1 = cut
            ix0 = [px0, qx0].max; iy0 = [py0, qy0].max
            ix1 = [px1, qx1].min; iy1 = [py1, qy1].min
            if ix1 <= ix0 || iy1 <= iy0
              next_pending << piece
              next
            end
            next_pending << [px0, py0, ix0, py1] if ix0 > px0 && py1 > py0
            next_pending << [ix1, py0, px1, py1] if px1 > ix1 && py1 > py0
            next_pending << [ix0, py0, ix1, iy0] if ix1 > ix0 && iy0 > py0
            next_pending << [ix0, iy1, ix1, py1] if ix1 > ix0 && py1 > iy1
          end
          pending = next_pending
          break if pending.empty?
        end
        pending
      end
      mitre_rects = []
      add_rect_tris = lambda do |r|
        x0, y0, x1, y1 = r
        next if x1 - x0 <= 1.0e-9 || y1 - y0 <= 1.0e-9
        face_tris << [[x0, y0], [x1, y0], [x1, y1]]
        face_tris << [[x0, y0], [x1, y1], [x0, y1]]
      end
      corner = lambda do |cx0, cy0, cx1, cy1|
        square = [cx0, cy0, cx1, cy1]
        pieces = subtract_rect.call(square, skirts + mitre_rects)
        pieces.each { |piece| add_rect_tris.call(piece) }
        mitre_rects.concat(pieces)
      end

      # Only join skirts that both reach the actual bbox corner. On a chamfered
      # or notched face, selected perpendicular sides need not meet there.
      d_corner = depth.to_f
      if cap_nx > 0.0 && cap_ny > 0.0 && nx_lo <= miny + tol && ny_lo <= minx + tol
        corner.call(minx - d_corner, miny - d_corner, minx, miny)
      end
      if cap_nx > 0.0 && cap_py > 0.0 && nx_hi >= maxy - tol && py_lo <= minx + tol
        corner.call(minx - d_corner, maxy, minx, maxy + d_corner)
      end
      if cap_px > 0.0 && cap_ny > 0.0 && px_lo <= miny + tol && ny_hi >= maxx - tol
        corner.call(maxx, miny - d_corner, maxx + d_corner, miny)
      end
      if cap_px > 0.0 && cap_py > 0.0 && px_hi >= maxy - tol && py_hi >= maxx - tol
        corner.call(maxx, maxy, maxx + d_corner, maxy + d_corner)
      end

      # Keep the finish/capture/trim phase alive even when opposing wall insets
      # consume a very narrow strip. The placement lambda below naturally skips
      # non-positive cells, while the caller can then restore the captured source
      # material for a genuine zero-piece result instead of leaving the face in a
      # half-painted state or dropping a selected edge trim.

      # Align the tiling grid to the face's OWN tiled region (its min corner) so the
      # first course is a FULL tile and the cut falls at the far edge. Previously the
      # grid snapped to the model's world origin (start = minx - minx % step), which
      # sliced the first tile to a width that depended only on where the face sat in
      # space — e.g. "30, 60, 60…" instead of "60, 60, …, 30". Computed here, after
      # any wall inset has finalised eff_min*, so a full tile sits flush at the inset.
      # Grid offset: shift WHERE the grout lines begin, by an independent DISTANCE in each
      # in-plane axis (project units; it wraps within one tile pitch). 0 = a full tile
      # flush at the corner. The grid still fills the whole face — only its phase moves.
      offx    = s.fetch(:offset_x, 0.0).to_f
      offy    = s.fetch(:offset_y, 0.0).to_f
      placement_minx = eff_minx
      placement_maxx = eff_maxx
      placement_miny = eff_miny
      placement_maxy = eff_maxy
      # Selected oblique edges can add skirt/mitre triangles outside the face
      # bbox. Include those triangles in the course envelope so the layout
      # actually places tiles over the overhang instead of clipping them back to
      # the original rectangle.
      face_tris.each do |triangle|
        triangle.each do |point|
          px = point[0].to_f
          py = point[1].to_f
          placement_minx = px if px < placement_minx
          placement_maxx = px if px > placement_maxx
          placement_miny = py if py < placement_miny
          placement_maxy = py if py > placement_maxy
        end
      end
      phx     = offx % step_x.to_f
      phy     = offy % step_y.to_f
      start_x = phx > 1.0e-6 ? placement_minx + phx - step_x : placement_minx
      start_y = phy > 1.0e-6 ? placement_miny + phy - step_y : placement_miny

      # Capture the face's TRUE original material so the "original" scheme stays
      # idempotent across re-runs. First tiling stores it as an attribute; on later
      # runs face.material is already Grout_HZ, so read the stored one back — otherwise
      # every "original" tile would turn grout-grey on the second Generate.
      orig_mat = captured_original_material(face)

      # Grass joints: the raised grass BED carries the green (see build_joint_bed);
      # the substrate showing between the blades and the tile walls must stay the
      # face's OWN material, not be painted grout-green. Every other fill paints the
      # face with grout so joints read as grouted down to the substrate.
      face_base = s.fetch(:stone_grass, false) ? orig_mat : grout_mat
      face.material      = face_base
      face.back_material = face_base

      # Effective tile-material picker: "original" overrides the global colour
      # picker with this face's captured material (per-face, so it's done here).
      tpick = (s.fetch(:color_scheme, "original") == "original") ? lambda { |_c, _r| orig_mat } : pick_mat

      diagonal_layout = %w[diagonal tile_jointed].include?(s[:layout].to_s)
      offset_ratio_x = diagonal_layout ? 0.0 : s.fetch(:offset_ratio, 0.0).to_f
      offset_ratio_y = diagonal_layout ? 0.0 : s.fetch(:offset_ratio_y, 0.0).to_f
      corner_r     = s.fetch(:corner_r, 0.0) # edge-bevel amount (mm); see build_tile
      # Plan-view corner rounding: the SAME "Round corners" control the stone engine uses
      # (stone_round, 0..1) now fillets grid/herringbone tile footprints too — a rounded /
      # cushion-edge tile instead of a knife-cornered square. 0 keeps the crisp square tile.
      trnd         = [[s.fetch(:stone_round, 0.0).to_f, 0.0].max, 1.0].min
      rseg         = 3 + (trnd * 3).round
      # A chamfer is one planar band; a bullnose uses four circular arc steps.
      round_segs   = s.fetch(:round_edge, false) ? 4 : 1
      min_area     = MIN_GEOMETRY_AREA # ignore sub-1 mm² clipped slivers
      randomize    = s.fetch(:randomize_texture, false) # per-tile UV variation (image only)
      sq_tol       = 1.mm.to_f                           # treat near-square tiles as square
      # Surface relief for tiles: a small deterministic per-tile lift + tilt + swing so
      # every tile catches light a little differently and the grout lines wander a hair
      # — the lippage of a real hand-laid / handmade (zellige) surface. Amplitude is a
      # fraction of the stone relief; the rotation is capped by the grout gap so two
      # neighbouring tiles can never touch (corner travel ≤ grout/4 each).
      relief_v     = [[s.fetch(:relief, 0.0).to_f, 0.0].max, 1.0].min
      relief_amp   = relief_v * surface_detail(s[:layout], depth, [s[:tile_w].to_f, s[:tile_h].to_f].min)[:relief]
      # Scale rotation continuously with relief; low settings keep straight joints.
      rot_disp     = relief_v * [s[:grout].to_f * 0.25, 0.5.mm.to_f].min
      # Footprints of every placed tile, collected for the raised grout/grass bed below.
      grout_fill   = [[s.fetch(:grout_fill, 0.0).to_f, 0.0].max, 0.95].min
      grass        = s.fetch(:stone_grass, false)
      fill_bed     = (grass || grout_fill > 0.01) && s[:grout].to_f > 0.5.mm.to_f
      placed_cells = []
      attempted_cells = 0

      # Places one tile given its full (pre-clip) rectangle in local coords and a
      # (col,row) for the colour scheme. The cell is clipped to the effective
      # bounds, then CUT to the real face outline (and around any opening) so it
      # fills right up to every edge. Full interior tiles keep the bevel; cut
      # tiles are built flat (a raw-cut edge, like real tiles). Shared by layouts.
      place_tile = lambda do |fx1, fy1, fx2, fy2, gcol, grow|
        attempted_cells += 1
        if attempted_cells > CELL_CAP
          raise CellBudgetExceeded, "Tile layout would exceed the #{CELL_CAP}-cell safety limit. Increase the tile size or select a smaller area."
        end
        tx1 = [fx1, placement_minx].max
        tx2 = [fx2, placement_maxx].min
        ty1 = [fy1, placement_miny].max
        ty2 = [fy2, placement_maxy].min
        # Sliver below SketchUp tolerance makes add_face raise → skip.
        next if (tx2 - tx1) <= min_tile || (ty2 - ty1) <= min_tile

        # Overhang: the edge tile touching an external edge (it may end up to a
        # grout-width short of the edge) extends `cap_*` past it as part of THIS
        # tile, so the top course overhangs as one continuous tile (no sliver).
        cap_tol = s[:grout].to_f + 0.001
        tx1 = (minx - cap_nx).to_f if cap_nx > 0 && tx1 <= minx + cap_tol
        tx2 = (maxx + cap_px).to_f if cap_px > 0 && tx2 >= maxx - cap_tol
        ty1 = (miny - cap_ny).to_f if cap_ny > 0 && ty1 <= miny + cap_tol
        ty2 = (maxy + cap_py).to_f if cap_py > 0 && ty2 >= maxy - cap_tol

        rx1 = tx1.to_f; ry1 = ty1.to_f; rx2 = tx2.to_f; ry2 = ty2.to_f
        rect_area = (rx2 - rx1) * (ry2 - ry1)
        # Clip the face's own triangulation (openings already excluded by SketchUp)
        # to this cell. The covered area tells us, with no classify_point and no
        # S-H bridging, exactly how much of the cell is real wall.
        cell_pieces = face_tris.map do |t|
          piece = clip_to_rect(t, rx1, ry1, rx2, ry2)
          wall_insets.each do |a, b, c|
            piece = clip_halfplane(piece, a, b, c)
            break if piece.empty?
          end
          piece
        end
                               .select { |p| poly_area2d(p) >= min_area }
        covered = cell_pieces.inject(0.0) { |a, p| a + poly_area2d(p) }
        next if covered < min_area # cell entirely on an opening / off the face

        tile_mat = tpick.call(gcol, grow)
        edge_mat, core_mat = piece_finish_materials(face.model, s, tile_mat)
        end_mat = s[:layout].to_s == "tile_wood_plank" ? core_mat : nil
        textured = (!tile_mat.texture.nil? rescue TileCrafter.rescue_value("safe fallback", false, $!))
        uv = nil
        if textured
          if tex_span
            uv = uv_span # one continuous image across the span; grout cuts through it
          else
            # UV corners for this cell, in model-corner order (bl, br, tr, tl). Default
            # maps the whole cell to 0..1 so the texture aligns across cut tiles.
            # "Randomize texture" instead gives each tile a flipped/rotated, slightly
            # zoomed random crop (keyed to its position) to break the obvious repeat.
            c = if randomize
                  sqr = ((fx2.to_f - fx1.to_f) - (fy2.to_f - fy1.to_f)).abs < sq_tol
                  directional = s[:layout].to_s == "tile_wood_plank" ||
                                PANEL_TYPES.key?(s[:layout].to_s) || ROOF_TYPES.include?(s[:layout].to_s)
                  random_uv((fx1.to_f * 1000.0).round, (fy1.to_f * 1000.0).round, sqr, directional)
                else
                  [[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]]
                end
            uv = [
              Geom::Point3d.new(tx1, ty1, depth).transform(to_world), Geom::Point3d.new(c[0][0], c[0][1], 0),
              Geom::Point3d.new(tx2, ty1, depth).transform(to_world), Geom::Point3d.new(c[1][0], c[1][1], 0),
              Geom::Point3d.new(tx2, ty2, depth).transform(to_world), Geom::Point3d.new(c[2][0], c[2][1], 0),
              Geom::Point3d.new(tx1, ty2, depth).transform(to_world), Geom::Point3d.new(c[3][0], c[3][1], 0)
            ]
          end
        end
        paint_uv = lambda { |f| (f.position_material(tile_mat, uv, true) rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if uv && f && f.valid? }

        if covered >= rect_area - min_area
          # Whole cell is on the wall (no opening touches it) — full bevelled tile.
          bv    = clamp_bevel(rx2 - rx1, ry2 - ry1, depth, corner_r)
          # Material-scale fillets avoid pill-shaped large tiles. The polygon helper
          # also clamps each corner to its adjacent edge lengths.
          # `fcell` is the footprint recorded for
          # the grout/grass bed — the rounded outline when rounding, so the joint bed fills
          # the little corner notches between rounded tiles instead of leaving bare wall.
          rrad  = trnd * surface_detail(s[:layout], depth, [rx2 - rx1, ry2 - ry1].min)[:radius]
          fcell = [[rx1, ry1], [rx2, ry1], [rx2, ry2], [rx1, ry2]]
          built = false
          if relief_amp > 1.0e-6
            # Lippage: lift + tilt this tile's top by a deterministic per-tile amount
            # (seeded from col/row, like the shade pick) via the stone builder, which
            # already carries a bevel on a tilted planar top.
            rr   = Random.new(((gcol.to_i * 73_856_093) ^ (grow.to_i * 19_349_663) ^ relief_seed ^ 0x2545f49) & 0x7fffffff)
            tmag = rr.rand * relief_amp * 0.5     # tilt rise across the radius
            lift = tmag + rr.rand * relief_amp * 0.5 # base lift (>= tmag: plane stays >= depth)
            ang  = rr.rand * 2.0 * Math::PI
            rcx  = (rx1 + rx2) / 2.0; rcy = (ry1 + ry2) / 2.0
            rad  = Math.hypot(rx2 - rcx, ry2 - rcy)
            rad  = 1.mm.to_f if rad < 1.mm.to_f
            gx   = Math.cos(ang) * tmag / rad
            gy   = Math.sin(ang) * tmag / rad
            bz   = depth.to_f + lift
            topz = lambda { |x, y| bz + gx * (x - rcx) + gy * (y - rcy) }
            poly = [[rx1, ry1], [rx2, ry1], [rx2, ry2], [rx1, ry2]]
            # Rotation jitter: swing the whole tile a hair around its centre so the
            # grout lines wander like a hand-laid floor. INTERIOR tiles only — edge
            # tiles stay set straight against the border, like a real installation —
            # and the travel cap keeps every joint at least half the grout gap wide.
            if rot_disp > 1.0e-6 &&
               rx1 > eff_minx.to_f + rot_disp && rx2 < eff_maxx.to_f - rot_disp &&
               ry1 > eff_miny.to_f + rot_disp && ry2 < eff_maxy.to_f - rot_disp
              rot  = (rr.rand * 2.0 - 1.0) * (rot_disp / rad)
              cosr = Math.cos(rot); sinr = Math.sin(rot)
              poly = poly.map { |px, py| dx = px - rcx; dy = py - rcy; [rcx + dx * cosr - dy * sinr, rcy + dx * sinr + dy * cosr] }
            end
            if rrad > 1.0e-6
              poly = round_poly_corners(poly, rrad, rseg)
              fcell = poly
            end
            built = build_stone(ents, poly, depth, bv, to_world, tile_mat, uv, round_segs, topz,
                                soften: rrad > 1.0e-6, side_mat: edge_mat, core_mat: core_mat, end_mat: end_mat)
          elsif rrad > 1.0e-6
            # Flat rounded tile: build the filleted footprint directly (build_tile only makes
            # a square). A bevelled tile goes through build_stone (eased top edge on the
            # rounded outline); a flat tile extrudes the outline via build_merged_tile.
            fcell = round_poly_corners([[rx1, ry1], [rx2, ry1], [rx2, ry2], [rx1, ry2]], rrad, rseg)
            built = build_stone(ents, fcell, depth, bv, to_world, tile_mat, uv, round_segs, nil,
                                soften: true, side_mat: edge_mat, core_mat: core_mat, end_mat: end_mat) if bv > 0.3.mm.to_f
            built ||= (build_merged_tile(ents, [fcell], depth, to_world, tile_mat, uv,
                                          soften: true, side_mat: edge_mat, core_mat: core_mat) ? true : false)
          end
          unless built
            top = build_tile(ents, tx1, ty1, tx2, ty2, depth, bv, to_world, tile_mat,
                             round_segs, edge_mat, core_mat, end_mat)
            next unless top
            paint_uv.call(top)
            fcell = [[rx1, ry1], [rx2, ry1], [rx2, ry2], [rx1, ry2]] # square fallback → square joint footprint
          end
          count += 1
          placed_cells << fcell if fill_bed
        else
          # Cut tile (cell straddles a wall edge or an opening). Merge the clipped
          # triangle pieces into clean face(s) and extrude. Disjoint wall parts on
          # either side of an opening stay separate — no bridge, no tab.
          d_cut = depth
          if relief_amp > 1.0e-6
            # Cut tiles join the lippage too (lift only, no tilt/swing) so a border
            # course doesn't read as one dead-flat strip beside relieved full tiles.
            rr    = Random.new(((gcol.to_i * 73_856_093) ^ (grow.to_i * 19_349_663) ^ relief_seed ^ 0x2545f49) & 0x7fffffff)
            d_cut = depth.to_f + rr.rand * relief_amp * 0.5
          end
          if build_merged_tile(ents, cell_pieces, d_cut, to_world, tile_mat, uv,
                               side_mat: core_mat, core_mat: core_mat)
            count += 1
            if fill_bed
              # The joint footprint stops at the corner inset too; the full cell
              # rectangle would cover (and so un-grout) the inside-corner joint.
              bed_cell = [[rx1, ry1], [rx2, ry1], [rx2, ry2], [rx1, ry2]]
              wall_insets.each { |a, b, c| bed_cell = clip_halfplane(bed_cell, a, b, c) }
              placed_cells << bed_cell if bed_cell.length >= 3 && poly_area2d(bed_cell) >= min_area
            end
          end
        end
      end

      case layout
      when "herringbone", "herringbone90"
        herringbone_each(placement_minx, placement_miny, placement_maxx, placement_maxy,
                         s[:tile_w], s[:tile_h], s[:grout], offx, offy) do |x1, y1, x2, y2, c2, r2|
          place_tile.call(x1, y1, x2, y2, c2, r2)
        end
      when "basketweave"
        basketweave_each(placement_minx, placement_miny, placement_maxx, placement_maxy,
                         s[:tile_w], s[:tile_h], s[:grout], offx, offy) do |x1, y1, x2, y2, c2, r2|
          place_tile.call(x1, y1, x2, y2, c2, r2)
        end
      else # grid / diagonal (offset bond)
        y = start_y
        row = 0
        y_limit = placement_maxy + (offset_ratio_y.abs > 1.0e-6 ? s[:tile_h].to_f : 0.0)
        while y < y_limit
          # Bond phase is FACE-RELATIVE (row 0,1,2… from this face's own start), so two
          # identical faces at different positions share the same running-bond start
          # instead of one set by absolute world position. (½ = running, ⅓ = third.)
          frac_x = (row * offset_ratio_x) % 1.0
          frac_x = 0.0 if frac_x > 1.0 - 1e-6
          x      = start_x - s[:tile_w] * frac_x
          col  = 0
          while x < placement_maxx
            frac_y = (col * offset_ratio_y) % 1.0
            frac_y = 0.0 if frac_y > 1.0 - 1e-6
            yy     = y - s[:tile_h] * frac_y
            place_tile.call(x, yy, x + s[:tile_w], yy + s[:tile_h], col, row)
            x += step_x
            col += 1
          end
          y += step_y
          row += 1
        end
      end

      # Raised joint bed (see build_joint_bed). Grass replaces the grout with a
      # tufted bed sitting just below the tile tops (outdoor pavers); otherwise the
      # joints fill to `grout_fill` of the depth — real grout lines sit nearly flush
      # with the tile face, not down at the bare substrate. The grout fill stops at
      # the bevel shoulder, where real grout meets an eased edge.
      if count > 0 && fill_bed && !placed_cells.empty?
        over = [s[:grout].to_f * 0.5, 0.8.mm.to_f].max
        if grass
          gh   = [depth.to_f * 0.8, 2.mm.to_f].max
          gh   = [gh, [depth.to_f - 0.5.mm.to_f, 1.mm.to_f].max].min
          tuft = [depth.to_f - 0.5.mm.to_f - gh, 0.0].max
          # Grass stands CLEAR of the tile walls (negative over) — overlapping bed
          # area under a tile would sprout render-grass up through it.
          clear = [s[:grout].to_f * 0.15, 0.3.mm.to_f].min
          build_joint_bed(ents, face, pts2d, placed_cells, to_world, to_local, normal, gh, tuft, -clear, grout_mat)
        else
          bvf = corner_r.to_f
          gh  = surface_joint_height(depth, grout_fill, bvf)
          # Shade variants mottle the bed like cured cement (see tile_stone_face).
          gmats = (color_variants(face.model, "Grout_HZ", s[:grout_rgb], 0.06, 5) rescue TileCrafter.rescue_value("safe fallback", [grout_mat], $!))
          build_joint_bed(ents, face, pts2d, placed_cells, to_world, to_local, normal, gh, 0.0, over, gmats, 0.25.mm.to_f)
        end
      end

      # Metal edge trim: cap each external edge with a square nosing bar (instead of
      # a tile overhang). `out` is the in-plane direction pointing AWAY from the
      # face interior (toward the open/drop side), so the bar caps the corner.
      unless trim_edges.empty?
        trim_mat = get_or_create_material(face.model, "TileTrim_HZ", [176, 179, 184])
        trim_edges.each do |a, b, edge_sign|
          ed  = a.vector_to(b)
          out = normal.cross(ed)
          next if out.length < 1.0e-9
          out.normalize!
          out.reverse! if edge_sign > 0.0
          build_edge_trim(ents, a, b, normal, out, depth, trim_mat)
        end
      end
      count
    end


    # Herringbone and basketweave are coordinated two-tile motifs: their L-shaped
    # repeat closes only when the long side is twice the short side. Preserve the
    # requested larger dimension and derive the short side instead of allowing a
    # square or overlong request to create overlaps/large empty blocks.
    def self.coordinated_tile_dimensions(tile_w, tile_h)
      long = [tile_w.to_f.abs, tile_h.to_f.abs].max
      long = 1.0e-6 if long < 1.0e-6
      [long, long * 0.5]
    end
    private_class_method :coordinated_tile_dimensions

    # Herringbone tile rectangles over a bbox (yields x1,y1,x2,y2,col,row).
    def self.herringbone_each(minx, miny, maxx, maxy, tile_w, tile_h, g, offx = 0.0, offy = 0.0)
      long, short = coordinated_tile_dimensions(tile_w, tile_h)
      gap   = [g.to_f, 0.0].max
      sp    = short + gap
      lp    = long + gap
      # Lattice vectors A=(lp+sp,sp), B=(lp,lp). Inverting that 2×2 matrix
      # gives integer-index bounds for the coordinated 2:1 repeat.
      width = maxx.to_f - minx.to_f
      height = maxy.to_f - miny.to_f
      phase_x = offx.to_f % (lp + sp)
      phase_y = offy.to_f % (lp + sp)
      origin_x = minx.to_f + phase_x
      origin_y = miny.to_f + phase_y
      corners = [[0.0, 0.0], [0.0, height], [width, 0.0], [width, height]]
      is = corners.map { |x, y| (x - y) / lp }
      js = corners.map { |x, y| (((lp + sp) * y) - (sp * x)) / (lp * lp) }
      imin = is.min.floor - 3; imax = is.max.ceil + 3
      jmin = js.min.floor - 3; jmax = js.max.ceil + 3
      i = imin
      while i <= imax
        j = jmin
        while j <= jmax
          hx = origin_x + i * (lp + sp) + j * lp
          hy = origin_y + i * sp + j * lp
          # Colour (col,row) keys off the MOTIF cell (i,j), not the lattice indices
          # bx/by: bx+by was always even, so checker/alt_rows collapsed to one colour.
          # Per-motif parity gives a real two-colour herringbone (both tiles of an L
          # share a colour; adjacent Ls alternate).
          yield(hx, hy, hx + long, hy + short, i, j)                 # H tile
          vx = hx + lp
          yield(vx, hy, vx + short, hy + long, i, j)                 # V tile
          j += 1
        end
        i += 1
      end
    end
    private_class_method :herringbone_each

    # Basketweave: square blocks alternate two stacked H tiles / two side-by-side V
    # tiles. With the coordinated 2:1 dimensions each block is exactly long+gap wide.
    def self.basketweave_each(minx, miny, maxx, maxy, tile_w, tile_h, g, offx = 0.0, offy = 0.0)
      long, short = coordinated_tile_dimensions(tile_w, tile_h)
      gap   = [g.to_f, 0.0].max
      sp    = short + gap
      lp    = long + gap
      bp    = lp
      phase_x = offx.to_f % bp
      phase_y = offy.to_f % bp
      bi0 = -1; bi1 = ((maxx - minx) / bp).ceil + 1
      bj0 = -1; bj1 = ((maxy - miny) / bp).ceil + 1
      bi = bi0
      while bi <= bi1
        bj = bj0
        while bj <= bj1
          ox = minx + phase_x + bi * bp; oy = miny + phase_y + bj * bp
          if (bi + bj).even?
            yield(ox, oy,      ox + long, oy + short,      bi, bj)
            yield(ox, oy + sp, ox + long, oy + sp + short, bi, bj)
          else
            yield(ox,     oy, ox + short,     oy + long, bi, bj)
            yield(ox + sp, oy, ox + sp + short, oy + long, bi, bj)
          end
          bj += 1
        end
        bi += 1
      end
    end
    private_class_method :basketweave_each

    # -------------------------------------------------------------------------
    # Initialise (called once after all methods are defined)
    # -------------------------------------------------------------------------
    load_settings

    # -------------------------------------------------------------------------
    # Menu (registered once per session)
    # -------------------------------------------------------------------------
    unless file_loaded?(__FILE__)
      menu = UI.menu("Extensions").add_submenu("Tile Crafter")
      menu.add_item("Open Tile Crafter…") { tile_selection }
      menu.add_item("Regenerate Last Surface") { retile }
      menu.add_item("Remove Surface and Restore Face") { remove_selected_tiles }
      menu.add_item("Remove All Generated Surfaces…") { remove_all_tiles }
      menu.add_item("Reset Settings to Defaults") do
        if UI.messagebox("Reset every Tile Crafter mode to its default settings?", MB_YESNO) == IDYES
          # Kill the browser context first: its debounced persist callback otherwise
          # can race this reset and write the old form values back over the defaults.
          stale_dialog = @dialog
          dialog_was_open = !!(stale_dialog && (stale_dialog.visible? rescue TileCrafter.rescue_value("safe fallback", true, $!)))
          @force_close.call if @force_close
          disable_preview(false)
          @bridge.close if @bridge
          @dialog = nil
          @bridge = nil
          @send_init = nil
          (stale_dialog.close rescue TileCrafter.rescue_value("safe fallback", nil, $!)) if stale_dialog
          detach_dialog_observers
          @settings.replace(deep_dup_defaults)
          save_settings
          note = dialog_was_open ? " Tile Crafter was closed; reopen it to see the defaults." : ""
          UI.messagebox("Settings reset to defaults.#{note}")
        end
      end

      # Right-click workflow for a face or a generated Tile Crafter surface. The two
      # texture entries are real UI::Commands so SketchUp can draw their checkmarks via
      # MF_CHECKED/MF_UNCHECKED and gray them when no usable uploaded image is active.
      UI.add_context_menu_handler do |context_menu|
        begin
          model = Sketchup.active_model
          target_group = context_target_group(model)
          tile_menu = context_menu.add_submenu("Tile Crafter")
          tile_menu.add_item("Open Tile Crafter…") { tile_selection }
          tile_menu.add_separator

          change_cmd = UI::Command.new("Change Material…") { change_material }
          change_cmd.status_bar_text = "Change the material of the selected Tile Crafter surface."
          change_cmd.set_validation_proc do
            target_group && (target_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) ? MF_ENABLED : MF_GRAYED
          end
          tile_menu.add_item(change_cmd)

          CONTEXT_TEXTURE_OPTIONS.each do |key, label|
            option_cmd = UI::Command.new(label) { toggle_context_texture_option(key) }
            option_cmd.status_bar_text = key == :tex_span ? "Spread the image across the selected surface area." : "Randomize the texture on each tile of the selected surface."
            option_cmd.set_validation_proc do
              context_option_validation(target_group, key)
            end
            tile_menu.add_item(option_cmd)
          end

          tile_menu.add_separator
          remove_cmd = UI::Command.new("Remove Surface and Restore Face") { remove_selected_tiles }
          remove_cmd.status_bar_text = "Remove the selected generated surface and restore its source face."
          remove_cmd.set_validation_proc do
            target_group && (target_group.valid? rescue TileCrafter.rescue_value("safe fallback", false, $!)) ? MF_ENABLED : MF_GRAYED
          end
          tile_menu.add_item(remove_cmd)
        rescue StandardError => e
          TileCrafter.log_error("context_menu", e)
        end
      end

      # Toolbar button so the plugin has a one-click icon, not only a menu entry.
      begin
        icon_dir = PLUGIN_DIR
        # SketchUp 2016+ renders SVG on Windows and PDF on macOS. Keep the
        # transparent PNGs for older hosts and partially installed asset sets.
        vector_extension = nil
        if Sketchup.version.to_i >= 16
          vector_extension = case Sketchup.platform
                             when :platform_osx then "pdf"
                             when :platform_win then "svg"
                             end
        end
        vector_icon = vector_extension && File.join(icon_dir, "logo.#{vector_extension}")
        vector_icon = nil unless vector_icon && File.file?(vector_icon)
        cmd = UI::Command.new("Tile Crafter") { tile_selection }
        cmd.small_icon      = vector_icon || File.join(icon_dir, "logo_24.png")
        cmd.large_icon      = vector_icon || File.join(icon_dir, "logo_32.png")
        cmd.tooltip         = "Tile Crafter — surface generator"
        cmd.status_bar_text = "Create tiles, stone, panels, terrain, curbs, and roof systems."
        toolbar = UI::Toolbar.new("Tile Crafter")
        toolbar.add_item(cmd)
        toolbar.restore # show it (honours the user's prior show/hide choice)
      rescue StandardError => e
        # best-effort: a single failed entity / API call must not abort the operation
        TileCrafter.log_error("toolbar_init", e)
      end

      # Keep the modeless dialog's model-bound observers in step with the
      # application. Registration is guarded by file_loaded? above, so a reload
      # cannot stack duplicate AppObservers.
      begin
        Sketchup.add_observer(ActiveModelWatcher.new) if Sketchup.respond_to?(:add_observer)
      rescue StandardError => e
        TileCrafter.log_error("active_model_observer", e)
      end

      file_loaded(__FILE__)
    end

  end
end
