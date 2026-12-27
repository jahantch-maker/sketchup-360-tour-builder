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

module SU360Tour
  module App
    module_function

    @dialog = nil
    @infos = {}
    @queue = []
    @save_buffers = {}
    @save_dir = nil

    # ---------- dialog ----------

    def show_panel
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
      d.add_action_callback('stitched') { |_c, _name| UI.start_timer(0.05, false) { capture_next } }
      d.add_action_callback('cancelCapture') { |_c| @queue = []; js_call('captureDone', {}) }
      d.add_action_callback('chooseFolder') { |_c| choose_folder }
      d.add_action_callback('saveChunk') do |_c, file, idx, total, data|
        save_chunk(file.to_s, idx.to_i, total.to_i, data.to_s)
      end
      d.add_action_callback('openFolder') do |_c|
        dir = @save_dir || (@tour_html && File.dirname(@tour_html))
        open_file(dir) if dir
      end
      d.add_action_callback('tourChunk') { |_c, idx, total, data, mode| tour_chunk(idx.to_i, total.to_i, data.to_s, mode.to_s) }
      d.add_action_callback('buildTourMeta') { |_c, names, mode| build_tour_meta(Array(names), mode.to_s) }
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
        UI.start_timer(0.05, false) { capture_next }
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
      UI.start_timer(0.05, false) { pass_next }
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
      UI.start_timer(0.05, false) { pass_next }
    end

    # ---------- saving ----------

    def choose_folder
      model = Sketchup.active_model
      base = model.path.to_s.empty? ? Dir.home : File.dirname(model.path)
      dir = UI.select_directory(title: 'Choose where to save the 360 images', directory: base)
      return unless dir
      name = model.title.to_s.empty? ? 'Untitled' : model.title.to_s
      @save_dir = File.join(dir, "#{name}_360")
      FileUtils.mkdir_p(@save_dir)
      @save_buffers = {}
      js_call('folderChosen', { folder: @save_dir })
    end

    def safe_file(name)
      n = File.basename(name).gsub(/[^0-9A-Za-z._\- ]/, '_')
      n.empty? ? 'image.jpg' : n
    end

    def save_chunk(file, idx, total, data)
      return unless @save_dir
      file = safe_file(file)
      buf = (@save_buffers[file] ||= [])
      buf[idx] = data
      return unless buf.compact.size == total
      b64 = buf.join.sub(/\Adata:[^,]*,/, '')
      File.binwrite(File.join(@save_dir, file), Base64.decode64(b64))
      @save_buffers.delete(file)
      js_call('fileSaved', { file: file })
    end

    def html_escape(s)
      s.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
    end

    def model_title
      t = Sketchup.active_model.title.to_s
      t.empty? ? '360 Tour' : t
    end

    # Folder used when the tour is opened without "Save all to folder":
    # next to the .skp file, or Documents\360 Tours for an unsaved model.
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

    # Fills the viewer template. data_json must already hold the images
    # as data URLs, so the page is one self-contained file.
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

    def write_html(dir, data_json)
      pw = tour_password
      data_json = JSON.generate(encrypt_tour(data_json, pw)) unless pw.empty?
      json = data_json.gsub('</') { '<\/' }
      tpl = File.read(File.join(PLUGIN_DIR, 'ui', 'tour_template.html'))
      out = tpl.sub('__TOUR_DATA__') { json }.sub('__TOUR_TITLE__') { html_escape(model_title) }
      path = File.join(dir, "#{safe_file(model_title)} - 360 Tour.html")
      File.write(path, out)
      path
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
                      planW: plan ? plan[:w] : 0, planH: plan ? plan[:h] : 0 }
        end
      end
      meta = {
        mode: mode,
        floors: floors,
        points: pts.map do |p|
          { name: p[:name], room: p[:room], floor: p[:floor], floorLabel: Core.floor_label(p[:floor]),
            pos: [p[:eye].x.to_m, p[:eye].y.to_m, p[:eye].z.to_m].map { |v| v.round(3) },
            eyeHeight: (p[:eye].z - p[:floor_z]).to_m.round(3),
            heading: Capture.vec_a(p[:heading]), uv: p[:uv] }
        end,
        links: links.map { |l| { a: l[:a], b: l[:b], type: l[:type] } }
      }
      js_call('tourMeta', meta)
    rescue StandardError => e
      UI.messagebox("Could not prepare the tour: #{e.message}")
      puts e.backtrace.first(8).join("\n")
    end

    # The finished tour arrives from the panel in chunks (images included).
    def tour_chunk(idx, total, data, mode)
      @tour_buf = [] if idx.zero? || @tour_buf.nil?
      @tour_buf[idx] = data
      return unless @tour_buf.compact.size == total
      json = @tour_buf.join
      @tour_buf = nil
      tour = JSON.parse(json)
      tour['title'] = model_title
      dir = mode == 'save' && @save_dir ? @save_dir : (@save_dir || default_dir)
      @tour_html = write_html(dir, JSON.generate(tour))
      # A light copy of the data (no images) for later steps.
      lite = Marshal.load(Marshal.dump(tour))
      lite['points'].each { |p| p.delete('img') }
      lite['floors'].each { |f| f.delete('plan') }
      File.write(File.join(dir, 'tour.json'), JSON.pretty_generate(lite))
      open_file(@tour_html) if mode == 'open'
      js_call(mode == 'save' ? 'allSaved' : 'tourOpened', { html: @tour_html, folder: dir })
    rescue StandardError => e
      UI.messagebox("The client tour could not be made: #{e.message}")
    end

    def open_file(path)
      UI.openURL('file:///' + path.tr('\\', '/').gsub(' ', '%20'))
    end
  end

  unless file_loaded?(__FILE__)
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
    file_loaded(__FILE__)
  end
end
