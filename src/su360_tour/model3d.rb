# Exports the model as real 3D geometry for the contractor tour.
#
# Everything visible on screen is exported: hidden objects and hidden tags are
# left out. Each component definition is stored once, with a list of places
# where it is used, so repeated furniture does not make the file bigger.
#
# Numbers go into one binary block (little endian, all lengths in inches):
#   positions  3 floats per vertex      normals  4 signed bytes per vertex
#   uvs        2 floats per vertex      indices  1 unsigned 32-bit integer
#   matrices   16 floats per instance (column by column)
# Linear dimensions are written into the header as world positions (dims).
# The header says where each part starts (byte offset) and how many there are.

require 'json'
require 'zlib'
require 'base64'

module SU360Tour
  module Model3D
    INHERIT = -1 # material index of faces that take the colour of their group

    class Exporter
      attr_reader :materials

      # sorting: a Sorter::Scan, tells what stays out and gets the place of every thing.
      def initialize(model, sorting = nil)
        @model = model
        @sorting = sorting
        @materials = []     # Sketchup::Material, in export order
        @mat_index = {}
        @defs = []          # { entities:, prims:, edges: }
        @def_index = {}
        @children = {}
        @instances = []     # [definition index, matrix, material index, pivot index, number of the group it is in]
        @pivots = []        # [x, y, angle] of components that always face the camera
        @tag_on = {}
        @blob = ''.b
        @image_defs = image_definitions
        walk(:model, model.entities, Geom::Transformation.new, INHERIT, -1, -1, [])
        @total = @defs.map { |d| d[:entities].length }.inject(0, :+)
        @done = 0
        @current = 0
        @position = 0
      end

      # Works for about `seconds`, then returns true when everything is done.
      def step(seconds = 0.4)
        stop = Time.now + seconds
        while @current < @defs.size
          d = @defs[@current]
          list = (d[:list] ||= d[:entities].to_a)
          while @position < list.size
            add_entity(d, list[@position])
            @position += 1
            return false if (@position % 200).zero? && Time.now > stop
          end
          finish_definition(d)
          @done += list.size
          d[:list] = nil
          @current += 1
          @position = 0
        end
        true
      end

      def percent
        return 100 if @total.zero?
        ((@done + @position) * 100 / @total).clamp(0, 100)
      end

      # Header (a hash) and the compressed numbers. material_images holds one
      # data URL (or nil) per material.
      def result(material_images)
        matrices = @blob.bytesize
        @instances.each { |i| @blob << i[1].pack('e16') }
        {
          defs: @defs.map { |d| { p: d[:prims], e: d[:edges] } },
          instances: @instances.map { |i| [i[0], i[2], i[3], i[4]] },
          matrices: matrices,
          pivots: @pivots,
          dims: dimensions,
          materials: @materials.each_with_index.map { |m, i| material_data(m, material_images[i]) },
          size: @blob.bytesize,
          bin: Base64.strict_encode64(Zlib::Deflate.deflate(@blob, 9))
        }
      end

      private

      # ---------- what is visible, and where ----------

      def tag_visible?(layer)
        return true unless layer
        return @tag_on[layer] if @tag_on.key?(layer)
        on = layer.visible? && layer.name != MARKER_TAG
        folder = layer.respond_to?(:folder) ? layer.folder : nil
        while on && folder
          on = folder.visible?
          folder = folder.folder
        end
        @tag_on[layer] = on
      end

      def shown?(entity)
        !entity.hidden? && tag_visible?(entity.layer)
      end

      # Imported pictures do not give their definition themselves.
      def image_definitions
        map = {}
        @model.definitions.each do |d|
          d.instances.each { |i| map[i] = d } if d.image?
        end
        map
      end

      def definition_of(entity)
        case entity
        when Sketchup::Group, Sketchup::ComponentInstance then entity.definition
        when Sketchup::Image then @image_defs[entity]
        end
      end

      def walk(key, entities, matrix, material, pivot, parent, path)
        unless @def_index[key]
          @def_index[key] = @defs.size
          @defs << { entities: entities, prims: [], edges: nil, open: {}, inherits_texture: false }
          @children[key] = entities.select { |e| definition_of(e) && shown?(e) && !Core.marker_instance?(e) }
        end
        index = @def_index[key]
        @defs[index][:inherits_texture] ||= material != INHERIT && !@materials[material].texture.nil?
        me = @instances.size
        @instances << [index, matrix_array(matrix), material, pivot, parent]
        @sorting.place(path, me) if @sorting && !path.empty?
        @children[key].each do |e|
          way = path + [e]
          next if @sorting && @sorting.leave_out?(way)
          d = definition_of(e)
          tr = matrix * e.transformation
          mat = e.material ? material_index(e.material) : material
          piv = pivot
          piv = add_pivot(tr) if piv == -1 && d.behavior.always_face_camera?
          walk(d, d.entities, tr, mat, piv, me, way)
        end
      end

      # SketchUp can keep a scale factor in the last number of the matrix.
      def matrix_array(tr)
        a = tr.to_a.map(&:to_f)
        w = a[15]
        w == 1.0 || w.zero? ? a : a.map { |v| v / w }
      end

      # The -Y side of such a component is turned towards the viewer.
      def add_pivot(tr)
        a = matrix_array(tr)
        @pivots << [a[12], a[13], Math.atan2(-a[5], -a[4])]
        @pivots.size - 1
      end

      def material_index(material)
        @mat_index[material] ||= begin
          @materials << material
          @materials.size - 1
        end
      end

      def material_data(m, image)
        c = m.color
        data = { c: [c.red, c.green, c.blue], a: m.alpha.to_f.round(3) }
        data[:n] = m.display_name
        if image
          data[:img] = image
          data[:size] = texture_size(m)
        end
        data
      end

      def texture_size(m)
        [m.texture.width.to_f, m.texture.height.to_f]
      end

      # ---------- geometry ----------

      def add_entity(d, e)
        return unless e.valid?
        case e
        when Sketchup::Face then add_face(d, e) if shown?(e)
        when Sketchup::Edge then add_edge(d, e) if !e.soft? && shown?(e)
        when Sketchup::DimensionLinear then add_dimension(d, e) if dimensions_on? && shown?(e)
        end
      end

      # ---------- dimensions ----------

      def dimensions_on?
        @model.rendering_options['DisplayDims'] != false
      end

      # Keeps [measured point 1, 2, end of the drawn line 1, 2, own text or nil]
      # in the coordinates of the group the dimension is in.
      def add_dimension(d, dim)
        a, b = dimension_points(dim)
        return unless a && b
        along = b - a
        off = dim.offset_vector
        if off.valid?
          # The drawn line is square to the offset, inside the dimension's plane.
          # It is not always parallel to a line from point to point.
          n = Geom::Vector3d.new(*dim.plane.to_a.first(3))
          line = n.valid? ? n * off : along
          along = line if line.valid?
        end
        return unless along.valid?
        p = a.offset(off)
        q = b.project_to_line([p, along])
        length = p.distance(q)
        return if length.to_f < 0.01
        (d[:dims] ||= []) << [a, b, p, q, own_text(dim, length)]
      rescue StandardError => e
        puts "[360 Tour Builder] a dimension was skipped: #{e.message}"
      end

      # The two measured points. A dimension on something inside a group knows
      # the way to it (SketchUp 2019 and later); its point then counts from
      # inside that group. The pair that lies in the dimension's own plane and
      # gives the length SketchUp shows is the right one.
      def dimension_points(dim)
        ends = [:start, :end].map { |k| end_points(dim, k) }
        pairs = ends[0].product(ends[1])
        plane = dim.plane.to_a.map(&:to_f)
        shown = dim.text.to_s
        pairs.min_by.with_index do |(a, b), i|
          away = plane.size == 4 ? [a, b].map { |p| off_plane(plane, p) }.max : 0
          same = [a.distance(b), measured(dim, a, b)].compact.any? { |l| Sketchup.format_length(l) == shown }
          [away < 0.02 ? 0 : 1, same ? 0 : 1, i]
        end
      end

      # Distance of a point from a plane.
      def off_plane(plane, p)
        (plane[0] * p.x.to_f + plane[1] * p.y.to_f + plane[2] * p.z.to_f + plane[3]).abs
      end

      # Length along the drawn line, or nil if there is no offset.
      def measured(dim, a, b)
        off = dim.offset_vector
        line = off.valid? ? Geom::Vector3d.new(*dim.plane.to_a.first(3)) * off : off
        line.valid? ? ((b - a) % line.normalize).abs : nil
      end

      # Possible positions of one end, the most reliable first.
      def end_points(dim, which)
        list = []
        way = "#{which}_attached_to"
        path, point = dim.respond_to?(way) ? dim.send(way) : nil
        if path
          leaf = path.leaf
          list << leaf.position.transform(path.transformation) if leaf.is_a?(Sketchup::Vertex)
          list << point.transform(path.transformation) if point
        end
        plain = dim.send(which)
        list << plain[1] if plain && plain[1]
        list
      end

      # Text typed by the user. nil when the dimension shows its own length:
      # the tour then writes the length with the chosen rounding.
      def own_text(dim, length)
        text = dim.text.to_s.strip
        text.empty? || text == '<>' || text == Sketchup.format_length(length) || text == length.to_s ? nil : text
      end

      # All dimensions at every place their group is used, in world inches.
      def dimensions
        list = []
        @instances.each do |index, matrix|
          (@defs[index][:dims] || []).each do |points|
            tr = Geom::Transformation.new(matrix)
            out = points.first(4).map { |p| p.transform(tr).to_a.map { |v| v.to_f.round(3) } }
            next if @sorting && @sorting.far?(out)
            list << { a: out[0], b: out[1], p: out[2], q: out[3], t: points[4] }
          end
        end
        list
      end

      # A face is exported once and drawn from both sides. If only one side is
      # painted, that paint is used on both.
      def add_face(d, face)
        front = !face.material.nil? || face.back_material.nil?
        material = front ? face.material : face.back_material
        textured = material ? !material.texture.nil? : d[:inherits_texture]
        flags = 4
        flags |= (front ? 1 : 2) if textured
        mesh = face.mesh(flags)
        count = mesh.count_points
        return if count < 3

        index = material ? material_index(material) : INHERIT
        prim = (d[:open][index] ||= { n: 0, pos: ''.b, nrm: ''.b, uv: textured ? ''.b : nil, idx: ''.b })
        points = (1..count).map { |i| mesh.point_at(i) }
        numbers = []
        normals = []
        points.each_with_index do |p, i|
          numbers << p.x.to_f << p.y.to_f << p.z.to_f
          n = mesh.normal_at(i + 1)
          normals << signed_byte(n.x) << signed_byte(n.y) << signed_byte(n.z) << 0
        end
        prim[:pos] << numbers.pack('e*')
        prim[:nrm] << normals.pack('c*')
        prim[:uv] << face_uvs(mesh, points, front, material).pack('e*') if textured
        base = prim[:n] - 1
        list = []
        mesh.polygons.each do |poly|
          (1..poly.size - 2).each { |i| list << base + poly[0].abs << base + poly[i].abs << base + poly[i + 1].abs }
        end
        prim[:idx] << list.pack('V*')
        prim[:n] += count
      end

      def signed_byte(v)
        (v.to_f * 127).round.clamp(-127, 127)
      end

      # Faces painted directly have finished texture coordinates (1 = one
      # repeat). Faces coloured through their group have them in inches; the
      # viewer divides those by the texture size of the group's material.
      def face_uvs(mesh, points, front, material)
        uvs = (1..points.size).map do |i|
          t = mesh.uv_at(i, front)
          q = t.z.to_f
          q = 1.0 if q.zero?
          [t.x.to_f / q, t.y.to_f / q]
        end
        if material && in_inches?(points, uvs)
          w, h = texture_size(material)
          uvs.map! { |u, v| [u / w, v / h] }
        end
        uvs.flatten
      end

      # True when texture coordinates grow exactly as fast as the face itself.
      def in_inches?(points, uvs)
        (1..2).all? do |i|
          length = points[0].distance(points[i]).to_f
          moved = Math.hypot(uvs[i][0] - uvs[0][0], uvs[i][1] - uvs[0][1])
          (moved - length).abs < length * 0.001
        end
      end

      def add_edge(d, edge)
        e = (d[:lines] ||= { ids: {}, pos: ''.b, idx: ''.b })
        pair = [edge.start, edge.end].map do |v|
          e[:ids][v.entityID] ||= begin
            p = v.position
            e[:pos] << [p.x.to_f, p.y.to_f, p.z.to_f].pack('e3')
            e[:ids].size
          end
        end
        e[:idx] << pair.pack('V2')
      end

      # Moves the collected numbers of one definition into the big block.
      def finish_definition(d)
        d[:open].each do |material, p|
          d[:prims] << { m: material, n: p[:n], pos: store(p[:pos]), nrm: store(p[:nrm]),
                         uv: p[:uv] ? store(p[:uv]) : -1, count: p[:idx].bytesize / 4, idx: store(p[:idx]) }
        end
        d[:open] = {}
        l = d.delete(:lines)
        return unless l
        d[:edges] = { n: l[:ids].size, pos: store(l[:pos]), count: l[:idx].bytesize / 4, idx: store(l[:idx]) }
      end

      def store(bytes)
        offset = @blob.bytesize
        @blob << bytes
        offset
      end
    end
  end
end
