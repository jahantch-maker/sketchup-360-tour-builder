# Shared helpers: settings, ray casting, floor detection and scene checks.
# Written for Ruby 2.5 (SketchUp 2019) and newer.

module SU360Tour
  DICT        = 'su360'.freeze
  MARKER_TAG  = '360 Points'.freeze
  MARKER_NAME = '360 Point'.freeze
  Z_AXIS      = Geom::Vector3d.new(0, 0, 1)

  TILT_TOLERANCE_DEG = 2.0     # more than this counts as tilted
  HEIGHT_TOLERANCE   = 0.05.m  # +/- 5 cm from the target eye height
  MIN_WALL_DISTANCE  = 0.5.m   # closer than this to a wall gives a warning
  FLOOR_SEARCH_DEPTH = 2.6.m   # how far below the camera to look for the floor

  # Runs a block once, a little later. Before SketchUp 2023.1 a timer keeps
  # firing while a message box opened by its block is on screen, so every later
  # firing is ignored here. Use this instead of UI.start_timer.
  def self.later(seconds)
    fired = false
    UI.start_timer(seconds, false) do
      unless fired
        fired = true
        yield
      end
    end
  end

  module Settings
    def self.eye_height
      v = Sketchup.read_default('SU360Tour', 'eye_height_in', 1.6.m.to_f)
      v.to_f.to_l
    end

    def self.eye_height=(len)
      Sketchup.write_default('SU360Tour', 'eye_height_in', len.to_f)
    end

    def self.pano_width
      Sketchup.read_default('SU360Tour', 'pano_width', 4096).to_i
    end

    # 'even' = soft, even light (recommended); 'model' = the model's own sun light/dark
    def self.lighting
      Sketchup.read_default('SU360Tour', 'lighting', 'even').to_s
    end

    def self.lighting=(v)
      Sketchup.write_default('SU360Tour', 'lighting', v.to_s == 'model' ? 'model' : 'even')
    end

    # 'screen' = tags (layers) as they are visible now; 'scene' = as saved in each scene
    def self.tags
      Sketchup.read_default('SU360Tour', 'tags', 'screen').to_s
    end

    def self.tags=(v)
      Sketchup.write_default('SU360Tour', 'tags', v.to_s == 'scene' ? 'scene' : 'screen')
    end

    def self.pano_width=(w)
      Sketchup.write_default('SU360Tour', 'pano_width', w.to_i)
    end
  end

  module Core
    module_function

    def fmt(len)
      Sketchup.format_length(len)
    end

    def marker_instance?(ent)
      ent.respond_to?(:definition) &&
        ent.definition.get_attribute(DICT, 'is_marker', false)
    end

    def path_has_marker?(path)
      path.any? { |e| marker_instance?(e) }
    end

    def path_transformation(path)
      tr = Geom::Transformation.new
      path.each do |e|
        tr *= e.transformation if e.respond_to?(:transformation)
      end
      tr
    end

    # Casts a ray and returns every hit (skipping 360 markers) up to max_dist.
    # Each hit: { point:, distance:, entity:, normal: (world, may be nil) }
    def cast_all(model, origin, dir, max_dist, max_hits = 12)
      dir = dir.clone.normalize
      hits = []
      start = origin.clone
      travelled = 0.0
      max_hits.times do
        res = model.raytest([start, dir], true)
        break unless res
        pt, path = res
        d = origin.distance(pt)
        break if d > max_dist
        ent = path.last
        unless path_has_marker?(path)
          normal = nil
          if ent.is_a?(Sketchup::Face)
            normal = ent.normal.transform(path_transformation(path[0..-2]))
            normal.normalize! if normal.valid?
          end
          hits << { point: pt, distance: d, entity: ent, normal: normal }
        end
        start = pt.offset(dir, 0.01) # step just past the surface
        travelled = d
        break if travelled > max_dist
      end
      hits
    end

    def first_hit_distance(model, origin, dir, max_dist)
      h = cast_all(model, origin, dir, max_dist, 6).first
      h ? h[:distance] : nil
    end

    # Floor below a camera: the lowest upward-facing surface within
    # FLOOR_SEARCH_DEPTH. This skips counters and furniture above the floor
    # but stops before reaching the storey below.
    def floor_below(model, eye)
      down = Geom::Vector3d.new(0, 0, -1)
      hits = cast_all(model, eye, down, FLOOR_SEARCH_DEPTH, 20)
      ups = hits.select { |h| h[:normal] && h[:normal].z > 0.7 }
      return nil if ups.empty?
      ups.max_by { |h| h[:distance] }[:point]
    end

    # Nearest wall/obstacle around the camera at eye level (16 directions).
    def wall_clearance(model, eye, max_dist = 10.m)
      best = nil
      16.times do |i|
        a = i * Math::PI / 8.0
        dir = Geom::Vector3d.new(Math.cos(a), Math.sin(a), 0)
        d = first_hit_distance(model, eye, dir, max_dist)
        best = d if d && (best.nil? || d < best)
      end
      best
    end

    def horizontal_heading(direction)
      v = Geom::Vector3d.new(direction.x, direction.y, 0)
      v = Geom::Vector3d.new(0, 1, 0) unless v.valid? && v.length > 1e-6
      v.normalize
    end

    def tilt_degrees(direction)
      d = direction.clone.normalize
      Math.asin([[d.z, 1.0].min, -1.0].max).radians.abs
    end

    # "drawing bath 2" -> "drawing bath"
    def room_from_scene_name(name)
      n = name.to_s.sub(/\s*360\s*\d*\s*\z/i, '').sub(/[\s_\-]*\d+\s*\z/, '').strip
      n.empty? ? name.to_s : n
    end

    # Looks at one scene and returns its data plus warnings and the fix.
    def analyze_page(model, page, target_h)
      cam = page.camera
      eye = cam.eye
      dir = cam.direction
      warnings = []
      marker_room = nil
      pid = page.get_attribute(DICT, 'point_id')
      marker_room = page.get_attribute(DICT, 'room') if pid

      tilt = tilt_degrees(dir)
      warnings << "Camera tilted #{tilt.round(1)}\u00B0 (will be levelled)" if tilt > TILT_TOLERANCE_DEG
      warnings << 'Camera is in parallel projection (360 uses perspective)' unless cam.perspective?

      floor = floor_below(model, eye)
      height = floor ? (eye.z - floor.z) : nil
      fixed_eye = eye.clone
      if floor.nil?
        warnings << 'No floor found under the camera'
      else
        if (height - target_h).abs > HEIGHT_TOLERANCE
          warnings << "Eye height #{fmt(height)} (will be set to #{fmt(target_h)})"
        end
        fixed_eye = Geom::Point3d.new(eye.x, eye.y, floor.z + target_h)
      end

      clearance = wall_clearance(model, fixed_eye)
      if clearance && clearance < MIN_WALL_DISTANCE
        warnings << "Only #{fmt(clearance)} from a wall or object (try nearer the room centre)"
      end

      heading = horizontal_heading(dir)
      needs_fix = (tilt > TILT_TOLERANCE_DEG) || !cam.perspective? ||
                  (floor && (height - target_h).abs > HEIGHT_TOLERANCE)

      {
        name: page.name,
        room: marker_room || room_from_scene_name(page.name),
        plugin_point: !pid.nil?,
        eye: fixed_eye,
        heading: heading,
        floor_z: floor ? floor.z : nil,
        height: height,
        clearance: clearance,
        warnings: warnings,
        needs_fix: needs_fix ? true : false,
        fixable: !floor.nil?
      }
    end

    # Applies the fix to a scene: level camera, correct eye height, perspective.
    def fix_page(model, page, info)
      return false unless info[:fixable]
      view = model.active_view
      old_cam = Sketchup::Camera.new(view.camera.eye, view.camera.target, view.camera.up,
                                     view.camera.perspective?, view.camera.fov)
      old_page = model.pages.selected_page
      fov = page.camera.perspective? ? page.camera.fov : 60.0
      eye = info[:eye]
      target = eye.offset(info[:heading], 1.m)
      cam = Sketchup::Camera.new(eye, target, Z_AXIS, true, fov)
      with_transitions_off(model) do
        model.pages.selected_page = page
        view.camera = cam
        page.update(1) # 1 = camera only
        model.pages.selected_page = old_page if old_page
        view.camera = old_cam
      end
      true
    end

    # Runs a block that switches scenes, without animation. Selecting a scene
    # makes SketchUp apply the tags saved in it, so the tags the user had on
    # screen are put back afterwards.
    def with_transitions_off(model)
      opts = model.options['PageOptions']
      old = opts['ShowTransition']
      tags = tag_state(model)
      opts['ShowTransition'] = false
      yield
    ensure
      opts['ShowTransition'] = old if opts
      restore_tags(tags) if tags
    end

    # Visibility of every tag, and of tag folders (SketchUp 2021 and newer).
    def tag_state(model)
      items = model.layers.to_a
      items += tag_folders(model.layers) if model.layers.respond_to?(:folders)
      items.map { |t| [t, t.visible?] }
    end

    def tag_folders(parent)
      parent.folders.flat_map { |f| [f] + tag_folders(f) }
    end

    def restore_tags(state)
      state.each { |t, vis| t.visible = vis if t.valid? && t.visible? != vis }
    end

    # Groups floor heights into storeys (within 1 m of each other).
    def assign_floors(points)
      zs = points.map { |p| p[:floor_z] }.compact.sort
      levels = []
      zs.each do |z|
        if levels.empty? || (z - levels.last.last) > 1.m
          levels << [z]
        else
          levels.last << z
        end
      end
      centers = levels.map { |l| l.inject(0.0) { |s, v| s + v } / l.size }
      points.each do |p|
        if p[:floor_z]
          idx = centers.each_with_index.min_by { |c, _i| (c - p[:floor_z]).abs }[1]
          p[:floor] = idx
        else
          p[:floor] = 0
        end
      end
      centers
    end

    def floor_label(i)
      names = ['Ground floor', 'First floor', 'Second floor', 'Third floor', 'Fourth floor']
      names[i] || "Floor #{i}"
    end
  end
end
