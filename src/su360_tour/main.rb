# 360 Tour Builder: menu, toolbar and the main panel.

require 'sketchup.rb'
require 'json'
require 'base64'
require 'fileutils'

require File.join(SU360Tour::PLUGIN_DIR, 'core')
require File.join(SU360Tour::PLUGIN_DIR, 'point_tool')
require File.join(SU360Tour::PLUGIN_DIR, 'capture')
require File.join(SU360Tour::PLUGIN_DIR, 'updater')
require File.join(SU360Tour::PLUGIN_DIR, 'tour')
require File.join(SU360Tour::PLUGIN_DIR, 'passes')
require File.join(SU360Tour::PLUGIN_DIR, 'model3d')
require File.join(SU360Tour::PLUGIN_DIR, 'sorter')

module SU360Tour
  module App
    module_function

    @dialog = nil
    @infos = {}
    @queue = []
    @buffers = {}
    @photo_dir = nil   # folder the 360 photos are being saved in
    @tour_file = nil   # HTML file chosen for the client tour
    @last_dir = nil    # folder the Open folder button shows

    # ---------- dialog ----------

    # notice: text for the status line once the panel has loaded.
    def show_panel(notice = nil)
      @notice = notice
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        send_list
        return
      end
      @dialog = UI::HtmlDialog.new(
        dialog_title: '360 Tour Builder',
        preferences_key: 'SU360Tour_Panel',
        scrollable: false,
        resizable: true,
        width: 1100,
        height: 720,
        style: UI::HtmlDialog::STYLE_DIALOG
      )
      @dialog.set_file(File.join(PLUGIN_DIR, 'ui', 'panel.html'))
      add_callbacks(@dialog)
      @dialog.show
    end

    def close_panel
      Sorter.close
      @dialog.close if @dialog && @dialog.visible?
      @dialog = nil
    end

    def js(code)
      @dialog.execute_script(code) if @dialog
    end

    def js_call(fn, payload)
      js("SU360.#{fn}(#{JSON.generate(payload)})")
    end

    def add_callbacks(d)
      d.add_action_callback('ready') do |_c|
        send_list
        js_call('setVersion', { version: PLUGIN_VERSION })
        js_call('updateStatus', { text: @notice }) if @notice
        @notice = nil
        unless @update_checked
          @update_checked = true
          Updater.check(true) { |t| js_call('updateStatus', { text: t }) }
        end
      end
      d.add_action_callback('checkUpdates') do |_c|
        Updater.check(false) { |t| js_call('updateStatus', { text: t }) }
      end
      d.add_action_callback('refresh') { |_c| send_list }
      d.add_action_callback('placePoint') do |_c|
        Sketchup.active_model.select_tool(PointTool.new(proc { send_list }))
      end
      d.add_action_callback('setEyeHeight') do |_c, text|
        begin
          len = text.to_s.to_l
          if len > 0.5.m && len < 3.m
            Settings.eye_height = len
          else
            UI.messagebox('Eye height should be between 0.5 m and 3 m.')
          end
        rescue ArgumentError
          UI.messagebox("Could not read \"#{text}\" as a length. Try 1.6m or 5'3\".")
        end
        send_list
      end
      d.add_action_callback('setWidth') { |_c, w| Settings.pano_width = w.to_i }
      d.add_action_callback('goToScene') do |_c, name|
        m = Sketchup.active_model
        p = m.pages[name.to_s]
        m.pages.selected_page = p if p
      end
      d.add_action_callback('fixScenes') { |_c, names| fix_scenes(Array(names)); send_list }
      d.add_action_callback('create360') { |_c, names| start_capture(Array(names)) }
      d.add_action_callback('stitched') { |_c, _name| SU360Tour.later(0.05) { capture_next } }
      d.add_action_callback('cancelCapture') { |_c| @queue = []; js_call('captureDone', {}) }
      d.add_action_callback('choosePhotoFolder') { |_c| guard { choose_photo_folder } }
      d.add_action_callback('photoChunk') do |_c, file, idx, total, data|
        guard { photo_chunk(file.to_s, idx.to_i, total.to_i, data.to_s) }
      end
      d.add_action_callback('photosDone') do |_c|
        @last_dir = @photo_dir
        js_call('photosSaved', { folder: @photo_dir })
      end
      d.add_action_callback('chooseTourFile') { |_c| guard { choose_tour_file } }
      d.add_action_callback('tourChunk') do |_c, mode, idx, total, data|
        guard { tour_chunk(mode.to_s, idx.to_i, total.to_i, data.to_s) }
      end
      d.add_action_callback('contractorTour') { |_c, names| guard { start_contractor(Array(names)) } }
      d.add_action_callback('textureChunk') do |_c, name, idx, total, data|
        guard { texture_chunk(name.to_s, idx.to_i, total.to_i, data.to_s) }
      end
      d.add_action_callback('openFolder') { |_c| guard { open_file(@last_dir) if @last_dir } }
      d.add_action_callback('buildTourMeta') { |_c, names, mode| guard { build_tour_meta(Array(names), mode.to_s) } }
      d.add_action_callback('exportPasses') { |_c, names| start_passes(Array(names)) }
      d.add_action_callback('computeLinks') { |_c, names| send_links(Array(names)) }
      d.add_action_callback('setLink') do |_c, a, b, on|
        Tour.set_override(Sketchup.active_model, a.to_s, b.to_s, on ? true : false)
        send_links(@link_names || [])
      end
      d.add_action_callback('setPassword') do |_c, pw|
        Sketchup.active_model.set_attribute(DICT, 'tour_password', pw.to_s)
      end
      d.add_action_callback('setLighting') { |_c, v| Settings.lighting = v.to_s }
      d.add_action_callback('setTags') { |_c, v| Settings.tags = v.to_s }
    end

    # ---------- scene list ----------

    def analyze_all
      model = Sketchup.active_model
      h = Settings.eye_height
      @infos = {}
      list = []
      model.pages.each do |page|
        info = Core.analyze_page(model, page, h)
        @infos[page.name] = info
        list << info
      end
      Core.assign_floors(list)
      list
    end

    def send_list
      return unless @dialog
      list = analyze_all
      model = Sketchup.active_model
      payload = {
        eyeHeight: Core.fmt(Settings.eye_height),
        width: Settings.pano_width,
        lighting: Settings.lighting,
        tags: Settings.tags,
        password: tour_password,
        modelName: model.title.to_s,
        scenes: list.map do |i|
          {
            name: i[:name],
            room: i[:room],
            pluginPoint: i[:plugin_point],
            floor: i[:floor],
            floorLabel: Core.floor_label(i[:floor]),
            height: i[:height] ? Core.fmt(i[:height]) : '?',
            clearance: i[:clearance] ? Core.fmt(i[:clearance]) : '-',
            warnings: i[:warnings],
            needsFix: i[:needs_fix],
            fixable: i[:fixable]
          }
        end
      }
      js_call('setList', payload)
    end

    def fix_scenes(names)
      model = Sketchup.active_model
      todo = names.map { |n| [model.pages[n], @infos[n]] }.select { |p, i| p && i && i[:needs_fix] && i[:fixable] }
      return 0 if todo.empty?
      model.start_operation('Fix 360 scenes', true)
      todo.each { |page, info| Core.fix_page(model, page, info) }
      model.commit_operation
      todo.size
    end

    # ---------- capture ----------

    def start_capture(names)
      analyze_all
      names = names.select { |n| @infos[n] }
      if names.empty?
        UI.messagebox('Tick at least one scene first.')
        return
      end
      bad = names.select { |n| @infos[n][:needs_fix] && @infos[n][:fixable] }
      unless bad.empty?
        msg = "These scenes will be fixed first (level camera, eye height #{Core.fmt(Settings.eye_height)}):\n\n"
        bad.each { |n| msg << "- #{n}: #{@infos[n][:warnings].join('; ')}\n" }
        msg << "\nYou can undo this with Edit > Undo."
        UI.messagebox(msg)
        fix_scenes(bad)
        analyze_all
      end
      nofloor = names.reject { |n| @infos[n][:fixable] }
      unless nofloor.empty?
        UI.messagebox("No floor was found under these cameras, so their current height is used:\n- " + nofloor.join("\n- "))
      end
      @queue = names.dup
      @total = names.size
      js_call('captureStarted', { total: @total })
      capture_next
    end

    def face_size
      # About 1.5x the pixels a face needs in the panorama, for sharpness.
      w = Settings.pano_width
      [[(w / 4.0 * 1.5).round, 512].max, 3072].min
    end

    def capture_next
      if @queue.empty?
        js_call('captureDone', {})
        return
      end
      name = @queue.shift
      model = Sketchup.active_model
      page = model.pages[name]
      info = @infos[name]
      unless page && info
        capture_next
        return
      end
      js_call('progress', { name: name, done: @total - @queue.size - 1, total: @total })
      result = nil
      begin
        Capture.with_capture_state(model) do
          Capture.prepare_page(model, page)
          result = Capture.capture_point(model, page, info, face_size)
        end
      rescue StandardError => e
        js_call('captureError', { name: name, message: e.message })
        SU360Tour.later(0.05) { capture_next }
        return
      end
      payload = {
        name: name,
        room: info[:room],
        floor: info[:floor],
        floorLabel: Core.floor_label(info[:floor]),
        position: [info[:eye].x.to_m.round(3), info[:eye].y.to_m.round(3), info[:eye].z.to_m.round(3)],
        floorZ: info[:floor_z] ? info[:floor_z].to_m.round(3) : nil,
        heading: Capture.vec_a(info[:heading]),
        width: Settings.pano_width,
        faceSize: result[:size],
        faces: result[:faces]
      }
      js_call('receiveFaces', payload)
    end

    # ---------- AI guide images ----------

    def start_passes(names)
      analyze_all
      names = names.select { |n| @infos[n] }
      if names.empty?
        UI.messagebox('Tick at least one scene first.')
        return
      end
      bad = names.select { |n| @infos[n][:needs_fix] && @infos[n][:fixable] }
      unless bad.empty?
        fix_scenes(bad)
        analyze_all
      end
      @pass_queue = names.dup
      @pass_total = names.size
      @pass_root = File.join(default_dir, 'ai_guides')
      FileUtils.mkdir_p(@pass_root)
      SU360Tour.later(0.05) { pass_next }
    end

    def pass_next
      if @pass_queue.nil? || @pass_queue.empty?
        js_call('updateStatus', { text: "AI guide images saved in #{@pass_root}" })
        open_file(@pass_root) if @pass_root
        return
      end
      name = @pass_queue.shift
      model = Sketchup.active_model
      page = model.pages[name]
      info = @infos[name]
      done = @pass_total - @pass_queue.size
      js_call('updateStatus', { text: "Exporting AI guide images for #{name} (#{done} of #{@pass_total})..." })
      if page && info
        begin
          slug = name.downcase.gsub(/[^a-z0-9]+/, '-').gsub(/\A-|-\z/, '')
          Passes.export_point(model, page, info, 1024, File.join(@pass_root, slug))
        rescue StandardError => e
          puts "[360 Tour Builder] AI guides failed for #{name}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
          js_call('updateStatus', { text: "Problem with #{name}: #{e.message}" })
        end
      end
      SU360Tour.later(0.05) { pass_next }
    end

    # ---------- saving ----------

    # Runs a save/open step. SketchUp hides errors raised in panel callbacks,
    # so any problem is shown to the user and printed in the Ruby Console.
    def guard
      yield
    rescue StandardError, ScriptError, NoMemoryError => e
      @buffers = {}
      @contractor = nil
      puts "[360 Tour Builder] #{e.class}: #{e.message}\n#{Array(e.backtrace).first(8).join("\n")}"
      js_call('failed', { message: "#{e.message} (details are in the Ruby Console)" })
      UI.messagebox("360 Tour Builder could not finish.\n\n#{e.message}")
    end

    def model_dir
      path = Sketchup.active_model.path.to_s
      path.empty? ? Dir.home : File.dirname(path)
    end

    def choose_photo_folder
      dir = UI.select_directory(title: 'Choose where to save the 360 photos', directory: @last_dir || model_dir)
      return unless dir
      @photo_dir = File.join(dir, "#{safe_file(model_title)}_360 photos")
      FileUtils.mkdir_p(@photo_dir)
      @buffers = {}
      js_call('photoFolderChosen', { folder: @photo_dir })
    end

    def choose_tour_file
      file = UI.savepanel('Save the client tour', @last_dir || model_dir, tour_file_name)
      return unless file
      file = file.tr('\\', '/')
      file += '.html' unless file =~ /\.html?\z/i
      @tour_file = file
      js_call('tourFileChosen', {})
    end

    def safe_file(name)
      n = File.basename(name).gsub(/[^0-9A-Za-z._\- ]/, '_')
      n.empty? ? 'image.jpg' : n
    end

    # Collects the pieces of a long text; returns the whole text once complete.
    def collect(name, idx, total, data)
      buf = (@buffers[name] ||= [])
      buf.clear if idx.zero?
      buf[idx] = data
      return nil unless buf.compact.size == total
      @buffers.delete(name)
      buf.join
    end

    def photo_chunk(file, idx, total, data)
      file = safe_file(file)
      whole = collect(file, idx, total, data)
      return unless whole
      File.binwrite(File.join(@photo_dir, file), Base64.decode64(whole.sub(/\Adata:[^,]*,/, '')))
    end

    def html_escape(s)
      s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
    end

    def model_title
      t = Sketchup.active_model.title.to_s
      t.empty? ? '360 Tour' : t
    end

    # Folder for the AI guide images: next to the .skp file, or Documents\360 Tours for an unsaved model.
    def default_dir
      model = Sketchup.active_model
      base = if model.path.to_s.empty?
               File.join(Dir.home, 'Documents', '360 Tours')
             else
               File.dirname(model.path)
             end
      dir = File.join(base, "#{safe_file(model_title)}_360")
      FileUtils.mkdir_p(dir)
      dir
    end

    def tour_password
      Sketchup.active_model.get_attribute(DICT, 'tour_password', '').to_s
    end

    # AES-256-GCM, key from the password with PBKDF2-SHA256. The page decrypts
    # with the browser's built-in WebCrypto, so nothing is readable without it.
    def encrypt_tour(plain_json, password)
      require 'openssl'
      salt = OpenSSL::Random.random_bytes(16)
      iv = OpenSSL::Random.random_bytes(12)
      iter = 150_000
      key = OpenSSL::PKCS5.pbkdf2_hmac(password, salt, iter, 32, OpenSSL::Digest::SHA256.new)
      c = OpenSSL::Cipher.new('aes-256-gcm')
      c.encrypt
      c.key = key
      c.iv = iv
      ct = c.update(plain_json) + c.final
      tag = c.auth_tag
      {
        title: model_title,
        enc: { salt: Base64.strict_encode64(salt), iv: Base64.strict_encode64(iv), iter: iter,
               data: Base64.strict_encode64(ct + tag) }
      }
    end

    def tour_file_name
      "#{safe_file(model_title)} - 360 Tour.html"
    end

    # Fills the viewer template. data_json must already hold the images
    # as data URLs, so the page is one self-contained file.
    def write_html(path, data_json, template = 'tour_template.html')
      pw = tour_password
      data_json = JSON.generate(encrypt_tour(data_json, pw)) unless pw.empty?
      json = data_json.gsub('</') { '<\/' }
      tpl = File.read(File.join(PLUGIN_DIR, 'ui', template), encoding: 'UTF-8')
      out = tpl.sub('__TOUR_DATA__') { json }.sub('__TOUR_TITLE__') { html_escape(model_title) }
      File.write(path, out)
    end

    # ---------- tour data: points, links, floor plans ----------

    def tour_points(names)
      analyze_all
      pts = names.map do |n|
        i = @infos[n]
        next nil unless i
        { name: n, room: i[:room], eye: i[:eye], heading: i[:heading], floor_z: i[:floor_z] || (i[:eye].z - Settings.eye_height) }
      end.compact
      Core.assign_floors(pts)
      pts
    end

    def send_links(names)
      @link_names = names
      pts = tour_points(names)
      list = Tour.links(Sketchup.active_model, pts)
      js_call('setLinks', { links: list, names: pts.map { |p| p[:name] } })
    end

    def build_tour_meta(names, mode)
      js_call('tourMeta', tour_meta(names).merge(mode: mode))
    end

    def tour_meta(names)
      model = Sketchup.active_model
      pts = tour_points(names)
      links = Tour.links(model, pts).reject { |l| l[:removed] }
      floors = []
      by_floor = pts.group_by { |p| p[:floor] }
      Capture.with_capture_state(model) do
        layer = model.layers[MARKER_TAG]
        layer.visible = false if layer
        si = model.shadow_info
        si['UseSunForAllShading'] = true
        if Settings.lighting == 'even'
          si['Light'] = 30
          si['Dark'] = 70
        end
        by_floor.keys.sort.each do |f|
          fp = by_floor[f]
          fz = fp.map { |p| p[:floor_z] }.min
          plan = nil
          begin
            plan = Tour.capture_plan(model, fz, fp)
          rescue StandardError => e
            puts "[360 Tour Builder] floor plan failed: #{e.message}"
          end
          fp.each { |p| p[:uv] = plan ? plan[:map].call(p[:eye]) : nil }
          floors << { index: f, label: Core.floor_label(f), plan: plan ? plan[:data] : nil,
                      planW: plan ? plan[:w] : 0, planH: plan ? plan[:h] : 0,
                      planUv: plan ? [0, 1000].map { |v| plan[:map].call(Geom::Point3d.new(v, v, 0)) } : nil }
        end
      end
      {
        floors: floors,
        points: pts.map do |p|
          { name: p[:name], room: p[:room], floor: p[:floor], floorLabel: Core.floor_label(p[:floor]),
            pos: [p[:eye].x.to_m, p[:eye].y.to_m, p[:eye].z.to_m].map { |v| v.round(3) },
            eyeHeight: (p[:eye].z - p[:floor_z]).to_m.round(3),
            heading: Capture.vec_a(p[:heading]), uv: p[:uv] }
        end,
        links: links.map { |l| { a: l[:a], b: l[:b], type: l[:type] } }
      }
    end

    # The finished tour arrives from the panel in chunks (images included).
    # mode 'save' writes the file the user chose; 'open' writes a temporary
    # copy and shows it in the browser.
    def tour_chunk(mode, idx, total, data)
      json = collect('tour', idx, total, data)
      return unless json
      tour = JSON.parse(json)
      tour['title'] = model_title
      if mode == 'save'
        write_html(@tour_file, JSON.generate(tour))
        @last_dir = File.dirname(@tour_file)
        js_call('tourSaved', { html: @tour_file })
      else
        dir = File.join(Dir.tmpdir, 'su360_tour')
        FileUtils.mkdir_p(dir)
        file = File.join(dir, tour_file_name)
        write_html(file, JSON.generate(tour))
        open_file(file)
        js_call('tourOpened', {})
      end
    end

    # ---------- contractor tour (real 3D model) ----------

    # Asks for the file name, then works in small steps so SketchUp and the
    # panel stay responsive: geometry, material pictures, floor plans, file.
    def start_contractor(names)
      model = Sketchup.active_model
      analyze_all
      names = names.select { |n| @infos[n] }
      return UI.messagebox('Tick at least one scene first.') if names.empty?
      names = scenes_inside(model, names)
      return if names.empty?
      # Inside an open group SketchUp reports positions differently.
      nil while model.active_path && model.close_active
      js_call('updateStatus', { text: 'Sort your groups in the new window, then press Save the tour.' })
      Sorter.open(model, tour_points(names)) { save_contractor(model, names) }
    end

    # The groups are sorted: now the file.
    def save_contractor(model, names)
      raise 'Another model was opened. Please start again.' unless Sketchup.active_model == model
      file = UI.savepanel('Save the contractor tour', @last_dir || model_dir, "#{safe_file(model_title)} - Contractor Tour.html")
      return unless file
      file = file.tr('\\', '/')
      file += '.html' unless file =~ /\.html?\z/i
      # Inside an open group SketchUp reports positions differently.
      nil while model.active_path && model.close_active
      job = { file: file, names: names, model: model, images: [] }
      @contractor = job
      js_call('contractorStarted', {})
      SU360Tour.later(0.1) do
        guard do
          job[:sorting] = Sorter::Scan.new(model, tour_points(names))
          job[:export] = Model3D::Exporter.new(model, job[:sorting])
          contractor_geometry(job)
        end
      end
    end

    # Leaves out scenes that look at the building from above, and says so.
    def scenes_inside(model, names)
      down = Z_AXIS.reverse
      above = names.select { |n| Core.cast_all(model, model.pages[n].camera.eye, down, FLOOR_SEARCH_DEPTH).empty? }
      return names if above.empty?
      inside = names - above
      msg = "These scenes are above the rooms or have no floor under them, so nobody can stand there:\n- #{above.first(15).join("\n- ")}\n"
      msg << "...and #{above.size - 15} more\n" if above.size > 15
      msg << if inside.empty?
               "\nTo stand inside a room: click \"+ Place 360 point\", click the floor in that room, choose the first " \
               "view direction, and type the room name. Then tick the new scene and try again."
             else
               "\nThey will be left out. The tour is made from the other #{inside.size} scene(s)."
             end
      UI.messagebox(msg)
      inside
    end

    def contractor_geometry(job)
      return unless @contractor.equal?(job)
      if job[:export].step
        contractor_texture(job)
      else
        js_call('updateStatus', { text: "Reading the 3D model... #{job[:export].percent}%" })
        SU360Tour.later(0.02) { guard { contractor_geometry(job) } }
      end
    end

    # Writes the next material picture and lets the panel make it smaller.
    def contractor_texture(job)
      materials = job[:export].materials
      i = job[:images].size
      i += 1 while i < materials.size && materials[i].texture.nil?
      return contractor_finish(job) if i >= materials.size
      job[:images][i] = nil
      js_call('updateStatus', { text: "Preparing material pictures... #{i + 1} of #{materials.size}" })
      textured = materials.count(&:texture)
      max = textured > 60 ? 512 : (textured > 25 ? 768 : 1024)
      jpg = materials[i].texture.filename.to_s =~ /\.jpe?g\z/i
      dir = File.join(Dir.tmpdir, 'su360_tour')
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "material.#{jpg ? 'jpg' : 'png'}")
      File.delete(path) if File.exist?(path)
      data = ''
      begin
        materials[i].texture.write(path, true)
        data = "data:image/#{jpg ? 'jpeg' : 'png'};base64,#{Base64.strict_encode64(File.binread(path))}"
      rescue StandardError => e
        puts "[360 Tour Builder] picture of #{materials[i].display_name} skipped: #{e.message}"
      end
      job[:waiting] = i
      js_call('shrinkTexture', { index: i, max: max, data: data })
    end

    # A small picture comes back from the panel ('none' if it was unreadable:
    # that material is then shown in its average colour).
    def texture_chunk(name, idx, total, data)
      whole = collect("texture#{name}", idx, total, data)
      job = @contractor
      return unless whole && job && job[:waiting] == name.to_i
      job[:waiting] = nil
      job[:images][name.to_i] = whole == 'none' ? nil : whole
      SU360Tour.later(0.01) { guard { contractor_texture(job) } }
    end

    def contractor_finish(job)
      js_call('updateStatus', { text: 'Preparing arrows and floor plans...' })
      raise 'Another model was opened. Please start again.' unless Sketchup.active_model == job[:model]
      tour = tour_meta(job[:names])
      # Free height above each point: up to 3 inches under the ceiling.
      tour_points(job[:names]).zip(tour[:points]) do |p, out|
        up = Core.first_hit_distance(job[:model], p[:eye], Z_AXIS, 3.m)
        out[:maxHeight] = up ? (p[:eye].z - p[:floor_z] + up - 3).to_f.round(1) : nil
      end
      tour[:title] = model_title
      tour[:standardHeight] = contractor_eye_height
      tour[:model] = job[:export].result(job[:images])
      model_operation(job[:model]) { tour[:model].merge!(job[:sorting].tour_data) }
      write_html(job[:file], JSON.generate(tour), 'contractor_template.html')
      @last_dir = File.dirname(job[:file])
      @contractor = nil
      js_call('contractorSaved', { html: job[:file], mb: (File.size(job[:file]) / 1_048_576.0).round(1) })
      open_file(job[:file])
    end

    # The numbers of the furniture are kept in the model.
    def model_operation(model)
      model.start_operation('Number the furniture', true)
      yield
      model.commit_operation
    end

    # Starting height in inches: the panel's eye height if it was set, else 5'6".
    def contractor_eye_height
      Sketchup.read_default('SU360Tour', 'eye_height_in', 66.0).to_f.round(1).clamp(12.0, 96.0)
    end

    # Opens a file or folder with its normal Windows program. A plain path is
    # used because file:/// links fail on names with characters such as # or %.
    def open_file(path)
      raise "Not found: #{path}" unless File.exist?(path)
      if Sketchup.platform == :platform_win
        require 'win32ole'
        WIN32OLE.new('Shell.Application').ShellExecute(path.tr('/', '\\'))
      else
        UI.openURL('file://' + path.gsub(/[^0-9A-Za-z\/._~-]/) { |c| c.bytes.map { |b| format('%%%02X', b) }.join })
      end
    end
  end

  # Menu and toolbar: once per SketchUp session, also when an update reloads
  # this file. The commands call App, so they always run the newest code.
  unless @ui_ready
    cmd_panel = UI::Command.new('360 Tour Builder') { App.show_panel }
    cmd_panel.tooltip = '360 Tour Builder'
    cmd_panel.status_bar_text = 'Open the 360 Tour Builder panel.'
    icon = File.join(PLUGIN_DIR, 'ui', 'icon.svg')
    if File.exist?(icon) && Sketchup.version.to_i >= 16
      cmd_panel.small_icon = icon
      cmd_panel.large_icon = icon
    end

    cmd_point = UI::Command.new('Place 360 Point') do
      Sketchup.active_model.select_tool(PointTool.new(proc { App.send_list }))
    end
    cmd_point.tooltip = 'Place 360 Point'
    cmd_point.status_bar_text = 'Click a floor spot to add a 360 point and scene.'
    pin = File.join(PLUGIN_DIR, 'ui', 'point.svg')
    if File.exist?(pin)
      cmd_point.small_icon = pin
      cmd_point.large_icon = pin
    end

    menu = UI.menu('Extensions').add_submenu('360 Tour Builder')
    menu.add_item(cmd_panel)
    menu.add_item(cmd_point)
    menu.add_separator
    menu.add_item('Check for updates') { Updater.check(false) }

    tb = UI::Toolbar.new('360 Tour Builder')
    tb.add_item(cmd_panel)
    tb.add_item(cmd_point)
    tb.restore
    @ui_ready = true
  end
end
