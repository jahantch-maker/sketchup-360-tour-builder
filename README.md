# 360 Tour Builder for SketchUp (version 0.4.5)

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
5. Then choose what you need:
   - **Open client tour**: look at the tour in your browser (nothing is saved in your folders).
   - **Save client tour (HTML)**: pick a name and folder; you get one HTML file to send to your client.
   - **Save 360 photos**: pick a folder; you get one JPG per point.

**Layers (tags):** by default the 360s show the layers that are visible on screen when you click **Create 360s**.
Choose *Layers: As saved in each scene* in the panel if your scenes deliberately show different layers.

## Tour features (0.4)
- Floor arrows between points: automatic when points can see each other, nearest point through a wall if a room has no visible neighbour, and stairs arrows between floors (closest points in plan). Edit them with **Arrows...** in the panel.
- Clickable floor plan per floor (top view cut at 1.2 m) with a cone showing where you look.
- Optional password: type one in the panel and the tour is encrypted (AES-256); leave empty for an open tour.

## Known limits
- Markers are on the tag "360 Points" and are hidden automatically in the images.

## Updates
Click **Update** in the panel (or Extensions > 360 Tour Builder > Check for updates). It checks
`version.json` in this repository, downloads the new `.rbz` and installs it. The panel reopens with the new version; no SketchUp restart is needed
(updating from 0.4.4 or older needs one last restart).
The panel also checks quietly once each time SketchUp starts.

## Making a release (developer)
1. Raise `PLUGIN_VERSION` in `src/su360_tour.rb` and `PANEL_VERSION` in `src/su360_tour/ui/panel.html`.
2. Run `python build.py "What's new"`, which rebuilds `dist/su360_tour_builder.rbz` and `version.json`.
3. Commit and push to `main`.
