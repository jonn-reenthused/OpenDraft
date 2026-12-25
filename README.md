# OpenDraft

An AutoCAD-compatible 2D/3D CAD and drafting package written in Flutter for macOS, Windows, and Linux, with a sandboxed Lua plugin system.

## Why does this exist?

I started using 123D way back when to make 3D printable things, then Autodesk killed it. So I moved to Fusion but realised that, given their anti-hobbyist actions, eventually Fusion would go the same way. So I started working on an alternative, noodling like I do over time. Then a banner started popping up on Fusion talking about new Licensing in 2027. Sort of feel like the end for that. So i've got it in an early Alpha state and released it publicly.

Obviously, there are alternative - the excellent FreeCAD and OpenSCAD projects for two. But they don't quite work how I want to, so here we are.

Oh, you may see some references to Rover in the code. This is because it was originally called RoverCAD - unfortunately in the time that I started it and now a different product was released called RoverCAD so I had to rename it. But too much of the internals were already referencing rover to change it all.

## Status: Milestone 1

- 2D drafting: LINE, PLINE (with arcs), CIRCLE (center/diameter/2P/3P/TTR), ARC, RECTANG, ELLIPSE, POINT
- Editing: ERASE, MOVE, COPY, ROTATE, SCALE, MIRROR, OFFSET, TRIM, EXTEND, FILLET, EXPLODE, SHELL, grip editing, UNDO/REDO
- Precision: absolute/relative/polar coordinate entry (`x,y`, `@dx,dy`, `@d<a`), direct distance entry, object snaps (endpoint, midpoint, center, node, quadrant, intersection, insertion, perpendicular, tangent, nearest), ORTHO, POLAR, grid snap
- Layers: on/off, freeze, lock, color, linetype, current layer (panel and `-LAYER` command)
- Selection: pick, window, crossing, fence, ALL/Last/Previous
- DXF read (ASCII + binary, R12–R2018) and write (R2000–R2018), keeping unsupported content intact
- Lua 5.4 plugins: `rover.command`, `rover.prompt`, `rover.doc`, `rover.layers`, `rover.events`, `rover.ui`

Still in progress for Milestone 1: more import and export options. Done so far:
SVG geometry import (`SVGIMPORT`), scaled image/PDF tracing underlays
(`IMAGEATTACH`, `PDFATTACH` + `SCALE` `Reference`), 3MF meshes via
`IMPORT3D`/`EXPORT3D`, ACIS/SASM `.sat`/`.smt` B-reps via `IMPORT3D` (one
solid per body, analytic-geometry subset), and Fusion 360 `.f3d`/`.f3z`
files via `IMPORT3D` — decoded from Fusion's ASM `Breps.BlobParts` streams
into real B-rep solids (bodies using spline surfaces or intcurve edges fall
back to the cached display tessellation, or are skipped when the file has no
graphics cache). Remaining: DWG read/write.

## Status: Milestone 2 (in progress)

Every feature should be usable with the mouse alone, not only through the
command line — each command will get a graphical counterpart (menus, toolbars,
grips, drag interactions, and dialogs) worked out feature by feature.

Done so far: **feature recipes** — EXTRUDE, REVOLVE, SWEEP, and LOFT keep
their profiles as driving sketches (consumed profiles are skipped when
selecting inputs for new features), and every primitive (BOX, CYLINDER,
CONE, SPHERE, TORUS, WEDGE) records its construction parameters. UNION,
SUBTRACT, INTERSECT, SHELL, and SLICE record recipes too and consume their
source solids (flagged `feat.used` + hidden, so they can regenerate but
can't be picked or re-selected); deleting a feature releases its sources.
MOVEFACE, DRAFTFACE, JOINFACES, FILLETEDGE, CHAMFEREDGE, SPLITBODY,
SPLITFACE, DRILLPRESS, and ROUTER record geometric probes
(points/normals for faces, endpoints/midpoints for edges) instead of
fragile face/edge indices, so they re-resolve their picks after upstream
features change. A failed regeneration keeps the feature's last geometry
and marks it `feat.err` (shown by `EDITFEATURE`'s List). ARRAY is
associative too — every member is a real entity whose recipe replays its
placement transform, so members follow edits to the source or the path,
and EDITFEATURE rebuilds the whole array when the count or spacing
changes. Editing or
constraining a driving profile regenerates the whole feature chain in the
same undo step; `EDITFEATURE` re-runs a feature with new parameters — its
`[List]` and `[Handle]` keywords reach consumed mid-chain features that
can't be clicked. A **Features panel** (right-hand tab) lists every feature
in creation order with its parameters, consumed state, and error badge —
tap to select, double-click (or the tune button) to edit parameters, delete
to release its source bodies.

Done so far: **transform gizmo** — toggled by the MOVE/ROTATE toolbar buttons.
With a selection active, MOVE shows axis arrows that drag the selection along
the cardinal direction; ROTATE shows per-axis rings where the inner ring
rotates freely and the outer ring snaps to 15° increments (which ring applies
is decided by where the drag starts). In 2D plan view only X/Y translation and
Z rotation are offered. The typed MOVE/ROTATE commands still work from the
command line.

Done so far: **3D grips** — selected solids show grips on every corner,
edge centre and face centre (meshes get bounding-box corners). Dragging a
grip translates the solid by that anchor, and while dragging the drop point
snaps to other entities' 3D grips — keeping real Z — so parts can be picked
up by a corner and landed on a target vertex, edge midpoint or face centre.
Grip snaps report and respect the standard endpoint/midpoint/centre/node
osnap modes.

## Writing a plugin

Create `~/.opendraft/plugins/hello_star/plugin.toml`:

```toml
name = "hello_star"
version = "1.0.0"
api_version = 1
description = "Draws star polylines and reports drawing statistics."
author = "OpenDraft"
permissions = ["commands", "document.read", "document.write"]
main = "main.lua"
```

and `main.lua`:

```lua
rover.command.register("STAR", function()
  local c = rover.prompt.point("Specify center of star")
  if not c then return end
  local r = rover.prompt.distance("Specify outer radius", { base = c })
  if not r or r <= 0 then return end
  local n = math.floor(rover.prompt.number("Enter number of points", { default = "5" }) or 5)
  if n < 3 then
    rover.ui.message("A star needs at least 3 points.")
    return
  end
  local pts = {}
  for i = 0, 2 * n - 1 do
    local radius = (i % 2 == 0) and r or r * 0.382
    local a = math.pi / 2 + i * math.pi / n
    pts[#pts + 1] = { c.x + radius * math.cos(a), c.y + radius * math.sin(a) }
  end
  local h = rover.doc.add_polyline(pts, true)
  rover.ui.message(("Created %d-point star (handle %s)"):format(n, h))
end, { description = "Draws a star-shaped closed polyline", group = "Samples" })

rover.command.register("DWGSTATS", function()
  local counts, total = {}, 0
  for _, e in ipairs(rover.doc.entities()) do
    counts[e.type] = (counts[e.type] or 0) + 1
    total = total + 1
  end
  rover.ui.message(("%d objects on %d layers"):format(total, #rover.layers.list()))
  for t, n in pairs(counts) do
    rover.ui.message(("  %-12s %d"):format(t, n))
  end
end, { description = "Counts objects by type", group = "Samples" })
```

## Command reference

Type a command name at the command line. Square-bracket `[Option]`s are typed
keywords; pressing Enter accepts the `<default>` shown in the prompt. A
selection prompt accepts picking, window/crossing boxes, `ALL`, `L` (last), or
`P` (previous). Commands marked * need the OpenCascade kernel (present in the
macOS and Linux builds; 3D solid commands report "kernel is not available"
otherwise).

### Draw

| Command | Description | Prompts / options |
| --- | --- | --- |
| LINE | Straight line segments | First point, then next points; `[Undo]` |
| PLINE | Polyline with line and arc segments | Start point, then next points; `[Arc/Line/Length/Close/Undo]` |
| CIRCLE | Circle | Center + radius, or `[3P/2P/Ttr]`; `[Diameter]` |
| ARC | Arc | Start point, second point, end point; or `[Center]` first |
| RECTANG | Rectangular polyline | First corner, opposite corner; `[Dimensions]` length/width |
| ELLIPSE | Ellipse | Axis endpoint 1, axis endpoint 2, other axis distance; or `[Center]` |
| POINT | Point object | One point per click |
| HATCH | Fills an enclosed area | Click inside an area; `[Select/Pattern/Scale/Angle/Undo]` |
| REGION | Converts closed objects to regions | Select circles, closed polylines, ellipses, splines |

### Modify

| Command | Description | Prompts / options |
| --- | --- | --- |
| ERASE | Deletes objects | Select objects |
| MOVE | Moves objects | Select objects; base point, second point; `[Displacement]` |
| COPY | Copies objects | Select objects; base point, then placement points; `[Displacement]` |
| ROTATE | Rotates objects | Select objects; base point, rotation angle |
| SCALE | Scales objects | Select objects; base point, scale factor or `[Reference]` (old length -> new length) |
| MIRROR | Mirrored copy | Select objects; two points on the mirror line |
| ARRAY | Associative array of copies | Objects; `[Rectangular/Polar/Path]` — rectangular prompts columns/rows/levels and a spacing cell, polar prompts a center, count, and fill angle, path spaces items evenly along a curve (`[Align]` rotates them to the tangent). Every member carries a recipe and regenerates when the source or path moves; EDITFEATURE changes counts/spacing/angle |
| OFFSET | Parallel copy | Offset distance or `[Through]`, object, side point |
| TRIM | Trims objects to other edges | Objects to trim (Quick mode: all objects are cutting edges) |
| EXTEND | Extends objects to other edges | Objects to extend (Quick mode: all objects are boundaries) |
| FILLET | Rounds 2D edges | First object, second object; `[Radius]` |
| STRETCH | Stretches crossed objects | Crossing window, base point, second point |
| EXPLODE | Breaks compound objects into parts | Select objects |

### Annotation

| Command | Description | Prompts / options |
| --- | --- | --- |
| TEXT | Single-line text | Start point, height, rotation angle, text; `[Justify/Style]` |
| MTEXT | Paragraph text | Two corners of the text box; `[Height/Justify/Rotation]`; `\P` starts a paragraph |
| TEXTEDIT | Edits text content | Select a text/mtext/attribute, enter new value |
| STYLE | Creates or sets a text style | Name, font file, fixed height (0 = variable), width factor |

### Dimensions

| Command | Description | Prompts / options |
| --- | --- | --- |
| DIMLINEAR | Horizontal/vertical/rotated dimension | Two extension-line origins (or select object), dim line location; `[Text/Horizontal/Vertical/Rotated]` |
| DIMALIGNED | Dimension aligned to an object | Two origins or object, dim line location; `[Text]` |
| DIMRADIUS | Radius dimension | Select arc/circle, dim line location |
| DIMDIAMETER | Diameter dimension | Select arc/circle, dim line location |
| DIMANGULAR | Angular dimension | Arc, circle, line, or vertex + two endpoints; or two lines |
| DIMSTYLE | Changes dimension style variables | Variable name, new value |

### 3D solids *

| Command | Description | Prompts / options |
| --- | --- | --- |
| BOX | Solid box | First corner, other corner or `[Cube/Length]`, height |
| CYLINDER | Solid cylinder | Base center, base radius, height |
| CONE | Solid cone | Base center, base radius, `[Top radius]`, height |
| SPHERE | Solid sphere | Center point, radius |
| TORUS | Solid torus | Center point, ring radius, tube radius |
| WEDGE | Solid wedge | First corner, opposite corner, height |
| EXTRUDE | Extrudes profiles into solids | Select profiles; height or `[Direction/Taper angle]` — profiles are kept as driving sketches: edit or constrain them and the solid regenerates |
| REVOLVE | Revolves profiles about an axis | Select profiles; axis start + end points, angle (default 360) — profiles kept as driving sketches |
| SWEEP | Sweeps a profile along a path | Profile object, path curve — both kept as driving sketches |
| LOFT | Lofts through cross sections | Sections in lofting order; `[Cross sections only/Ruled]` — sections kept as driving sketches |
| SHELL | Hollows a solid or closed 2D profile, leaving walls | Object; wall thickness; on solids: top and bottom layer thickness (0 = cut through) |
| SLICE | Cuts solids with a plane | Objects — then a gadget shows a yellow cut footprint through the targets: drag the stub tip to lean the plane, its shaft or a typed number to slide along the normal, the center to slide within the plane; clicking a face puts the plane flush on it. `[Object/Zaxis/View/XY/YZ/ZX/3points]` keywords set the plane wholesale, `[Flip]` swaps the kept side, `[Both]` keeps both halves; `Cut` or Enter commits |
| SECTION | Region where a plane cuts solids | Objects; plane as in SLICE |
| SECTIONPLANE | Live clip plane for 3D views | Same gadget as SLICE (footprint, tilt stub, normal slide, face-click snap) — but the plane entity is created up front so the scene **clips live while you drag**; `[Flip]` swaps the clipped side, `[On]`/`[Off]` toggles all planes; `Plane` or Enter commits. Cut faces are capped and the removed half is unpickable; MOVE or hide/erase the plane entity |
| SPLITBODY | Splits solids with a face, solid, or curve | Solids to split; tool: click a solid (whole-solid tool), a closed profile (planar face), or an open curve (swept along Z into a curtain) — `[Face]`/`[Object]` pick explicitly; each part is a feature that regenerates if the tool moves |
| SPLITFACE | Splits a solid face along a curve | A face, then a curve (line/arc/polyline) crossing it — projected onto the face along its normal |
| FLATSHOT | Projects solids to a flat 2D block | Select solids (current view) |
| UNION | Combines solids, regions, or closed 2D objects | Select two or more objects; closed objects are converted to regions automatically |
| SUBTRACT | Subtracts solids, regions, or closed 2D objects | Objects to subtract from, then objects to subtract |
| INTERSECT | Keeps the overlap of solids, regions, or closed 2D objects | Select two or more objects |
| MOVEFACE | Moves faces of a solid along their normals | Select faces (repeat, Enter done); base point, second point — each face moves by the displacement projected on its normal; planar faces only |
| DRAFTFACE | Tapers faces about a neutral plane (mold draft) | Select faces (repeat, Enter done); pull direction `[Xaxis/Yaxis/Zaxis/2points]` (default Z), a point on the neutral plane (default on the face), draft angle — the face keeps its trace on the plane and tapers along the pull |
| MITRE | Chop-saw cut across a face | Face, then a corner or edge (snapped) — then a gadget shows a yellow cut footprint; drag the pivot to reposition, swing the blade trace for the angle, `[Angle/Flip]` keywords (`Flip` swaps the kept side); `Cut` or Enter commits |
| DRILLPRESS | Drills a bit-sized or threaded hole into a face | Face point, then an on-screen gadget: a ghost hole previews position/angle/size/depth; drag the center to reposition, the stub to tilt the drill axis, the rim for bit diameter, the bottom cap for depth — or `[Bit/Thread/Depth/Through/Tilt]` keywords (`Thread` M3–M12 sets the tap drill + cosmetic circle); `Drill` or Enter commits |
| ROUTER | Routes a flat-bottom channel across a face | Face — then a gadget shows a ghost slot; drag the start/end handles to shape the path, the rim for bit diameter, the depth cap for depth — clicking the face moves the whole channel; `[Bit/Depth/Start/End]` keywords; `Route` or Enter commits |
| JOINFACES | Joins coplanar faces of a solid into one face | Select faces (repeat, Enter done); must pick ≥2 planar faces on the same plane that share edges — they merge into a single face |
| EDITFEATURE | Edits the parameters of a feature-based solid | Select a solid made by EXTRUDE/REVOLVE/SWEEP/LOFT or a primitive; re-enter its parameters (primitives: dimensions/radii; extrude: height, taper; revolve: angle) and it rebuilds in place |
| FILLETEDGE | Rounds solid edges | Select edges (repeat); `[Radius]` |
| CHAMFEREDGE | Bevels solid edges | Select edges (repeat); `[Distance]` |
| MASSPROP | Mass properties of solids and regions | Select objects |
| ALIGN | Mates objects by a feature pair | Select objects; source face/edge/point, target face/edge/point; `[Flip]` |
| STLOUT | Exports solids/meshes to STL | Select objects, output file path |
| EXPORT3D | Exports solids to STEP, IGES, STL, or 3MF | Select objects, file path |
| IMPORT3D | Imports STEP, IGES, STL, 3MF, or F3D | File path (units converted to drawing units) |

### Blocks and attributes

| Command | Description | Prompts / options |
| --- | --- | --- |
| BLOCK | Creates a block definition | Name, base point, objects, `[Retain/Convert/Delete]` |
| INSERT | Inserts a block | Block name or `[?]`, insertion point, `[Scale/Rotate]` |
| ATTDEF | Attribute definition | Tag, prompt, default value, text position/height/rotation |
| ATTEDIT | Edits block attribute values | Select block reference, new value per attribute |

### Dynamic blocks

| Command | Description | Prompts / options |
| --- | --- | --- |
| BEDIT | Opens the block editor | Block name |
| BCLOSE | Closes the block editor | — |
| BPARAMETER | Adds a dynamic parameter | `[Linear/Rotation/Flip/Visibility/Lookup]`, name, points |
| BACTION | Adds an action to a parameter | Parameter, action type, frame corners, objects |
| BVSTATE | Manages visibility states | `[New/Set/Rename/Delete/Hide/Show]` |
| BLOOKUP | Manages lookup table rows | `[Add/Delete/List]` |
| BPARAMS | Lists the block's parameters | — |

### External references and underlays

| Command | Description | Prompts / options |
| --- | --- | --- |
| XATTACH | Attaches a drawing as an xref | Path, `[Attach/Overlay]`, insertion point, scale, rotation |
| XREF | Manages xrefs | `[?/Bind/Detach/Path/Unload/Reload/Attach]` |
| XCLIP | Clips a block or xref | Reference, `[ON/OFF/Delete/New]`, boundary `[Rectangular/Polygonal]` |
| IMAGEATTACH | Attaches a raster image | Path, insertion point, image width (typed or picked), rotation |
| IMAGECLIP | Clips a raster image | Select image, `[ON/OFF/Delete/New]`, boundary |
| IMAGEADJUST | Brightness/contrast/fade | Select images, values 0–100 |
| PDFATTACH | Attaches a PDF page as underlay | Path, page, insertion point, scale (default: physical page size) or `[Reference]` width, rotation |
| PDFCLIP | Clips a PDF underlay | Select underlay, `[ON/OFF/Delete/New]`, boundary |
| SVGIMPORT (SVGIN) | Imports an SVG as drawing geometry | Path, insertion point, scale (default: 96 units/inch) or `[Reference]` width, rotation |

### Layers and properties

| Command | Description | Prompts / options |
| --- | --- | --- |
| LAYER | Manages layers | `[?/Make/Set/New/ON/OFF/Color/Freeze/Thaw/LOck/Unlock]` |
| LINETYPE | Loads and sets linetypes | `[?/Load/Set]` |
| LTSCALE | Global linetype scale | Scale factor |
| COLOR | Color for new objects | `ByLayer/ByBlock/1-255` |
| LWEIGHT | Lineweight for new objects | `ByLayer/ByBlock/Default` or mm value |
| MATERIAL | Manages materials | `[?/New/Assign/Remove]` |

### Parametric constraints

| Command | Description | Prompts / options |
| --- | --- | --- |
| GEOMCONSTRAINT | Applies a geometric constraint | Constraint type keyword, objects/points |
| GCHORIZONTAL, GCVERTICAL, GCPERPENDICULAR, GCPARALLEL, GCTANGENT, GCCOINCIDENT, GCCONCENTRIC, GCCOLLINEAR, GCEQUAL, GCFIX, GCSYMMETRIC | One-shot geometric constraints | Objects (or `[2Points]` for coincident) |
| DIMCONSTRAINT | Applies a dimensional constraint | Constraint type `[Linear/Horizontal/Vertical/Aligned/ANgular/Radius/Diameter]` (default `Aligned`), then objects/points |
| DCLINEAR, DCHORIZONTAL, DCVERTICAL, DCALIGNED, DCANGULAR, DCRADIUS, DCDIAMETER | One-shot dimensional constraints | Object or points, value |
| PARAMETERS | Manages parameters and expressions | List/edit constraint parameters |
| DELCONSTRAINT | Removes constraints | Select objects |
| AUTOCONSTRAIN | Infers constraints | Select objects |
| CONSTRAINTBAR | Shows/hides constraint glyphs | `[ON/OFF]` |

### Layouts

| Command | Description | Prompts / options |
| --- | --- | --- |
| LAYOUT | Manages paper-space layouts | `[New/Rename/Delete/Set/?]` |
| MVIEW | Creates a layout viewport | Corner, opposite corner; `[Fit]` |
| VPSCALE | Sets a viewport's zoom | Select viewport, scale (`1:50`) or Fit |

### View and UCS

| Command | Description | Prompts / options |
| --- | --- | --- |
| VIEW | Standard 3D or named views | `[?/Delete/Restore/Save/Top/Bottom/Front/BAck/Left/Right/SWiso/SEiso/NEiso/NWiso/Plan]` |
| PLAN | Returns to the plan (top) view | — |
| VSCURRENT (VS) | Sets the visual style | `[2dwireframe/Wireframe/Hidden/Shaded/shadedwithEdges/Conceptual]` (default `Conceptual`) |
| PERSPECTIVE | Toggles perspective projection | `[ON/OFF]` |
| UCS | Manages the user coordinate system | Origin + X/Y points, or `[Face/Previous/View/World/ZAxis]` |
| ZOOM | View magnification | Scale factor, window corners, or `[Extents/Window]` |

### Inquiry and editing session

| Command | Description | Prompts / options |
| --- | --- | --- |
| DIST | Distance and angle between points | First point, second point |
| ID | Coordinates of a location | Point |
| LIST | Property data for objects | Select objects |
| UNDO | Reverses commands | Number of operations |
| U | Reverses the last operation | — |
| REDO | Reverses an UNDO | — |
| ORTHO | Constrains cursor orthogonally | `[ON/OFF]` |
| OSNAP | Running object snaps | Mode list (`END,MID,CEN,...`) or `[ON/OFF]` |
| SNAP | Grid snap spacing | Spacing or `[ON/OFF]` |
| GRID | Displays the grid | `[ON/OFF]` |

### Output

| Command | Description | Prompts / options |
| --- | --- | --- |
| PLOT (PRINT) | Plots the drawing or a layout to PDF or SVG | Monochrome?, `[Extents/Window]` area + corners, paper size, orientation, scale (`Fit` or `1:n`), output format |

### Aliases

Draw/modify: `L` LINE · `PL` PLINE · `C` CIRCLE · `A` ARC · `REC` RECTANG ·
`EL` ELLIPSE · `PO` POINT · `E` ERASE · `M` MOVE · `CO`/`CP` COPY ·
`RO` ROTATE · `SC` SCALE · `MI` MIRROR · `AR` ARRAY · `O` OFFSET · `TR` TRIM ·
`EX` EXTEND · `F` FILLET · `X` EXPLODE · `S` STRETCH · `H`/`BH` HATCH

Annotation/dimensions: `DT` TEXT · `T`/`MT` MTEXT · `ED`/`DDEDIT` TEXTEDIT ·
`ST` STYLE · `DLI` DIMLINEAR · `DAL` DIMALIGNED · `DRA` DIMRADIUS ·
`DDI` DIMDIAMETER · `DAN` DIMANGULAR · `D`/`DST` DIMSTYLE

Properties/inquiry: `LA` LAYER · `LT` LINETYPE · `LTS` LTSCALE · `COL` COLOR ·
`LW` LWEIGHT · `DI` DIST · `LI` LIST · `U` UNDO · `Z` ZOOM · `OS` OSNAP

Blocks/layouts: `B` BLOCK · `I` INSERT · `ATT` ATTDEF · `ATE` ATTEDIT ·
`MV` MVIEW · `LO` LAYOUT · `BE` BEDIT · `BC` BCLOSE · `BPARAM` BPARAMETER ·
`AC` BACTION

3D: `AL` ALIGN · `CYL` CYLINDER · `DFT` DRAFTFACE · `DP` DRILLPRESS · `EXT` EXTRUDE · `F3D` FILLETEDGE ·
`MIT` MITRE · `RTR` ROUTER ·
`IN` INTERSECT · `REG` REGION · `REV` REVOLVE · `SEC` SECTION · `SL` SLICE ·
`SPLANE` SECTIONPLANE ·
`STEPOUT` EXPORT3D · `SU` SUBTRACT · `TOR` TORUS · `UNI` UNION · `WE` WEDGE

References/output: `SVGIN` SVGIMPORT · `XA` XATTACH · `XC` XCLIP · `XR`/`-XREF` XREF ·
`IAT` IMAGEATTACH · `ICL` IMAGECLIP · `PRINT` PLOT · `-VIEW` VIEW ·
`VS` VSCURRENT

Parametric: `GCON` GEOMCONSTRAINT · `DCON` DIMCONSTRAINT · `PAR` PARAMETERS ·
`DELCON` DELCONSTRAINT · `AUTOC` AUTOCONSTRAIN · `CBAR` CONSTRAINTBAR ·
`GCH`/`GCV`/`GCPE`/`GCPA`/`GCT`/`GCCO`/`GCCN`/`GCCL`/`GCE`/`GCF`/`GCSY`
(geometric) · `DLI2`/`DCA`/`DCR`/`DCD`/`DCAN` (dimensional)
