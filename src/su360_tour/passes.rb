# Guide images for the AI step. For every 360 point and each of the 6
# directions this writes:
#   beauty  - the normal SketchUp view (lighting as chosen in the panel)
#   lines   - black edges on white (for edge / line-art control)
#   depth   - white = near, black = far, made with SketchUp fog; the
#             distance for black is saved in meta.json, so depth can be
#             turned back into metres later (for measuring)
#   ids     - every material as its own flat colour (for masks and
#             per-material prompts); the colour list is in meta.json
# The model itself is never changed: all temporary changes are undone.

require 'json'
require 'fileutils'

module SU360Tour
  module Passes
    module_function

    RO_KEYS = %w[RenderMode Texture DisplayFog FogStartDist FogEndDist FogColor FogUseBkColor
                 BackgroundColor DrawSky DrawGround DrawHorizon EdgeDisplayMode DrawSilhouettes
                 DrawDepthQue DrawLineEnds ExtendLines JitterEdges DrawProfilesOnly
                 FaceFrontColor FaceBackColor FaceColorMode DisplayColorByLayer ModelTransparency
                 DisplayWatermarks DisplaySketchAxes DisplayText DisplayDims].freeze
    SI_KEYS = %w[DisplayShadows UseSunForAllShading Light Dark].freeze

    def set(hash, key, value)
      hash[key] = value if hash.keys.include?(key)
    rescue StandardError
      nil
    end

    def snapshot(model)
      ro = model.rendering_options
      si = model.shadow_info
      [RO_KEYS.map { |k| [k, (ro[k] rescue nil)] }, SI_KEYS.map { |k| [k, si[k]] }]
    end

    def restore(model, snap)
      ro = model.rendering_options
      si = model.shadow_info
      snap[0].each { |k, v| set(ro, k, v) unless v.nil? }
      snap[1].each { |k, v| si[k] = v unless v.nil? }
    end

    def common_clean(ro, si)
      set(ro, 'DrawSky', false)
      set(ro, 'DrawGround', false)
      set(ro, 'DrawHorizon', false)
      set(ro, 'DisplayWatermarks', false)
      set(ro, 'DisplaySketchAxes', false)
      set(ro, 'DisplayText', false)
      set(ro, 'DisplayDims', false)
      set(ro, 'DisplayColorByLayer', false)
      si['DisplayShadows'] = false
    end

    def flat_light(si)
      si['UseSunForAllShading'] = true
      si['Light'] = 0
      si['Dark'] = 100
    end

    def style_lines(model)
      ro = model.rendering_options
      si = model.shadow_info
      common_clean(ro, si)
      set(ro, 'RenderMode', 1) # hidden line
      set(ro, 'DisplayFog', false)
      set(ro, 'BackgroundColor', Sketchup::Color.new(255, 255, 255))
      set(ro, 'EdgeDisplayMode', 1)
      set(ro, 'DrawDepthQue', false)
      set(ro, 'DrawLineEnds', false)
      set(ro, 'ExtendLines', false)
      set(ro, 'JitterEdges', false)
    end

    def style_depth(model, far)
      ro = model.rendering_options
      si = model.shadow_info
      common_clean(ro, si)
      flat_light(si)
      set(ro, 'RenderMode', 5) # monochrome
      set(ro, 'FaceFrontColor', Sketchup::Color.new(255, 255, 255))
      set(ro, 'FaceBackColor', Sketchup::Color.new(255, 255, 255))
      set(ro, 'EdgeDisplayMode', 0)
      set(ro, 'DrawSilhouettes', false)
      set(ro, 'BackgroundColor', Sketchup::Color.new(0, 0, 0))
      set(ro, 'DisplayFog', true)
      set(ro, 'FogUseBkColor', false)
      set(ro, 'FogColor', Sketchup::Color.new(0, 0, 0))
      set(ro, 'FogStartDist', 0.0)
      set(ro, 'FogEndDist', far.to_f)
    end

    def id_color(i)
      # Spread hues so neighbouring ids look different.
      h = (i * 0.618033988749895) % 1.0
      s = 0.55 + 0.4 * ((i * 7) % 3) / 2.0
      v = 0.65 + 0.35 * ((i * 5) % 2)
      hsv_to_rgb(h, s, v)
    end

    def hsv_to_rgb(h, s, v)
      i = (h * 6).floor
      f = h * 6 - i
      p = v * (1 - s)
      q = v * (1 - f * s)
      t = v * (1 - (1 - f) * s)
      r, g, b = case i % 6
                when 0 then [v, t, p]
                when 1 then [q, v, p]
                when 2 then [p, v, t]
                when 3 then [p, q, v]
                when 4 then [t, p, v]
                else [v, p, q]
                end
      [(r * 255).round, (g * 255).round, (b * 255).round]
    end

    # Recolours materials inside an operation that the caller aborts.
    def style_ids(model, legend)
      ro = model.rendering_options
      si = model.shadow_info
      common_clean(ro, si)
      flat_light(si)
      set(ro, 'RenderMode', 2) # shaded, no textures
      set(ro, 'Texture', false)
      set(ro, 'EdgeDisplayMode', 0)
      set(ro, 'DrawSilhouettes', false)
      set(ro, 'DisplayFog', false)
      set(ro, 'BackgroundColor', Sketchup::Color.new(0, 0, 0))
      set(ro, 'FaceFrontColor', Sketchup::Color.new(128, 128, 128))
      set(ro, 'FaceBackColor', Sketchup::Color.new(128, 128, 128))
      legend['(no material)'] = [128, 128, 128]
      model.materials.to_a.each_with_index do |m, i|
        rgb = id_color(i + 1)
        legend[m.display_name] = rgb
        m.texture = nil if m.texture
        m.color = Sketchup::Color.new(*rgb)
        m.alpha = 1.0
      end
    end

    def far_distance(model, eye)
      best = 0.0
      dirs = []
      8.times { |i| a = i * Math::PI / 4; dirs << [Math.cos(a), Math.sin(a), 0] }
      8.times { |i| a = i * Math::PI / 4; dirs << [Math.cos(a) * 0.7, Math.sin(a) * 0.7, 0.7]; dirs << [Math.cos(a) * 0.7, Math.sin(a) * 0.7, -0.7] }
      dirs << [0, 0, 1] << [0, 0, -1]
      dirs.each do |d|
        dist = Core.first_hit_distance(model, eye, Geom::Vector3d.new(*d), 60.m)
        best = dist if dist && dist > best
      end
      far = best * 1.1
      far = 3.m if far < 3.m
      far = 40.m if far > 40.m
      far
    end

    def write_faces(model, info, face_size, dir, pass)
      view = model.active_view
      Capture.face_specs(info[:heading]).each do |name, fwd, up|
        cam = Sketchup::Camera.new(info[:eye], info[:eye].offset(fwd, 1.m), up, true, 90.0)
        cam.aspect_ratio = 1.0 if cam.respond_to?(:aspect_ratio=)
        view.camera = cam
        file = File.join(dir, "#{pass}_#{name}.png")
        view.write_image(filename: file, width: face_size, height: face_size,
                         antialias: pass == 'lines' || pass == 'beauty', transparent: false)
      end
    end

    # Exports all passes for one point. Returns the meta hash.
    def export_point(model, page, info, face_size, dir)
      FileUtils.mkdir_p(dir)
      far = far_distance(model, info[:eye])
      legend = {}
      Capture.with_capture_state(model) do
        Capture.prepare_page(model, page)
        snap = snapshot(model)
        begin
          write_faces(model, info, face_size, dir, 'beauty')
          style_lines(model)
          write_faces(model, info, face_size, dir, 'lines')
          restore(model, snap)
          style_depth(model, far)
          write_faces(model, info, face_size, dir, 'depth')
          restore(model, snap)
          model.start_operation('360 material ids', true)
          begin
            style_ids(model, legend)
            write_faces(model, info, face_size, dir, 'ids')
          ensure
            model.abort_operation
          end
        ensure
          restore(model, snap)
        end
      end
      meta = {
        scene: page.name,
        room: info[:room],
        eye_m: [info[:eye].x.to_m, info[:eye].y.to_m, info[:eye].z.to_m].map { |v| v.round(4) },
        faces: Capture.face_specs(info[:heading]).map do |name, fwd, up|
          { name: name, forward: Capture.vec_a(fwd), up: Capture.vec_a(up), fov_deg: 90 }
        end,
        face_size: face_size,
        depth: { encoding: 'linear fog, white = 0 m, black = far_m', far_m: far.to_m.round(4) },
        material_ids: legend
      }
      File.write(File.join(dir, 'meta.json'), JSON.pretty_generate(meta))
      meta
    end
  end
end
