# 360 Tour Builder for SketchUp (2019 and newer)
# Loader file. The extension code lives in the su360_tour folder.

require 'sketchup.rb'
require 'extensions.rb'

module SU360Tour
  PLUGIN_NAME    = '360 Tour Builder'.freeze
  PLUGIN_VERSION = '0.3.0'.freeze
  PLUGIN_DIR     = File.join(File.dirname(__FILE__), 'su360_tour').freeze

  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new(PLUGIN_NAME, File.join(PLUGIN_DIR, 'main'))
    ext.description = 'Place 360 points, check scenes, and stitch 360 panoramas for a Street View style tour.'
    ext.version     = PLUGIN_VERSION
    ext.creator     = 'Jahanzaib'
    Sketchup.register_extension(ext, true)
    file_loaded(__FILE__)
  end
end
