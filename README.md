# 360 Tour Builder for SketchUp (version 0.3.0)

Works in SketchUp 2019 and 2024 (Windows).

## Install
1. In SketchUp: **Window > Extension Manager > Install Extension**.
2. Pick `dist/su360_tour_builder.rbz` (download it from this repository) and accept the warning about an unsigned extension.
3. Restart SketchUp. A small **360 Tour Builder** toolbar appears (two buttons). It is also under **Extensions > 360 Tour Builder**.

## Use
1. Click the **360** button to open the panel. All your scenes appear, grouped by floor, with warnings
   (tilted camera, wrong eye height, too close to a wall).
2. Click **+ Place 360 point**, click the floor near the room centre, move the mouse to choose which way the
   view starts facing, click again, and type the room name. A green disc marker and a scene are added.
3. Tick the scenes you want (buttons: Tick all, Only 360 points, One per room).
4. Click **Create 360s**. Scenes with problems are listed, fixed automatically (undo with Edit > Undo),
   then each one is captured in 6 directions and stitched. Previews appear on the right: drag to look, scroll to zoom.
5. Click **Save all to folder**. You get `<model> - 360 Tour.html` (send this to your client: it opens in any browser, phone or PC, with drag-to-look, zoom and a room list), one JPG per point, and `tour.json`.

## Known limits of this test version
- Jump links between points and the clickable floor plan are the next step (positions are already saved).
- Markers are on the tag "360 Points" and are hidden automatically in the images.

## Updates
Click **Update** in the panel (or Extensions > 360 Tour Builder > Check for updates). It checks
`version.json` in this repository, downloads the new `.rbz` and installs it. Restart SketchUp afterwards.
The panel also checks quietly once each time SketchUp starts.

## Making a release (developer)
1. Raise `PLUGIN_VERSION` in `src/su360_tour.rb`.
2. Run `python build.py "What's new"`, which rebuilds `dist/su360_tour_builder.rbz` and `version.json`.
3. Commit and push to `main`.
