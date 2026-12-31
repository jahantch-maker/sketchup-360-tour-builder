# Sorts the groups of the model for the working drawings of the contractor tour.
#
# Every group or component gets a category (Furniture, Walls, ...), first guessed
# from the name of its layer. A choice made by hand is kept on the group itself,
# the layers of the model stay as they are. The window only lists what is in or
# around the rooms of the ticked scenes.

require 'json'
require 'set'

module SU360Tour
  module Sorter
    # Name, kind and the words that suggest it. The order matters: "Ceiling fan"
    # is a fan, "Wall cladding" is no wall.
    # item: gets drawings of its own; fixed: belongs to the wall behind it; shell: the building.
    CATEGORIES = [
      ['Switchboards',       'fixed', /switch|socket|\bdb\b|electric panel/],
      ['TV and AC',          'fixed', /\ba ?c\b|air ?con|\bsplit\b|\btv\b|television/],
      ['Lights and fans',    'fixed', /light|lamp|\bfans?\b|chandelier|\bled\b/],
      ['Bathroom fittings',  'item',  /sanitary|plumb|\bbasin|toilet|commode|\bwc\b|\btaps?\b|shower|\bsink/],
      ['Chairs',             'item',  /chair|sofa|stool|\bseat|kursi|bench/],
      ['Decoration',         'item',  /decor|\bplants?\b|\bvase|picture|painting|frame|\brugs?\b|carpet|curtain|\bbooks?\b/],
      ['Wall cladding',      'fixed', /clad|mou?ld|panell?ing|wall panel|wainscot|\bsheet|skirting/],
      ['Doors and windows',  'fixed', /\bdoor|window|glazing|partition glass/],
      ['Furniture',          'item',  /furni|\bdesk|\btable|cabinet|cupboard|wardrobe|almi?rah?|almari|\bbeds?\b|counter|shel(f|v)|console|drawer/],
      ['Stairs',             'item',  /stair|\bsteps?\b|railing/],
      ['Ceiling',            'shell', /ceiling|gypsum/],
      ['RCC slab and beams', 'shell', /slab|\bbeam|\brcc\b|lent[ae]r|lintel|\broof/],
      ['Columns',            'shell', /column|pillar/],
      ['Walls',              'shell', /\bwalls?\b|partition|brick|masonry/],
      ['Floor',              'shell', /floor|\btiles?\b/]
    ].freeze
    ORDER = ['Furniture', 'Chairs', 'Decoration', 'Bathroom fittings', 'Stairs', 'Wall cladding', 'Doors and windows',
             'Switchboards', 'Lights and fans', 'TV and AC', 'Walls', 'Columns', 'Floor', 'Ceiling', 'RCC slab and beams'].freeze
    ALWAYS = %w[Walls Floor].freeze # nobody can walk in a room without them
    UNSORTED = 'Not sorted'.freeze
    # What stays out of the tour for each kind of contractor.
    TYPES = {
      'all' => [],
      'wood' => ['Bathroom fittings'],
      'civil' => ['Furniture', 'Chairs', 'Decoration', 'Wall cladding', 'Switchboards', 'Lights and fans', 'TV and AC'],
      'electrical' => ['Decoration', 'Wall cladding', 'Bathroom fittings', 'Stairs']
    }.freeze
    BIG = 180.0 # inches: a group without a layer that is longer holds several things

    # The category that a layer or group name suggests, or nil.
    def self.guess(text)
      t = text.to_s.downcase.gsub(/[_\-.\/]+/, ' ')
      found = CATEGORIES.find { |_n, _k, words| t =~ words }
      found && found[0]
    end

    # One thing in the model: the way to it, its category and its size.
    Unit = Struct.new(:path, :category, :saved, :box, :room, :item, :mixed) do
      def entity
        path.last
      end

      def key
        Sorter.key(path)
      end
    end

    def self.key(path)
      path.map(&:entityID).join('/')
    end

    # Everything that is found in the model for one export.
    class Scan
      attr_reader :units, :loose, :away, :boxes, :rooms_only

      # points: the ticked scenes ({ eye:, floor_z:, room: })
      # known: what does not change while the user sorts (rooms, layers in groups)
      def initialize(model, points, known = {})
        @model = model
        @plain = model.layers[0]
        @tag_on = {}
        @layers_in = (known[:layers] ||= {})
        @marked_in = {}
        @options = Options.new(model)
        @rooms_only = @options.rooms_only?
        @boxes = (known[:boxes] ||= points.map { |p| Rooms.box(model, p) })
        @units = []
        @out = {}     # what stays out of the file
        @away = 0     # how many of them are in other rooms
        @places = Hash.new { |h, k| h[k] = [] }
        @loose = model.entities.count { |e| e.is_a?(Sketchup::Face) && visible?(e) }
        walk([], model.entities, Geom::Transformation.new, nil, nil)
      end

      def visible?(entity)
        !entity.hidden? && layer_on?(entity.layer)
      end

      def on_no_layer?(unit)
        unit.path.all? { |e| e.layer.nil? || e.layer == @plain }
      end

      # For the export: true if a thing and all that is in it stays out.
      def leave_out?(path)
        @out.key?(Sorter.key(path))
      end

      # For the export: this thing got this number in the file.
      def place(path, index)
        k = Sorter.key(path)
        @places[k] << index if (@by_key ||= by_key)[k]
      end

      # A dimension of the model that belongs to a room which is left out.
      def far?(points)
        @rooms_only && points.none? { |p| @boxes.any? { |b| Rooms.inside?(b, p) } }
      end

      # Things that were made one item stand together. [[units], ...]
      def items
        order = {}
        @units.reject { |u| @out.key?(u.key) }.each do |u|
          (order[u.item ? [Sorter.key(u.path[0..-2]), u.item, u.category] : u.key] ||= []) << u
        end
        order.values
      end

      # Layers and items for the header of the 3D model. Numbers stay with their
      # group, so "Furniture 3" is the same thing in the next tour.
      def tour_data
        names = @options.names
        lists = Hash.new { |h, k| h[k] = [] }
        items.each { |list| lists[list[0].category] << list }
        used = (names + [UNSORTED]).select { |n| lists.key?(n) }
        items = []
        used.each_with_index do |name, l|
          number(name, lists[name]).each do |n, list|
            at = list.flat_map { |u| @places[u.key] }
            next if at.empty?
            kind = @options.kind(name)
            items << { l: l, r: kind == 'item' ? list[0].room : '', i: at, n: n }
          end
        end
        { layers: used.map { |n| { n: n, k: @options.kind(n) } }, items: items }
      end

      private

      def by_key
        Hash[@units.map { |u| [u.key, true] }]
      end

      def number(name, lists)
        taken = {}
        rest = []
        done = lists.map do |list|
          c, n = list[0].entity.get_attribute(DICT, 'sort_no', '').to_s.split('|')
          n = n.to_i
          if c == name && n > 0 && !taken[n]
            taken[n] = true
            [n, list]
          else
            rest << list
            nil
          end
        end.compact
        free = 0
        rest.each do |list|
          free += 1 while free.zero? || taken[free]
          taken[free] = true
          list[0].entity.set_attribute(DICT, 'sort_no', "#{name}|#{free}")
          done << [free, list]
        end
        done.sort_by(&:first)
      end

      def layer_on?(layer)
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

      def children(entities)
        entities.select { |e| Sorter.holder?(e) && visible?(e) && !Core.marker_instance?(e) }
      end

      # inside: the unit that all this is part of, or nil.
      # given: the category of a group that was split by hand.
      def walk(path, entities, matrix, inside, given)
        children(entities).each do |e|
          way = path + [e]
          tr = matrix * e.transformation
          saved = saved_category(e)
          if inside && saved.nil?
            walk(way, e.definition.entities, tr, inside, nil) if marked_in?(e.definition)
            next
          end
          box = world_box(e.definition.bounds, tr)
          next if box.nil?
          guessed = saved || given || category_of(way)
          if e.get_attribute(DICT, 'sort_open', false) || (saved.nil? && holds_several?(e, guessed, box))
            # faces that lie between the groups in it stay a thing of their own
            add(way, e, guessed, saved, box, true) if near?(box) && e.definition.entities.any? { |f| f.is_a?(Sketchup::Face) && visible?(f) }
            walk(way, e.definition.entities, tr, nil, saved || given)
            next
          end
          unit = add(way, e, guessed || inner_kinds(e).first, saved, box, false)
          walk(way, e.definition.entities, tr, unit, nil) if unit && marked_in?(e.definition)
        end
      end

      # opened: only what lies loose in a group whose groups stand for themselves
      def add(way, e, category, saved, box, opened)
        unit = Unit.new(way, category || UNSORTED, !saved.nil?, box, nil, e.get_attribute(DICT, 'sort_item'), nil)
        unless near?(box)
          @out[unit.key] = true
          @away += 1
          return nil
        end
        unit.room = room_of(box)
        unit.mixed = opened ? [] : other_layers(e)
        @out[unit.key] = true if @options.off?(unit.category) && !opened
        @units << unit
        unit
      end

      def saved_category(e)
        c = e.get_attribute(DICT, 'sort_as').to_s
        c.empty? ? nil : c
      end

      # Its own layer decides, else the layer of the group it is in, else its name.
      def category_of(path)
        path.reverse_each do |e|
          next if e.layer.nil? || e.layer == @plain
          g = Sorter.guess(e.layer.name)
          return g if g
        end
        e = path.last
        Sorter.guess(e.name) || Sorter.guess(e.definition.name)
      end

      # A room, floor or building in one group is opened, so that the things in it can be sorted.
      def holds_several?(e, guessed, box)
        big = [box[1][0] - box[0][0], box[1][1] - box[0][1]].max > BIG
        return true if big && (guessed.nil? || @options.kind(guessed) != 'shell') && building_in?(e.definition)
        return false if guessed || children(e.definition.entities).size < 2
        inner_kinds(e).size > 1 || (e.layer == @plain && big)
      end

      # Walls, floors or pillars are in it: the building itself, also when its
      # outer group was put on the layer of the furniture by mistake.
      def building_in?(definition, depth = 4)
        children(definition.entities).any? do |c|
          g = c.layer && c.layer != @plain ? Sorter.guess(c.layer.name) : nil
          (g && @options.kind(g) == 'shell') || (depth > 1 && building_in?(c.definition, depth - 1))
        end
      end

      def inner_kinds(e)
        children(e.definition.entities).map { |c| c.layer && c.layer != @plain ? Sorter.guess(c.layer.name) : nil }.compact.uniq
      end

      # Something in this definition was sorted by hand.
      def marked_in?(definition)
        return @marked_in[definition] if @marked_in.key?(definition)
        @marked_in[definition] = false
        @marked_in[definition] = definition.entities.any? do |e|
          Sorter.holder?(e) && (saved_category(e) || marked_in?(e.definition))
        end
      end

      # Names of the other layers that are used inside a group. Turning one of
      # those layers off in SketchUp takes a part of the group away.
      def other_layers(e)
        (layers_in(e.definition) - [@plain, e.layer]).map(&:name).sort
      end

      def layers_in(definition)
        return @layers_in[definition] if @layers_in.key?(definition)
        @layers_in[definition] = Set.new
        set = Set.new
        definition.entities.each do |e|
          set << e.layer if e.respond_to?(:layer) && e.layer
          set.merge(layers_in(e.definition)) if Sorter.holder?(e)
        end
        @layers_in[definition] = set
      end

      def world_box(bounds, tr)
        return nil if bounds.empty?
        pts = (0..7).map { |i| bounds.corner(i).transform(tr).to_a.map(&:to_f) }
        [0, 1].map { |s| (0..2).map { |c| pts.map { |p| p[c] }.send(s.zero? ? :min : :max) } }
      end

      def near?(box)
        !@rooms_only || @boxes.any? { |b| Rooms.meet?(b, box) }
      end

      def room_of(box)
        mid = (0..2).map { |c| (box[0][c] + box[1][c]) / 2 }
        @boxes.min_by { |b| Rooms.distance(b, mid) }[:room]
      end
    end

    # The space of a room, from its scene.
    module Rooms
      module_function

      MARGIN = 16.0 # inches: the walls and what is fixed in them

      # Looks around just under the ceiling, above the doors, so that only the
      # room itself is seen.
      def box(model, point)
        eye = point[:eye]
        ups = [[0, 0], [24, 0], [-24, 0], [0, 24], [0, -24]].map do |x, y|
          Core.first_hit_distance(model, Geom::Point3d.new(eye.x + x, eye.y + y, eye.z), Z_AXIS, 180)
        end.compact.map(&:to_f).sort
        ceiling = ups.empty? ? nil : eye.z.to_f + ups[ups.size / 2]
        look = ceiling && ceiling - eye.z.to_f > 12 ? ceiling - 6 : [eye.z.to_f, point[:floor_z].to_f + 96].max
        from = Geom::Point3d.new(eye.x, eye.y, look)
        xs = [eye.x.to_f]
        ys = [eye.y.to_f]
        48.times do |i|
          a = i * Math::PI / 24
          d = Core.first_hit_distance(model, from, Geom::Vector3d.new(Math.cos(a), Math.sin(a), 0), 720)
          d = (d || 360).to_f
          xs << eye.x.to_f + Math.cos(a) * d
          ys << eye.y.to_f + Math.sin(a) * d
        end
        top = ceiling ? ceiling + 36 : point[:floor_z].to_f + 130
        { room: point[:room], lo: [xs.min, ys.min, point[:floor_z].to_f - 6], hi: [xs.max, ys.max, top] }
      end

      def meet?(room, box)
        (0..2).all? do |c|
          m = c == 2 ? 0 : MARGIN
          box[1][c] > room[:lo][c] - m && box[0][c] < room[:hi][c] + m
        end
      end

      def inside?(room, p)
        meet?(room, [p, p])
      end

      def distance(room, p)
        Math.sqrt((0..2).map { |c| [room[:lo][c] - p[c], 0, p[c] - room[:hi][c]].max**2 }.inject(:+))
      end
    end

    # Choices that are kept in the model.
    class Options
      def initialize(model)
        @model = model
      end

      def read(name, default)
        text = @model.get_attribute(DICT, name)
        text ? JSON.parse(text)[0] : default
      rescue StandardError
        default
      end

      def write(name, value)
        @model.set_attribute(DICT, name, JSON.generate([value]))
      end

      def own # categories the user added: [[name, kind], ...]
        read('sort_own', [])
      end

      def names
        ORDER + own.map(&:first)
      end

      def kind(name)
        c = CATEGORIES.find { |n, _k, _w| n == name } || own.find { |n, _k| n == name }
        c ? c[1] : 'item'
      end

      def off
        read('sort_off', []) - ALWAYS
      end

      def off?(name)
        (@off ||= off).include?(name)
      end

      def type
        read('sort_type', 'all')
      end

      def rooms_only?
        read('sort_rooms', true) != false
      end
    end

    def self.holder?(e)
      e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    end

    # ---------- the window ----------

    class Watcher < Sketchup::SelectionObserver
      %w[onSelectionBulkChange onSelectionCleared onSelectionAdded onSelectionRemoved onSelectedRemoved].each do |m|
        define_method(m) { |*_a| Sorter.selected }
      end
    end

    class << self
      # points: a block that gives the ticked scenes. done: called with nothing
      # when the user goes on to save the tour.
      def open(model, points, &done)
        close
        @model = model
        @points = points
        @done = done
        @picked = []
        @known = {}
        @dialog = UI::HtmlDialog.new(dialog_title: 'Sort for the contractor tour', preferences_key: 'SU360Tour_Sorter',
                                     scrollable: false, resizable: true, width: 980, height: 700,
                                     style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.set_file(File.join(PLUGIN_DIR, 'ui', 'sorter.html'))
        callbacks(@dialog)
        dialog = @dialog
        @dialog.set_on_closed { stop_watching if @dialog.equal?(dialog) }
        @watcher = Watcher.new
        model.selection.add_observer(@watcher)
        @dialog.show
      end

      def close
        d = @dialog
        stop_watching
        d.close if d && d.visible?
      end

      def stop_watching
        @model.selection.remove_observer(@watcher) if @watcher && @model
        @watcher = @dialog = nil
      end

      def scan
        Scan.new(@model, @points, @known ||= {})
      end

      def callbacks(d)
        on(d, 'ready') { refresh }
        on(d, 'refresh') do
          @known = {}
          refresh
        end
        on(d, 'pick') { |ids| pick(Array(ids)) }
        on(d, 'look') { |id| look_at(id) }
        on(d, 'move') { |name| change('Sort for drawings') { |e| e.set_attribute(DICT, 'sort_as', name.to_s) } }
        on(d, 'reset') do
          change('Sort by layer again') { |e| %w[sort_as sort_item sort_open sort_no].each { |k| e.delete_attribute(DICT, k) } }
        end
        on(d, 'join') { join }
        on(d, 'split') { split }
        on(d, 'toggle') { |name, use| options { |o| o.write('sort_off', use ? o.off - [name] : (o.off | [name]) - ALWAYS) } }
        on(d, 'type') { |t| options { |o| o.write('sort_type', t); o.write('sort_off', TYPES[t] || []) } }
        on(d, 'rooms') { |use| options { |o| o.write('sort_rooms', use ? true : false) } }
        on(d, 'add') do |name, kind|
          name = name.to_s.strip[0, 30]
          options { |o| o.write('sort_own', o.own + [[name, kind == 'fixed' ? 'fixed' : 'item']]) unless name.empty? || o.names.any? { |n| n.casecmp(name).zero? } }
        end
        on(d, 'cancel') { close }
        on(d, 'save') do
          done = @done
          close
          SU360Tour.later(0.05) { App.guard { done.call } }
        end
      end

      def on(dialog, name)
        dialog.add_action_callback(name) { |_c, *args| App.guard { yield(*args) } }
      end

      def options
        o = Options.new(@model)
        operation('Contractor tour choices') { yield o }
        refresh
      end

      def operation(name)
        @model.start_operation(name, true)
        yield
        @model.commit_operation
      rescue StandardError
        @model.abort_operation
        raise
      end

      # Does something with every picked group.
      def change(name)
        list = @picked.map(&:last).uniq.select(&:valid?)
        return tell('Choose one or more things first.') if list.empty?
        operation(name) do
          list.each do |e|
            e.delete_attribute(DICT, 'sort_open')
            yield e
          end
        end
        refresh
      end

      def join
        units = picked_units
        return tell('Choose two or more things first.') if units.size < 2
        if units.map { |u| Sorter.key(u.path[0..-2]) }.uniq.size > 1
          return tell('These are inside different groups. Only things side by side in the same group can become one item.')
        end
        category = units.map(&:category).find { |c| c != UNSORTED } || UNSORTED
        id = "#{Time.now.to_i}#{rand(100_000)}"
        operation('Make one item') do
          units.each do |u|
            u.entity.set_attribute(DICT, 'sort_item', id)
            u.entity.set_attribute(DICT, 'sort_as', category)
          end
        end
        refresh
      end

      # Joined things apart again; a single group into the groups in it.
      def split
        units = picked_units
        return tell('Choose something first.') if units.empty?
        small = 0
        operation('Split into parts') do
          units.each do |u|
            if u.item
              u.entity.delete_attribute(DICT, 'sort_item')
            elsif u.entity.definition.entities.any? { |e| Sorter.holder?(e) }
              u.entity.set_attribute(DICT, 'sort_open', true)
            else
              small += 1
            end
          end
        end
        refresh
        tell('There are no groups inside this one, so it stays one thing.') if small == units.size
      end

      def picked_units
        keys = @picked.map { |p| Sorter.key(p) }
        (@scan ? @scan.units : []).select { |u| u.entity.valid? && keys.include?(u.key) }
      end

      # Rows were ticked in the window: select them in the model too.
      def pick(ids)
        units = ids.map { |i| @scan.units[i.to_i] }.compact.select { |u| u.entity.valid? }
        @picked = units.map(&:path)
        @quiet = true
        here = Array(@model.active_path)
        s = @model.selection
        s.clear
        show = @picked.map { |p| p.first(here.size) == here ? p[here.size] : nil }.compact.uniq
        s.add(show) unless show.empty?
        SU360Tour.later(0.2) { @quiet = false }
      end

      def look_at(id)
        u = @scan.units[id.to_i]
        return unless u && u.entity.valid?
        lo, hi = u.box
        mid = Geom::Point3d.new(*(0..2).map { |c| (lo[c] + hi[c]) / 2 })
        room = @scan.boxes.min_by { |b| Rooms.distance(b, mid.to_a.map(&:to_f)) }
        eye = Geom::Point3d.new((room[:lo][0] + room[:hi][0]) / 2, (room[:lo][1] + room[:hi][1]) / 2, room[:lo][2] + 66)
        eye = eye.offset(X_AXIS, 60) if eye.distance(mid) < 40
        @model.active_view.camera = Sketchup::Camera.new(eye, mid, Z_AXIS, true, 70.0)
      end

      # The selection in the model changed.
      def selected
        return if @quiet || @waiting || @dialog.nil?
        @waiting = true
        SU360Tour.later(0.1) do
          @waiting = false
          App.guard { take_selection } if @dialog && !@quiet
        end
      end

      def take_selection
        here = Array(@model.active_path)
        chosen = @model.selection.to_a.select { |e| Sorter.holder?(e) }
        @picked = chosen.map { |e| here + [e] }
        keys = @picked.map { |p| Sorter.key(p) }
        rows = []
        outside = 0
        keys.each do |k|
          at = @scan.units.each_index.select { |i| u = @scan.units[i].key; u == k || k.start_with?("#{u}/") || u.start_with?("#{k}/") }
          outside += 1 if at.empty?
          rows |= at
        end
        push('picked', count: @picked.size, rows: rows, outside: outside)
      end

      def tell(text)
        push('tell', text: text)
      end

      def push(name, data)
        @dialog.execute_script("SORT.#{name}(#{JSON.generate(data).gsub('</') { '<\/' }})") if @dialog
      end

      def refresh
        raise 'Another model was opened. Please start again.' unless Sketchup.active_model == @model
        @scan = scan
        o = Options.new(@model)
        still = @picked.select { |p| p.all?(&:valid?) }
        @picked = still
        keys = still.map { |p| Sorter.key(p) }
        groups = {}
        @scan.units.each { |u| (groups[[Sorter.key(u.path[0..-2]), u.item]] ||= []) << u if u.item }
        ids = groups.values.each_with_index.flat_map { |list, i| list.size > 1 ? list.map { |u| [u.key, i + 1] } : [] }
        joined = Hash[ids]
        names = o.names
        names += @scan.units.map(&:category).uniq - names - [UNSORTED]
        push('show', {
          rooms: @scan.boxes.map { |b| b[:room] }.uniq, roomsOnly: @scan.rooms_only, away: @scan.away, loose: @scan.loose,
          type: o.type, unsorted: UNSORTED,
          categories: names.map { |n| { n: n, k: o.kind(n), on: !o.off?(n), always: ALWAYS.include?(n) } },
          units: @scan.units.map do |u|
            { c: u.category, hand: u.saved, name: label(u), layer: u.entity.layer ? layer_name(u.entity.layer) : '', room: u.room,
              size: (0..2).map { |c| Core.fmt((u.box[1][c] - u.box[0][c]).to_l) }.join(' x '),
              plain: @scan.on_no_layer?(u), mixed: u.mixed, joined: joined[u.key], picked: keys.include?(u.key) }
          end
        })
      end

      def layer_name(layer)
        layer.respond_to?(:display_name) ? layer.display_name : layer.name
      end

      def label(u)
        n = u.entity.name.to_s
        n = u.entity.definition.name.to_s if n.empty?
        n =~ /\A(Group|Component|Difference|Union)?#?\d*\z/ ? 'Group' : n
      end
    end
  end
end
