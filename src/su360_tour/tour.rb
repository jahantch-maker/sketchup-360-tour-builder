# Tour data: links between points (arrows) and one floor plan per floor.

require 'json'
require 'base64'
require 'tmpdir'

module SU360Tour
  module Tour
    MAX_SIGHT   = 15.m
    PLAN_PX     = 1400 # longest side of a floor plan image
    PLAN_CUT    = 1.2.m # section cut height above the floor
    PLAN_MARGIN = 1.5.m

    module_function

    def key(a, b)
      [a, b].sort.join('|')
    end

    def overrides(model)
      removed = JSON.parse(model.get_attribute(DICT, 'links_removed', '[]')) rescue []
      added = JSON.parse(model.get_attribute(DICT, 'links_added', '[]')) rescue []
      [removed, added]
    end

    def set_override(model, a, b, on)
      removed, added = overrides(model)
      k = key(a, b)
      removed.delete(k)
      added.delete(k)
      if on
        added << k
      else
        removed << k
      end
      model.set_attribute(DICT, 'links_removed', JSON.generate(removed.uniq))
      model.set_attribute(DICT, 'links_added', JSON.generate(added.uniq))
    end

    def can_see?(model, a, b)
      v = b - a
      d = v.length
      return false if d > MAX_SIGHT
      return true if d < 0.05.m
      Core.first_hit_distance(model, a, v, d - 0.05.m).nil?
    end

    def xy_dist(a, b)
      Math.hypot(a.x - b.x, a.y - b.y)
    end

    # points: [{name:, eye: Point3d, floor: Integer}]
    # Returns [{a:, b:, type: 'sight'|'near'|'stairs'|'manual', removed: bool}]
    def links(model, points)
      auto = {}
      by_floor = points.group_by { |p| p[:floor] }

      by_floor.each_value do |pts|
        pts.combination(2).each do |p, q|
          auto[key(p[:name], q[:name])] = 'sight' if can_see?(model, p[:eye], q[:eye])
        end
        # Make every point reachable: join separate groups by their closest pair.
        groups = connected_groups(pts, auto)
        while groups.size > 1
          best = nil
          g0 = groups[0]
          groups[1..-1].each do |g|
            g0.each do |p|
              g.each do |q|
                d = p[:eye].distance(q[:eye])
                best = [d, p, q] if best.nil? || d < best[0]
              end
            end
          end
          auto[key(best[1][:name], best[2][:name])] = 'near'
          groups = connected_groups(pts, auto)
        end
      end

      # Stairs: link neighbouring floors through their closest points in plan.
      floors = by_floor.keys.sort
      floors.each_cons(2) do |f1, f2|
        best = nil
        by_floor[f1].each do |p|
          by_floor[f2].each do |q|
            d = xy_dist(p[:eye], q[:eye])
            best = [d, p, q] if best.nil? || d < best[0]
          end
        end
        auto[key(best[1][:name], best[2][:name])] = 'stairs' if best
      end

      removed, added = overrides(model)
      names = points.map { |p| p[:name] }
      list = auto.map do |k, type|
        a, b = k.split('|', 2)
        { a: a, b: b, type: type, removed: removed.include?(k) }
      end
      added.each do |k|
        next if auto[k]
        a, b = k.split('|', 2)
        next unless names.include?(a) && names.include?(b)
        list << { a: a, b: b, type: 'manual', removed: false }
      end
      list
    end

    def connected_groups(pts, links)
      parent = {}
      pts.each { |p| parent[p[:name]] = p[:name] }
      find = lambda do |x|
        x = parent[x] while parent[x] != x
        x
      end
      links.each_key do |k|
        a, b = k.split('|', 2)
        next unless parent[a] && parent[b]
        ra = find.call(a)
        rb = find.call(b)
        parent[ra] = rb if ra != rb
      end
      pts.group_by { |p| find.call(p[:name]) }.values
    end

    # Top view of one floor with everything above PLAN_CUT cut away.
    # Returns { data: dataURL, w:, h:, map: lambda(Point3d) -> [u, v] (0..1) }
    def capture_plan(model, floor_z, pts)
      view = model.active_view
      bb = Geom::BoundingBox.new
      pts.each { |p| bb.add(p[:eye]) }
      mb = model.bounds
      minx = [bb.min.x - PLAN_MARGIN * 3, mb.min.x].max
      maxx = [bb.max.x + PLAN_MARGIN * 3, mb.max.x].min
      miny = [bb.min.y - PLAN_MARGIN * 3, mb.min.y].max
      maxy = [bb.max.y + PLAN_MARGIN * 3, mb.max.y].min
      w = [maxx - minx, 1.m].max
      h = [maxy - miny, 1.m].max
      cx = (minx + maxx) / 2.0
      cy = (miny + maxy) / 2.0
      if w >= h
        pw = PLAN_PX
        ph = [(PLAN_PX * h / w).round, 200].max
      else
        ph = PLAN_PX
        pw = [(PLAN_PX * w / h).round, 200].max
      end
      file = File.join(Dir.tmpdir, 'su360_tour', "plan_#{floor_z.to_f.round}.png")
      FileUtils.mkdir_p(File.dirname(file))
      File.delete(file) if File.exist?(file)

      ro = model.rendering_options
      saved_ro = {}
      %w[DisplaySectionPlanes DisplaySectionCuts].each { |k| saved_ro[k] = ro[k] }
      active_before = model.entities.active_section_plane rescue nil
      sp = nil
      model.start_operation('360 floor plan', true)
      begin
        cut_z = floor_z + PLAN_CUT
        sp = model.entities.add_section_plane([Geom::Point3d.new(cx, cy, cut_z), Geom::Vector3d.new(0, 0, -1)])
        sp.activate
        ro['DisplaySectionPlanes'] = false
        ro['DisplaySectionCuts'] = true
        top = [mb.max.z, cut_z].max + 10.m
        cam = Sketchup::Camera.new(Geom::Point3d.new(cx, cy, top), Geom::Point3d.new(cx, cy, floor_z),
                                   Geom::Vector3d.new(0, 1, 0), false)
        cam.height = h
        cam.aspect_ratio = w / h if cam.respond_to?(:aspect_ratio=)
        view.camera = cam
        view.write_image(filename: file, width: pw, height: ph, antialias: true, transparent: false)
      ensure
        model.abort_operation
        sp.erase! if sp && sp.valid?
        model.entities.active_section_plane = active_before if active_before && active_before.valid? rescue nil
        saved_ro.each { |k, v| ro[k] = v unless v.nil? }
      end
      data = File.exist?(file) ? "data:image/png;base64,#{Base64.strict_encode64(File.binread(file))}" : nil
      mapper = lambda do |pt|
        [((pt.x - cx) / w + 0.5).round(4), (0.5 - (pt.y - cy) / h).round(4)]
      end
      { data: data, w: pw, h: ph, map: mapper }
    end
  end
end
