# Captures the 6 cube faces for one 360 point.

require 'tmpdir'
require 'fileutils'
require 'base64'

module SU360Tour
  module Capture
    module_function

    # Face directions are given in world coordinates and passed to the
    # stitcher, so both sides use exactly the same convention.
    def face_specs(heading)
      f = heading.clone.normalize
      r = f * Z_AXIS
      r.normalize!
      z = Z_AXIS
      [
        ['front', f,         z],
        ['right', r,         z],
        ['back',  f.reverse, z],
        ['left',  r.reverse, z],
        ['up',    z,         f.reverse],
        ['down',  z.reverse, f]
      ]
    end

    def vec_a(v)
      [v.x.to_f, v.y.to_f, v.z.to_f]
    end

    # Returns { faces: [{name, forward, up, right, data}], size: n }
    def capture_point(model, page, info, face_size)
      view = model.active_view
      dir = File.join(Dir.tmpdir, 'su360_tour')
      FileUtils.mkdir_p(dir)

      faces = []
      face_specs(info[:heading]).each do |name, fwd, up|
        cam = Sketchup::Camera.new(info[:eye], info[:eye].offset(fwd, 1.m), up, true, 90.0)
        cam.aspect_ratio = 1.0 if cam.respond_to?(:aspect_ratio=)
        view.camera = cam
        file = File.join(dir, "face_#{name}.png")
        File.delete(file) if File.exist?(file)
        ok = view.write_image(filename: file, width: face_size, height: face_size,
                              antialias: true, transparent: false)
        raise "SketchUp could not write the #{name} image" unless ok && File.exist?(file)
        data = Base64.strict_encode64(File.binread(file))
        right = fwd * up
        right.normalize!
        faces << {
          name: name,
          forward: vec_a(fwd),
          up: vec_a(up),
          right: vec_a(right),
          data: "data:image/png;base64,#{data}"
        }
      end
      { faces: faces, size: face_size }
    end

    # Runs a block with the scene's style/tags active and markers hidden,
    # then puts the user's view back.
    def with_capture_state(model)
      view = model.active_view
      c = view.camera
      saved_cam = Sketchup::Camera.new(c.eye, c.target, c.up, c.perspective?, c.fov)
      saved_page = model.pages.selected_page
      si = model.shadow_info
      saved_light = LIGHT_KEYS.map { |k| [k, si[k]] }
      Core.with_transitions_off(model) do
        begin
          yield
        ensure
          model.pages.selected_page = saved_page if saved_page
          view.camera = saved_cam
          saved_light.each { |k, v| si[k] = v unless v.nil? }
        end
      end
    end

    LIGHT_KEYS = %w[UseSunForAllShading Light Dark].freeze

    def prepare_page(model, page)
      tags = Core.tag_state(model)
      model.pages.selected_page = page
      # Selecting the scene hides tags that were turned on after it was saved.
      Core.restore_tags(tags) if Settings.tags == 'screen'
      layer = model.layers[MARKER_TAG]
      layer.visible = false if layer
      # SketchUp normally lights faces from the camera, so each of the 6
      # directions would get different shading and leave dark strips where
      # the pictures meet. Lighting from a fixed (sun) direction keeps all
      # 6 pictures consistent.
      si = model.shadow_info
      si['UseSunForAllShading'] = true
      if Settings.lighting == 'even'
        si['Light'] = 30
        si['Dark'] = 70
      end
    end
  end
end
