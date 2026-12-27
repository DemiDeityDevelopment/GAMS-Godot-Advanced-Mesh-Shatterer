# GAMS – Godot Advanced Mesh Shatterer

Destruction for Godot 4.5+ (tested with 4.7): break, cut, dent and tear 3D
meshes at runtime. The broken pieces are real closed meshes with their own
inner faces (own material and UVs) and become `RigidBody3D` fragments with
matching collision. Everything is driven by one node, `GAMSShatterableMesh3D`,
and configured in the inspector.

## Contents

- [Install](#install)
- [Upgrading from 0.1](#upgrading-from-01)
- [Quick start](#quick-start)
- [How it works](#how-it-works)
- [Features](#features)
- [Settings reference](#settings-reference)
- [Scripting API](#scripting-api)
- [Helper nodes and resources](#helper-nodes-and-resources)
- [How the features work together](#how-the-features-work-together)
- [Performance](#performance)
- [Demo](#demo)
- [Native kernel](#native-kernel)
- [Tests](#tests)
- [Layout](#layout)
- [License](#license)

## Install

Copy `addons/gams_godot_advanced_mesh_shatterer` into your project and enable **GAMS - Godot Advanced Mesh Shatterer**
under *Project Settings > Plugins*. The C++ kernel in `addons/gams_godot_advanced_mesh_shatterer/bin`
is optional; without it the GDScript version runs (see [Native kernel](#native-kernel)).

### Upgrading from 0.1

0.2.0 renames everything so it can't clash with your own code: the addon
folder is now `addons/gams_godot_advanced_mesh_shatterer`, every class starts
with `GAMS` (`ShatterableMesh3D` is `GAMSShatterableMesh3D`, `ShatterBlade` is
`GAMSShatterBlade`, `FractureData` is `GAMSFractureData` and so on) and so do
the script files (`gams_shatterable_mesh_3d.gd`). To upgrade: close the
editor, delete `addons/mesh_shatterer`, copy in the new folder, rename the
class names in your own scripts, open the project and re-assign the scripts
of your shatterable meshes if a scene reports them missing.

## Quick start

1. Add a `GAMSShatterableMesh3D` (it is a `MeshInstance3D`) and assign a closed
   (watertight) mesh, for example a `BoxMesh`.
2. Pick a **Preset** (stone, glass, wood, concrete wall, ceramic, metal) or set
   the values yourself.
3. From your game code call `hit(point, velocity, damage, type)` for hits that
   respect hit points, damage types and weak points, or `shatter(point)` to
   break it right away. A blade calls `strike(plane, point, sharpness)`.

```gdscript
func _on_body_entered(body: Node) -> void:
    var target := GAMSShatterableMesh3D.find_from_collider(body)
    if target:
        target.hit(global_position, linear_velocity, 1.0, GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING)
```

### Your own meshes, your own scripts: `GAMSShatterable`

`GAMSShatterableMesh3D` replaces the script of a `MeshInstance3D`. If your
mesh already has a script (or you don't want to change it), add a
`GAMSShatterable` node **as a child** of the mesh instead. Your mesh keeps its
script, name and place in the tree; `GAMSShatterable` takes its shape and
materials, stands in for it while it is whole and breaks in its place. It has
every setting of `GAMSShatterableMesh3D` (it is one) and can use a profile.

- Static (`BODY_STATIC`): it makes its own collision. Remove collision you gave
  the mesh yourself.
- Moving (`BODY_RIGID`): put your mesh under your own `RigidBody3D`. Your body
  keeps its shapes and script; when the mesh breaks, the body stops colliding
  and is frozen until `restore()`. Without a `RigidBody3D` above the mesh it
  stays static (with a warning).
- Your mesh is only hidden from rendering while `GAMSShatterable` stands in
  for it; its `visible` is not changed (hiding your mesh hides both).
- `GAMSShatterBlade` and `GAMSShatterHammer` are child nodes too: put them under any
  body of yours.

Demo: the blue crate at x = 25, z = -25 has its own script (a label counting
how often it broke, a new colour after each restore).

## How it works

1. **Fracture.** The mesh is cut into Voronoi cells: random seed points (more
   or less even, optionally stretched by `fracture_grain`) and, for every pair,
   the plane halfway between them. Each cut is closed with a cap, so every piece
   is a solid with inner faces (`interior_material`, planar UVs).
2. **When.** The fracture is computed in a background thread as soon as the
   node is ready, or baked in the editor (**Bake Fracture**, undoable with
   Ctrl+Z), or computed at the moment of impact (`fracture_at_impact`).
3. **Breaking.** On a break the pieces become `RigidBody3D`s with convex
   collision (several hulls for concave pieces), get the body's velocity plus
   a burst, and inherit the settings so they can break, be cut and be
   restored again.
4. **Local breaking.** With `break_radius` only the area around the hit
   breaks. *Chunks* mode splits the whole mesh up front and releases the
   chunks in the radius instantly; *Precise* mode cuts an exact hole in the
   background. A support check drops whatever lost its connection to the
   ground.
5. **Everything else** (cuts, dents, rebar, load, navigation, restore) builds
   on these pieces and on the current shape of the remaining mesh.

## Features

**Breaking**
- Voronoi fracture with closed inner faces, presets, piece count/variance/evenness, grain.
- Spider-web pattern around the hit point for any material, or inverted (a
  big piece at the hit, small shards at the edges); the shards can stay in
  place and fall out one after another.
- Open surfaces (a leaf, a cloth, a one-sided Möbius strip) are detected and
  broken and cut as thin surfaces.
- Local breaking (chunks or precise holes) with support check; cantilevers
  longer than `support_max_span` pieces fall, and parts whose centre of mass
  is outside what they stand on tip over (`topple_check`).
- Recursive breaking: pieces break again (`fragment_shatter_depth`).
- Explosion from the hit point, from the centre or towards the vertical axis;
  implosion (negative speed) with optional rebound.
- Area damage for grenades: `GAMSShatterableMesh3D.explode_at()`, with a blast
  wave (`shockwave()`) that throws light objects and barely moves heavy ones.

**Damage**
- Hit points per mesh with crack decals; walls that break locally count hits per spot.
- Damage types (blunt, sharp, piercing, explosive, impact), each with a
  *multiplier* and a minimum *strength* (resistance). Too weak or immune hits
  glance off (`&"deflect"`).
- Weak points (`GAMSShatterWeakPoint` nodes) with their own multiplier.
- Impact damage from falling pieces and from bodies with a `GAMSShatterImpactSource`.
- Bullet holes (decals) per material.
- Hinges (`GAMSShatterHinge`): doors and hatches swing, shot hinges tear off.
- Built-in particle effects per material and a sound list per action.

**Cutting**
- `slice()` cuts along any plane; static meshes keep the grounded half.
- `notch()` cuts only as deep as the blade goes: a visible notch. Notches
  that enclose a part cut it out; the part can still be cut and broken.
- `strike()`: blades cut only if their sharpness reaches `cut_resistance`,
  otherwise the hit is a blunt blow.
- Cut marks: a line along every cut, optionally glowing and cooling down.

**Deformation (no soft-body physics)**
- `deformable`: hits push dents into the surface; the mesh is subdivided
  automatically when the game starts. Enough damage on one spot tears a piece out.
- Springy dents (`dent_springback`) and recovering spots (`dent_heal_rate`) for rubber and plastic.

**Structure**
- Reinforcement (`rebar`): steel rods in a configurable pattern; pieces hang
  on them until the rods are cut.
- Load: `max_load` in kg; everything resting on top counts, damage lowers the
  limit; overloaded meshes creak and crack for `overload_delay` seconds first.
- Weight: `total_mass` per original mesh; every piece weighs its share by volume.

**Structure (2)**
- Joints (`GAMSShatterJoint`) hold parts of a structure together (bridges,
  scaffolds); they tear from hits, overload or when a part breaks.

**Authoring**
- Profiles (`GAMSShatterProfile`): all settings of a mesh in one file. Save a mesh
  you like with **Save as Profile** and drop the file on another mesh to get
  the same object; linked meshes follow the file.
- Material templates: `GAMSShatterMaterial` resources (`addons/gams_godot_advanced_mesh_shatterer/materials/`:
  stone, concrete, glass, wood, metal, sheet metal, ice, rubber, ceramic).
- Physics material (friction, bounce) for pieces.
- `fragment_spawned` signal for every new piece (loot, score, your scripts).
- Preview Break button: watch the break in the editor.

**World**
- Restore: pieces fly back or the destruction rewinds like a video; optional
  self-repair after a delay.
- Morph (`GAMSShatterMorph`): on restore the debris changes into pieces of another
  shape and joins into it (cube -> sphere -> cube ...).
- Save and load of the whole destruction state (`GAMSShatterSaveState`).
- Navigation: the navmesh is rebaked after changes; resting debris can block it.
- Fragment budget, freezing of resting pieces, LOD and draw distance for pieces.
- Editor preview (exploded view) and support graph.

## Settings reference

All settings are in the inspector of `GAMSShatterableMesh3D`, grouped as below.

### Profile, preset and material
| Setting | Effect |
|---|---|
| `profile` | A `GAMSShatterProfile` with all settings (and the mesh and its materials). While linked, the mesh uses the profile's values: they are hidden in the inspector (only overridden settings show; **Show all** lists the rest read-only) and not stored in the scene, so changing the file changes every mesh that uses it (reload the scene to see it in the editor). **Save as Profile** writes the current mesh to `res://shatter_profiles/<scene>_<name>.tres` and links it; **Unlink Profile (keep values)** keeps the values on the mesh and drops the link. |
| `profile_overrides` | Names of settings that keep this mesh's own value although a profile is linked (e.g. `hit_points`, `fragment_count`, `mesh`, `surface_overrides`). In the inspector: **Override a setting...** picks one from a filterable list (it then shows up and can be changed), **Use profile** next to an override gives it back to the profile. From code: `mesh.profile_overrides = ["hit_points"]`. |
| `preset` | Fills in matching values (stone, glass, wood, concrete wall, ceramic, metal). Fine-tune afterwards. |
| `shatter_material` | A `GAMSShatterMaterial` resource shared by many meshes; its values replace the matching settings when the game starts (**Apply Material Now** copies them in the editor). |

A profile opened in the inspector shows the same settings and groups as the
mesh (fold them open and closed as usual, with the revert arrow for changed
values); the file stores only the values that differ from the defaults.

Order: the profile sets everything first, then a `shatter_material` (also the
one stored in the profile) replaces its material values when the game starts,
and the settings in `profile_overrides` keep the mesh's own values. Never in a
profile, because they belong to one place: home position, navigation region,
saved state, baked `fracture_data`, painted `rebar_regions` and the preset
picker.

### Fracture
| Setting | Effect |
|---|---|
| `shatterable`, `sliceable` | Allow breaking / cutting at all. |
| `fragment_count`, `fragment_count_variance` | Number of pieces and its random variation. |
| `uniformity` | 0 = very uneven pieces, 1 = evenly sized pieces. |
| `random_seed` | Fixed value = repeatable fracture, 0 = random each time. |
| `fracture_grain` | Stretches the pieces, e.g. `(1, 0.25, 1)` for wood splinters. |
| `fracture_pattern`, `radial_rings`, `radial_rays`, `crack_hold_time` | Random pieces, a spider web around the hit, or an inverted web (big piece at the hit, small shards at the edges, those fall first); shards can stay and fall out over time. Grid, Layers and Bricks cut with straight lines (below). |
| `pattern_cells`, `pattern_cell_size` | Grid / Layers / Bricks: pieces per axis (Layers use Y; Bricks are rows along Y of bricks along X, Z deep). A cell size > 0 makes every cell that size instead, so a sphere breaks into real cubes and the surface trims the outer ones. Bricks: cell size = brick height, bricks are twice as long. |
| `pattern_jitter`, `pattern_rotation` | 0 = perfectly straight cuts, up to 1 = cuts moved by up to a cell; turn the whole layout (slanted slate layers, a grid not aligned with the mesh). |
| `pattern_follows_original` | On (default): the layout stays where it was on the whole mesh, also for what is left after breaks and for parts that were cut off, so their bricks line up with the original. Off: every part lays out its own pattern in its own bounds. Pieces cut with straight lines are linked by the face they share for the support check, so a brick resting across two others is carried by both. |
| `break_styles` | More ways to break, each a `GAMSShatterBreakStyle` with a name (see [Break styles](#break-styles)). |
| `interior_material`, `interior_uv_scale` | Look of the inner (broken) faces. |
| `repair_pieces` | On (default): every new piece is made watertight right after the break: corners that almost touch are welded, T-junctions (a corner lying on a neighbour's edge, the cause of thin cracks and flickering texture seams) are split, and any open edge loop left over is closed with an inner face. Runs in the native kernel (about 0.3 ms per piece, in the background with the fracture), with a slower GDScript fallback. Off: pieces keep the raw cut. `GAMSFractureData.repair_stats` counts repaired pieces, filled holes and the time spent. |
| `fracture_data` | Baked result (Bake Fracture button). Can be saved as `.tres` and shared. |
| `precompute_on_ready` | Compute the fracture in the background when nothing is baked. |
| `prepare_pieces_on_ready` | Then also build the pieces' collision shapes (one mesh per frame), so even the first break builds none. |
| `use_piece_pool` | Take loose pieces from the shared pool (default) or create and free them as before. |
| `pool_prewarm` | Adds this many empty pieces to the shared piece pool on ready (see [Piece pool](#piece-pool)). |

### Impact
| Setting | Effect |
|---|---|
| `fracture_at_impact`, `impact_bias`, `impact_radius` | Fresh fracture at the hit point with small shards around it. |
| `break_radius` | > 0: only the area around the hit breaks. |
| `keep_local_breaks` | On (default): a part cut off a locally breaking mesh keeps breaking locally once it is a loose rigid body: single pieces break off, and pieces no longer connected to the rest of the part drop away. Chunks that lose their hold together (the upper half of a wall cut across, the part above a hole) fall as one part made of exactly those chunks, which can be broken further. Off: the next hit breaks the whole part, and lost chunks fall one by one. |
| `partial_mode` | Chunks (pre-split, instant) or Precise (exact holes, background). |
| `support_check`, `support_max_span`, `topple_check` | Unsupported parts fall; how far pieces may stick out sideways; parts that would tip over fall too. |
| `anchor_mode`, `anchor_regions`, `anchor_paint_size` | What holds a static mesh when it is cut, notched or partly broken. **Ground** (default): parts that still reach the mesh's lowest point stay. **Regions**: parts that still touch a painted anchor region stay (a shelf on a wall, a lamp on a ceiling), everything else falls; halves held by a region never topple. **Both**: either. Paint regions with the toolbar's **Paint Anchor** tool (green boxes in the editor). |
| `link_strength`, `link_wear` | Chunk walls: kg each link of the support graph (the mortar between two pieces) carries; bigger contacts carry more. The weight of the pieces flows down along the shortest ways to the ground (straight down, diagonally through the bond, sideways around a hole); an overloaded link gives way and whatever loses its hold falls, so a wall with a growing hole sags in. Hits wear the links around them. 0 = links never give way. |
| `piece_hit_points` | Chunk walls: hit points of every piece. A hit damages the pieces around it (less further away), only those out of hit points break out. 0 = as before (hits per spot). |
| `strength_regions`, `strength_factors`, `strength_paint_factor`, `strength_paint_size` | Painted regions (toolbar **Paint Strength**) that make pieces and links in them weaker (< 1, orange) or stronger (> 1, blue). In code: `set_link_strength(a, b, kg)`, `get_link_capacity()`, `get_link_load()`, `set_piece_hit_points(i, hp)`, `get_piece_hit_points(i)`. The H view colours links and pieces by what is left: green, yellow, red. |

### Intact Body
| Setting | Effect |
|---|---|
| `body_mode` | Static collider, rigid body (uses the parent `RigidBody3D` or creates one), or none. |
| `intact_collision_layer/mask` | Collision of the intact mesh. |
| `break_impact_speed`, `impact_grace_time` | Rigid mode: break on hard impacts. |

### Forces
| Setting | Effect |
|---|---|
| `explosion_origin`, `explosion_speed`, `explosion_falloff_radius` | Burst from hit point, centre or vertical axis; negative = implosion. |
| `implosion_time`, `implosion_rebound` | Pieces meet in the centre at the same moment, then optionally burst out. |
| `impact_push`, `impact_push_radius` | Share of the projectile's velocity passed to nearby pieces. |
| `random_spin` | Random rotation of the pieces. |

### Fragments
| Setting | Effect |
|---|---|
| `density`, `total_mass` | Weight: volume × density, or a fixed total in kg. Pieces get their share by volume. |
| `fragment_physics_material` | Friction and bounce of the pieces and the intact rigid body. |
| `fragments_inherit_layers`, `fragment_collision_layer/mask` | Collision layers of the pieces. |
| `fragment_lifetime`, `free_after_shatter` | Remove pieces after a time; free the node after breaking. |

### Damage & Effects
| Setting | Effect |
|---|---|
| `hit_points` | Hits needed to break (per spot for locally breaking meshes). |
| `impact_damage`, `min_impact_speed`, `impact_energy_per_hit_point` | Damage from crashes, by mass and speed. |
| Damage Types: `*_multiplier` | How much blunt / sharp / piercing / explosive / impact hits count (0 = immune). |
| Damage Types: `*_resistance` | Minimum strength of a hit of that type; weaker hits glance off. |
| `show_cracks`, `crack_size`, `crack_texture` | Crack decals while not broken yet. |
| `bullet_holes`, `bullet_hole_size`, `bullet_hole_color`, `bullet_hole_texture`, `max_bullet_holes` | Holes where piercing hits land (dark for wood, light for glass, ...). |
| `effect_material`, `break_effect`, `effect_lifetime` | Built-in particles (dust, shards, splinters, sparks) and/or your own scene. |
| Sounds: `break_sounds`, `crack_sounds`, `slice_sounds`, `blunt_sounds`, `deflect_sounds`, `dent_sounds`, `tear_sounds`, `collapse_sounds`, `overload_sounds`, `strain_sounds`, `hinge_sounds`, `restore_sounds`, `debris_impact_sounds` | One random sound per action; empty list = silent. Debris sounds play when pieces hit something faster than `debris_impact_min_speed`. |
| `break_sound_volume_db`, `sound_pitch_variance` | Volume and random pitch. |

### Deformation
| Setting | Effect |
|---|---|
| `deformable` | Hits dent the mesh instead of cracking it. |
| `dent_depth`, `dent_radius`, `max_dent_depth` | Depth per damage point, reach of a dent, deepest possible dent. |
| `tear_damage`, `tear_radius` | Damage on one spot that tears a piece out, and its size. |
| `dent_resolution` | Longest triangle edge after the automatic subdivision (smaller = rounder, slower). |
| `dent_springback`, `springback_time` | Share of a dent that springs back, and how fast. |
| `dent_heal_rate` | Damage per second the dented spots recover. |

### Reinforcement
| Setting | Effect |
|---|---|
| `rebar` | Steel rods inside the mesh (best with chunk walls). |
| `rebar_pattern` | Grid, horizontal, vertical, diagonal, grid + diagonal. |
| `rebar_spacing`, `rebar_offset`, `rebar_layers`, `rebar_thickness` | Layout of the rods. |
| `rebar_strength` | Damage a rod segment takes before it is cut (explosions count 2.5×, bullets and clubs 0.5×). |
| `rebar_hold_pieces`, `rebar_slack` | Broken-off pieces hang on the rods and can sag this far. |
| `rebar_max_span` | Bare rods hold only this many segments beyond standing concrete; rods further out, or with no concrete left, fall with their pieces. |
| `rebar_material` | Look of the rods. |
| `rebar_regions`, `rebar_paint_size` | Rods only inside these boxes (painted in the editor); empty = everywhere. |

### Load
| Setting | Effect |
|---|---|
| `max_load` | kg the mesh carries. Resting bodies on top count, also stacked ones; characters count with an `ms_mass` meta. A body with an `ms_carried` meta (held by a character) is skipped; add its mass to the carrier's `ms_mass` instead. Damage lowers the limit. |
| `load_height`, `load_check_interval` | How high above stacks count, how often to check. |
| `overload_delay` | Seconds of creaking and cracking before an overloaded mesh gives way. |

### Fragment Budget
| Setting | Effect |
|---|---|
| `max_active_fragments` | Limit for all loose pieces together; the oldest shrink away. |
| `small_fragment_volume`, `small_fragment_lifetime` | Tiny pieces disappear after a while. |
| `freeze_after_rest`, `fade_out_time` | Freeze resting pieces (cheap); shrink animation. |
| `lod_distance`, `lod_remove_volume` | Far pieces lose shadows, freeze when resting, tiny ones vanish. |
| `fragment_visibility_range` | Pieces are not drawn beyond this distance. |

### Break styles

A mesh can break in as many ways as you like: add `GAMSShatterBreakStyle`
resources to `break_styles`, each with a `name`. A weapon names the style it
wants:

```gdscript
mesh.hit(point, velocity, damage, type, strength, &"crumble")
mesh.shatter(point, velocity, &"splinter")
```

A style only sets what you change, everything left at "keep" uses the mesh's
own value:

| Setting | Effect |
|---|---|
| `fracture_pattern`, `fragment_count`, `uniformity`, `fracture_grain` | Pattern (random, spider web, grid, layers, bricks), piece count, evenness, grain (splinters: `(1, 0.2, 1)`). |
| `pattern_cells`, `pattern_cell_size`, `pattern_jitter` | Grid / layers / bricks layout. |
| `break_radius`, `partial_mode` | 0 = the whole mesh breaks, > 0 = only around the hit (crumbling); Precise is needed for a local break in another piece count. |
| `small_fragment_volume` | Pieces below this vanish after a while. |
| `damage_multiplier` | Hit points a hit with this style costs, times this. |
| `effect_material`, `break_sounds` | Particles and sounds of this style. |

The style applies to that hit only, and styles don't get in each other's way:
each break works on what is left of the mesh (crumble a corner off, then
splinter the rest). A local break in another style is computed at the hit
(Precise mode); in pre-computed Chunks mode a style changes the reach, look,
sound and damage, not the chunks themselves. The demo's B key switches the
bullets between the styles of the styled block.

### Piece pool

Loose pieces are pooled by `GAMSShatterPool` (one pool for the whole game):

1. When a piece is done (faded out, over `max_active_fragments`, or flown home
   by a restore) it is not freed. It is reset (velocity, metas, signals,
   collision shapes removed, mesh cleared) and parked under a hidden
   `GAMSShatterPool` node with processing and physics off.
2. The next break takes a parked piece instead of creating a RigidBody3D,
   MeshInstance3D and GAMSShatterImpactSource; it only gets its new mesh,
   materials, shapes and settings.
3. Collision shapes are built once per fracture and scale and shared by every
   piece made from it (`GAMSFractureData.shape_cache`), so breaking the same
   object again, or identical objects that share their fracture, builds no
   shapes. `prepare_pieces_on_ready` builds them right after loading.
4. Timers of an earlier use (lifetime, navigation watcher) check the piece's
   generation and do nothing once it was reused.

Pieces that can break or be cut again (`fragments_sliceable`,
`fragment_shatter_depth`) are full GAMSShatterableMesh3D nodes and are not pooled;
they still use the shared shapes. Measured with 200 pieces: 15.7 ms the first
time, 2.4 ms with pool and shapes (8 ms for cuttable pieces, shapes only).

```gdscript
GAMSShatterPool.enabled = true       # on by default
GAMSShatterPool.max_size = 512       # pieces kept at most
GAMSShatterPool.prewarm(300)         # make empty pieces now (loading screen)
print(GAMSShatterPool.get_stats())   # {"free", "created", "reused", "released"}
GAMSShatterPool.clear()              # free the parked pieces (level change)
```

Turn it off globally with `GAMSShatterPool.enabled = false`, or per mesh with
`use_piece_pool = false`: pieces are then created and freed as before. To use
your own pool, set `GAMSShatterPool.custom_acquire` (returns a RigidBody3D not in
the tree; missing "Mesh" and "ImpactSource" children are added) and
`GAMSShatterPool.custom_release` (gets a finished piece, returns true if it took
it); `GAMSShatterPool.reset_piece(body)` cleans a piece for reuse.

There are no pool buttons in the inspector: the pool only exists while the
game runs. The demo's P key shows the pool numbers in the status line.

### Slicing
| Setting | Effect |
|---|---|
| `slice_separation`, `free_standing_halves` | Push between halves; static halves that both stand become rigid. |
| `cut_resistance` | Sharpness a blade needs to cut (glass 1, wood 3, stone 6, metal 8–9). |
| Cut Marks: `cut_marks`, `cut_mark_color`, `cut_mark_width`, `cut_mark_texture`, `cut_mark_lifetime` | Line along every cut. |
| Cut Marks: `cut_glow_color`, `cut_glow_energy`, `cut_glow_time` | Glow that cools down (hot metal, laser). |

### Recursive Shattering
| Setting | Effect |
|---|---|
| `fragments_sliceable` | Pieces can be cut. |
| `fragment_shatter_depth`, `refracture_count`, `min_refracture_volume` | How often and into how many pieces they break again. |

### Restore
| Setting | Effect |
|---|---|
| `restorable`, `restore_duration` | `restore()` brings all pieces back and rebuilds the mesh. |
| `restore_style` | Fly back, or rewind the recorded motion. |
| `auto_restore_delay` | Self-repair after this many seconds without damage (game time: follows `Engine.time_scale` and pausing). |
| `rewind_max_time`, `rewind_speed` | Length of the recording, playback speed. |
| `return_to_home`, `home_position`, `home_rotation` | Rigid meshes: restore also brings the body back to this place (both zero = where it started). Buttons **Use Current Position / Rotation** fill in the node's current pose. Works for non-restorable meshes too. |

### Save & Load
| Setting | Effect |
|---|---|
| `persist_state` | Included in `save_scene_state()`. |
| `state_resource`, `load_state_on_ready` | A `GAMSShatterSaveState` to save into / load from on start. |

`save_state()` on a mesh replaces whatever its `state_resource` held before.
Give every mesh its own resource (or use `save_scene_state()` /
`GAMSShatterSaveState.capture(root)` for the whole scene in one file); two meshes
sharing one `state_resource` overwrite each other.

### Navigation
| Setting | Effect |
|---|---|
| `update_navigation`, `navigation_region`, `navigation_rebake_delay` | Rebake the navmesh after breaks, cuts and repairs. |
| `debris_blocks_navigation` | Resting debris is an obstacle (off: agents walk through it). |

### Reuse, Preview & Debug
| Setting | Effect |
|---|---|
| `share_fracture`, `shared_variants` | Identical objects share computed fractures. |
| `preview_fracture`, `preview_spread` | Exploded preview in the editor. |
| `show_support_graph`, `debug_support_view` | Which piece holds which (chunk walls), in the editor / in game. |
| Bake Fracture / Clear Bake | Buttons; both can be undone with Ctrl+Z. |
| Preview Break | Plays the break in the editor without changing anything. |

### Editor toolbar

With a `GAMSShatterableMesh3D` selected, the 3D view shows a Mesh Shatterer
toolbar: **Paint Weak Points** (click on the mesh to add one), **Paint Rebar**
(click to add a region with rods), **Paint Strength** (click to make pieces
and links there weaker or stronger by `strength_paint_factor`), **Paint
Anchor** (click where the mesh is
fixed: wall, ceiling; switches `anchor_mode` to Regions), **Erase** (click on a
weak point or region) and **Show weak points / rebar / anchors** (show or hide
them in the editor). All painting can be undone with Ctrl+Z.

## Scripting API

**Methods**

| Method | Description |
|---|---|
| `hit(point, velocity, damage, type, strength)` | A hit: resistance, multipliers, weak points, hit points, dents, rebar. |
| `shatter(point, velocity)` | Break now (locally if `break_radius` > 0). |
| `slice(plane, push)` | Cut along a global plane. |
| `strike(plane, point, sharpness, push, blunt_damage, forward, depth, length)` | Blade: cut, notch (with a finite `depth`) or blunt blow. |
| `notch(plane, point, forward, depth, length, width, push)` | Cut a notch; enclosed parts come off. |
| `receive_impact(point, relative_velocity, mass)` | Crash damage (used by `GAMSShatterImpactSource`). |
| `restore(duration)` | Bring everything back. |
| `bake()`, `clear_bake()` | Fracture in advance / remove the bake. |
| `save_state()`, `load_state()` | Into / from `state_resource`. |
| `get_remaining_hit_points()`, `get_total_mass()`, `get_current_load()`, `get_load_capacity()` | State queries. |
| `damage_multiplier(type)`, `damage_resistance(type)`, `weak_point_factor(point, type)` | Damage rules. |
| `is_shattered()`, `is_breaking()`, `get_rigid_body()` | State. |
| `set_debug_view(on)` | Support graph in game. |

**Static functions**

| Function | Description |
|---|---|
| `find_from_collider(collider)` | The `GAMSShatterableMesh3D` behind a collider (intact mesh or piece). |
| `explode_at(context, point, radius, damage, force)` | Area damage and blast wave. |
| `shockwave(context, point, radius, impulse)` | Push loose bodies away by mass, without damage. |
| `save_scene_state(root)`, `load_scene_state(root, state)` | Whole destruction state as a Dictionary. |
| `rebake_navigation(region, delay)` | Combined, delayed navmesh rebake. |
| `get_active_fragment_count()`, `clear_shared_cache()` | Budget and cache. |

**Signals**

- `broke(kind, point, strength, fragments)`: every action. `kind` is
  `shatter`, `partial`, `collapse`, `slice`, `notch`, `blunt`, `crack`,
  `deflect`, `dent`, `tear`, `strain`, `overload` or `hinge`.
- `shattered(fragments)`, `restored`.
- `fragment_spawned(body)`: every new piece (also pieces of pieces, on the
  original mesh). Nothing is connected by default; connect it in your game.

**Groups**: `mesh_shatterer` (all), `mesh_shatterer_restorable`
(e.g. `get_tree().call_group(GAMSShatterableMesh3D.RESTORE_GROUP, "restore")`).

## Helper nodes and resources

| Class | Use |
|---|---|
| `GAMSShatterable` | Child of your own `MeshInstance3D`: makes it breakable without changing its script (see [Your own meshes](#your-own-meshes-your-own-scripts-gamsshatterable)). |
| `GAMSShatterWeakPoint` | Child of a `GAMSShatterableMesh3D`: radius, damage multiplier, optional damage types. Red sphere in the editor; in game hidden unless `visible_in_game` or `GAMSShatterWeakPoint.set_all_visible(tree, true)`. |
| `GAMSShatterImpactSource` | Child of any `RigidBody3D` (car, thrown barrel): it does crash damage (and can play impact sounds). |
| `GAMSShatterBlade` | A cutting edge in the world (saw, axe trap, guillotine, the sharp edge of any body). Only the edge cuts: it runs along the node's local X (`edge_length`), cuts towards local -Z, the cut plane is local XZ (red line in the editor). A mesh that touches the edge while blade and mesh move against each other faster than `min_speed` is cut with `strike()` (`sharpness` against the mesh's `cut_resistance`). Each pass cuts a target once (its halves too); it can be cut again after the edge has left it (`rearm_time` at the earliest). Too blunt: one blow (`blunt_damage`), then the edge shoves a loose target along instead of passing through it (`push_when_blunt`). `cut_depth` below INF is how high the blade is behind its edge (drawn in the editor): it carves a notch as deep as the edge actually went in, made when the edge stops going in or leaves the target; where the blade's back reaches the target it goes no deeper. While the blade is stuck in a target (`hold_target`), a belt or gravity can't carry the target on. Signal `blocked(target)` when the blade can't go further (too blunt, or its back reached the target): a machine can stop or reverse there. Blade against blade: where the edge meets the edge of a blade on the target (a `GAMSShatterBlade` under its mesh or body, e.g. two swords), the sharper edge cuts the other blade; equally sharp (or blunter), they clash: signal `clashed(target, other_blade)`, then `blocked`, and a loose body is pushed back (`clash_bounce`). Elsewhere on the other blade (its back, its flat) only its material (`cut_resistance`) counts. Demo at x = 25, z = -20: equally sharp edge on edge (both go back), a sharper blade cutting a blunter one, and equally sharp but hitting the other blade's back (it is cut). Also `cuts_both_ways`, `push`, `notch_width`, `ignore`; signal `cut(target, parts, was_cut)`. The faces of the body it sits on don't cut: give that body a `GAMSShatterImpactSource` for blunt hits. |
| `GAMSShatterPunch` | A sharp face (punch, cookie cutter, the sharp face of a cube): the face lies in its local XY plane (`shape` rectangle, circle with `sides`, or a convex `polygon`; `face_size`) and cuts towards local -Z. A mesh the face is pushed into faster than `min_speed` gets a hole in the face's shape, right through or `cut_depth` deep, `clearance` wider so the body fits through; what was in the way comes out as a plug (`push`). Too blunt (`sharpness` below the mesh's `cut_resistance`): signal `blocked`. Signal `punched(target, parts)`. Also callable directly: `GAMSShatterableMesh3D.punch(face_points, direction, depth, push_velocity, clearance)`, e.g. for bullet holes of any shape. Demo at x = 25.5, z = -9: a cube and a cylinder are pushed through a wall. |
| `GAMSShatterHammer` | A striking face (hammer, press, piston, wrecking ball): what is within `head_radius` and gets hit faster than `min_speed` (along its local -Z, or any way with `directional` off) gets a blunt `hit()` (`damage` at `reference_speed`, more when faster) and the blow's momentum: `hammer_mass` and `bounce` decide how fast it flies off (light things far, heavy ones barely). A mesh that needs more blows or can't break at all flies off whole; pieces of one that breaks fly off too. With `push_other_bodies` it also knocks away plain rigid bodies. `push` scales the momentum, `hit_interval` per target, optional break `style`; signal `struck`. |
| `GAMSShatterJoint` | Holds two parts (meshes or bodies) together; settings: strength, radius, `max_stretch`, `can_bend`, `break_with_parts`. A bending joint is a single pivot point: put two per seam (one at each edge) to make a hinge line, so planks can sag but not twist. It tears when a cut or notch removes the material where it holds a part (an end cut off, a corner or a slot cut out around it); a part that loses material also gets lighter. After a restore it joins the parts again once both are whole and back in place (parts with `return_to_home` exactly at home). |
| `GAMSShatterProfile` | Every setting of a mesh in one file: `capture(mesh)`, `apply_to(mesh, skip)`, `covers(name)`. Link it with `GAMSShatterableMesh3D.profile`. |
| `GAMSShatterPool` | Shared pool of loose pieces: `enabled`, `max_size`, `prewarm(n)`, `clear()`, `get_stats()`, `custom_acquire` / `custom_release` / `reset_piece()` for your own pool (see [Piece pool](#piece-pool)). |
| `GAMSShatterBreakStyle` | One way a mesh can break, picked by name per hit (see [Break styles](#break-styles)). |
| `GAMSShatterMaterial` | Shared material settings (look, weight, damage, deformation, cut marks, sounds) with `apply_to(mesh)`. |
| `GAMSShatterMorph` | Child of a restorable `GAMSShatterableMesh3D` with a list of `shapes`. Restoring a broken mesh turns its pieces into pieces of the next shape (they fly home while their shape and colour blend over) and the mesh becomes that shape; the next break and restore gives the shape after that. The next shape is broken in the background right after the break, as many parts as there is debris, each where its piece belonged. Settings: `duration`, `arc_height`; signal `morphed`. Uses `restore_override`, `get_restorable_fragments()` and `replace_mesh()` of the mesh, which you can use for your own restore effects too. |
| `GAMSShatterHinge` | Child of a rigid `GAMSShatterableMesh3D`: axis, what it is fixed to, strength, angle limits. Hits near it wear it down until it tears off; `restore()` hangs the mesh back. |
| `GAMSShatterSaveState` | Resource with `capture(root)`, `apply(root)`, `save_to(path)`, `load_from(path)`. |
| `GAMSFractureData` | Baked fracture (meshes, hulls, volumes). Share it between identical objects. |
| `GAMSShatterEffects` | Built-in particle bursts per material and action. |

## How the features work together

- **Hits** go through one pipeline: resistance → multiplier → weak points →
  rebar damage → dent *or* crack/hit points → break. So a weak point also
  speeds up dents and tears, and explosions also cut rods.
- **Locally breaking walls** count hit points per spot; a hit on one spot does
  not weaken the whole wall. The load limit uses the most damaged spot.
- **Pieces inherit** materials, damage rules, effects, sounds, cut marks, LOD,
  weight share and (for cut halves) deformation. Rebar and load limits stay
  with the original.
- **Restore and rewind** remove rod joints and navigation obstacles first,
  then bring every piece back, also pieces of pieces and loaded pieces.
  Transparent pieces that broke again merge back before the cut heals.
- **Save/load** includes where rigid bodies are, cut, notched and dented shapes, bullet holes, cracks,
  cut marks, pieces, home positions, rewind recordings and rod damage. Pieces
  hanging on rods are loaded as loose pieces.
- **Rewind** also plays notches backwards (each notch heals in turn) and lets
  bullet holes and cut marks disappear in reverse order.
- **Notches** work on every closed mesh (also skewed, concave, dented and
  rigid ones); chunk walls lose the chunks the notch runs through. Very long
  chains of overlapping notches can in rare cases leave a thin bridge.
- **Carried pieces** (games that pick things up) simply move; debris that
  moves stops blocking the navmesh and is not frozen by LOD while near.
- **Support check** happens at break time: chunk walls show their graph (H in
  the demo); precise and dented meshes check support when a hole is cut.

## Performance

- The heavy geometry work runs in worker threads and in the C++ kernel;
  objects can be prepared in advance (bake, `precompute_on_ready`).
- Breaking a prepared object: roughly 1–20 ms depending on the piece count.
  Concave pieces get their compound collision in the background.
- Dented meshes are subdivided (`dent_resolution`); a dent costs about 1 ms, a
  cut through a 6500-triangle door about 45 ms. Use coarser resolution for
  large surfaces. Their collision is a three times coarser copy that follows
  the dents (rebuilt at most every 0.2 s, about 0.5 ms for the demo door).
- Walls that break in chunks prepare the first hit (support graph and chunk
  collision shapes) over a few frames once the fracture is ready, so the first
  hit doesn't stall the game.
- `tests/stress_test.gd` and the demo's P key measure where the time goes
  (see [Tests](#tests)).
- Weight costs nothing extra: each piece's mass comes from the volume that is
  computed anyway.
- Keep the number of loose pieces down with `max_active_fragments`,
  `freeze_after_rest`, `small_fragment_volume` and LOD.

## Demo

Open `addons/gams_godot_advanced_mesh_shatterer/demo/demo_scene.tscn` and run it (F6). Every test
body has a label with its settings. Each test body is built from a profile in
`addons/gams_godot_advanced_mesh_shatterer/demo/profiles/` (the barrel is `cylinder.tres`): drag one
onto any `MeshInstance3D` with the `GAMSShatterableMesh3D` script to get the same
object in your own scene.

| Key | Action |
|---|---|
| WASD, Space, mouse | Move, jump, look |
| Left click | Shoot (throws a carried body) |
| F | Normal / heavy ammo (penetration strength 1 / 4) |
| B | Ammo break style: mesh default / crumble / splinter / cubes / bricks / random (for meshes with break styles) |
| Right click, mouse wheel | Sword slash, tilt the cut |
| Q / R | Lower / raise the sword's sharpness |
| E | Grenade |
| T | Pick up / drop any loose body (heavy ones follow slowly; `max_lift_mass` on the player sets a limit) |
| C | Sword: cut through / carve notches |
| Z / X | Carve depth down / up |
| V | Show / hide weak points (hidden by default) |
| G | Restore everything |
| H | Support graph of chunk walls (updates itself after breaks and restores) |
| N | Navigation mesh |
| K / L | Save / load the destruction state |
| P | Stress test: a wall of 200 pieces in front of you, with FPS, frame time and draw calls in the status line (press again to remove it) |
| Esc | Release the mouse |

Test areas: the front rows (basic shapes, materials, partial walls, implosion,
door frame, restore styles), two walled yards with walkers (wall A: navmesh
ignores rubble, wall B: rubble blocks it), the row behind the start (damage
types, cut marks, LOD, dented metal door with a weak lock, rubber block) and
the area behind that (plank with a 120 kg limit and weights, light/heavy/too
heavy crates (the player can lift all of them), reinforced concrete wall, wall with weak points), two Möbius
bands (thick and a one-sided thin surface) next to the start, and the row at
the very back (spider-web and inverse spider-web windows, stone slab, bullet holes in wood and
steel, a door on hinges, blast-wave boxes, a carving block) and the last row
(pipe, bowl, stairs, arch, gear, table, hollow box, a bridge on joints in the middle of each seam and bridge B behind it with two joints per seam at the edges, which keeps the planks from twisting when you step on one side;
several use the ready-made materials). The grid-pattern sphere breaks into cubes, the slate block into slanted
layers and the brick-pattern wall into real bricks (rows z = -12 and -19); the
shelf on a wall and the bar hanging from a ceiling (x = 23 and 27) show anchor
regions; the block next to them (x = 23, z = 5) has three break styles and the wall behind it (x = 24, z = 9) crumbles holes by default and breaks into bricks or random rubble with the 'bricks' and 'random' styles; the
mortar wall behind the brick wall (z = -22.5) carries its weight through its
links and sags in when the hole gets too big (H shows the load). The orange morph cube (row at z = -12)
turns into a sphere when you break it and press G, and back into a cube the
next time. Six conveyor belts keep bringing new objects, timed so they reach the
machine when it comes through: at x = 24 (z = 16, 22, 28) a swinging blade
(`GAMSShatterBlade`: it cuts the soft ones and shoves the hard ones off the belt),
a swinging sledgehammer (`GAMSShatterHammer`: breaks what it can and knocks the
rest away, every fourth object is a plain rubber ball) and a chopper whose
blade is only 0.45 m high (it notches as deep as it goes in, holds the object
while it is in it and stops where its back meets the object); at x = -24,
z = 10 a chopper with three blades that cuts every object into four slices at
once; at x = -22, z = 25 a 16 m factory belt: a saw takes the top off, two
saws chamfer the top edges, a press stamps a groove, the offcuts are thrown
off and every crate comes out the same shape; at x = -6, z = -15 the other way
round: the belt carries knives into a wooden beam (short ones notch it as
deep as their blade is long and stay stuck there, a blunt one only knocks,
a long one cuts the end off; the beam repairs itself and the stuck knives
go). The hammer belt's shards come
from the piece pool and go back to it; whatever reaches the end of a belt is
removed (`demo/demo_conveyor.gd`).

## Native kernel

The geometry code also exists as a C++ GDExtension (`native/`). It is used
automatically when `addons/gams_godot_advanced_mesh_shatterer/bin` contains a library for your
platform; otherwise the GDScript version runs. It works with the standard
Godot build (no .NET needed). Building on Windows needs git, CMake and Visual
Studio (C++ workload):

```powershell
native/build.ps1
```

This fetches godot-cpp and builds debug and release libraries into
`addons/gams_godot_advanced_mesh_shatterer/bin`. A running editor keeps the old library loaded:
restart it afterwards. `GAMSFractureData.use_native = false` switches to GDScript
for comparison. `.github/workflows/build.yml` builds Windows, Linux and macOS
libraries on GitHub.

## Tests

```powershell
tests/run_tests.ps1 -Godot "C:\Godot\godot.exe"
```

`tests/run_tests.gd` checks the geometry kernel, `tests/scene_tests.gd` runs
the demo level and checks the features together (impacts, explosions, rewind,
self-repair, save/load, navigation, damage types, dents, rebar, weak points,
load, weight, carrying). `tests/tool_tests.gd` checks `GAMSShatterBlade`,
`GAMSShatterHammer`, the demo conveyor belts and through-cuts and notches mixed
on the same bodies.

`tests/combo_tests.gd` combines every kind of damage (slice, notch, punch,
pocket, hit, restore) with every other one on seven kinds of body (two
materials, rigid, deformable, sphere, chunk wall, precise wall, rebar wall)
and checks after each step that the meshes keep their UVs, normals and
materials, stay closed, don't grow too many triangles, that no step or frame
is slow and that restore makes everything whole again. `--pairs` runs only the
36 pairs, `--chain` only a long chain of 25 steps on the same bodies:

```powershell
godot --headless --fixed-fps 60 --path . --script res://tests/combo_tests.gd -- --pairs
```

`tests/stress_test.gd` is a benchmark, not a pass/fail test: a wall with 200
pieces shot apart (with and without rebar), a metal door under 30 seconds of
fire and an explosion among 400 loose pieces. It prints a table of where the
time goes (total, average and worst time per step) and the frame times.

```powershell
godot --headless --fixed-fps 60 --path . --script res://tests/stress_test.gd
```

Add `-- --quick` for a shorter run. It runs headless, so rendering cost is not
included.

## Layout

| Path | Purpose |
|---|---|
| `core/gams_shatter_geometry.gd` | Triangle soup, mesh import/export, volume/centroid |
| `core/gams_shatter_slicer.gd` | Plane clipping with capped cuts (supports holes) |
| `core/gams_voronoi_fracture.gd` | Seed generation and Voronoi cells |
| `core/gams_fracture_data.gd` | Baked fracture resource, partial breaking, support |
| `core/gams_shatter_simplify.gd` | Merges flat regions to keep triangle counts low |
| `core/gams_shatter_dent.gd` | Subdivision and dents |
| `core/gams_shatter_rebar.gd` | Rod layout, damage and drawing |
| `core/gams_shatter_notch.gd` | Notches (box-shaped cuts) |
| `core/gams_shatter_material.gd`, `materials/` | Material resource and ready-made materials |
| `core/gams_shatter_save_state.gd` | Save resource |
| `nodes/gams_shatterable_mesh_3d.gd` | The main node |
| `nodes/gams_shatter_weak_point.gd`, `nodes/gams_shatter_hinge.gd`, `nodes/gams_shatter_joint.gd`, `nodes/gams_shatter_impact_source.gd` | Helper nodes |
| `plugin.gd` | Editor toolbar (painting weak points and rebar) |
| `nodes/gams_shatter_effects.gd`, `nodes/gams_shatter_debug_view.gd` | Particles, preview and support graph |
| `native/` | C++ kernel source |
| `demo/` | Test level with a first-person player |

## License

MIT, see `LICENSE`.
