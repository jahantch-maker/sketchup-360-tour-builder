# Click-to-place tool for 360 points.
# Click 1: a spot on the floor. Click 2: the direction the tour starts facing.

module SU360Tour
  class PointTool
    STATE_PICK_FLOOR = 0
    STATE_PICK_FACING = 1

    def initialize(on_done = nil)
      @on_done = on_done
      @ip = Sketchup::InputPoint.new
      reset
    end

    def reset
      @state = STATE_PICK_FLOOR
      @floor_pt = nil
      @hover_pt = nil
      @hover_ok = false
      @hover_note = nil
      @clearance = nil
      @facing = nil
    end

    def activate
      reset
      update_status
      Sketchup.active_model.active_view.invalidate
    end

    def deactivate(view)
      view.invalidate
    end

    def resume(view)
      update_status
      view.invalidate
    end

    def onCancel(_reason, view)
      reset
      update_status
      view.invalidate
    end

    def update_status
      if @state == STATE_PICK_FLOOR
        Sketchup.status_text = '360 point: click the FLOOR near the room centre. ' \
          'Tips: small rooms (bathroom) 1 point; large rooms 2-3 points; keep 0.5 m+ from walls and furniture. Esc = cancel.'
      else
        Sketchup.status_text = '360 point: move the mouse to choose which way the view starts facing, then click. Esc = start again.'
      end
    end

    def eye_height
      Settings.eye_height
    end

    def onMouseMove(_flags, x, y, view)
      model = view.model
      if @state == STATE_PICK_FLOOR
        @ip.pick(view, x, y)
        @hover_pt = @ip.valid? ? @ip.position : nil
        @hover_ok = false
        @hover_note = nil
        @clearance = nil
        if @hover_pt
          face = @ip.face
          if face
            tr = @ip.transformation
            n = face.normal.transform(tr)
            n.normalize! if n.valid?
            if n.valid? && n.z > 0.7
              @hover_ok = true
            else
              @hover_note = 'Not a floor surface'
            end
          else
            @hover_note = 'Point at a floor face'
          end
          if @hover_ok
            eye = @hover_pt.offset(Z_AXIS, eye_height)
            @clearance = Core.wall_clearance(model, eye)
            if @clearance && @clearance < MIN_WALL_DISTANCE
              @hover_note = "Close to a wall: #{Core.fmt(@clearance)}"
            end
          end
        end
      else
        @ip.pick(view, x, y)
        if @ip.valid?
          v = @ip.position - @floor_pt
          v = Geom::Vector3d.new(v.x, v.y, 0)
          @facing = v.normalize if v.valid? && v.length > 1e-3
        end
      end
      view.invalidate
    end

    def onLButtonDown(_flags, _x, _y, view)
      if @state == STATE_PICK_FLOOR
        return unless @hover_pt
        unless @hover_ok
          UI.beep
          Sketchup.status_text = 'Please click on a floor (a level, upward-facing face).'
          return
        end
        @floor_pt = @hover_pt.clone
        @facing = Core.horizontal_heading(view.camera.direction)
        @state = STATE_PICK_FACING
        update_status
      else
        create_point(view)
        reset
        update_status
      end
      view.invalidate
    end

    def draw(view)
      @ip.draw(view) if @ip.valid? && @state == STATE_PICK_FLOOR
      pt = @state == STATE_PICK_FLOOR ? @hover_pt : @floor_pt
      return unless pt
      ok = @state == STATE_PICK_FACING || @hover_ok
      warn = @clearance && @clearance < MIN_WALL_DISTANCE
      color = if !ok then Sketchup::Color.new(220, 40, 40)
              elsif warn then Sketchup::Color.new(240, 150, 0)
              else Sketchup::Color.new(20, 170, 70)
              end
      eye = pt.offset(Z_AXIS, eye_height)

      # Floor ring
      view.drawing_color = color
      view.line_width = 3
      ring = []
      r = 0.25.m
      25.times do |i|
        a = i * 2 * Math::PI / 24
        ring << pt.offset(Geom::Vector3d.new(Math.cos(a) * r, Math.sin(a) * r, 0))
      end
      view.draw(GL_LINE_STRIP, ring)
      # Camera post
      view.line_stipple = '-'
      view.draw(GL_LINES, [pt, eye])
      view.line_stipple = ''
      view.draw_points([eye], 10, 2, color)
      # Facing arrow
      if @facing
        tip = pt.offset(@facing, 0.6.m)
        side = @facing * Z_AXIS
        l = tip.offset(@facing.reverse, 0.15.m).offset(side, 0.08.m)
        rr = tip.offset(@facing.reverse, 0.15.m).offset(side.reverse, 0.08.m)
        view.draw(GL_LINES, [pt, tip, tip, l, tip, rr])
      end

      # Label
      lines = ["Eye height #{Core.fmt(eye_height)}"]
      lines << "Nearest wall #{Core.fmt(@clearance)}" if @clearance
      lines << @hover_note if @hover_note
      lines << 'Click to set the start direction' if @state == STATE_PICK_FACING
      sp = view.screen_coords(eye)
      lines.each_with_index do |t, i|
        view.draw_text(Geom::Point3d.new(sp.x + 15, sp.y - 10 + i * 16, 0), t)
      end
    end

    def getExtents
      bb = Geom::BoundingBox.new
      bb.add(@floor_pt.offset(Z_AXIS, eye_height)) if @floor_pt
      bb.add(@hover_pt.offset(Z_AXIS, eye_height)) if @hover_pt
      bb
    end

    def create_point(view)
      model = view.model
      rooms = model.pages.map { |p| p.get_attribute(DICT, 'room') }.compact.uniq
      default_room = @last_room || rooms.last || 'Living room'
      res = UI.inputbox(['Room name'], [default_room], 'New 360 point')
      return unless res
      room = res[0].to_s.strip
      room = 'Room' if room.empty?
      @last_room = room

      eye = @floor_pt.offset(Z_AXIS, eye_height)
      target = eye.offset(@facing || Geom::Vector3d.new(0, 1, 0), 1.m)
      cam = Sketchup::Camera.new(eye, target, Z_AXIS, true, 60.0)

      n = 1
      n += 1 while model.pages[ "#{room} 360 #{n}" ]
      name = "#{room} 360 #{n}"
      point_id = "p#{Time.now.to_i}#{rand(1000)}"

      model.start_operation('Add 360 Point', true)
      begin
        layer = model.layers[MARKER_TAG] || model.layers.add(MARKER_TAG)
        defn = SU360Tour::Marker.definition(model)
        facing = @facing || Geom::Vector3d.new(0, 1, 0)
        xaxis = facing * Z_AXIS # right-handed: x = y cross z
        tr = Geom::Transformation.axes(@floor_pt, xaxis, facing, Z_AXIS)
        inst = model.entities.add_instance(defn, tr)
        inst.layer = layer
        inst.name = name
        inst.set_attribute(DICT, 'point_id', point_id)
        inst.set_attribute(DICT, 'room', room)

        old_cam = view.camera
        saved = Sketchup::Camera.new(old_cam.eye, old_cam.target, old_cam.up, old_cam.perspective?, old_cam.fov)
        Core.with_transitions_off(model) do
          view.camera = cam
          page = model.pages.add(name)
          page.set_attribute(DICT, 'point_id', point_id)
          page.set_attribute(DICT, 'room', room)
          view.camera = saved
        end
        model.commit_operation
      rescue StandardError => e
        model.abort_operation
        UI.messagebox("Could not add the 360 point: #{e.message}")
        return
      end
      Sketchup.status_text = "Added #{name}."
      @on_done.call if @on_done
    end
  end

  module Marker
    module_function

    # A flat disc with an arrow showing the start direction.
    def definition(model)
      d = model.definitions.find { |x| x.get_attribute(DICT, 'is_marker', false) }
      return d if d
      d = model.definitions.add(MARKER_NAME)
      d.set_attribute(DICT, 'is_marker', true)
      ents = d.entities
      r = 0.2.m
      z = 0.005.m
      circle = ents.add_circle(Geom::Point3d.new(0, 0, z), Z_AXIS, r, 24)
      face = ents.add_face(circle)
      face.reverse! if face && face.normal.z < 0
      arrow = [
        Geom::Point3d.new(-0.06.m, 0.05.m, z * 2),
        Geom::Point3d.new(0.06.m, 0.05.m, z * 2),
        Geom::Point3d.new(0, 0.3.m, z * 2)
      ]
      af = ents.add_face(arrow)
      af.reverse! if af && af.normal.z < 0
      mat = model.materials['360 Point'] || model.materials.add('360 Point')
      mat.color = Sketchup::Color.new(20, 170, 70)
      face.material = mat if face
      if af
        amat = model.materials['360 Point Arrow'] || model.materials.add('360 Point Arrow')
        amat.color = Sketchup::Color.new(255, 255, 255)
        af.material = amat
      end
      d
    end
  end
end
