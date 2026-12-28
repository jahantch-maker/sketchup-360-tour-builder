# Update button: checks GitHub for a newer version and installs it.
#
# It tries SketchUp's own downloader first. If that gives no answer within
# a few seconds, or fails, it falls back to plain Ruby (Net::HTTP).
# Every step is written to the Ruby Console (Window > Ruby Console).

require 'json'
require 'tmpdir'

module SU360Tour
  module Updater
    REPO    = 'jahantch-maker/sketchup-360-tour-builder'.freeze
    BRANCH  = 'main'.freeze
    RAW     = "https://raw.githubusercontent.com/#{REPO}".freeze
    HEAD    = "https://api.github.com/repos/#{REPO}/git/ref/heads/#{BRANCH}".freeze
    LOADED  = PLUGIN_VERSION # version of the code that is running now
    TIMEOUT = 8 # seconds to wait for SketchUp's downloader

    module_function

    def log(msg)
      puts "[360 Tour Builder updater] #{msg}"
    end

    def newer?(remote, local)
      a = remote.to_s.split('.').map(&:to_i)
      b = local.to_s.split('.').map(&:to_i)
      (a <=> b) == 1
    end

    # Fetches url and calls block once with [body_or_nil, error_or_nil].
    def fetch(url, &block)
      full = "#{url}?t=#{Time.now.to_i}"
      done = false
      finish = lambda do |body, err|
        next if done
        done = true
        begin
          block.call(body, err)
        rescue StandardError => e
          log("Error after download: #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
          UI.messagebox("Update error: #{e.message}")
        end
      end

      started = false
      if defined?(Sketchup::Http::Request)
        begin
          @requests ||= []
          req = Sketchup::Http::Request.new(full, Sketchup::Http::GET)
          @requests << req
          req.start do |r, res|
            @requests.delete(r)
            code = res ? res.status_code : nil
            log("SketchUp downloader: #{url} -> #{code.inspect}")
            if code == 200
              finish.call(res.body.to_s.dup.force_encoding('BINARY'), nil)
            else
              SU360Tour.later(0) { fallback(full, finish) }
            end
          end
          started = true
        rescue StandardError => e
          log("SketchUp downloader could not start: #{e.message}")
        end
      end

      if started
        SU360Tour.later(TIMEOUT) do
          unless done
            log("No answer after #{TIMEOUT}s, trying plain Ruby download")
            fallback(full, finish)
          end
        end
      else
        fallback(full, finish)
      end
    end

    def fallback(url, finish)
      require 'net/http'
      require 'uri'
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 10
      http.read_timeout = 30
      res = http.request(Net::HTTP::Get.new(uri.request_uri))
      log("Ruby downloader: #{url} -> #{res.code}")
      if res.is_a?(Net::HTTPSuccess)
        finish.call(res.body.to_s.force_encoding('BINARY'), nil)
      else
        finish.call(nil, "GitHub answered #{res.code}")
      end
    rescue StandardError => e
      log("Ruby downloader failed: #{e.class}: #{e.message}")
      finish.call(nil, e.message)
    end

    # silent: only speak up when an update exists (used when the panel opens).
    def check(silent = false, &status)
      status ||= proc { |_s| }
      status.call('Checking for updates...')
      latest_base { |base| check_version(base, silent, status) }
    end

    # GitHub can serve an old copy of a branch's files for 5 minutes, but never
    # of a given commit. So ask for the newest commit first; if that fails, use
    # the branch.
    def latest_base
      fetch(HEAD) do |body, _err|
        sha = body.to_s[/"sha"\s*:\s*"(\h{40})"/, 1]
        yield "#{RAW}/#{sha || BRANCH}"
      end
    end

    def check_version(base, silent, status)
      log("Checking #{base}/version.json (installed: #{PLUGIN_VERSION})")
      fetch("#{base}/version.json") do |body, err|
        if body.nil?
          status.call("Could not check for updates: #{err}")
          UI.messagebox("Could not check for updates.\n\n#{err}\n\nDetails are in Window > Ruby Console.") unless silent
          next
        end
        info = JSON.parse(body.force_encoding('UTF-8'))
        remote = info['version'].to_s
        log("Latest on GitHub: #{remote}")
        if newer?(remote, PLUGIN_VERSION)
          status.call("Version #{remote} is available.")
          msg = "360 Tour Builder #{remote} is available (you have #{PLUGIN_VERSION}).\n\n"
          msg << "What's new:\n#{info['notes']}\n\n" unless info['notes'].to_s.empty?
          msg << "The panel will close and reopen. Save any 360s you want to keep first.\n\nInstall it now?"
          download_and_install(base, info, status) if UI.messagebox(msg, MB_YESNO) == IDYES
        else
          status.call("You have the latest version (#{PLUGIN_VERSION}).")
          UI.messagebox("You have the latest version (#{PLUGIN_VERSION}).") unless silent
        end
      end
    end

    # Replaces the running code with the files just installed, so SketchUp does
    # not have to be restarted.
    def reload(version)
      return if LOADED == version # already done
      Sketchup.active_model.select_tool(nil)
      App.close_panel
      verbose = $VERBOSE
      begin
        $VERBOSE = nil # constants are set again on purpose
        load "#{PLUGIN_DIR}.rb"
        files = Dir.glob(File.join(PLUGIN_DIR, '*.rb')).sort
        main = File.join(PLUGIN_DIR, 'main.rb')
        ((files - [main]) << main).each { |f| load f }
      ensure
        $VERBOSE = verbose
      end
      raise "still running #{PLUGIN_VERSION}" unless PLUGIN_VERSION == version
      App.show_panel("Version #{version} is installed and running. No restart needed.")
    rescue StandardError, ScriptError => e
      log("Reload failed: #{e.class}: #{e.message}")
      UI.messagebox("Version #{version} is installed.\n\nPlease save your model, close EVERY SketchUp window and open SketchUp again to finish the update.")
    end

    def download_and_install(base, info, status)
      path = info['rbz'] || 'dist/su360_tour_builder.rbz'
      status.call('Downloading the update...')
      fetch("#{base}/#{path}") do |body, err|
        expected = info['size'].to_i
        if body.nil? || body[0, 2] != 'PK' || (expected > 0 && body.bytesize != expected)
          log("Download problem: #{err} size=#{body ? body.bytesize : 0} expected=#{expected}")
          status.call('Download failed.')
          UI.messagebox("The update could not be downloaded. #{err}\n\nDetails are in Window > Ruby Console.")
          next
        end
        file = File.join(Dir.tmpdir, "su360_tour_builder_#{info['version']}.rbz")
        File.binwrite(file, body)
        Sketchup.install_from_archive(file)
        # Reload outside the panel's own callback, because the panel is closed.
        SU360Tour.later(0.1) { reload(info['version']) }
      end
    end
  end
end
