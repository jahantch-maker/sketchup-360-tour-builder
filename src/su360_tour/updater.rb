# Update button: checks GitHub for a newer version and installs it.

require 'json'
require 'tmpdir'

module SU360Tour
  module Updater
    REPO   = 'jahantch-maker/sketchup-360-tour-builder'.freeze
    BRANCH = 'main'.freeze
    RAW    = "https://raw.githubusercontent.com/#{REPO}/#{BRANCH}".freeze

    module_function

    def newer?(remote, local)
      a = remote.to_s.split('.').map(&:to_i)
      b = local.to_s.split('.').map(&:to_i)
      (a <=> b) == 1
    end

    # Keeps a reference to each request; SketchUp drops requests that are
    # garbage collected before they finish.
    def get(url, &block)
      @requests ||= []
      req = Sketchup::Http::Request.new("#{url}?t=#{Time.now.to_i}", Sketchup::Http::GET)
      @requests << req
      req.start do |r, res|
        @requests.delete(r)
        block.call(res)
      end
    end

    # silent: only speak up when an update exists (used when the panel opens).
    def check(silent = false, &status)
      status ||= proc { |_s| }
      status.call('Checking for updates...')
      get("#{RAW}/version.json") do |res|
        if res.nil? || res.status_code != 200
          status.call('Could not reach GitHub to check for updates.')
          UI.messagebox("Could not check for updates (GitHub answered #{res ? res.status_code : 'nothing'}).") unless silent
          next
        end
        begin
          info = JSON.parse(res.body)
        rescue JSON::ParserError
          status.call('The update information on GitHub could not be read.')
          next
        end
        remote = info['version'].to_s
        if newer?(remote, PLUGIN_VERSION)
          status.call("Version #{remote} is available.")
          msg = "360 Tour Builder #{remote} is available (you have #{PLUGIN_VERSION}).\n\n"
          msg << "What's new:\n#{info['notes']}\n\n" if info['notes'] && !info['notes'].to_s.empty?
          msg << 'Install it now?'
          if UI.messagebox(msg, MB_YESNO) == IDYES
            download_and_install(info, status)
          end
        else
          status.call("You have the latest version (#{PLUGIN_VERSION}).")
          UI.messagebox("You have the latest version (#{PLUGIN_VERSION}).") unless silent
        end
      end
    end

    def download_and_install(info, status)
      path = info['rbz'] || 'dist/su360_tour_builder.rbz'
      url = "#{RAW}/#{path}"
      status.call('Downloading the update...')
      get(url) do |res|
        if res.nil? || res.status_code != 200
          UI.messagebox("The download failed (GitHub answered #{res ? res.status_code : 'nothing'}).")
          status.call('Download failed.')
          next
        end
        body = res.body.to_s.dup.force_encoding('BINARY')
        expected = info['size'].to_i
        if body[0, 2] != 'PK' || (expected > 0 && body.bytesize != expected)
          body = download_fallback(url)
        end
        unless body && body[0, 2] == 'PK'
          UI.messagebox('The downloaded file looks damaged. Please try again later.')
          status.call('Download damaged.')
          next
        end
        file = File.join(Dir.tmpdir, "su360_tour_builder_#{info['version']}.rbz")
        File.binwrite(file, body)
        begin
          Sketchup.install_from_archive(file)
          status.call("Version #{info['version']} installed. Restart SketchUp to use it.")
          UI.messagebox("Version #{info['version']} is installed.\n\nPlease close and reopen SketchUp to finish the update.")
        rescue StandardError => e
          UI.messagebox("The update could not be installed: #{e.message}")
          status.call('Install failed.')
        end
      end
    end

    # Plain Ruby download, used if SketchUp's own downloader changed the bytes.
    def download_fallback(url)
      require 'net/http'
      require 'uri'
      uri = URI("#{url}?t=#{Time.now.to_i}")
      res = Net::HTTP.get_response(uri)
      res.is_a?(Net::HTTPSuccess) ? res.body.to_s.force_encoding('BINARY') : nil
    rescue StandardError
      nil
    end
  end
end
