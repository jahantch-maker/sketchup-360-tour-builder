# 360 Tour Builder for SketchUp (version 0.9.0)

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

## Contractor tour (0.5)
Tick the scenes the contractor should be able to stand at and click **Contractor tour (3D)...**. No 360s are needed.
You get one HTML file that holds the real 3D model and opens in any up-to-date browser, also on a phone and offline.
- **Sorting window**: before saving, every group is put in a layer such as Furniture, Walls or Switchboards, guessed from its
  SketchUp layer. Correct it by selecting in the model or in the window; the choice is kept on the group and your SketchUp layers stay
  untouched. It warns about things without a layer and about groups that hold pieces of another layer. **Make one item** joins loose
  pieces for one drawing. Untick layers the contractor does not need, or choose the kind of contractor. Only the rooms of the ticked
  scenes are exported, unless you untick that.
- Same arrows, rooms, floor plan and optional password as the client tour.
- **Height** button in the bottom bar opens an upright slider: from 6" above the floor up to the ceiling, with a line every 6 inches. The orange line is
  the normal eye height, and a button goes back to 5'-6". Zoom with two fingers or the mouse wheel; it goes to the fingers or the cursor.
- Joystick (bottom left) or the W A S D keys to move inside the room. The camera stays 1'6" from walls and anything else at
  camera height (in narrower places it stays in the middle). Door-sized openings up to 4'6", window openings and floor edges
  are closed; use the arrows or the floor plan to go to another room.
- **Measure** (ruler button or the M key): tap two points to get the real size between them in feet and inches. Points snap to
  corners, midpoints and edges.
  Quicker: hold a finger (or the mouse button) and slide; a magnifier follows. On a line the whole line changes colour and is
  measured on release (straight pieces of one object are joined, curves are left out). On a plain wall, floor or ceiling you get
  the clear distance straight across to the facing surface. On a corner the point is taken. Sizes are drawn beside the line of the model.
  A slanted size gets its level and upright sizes automatically; deleting the slanted one deletes all three.
  Rounding is 1/8" and can be set from 1/16" to 1". Tap a size to delete it. Sizes are not stored in the file.
  Signs show what you point at: square = corner, triangle = middle, right angle = 90 degrees to a line. Corners where a line
  enters the ceiling, a wall or the floor, and the line where two surfaces meet, can be picked too. Drag a size to move it.
- **Drawings** (Shift+D): tap furniture or a wall, or pick it from the list, and get a sheet to scale on A4 or A3 with sizes: top, front,
  sides, back, section, moulding detail and 3D views, each can be switched off. Add sizes (straight, slanted or a whole line), radius,
  move or remove them; **Missing** turns every line without a size red. Feet and inches or inches only, smallest part 1" to 1/16".
  Layers can be switched on and off. **Save PDF** or **Print**; print at 100% to keep the scale.
- **Wall elevation** (house button or the E key): tap a wall to see it straight on, without perspective. Wall, door and window
  sizes appear by themselves; the arrows go around the room; measuring works there too. **Furniture** hides or shows the
  furniture. Press the button again to go back.
- **Pillars**: hides or shows free-standing pillars and partition walls, in elevations and in the top view.
- **Top view**: in the elevation tools, shows the room from above without perspective. The ceiling and what hangs from it are left out, so depths can be read and measured.
- **Section**: elevations and the top view are true sections, like a section plane in SketchUp: walls, floor, ceiling and everything else that is cut are solid black. An elevation shows furniture up to 1 foot from the wall, with everything joined to it.
- **Cut**: moves the section. Drag the red line on the small room plan or use the slider; everything behind the cut is shown. **Auto** puts it back, and closing Cut returns to the normal elevation.
- **Furniture sizes**: widths, heights and depths appear by themselves, columns included. The **Eraser** among the measuring tools removes single sizes, and Undo brings them back.
- Scenes above the building are left out with a message. Use **+ Place 360 point** inside each room.
- Exactly what is visible in SketchUp is exported. To make a heavy file lighter, hide layers such as plants or decoration first.
- The panel shows the file size when it is saved. Material pictures are reduced to 512-1024 pixels.
- The look is close to SketchUp's own view, without shadows. Section cuts and text are not exported. Dimensions are, except radius and diameter.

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
