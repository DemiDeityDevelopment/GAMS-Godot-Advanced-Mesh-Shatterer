# GAMS – Godot Advanced Mesh Shatterer

Destruction for Godot 4.5+ (tested with 4.7): break, cut, dent and tear 3D
meshes at runtime. The broken pieces are real closed meshes with their own
inner faces (own material and UVs) and become `RigidBody3D` fragments with
matching collision. Everything is driven by one node, `ShatterableMesh3D`,
and configured in the inspector.

## Contents

- [Install](#install)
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

Copy `addons/mesh_shatterer` into your project and enable **Mesh Shatterer**
under *Project Settings > Plugins*. The C++ kernel in `addons/mesh_shatterer/bin`
is optional; without it the GDScript version runs (see [Native kernel](#native-kernel)).

## Quick start

1. Add a `ShatterableMesh3D` (it is a `MeshInstance3D`) and assign a closed
   (watertight) mesh, for example a `BoxMesh`.
2. Pick a **Preset** (stone, glass, wood, concrete wall, ceramic, metal) or set
   the values yourself.
3. From your game code call `hit(point, velocity, damage, type)` for hits that
   respect hit points, damage types and weak points, or `shatter(point)` to
   break it right away. A blade calls `strike(plane, point, sharpness)`.

```gdscript
func _on_body_entered(body: Node) -> void:
    var target := ShatterableMesh3D.find_from_collider(body)
    if target:
        target.hit(global_position, linear_velocity, 1.0, ShatterableMesh3D.DamageType.DAMAGE_PIERCING)
```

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
- Local breaking (chunks or precise holes) with support check; cantilevers
  longer than `support_max_span` pieces fall.
- Recursive breaking: pieces break again (`fragment_shatter_depth`).
- Explosion from the hit point, from the centre or towards the vertical axis;
  implosion (negative speed) with optional rebound.
- Area damage for grenades: `ShatterableMesh3D.explode_at()`.

**Damage**
- Hit points per mesh with crack decals; walls that break locally count hits per spot.
- Damage types (blunt, sharp, piercing, explosive, impact), each with a
  *multiplier* and a minimum *strength* (resistance). Too weak or immune hits
  glance off (`&"deflect"`).
- Weak points (`ShatterWeakPoint` nodes) with their own multiplier.
- Impact damage from falling pieces and from bodies with a `ShatterImpactSource`.
- Built-in particle effects per material and a sound list per action.

**Cutting**
- `slice()` cuts along any plane; static meshes keep the grounded half.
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
- Load: `max_load` in kg; everything resting on top counts, damage lowers the limit.
- Weight: `total_mass` per original mesh; every piece weighs its share by volume.

**World**
- Restore: pieces fly back or the destruction rewinds like a video; optional
  self-repair after a delay.
- Save and load of the whole destruction state (`ShatterSaveState`).
- Navigation: the navmesh is rebaked after changes; resting debris can block it.
- Fragment budget, freezing of resting pieces, LOD and draw distance for pieces.
- Editor preview (exploded view) and support graph.

## Settings reference

All settings are in the inspector of `ShatterableMesh3D`, grouped as below.

### Preset
| Setting | Effect |
|---|---|
| `preset` | Fills in matching values (stone, glass, wood, concrete wall, ceramic, metal). Fine-tune afterwards. |

### Fracture
| Setting | Effect |
|---|---|
| `shatterable`, `sliceable` | Allow breaking / cutting at all. |
| `fragment_count`, `fragment_count_variance` | Number of pieces and its random variation. |
| `uniformity` | 0 = very uneven pieces, 1 = evenly sized pieces. |
| `random_seed` | Fixed value = repeatable fracture, 0 = random each time. |
| `fracture_grain` | Stretches the pieces, e.g. `(1, 0.25, 1)` for wood splinters. |
| `interior_material`, `interior_uv_scale` | Look of the inner (broken) faces. |
| `fracture_data` | Baked result (Bake Fracture button). Can be saved as `.tres` and shared. |
| `precompute_on_ready` | Compute the fracture in the background when nothing is baked. |

### Impact
| Setting | Effect |
|---|---|
| `fracture_at_impact`, `impact_bias`, `impact_radius` | Fresh fracture at the hit point with small shards around it. |
| `break_radius` | > 0: only the area around the hit breaks. |
| `partial_mode` | Chunks (pre-split, instant) or Precise (exact holes, background). |
| `support_check`, `support_max_span` | Unsupported parts fall; how far pieces may stick out sideways. |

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
| `effect_material`, `break_effect`, `effect_lifetime` | Built-in particles (dust, shards, splinters, sparks) and/or your own scene. |
| Sounds: `break_sounds`, `crack_sounds`, `slice_sounds`, `blunt_sounds`, `deflect_sounds`, `dent_sounds`, `tear_sounds`, `collapse_sounds`, `overload_sounds`, `restore_sounds` | One random sound per action; empty list = silent. |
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

### Load
| Setting | Effect |
|---|---|
| `max_load` | kg the mesh carries. Resting bodies on top count, also stacked ones; characters count with an `ms_mass` meta. Damage lowers the limit. |
| `load_height`, `load_check_interval` | How high above stacks count, how often to check. |

### Fragment Budget
| Setting | Effect |
|---|---|
| `max_active_fragments` | Limit for all loose pieces together; the oldest shrink away. |
| `small_fragment_volume`, `small_fragment_lifetime` | Tiny pieces disappear after a while. |
| `freeze_after_rest`, `fade_out_time` | Freeze resting pieces (cheap); shrink animation. |
| `lod_distance`, `lod_remove_volume` | Far pieces lose shadows, freeze when resting, tiny ones vanish. |
| `fragment_visibility_range` | Pieces are not drawn beyond this distance. |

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
| `auto_restore_delay` | Self-repair after this many seconds without damage. |
| `rewind_max_time`, `rewind_speed` | Length of the recording, playback speed. |

### Save & Load
| Setting | Effect |
|---|---|
| `persist_state` | Included in `save_scene_state()`. |
| `state_resource`, `load_state_on_ready` | A `ShatterSaveState` to save into / load from on start. |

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

## Scripting API

**Methods**

| Method | Description |
|---|---|
| `hit(point, velocity, damage, type, strength)` | A hit: resistance, multipliers, weak points, hit points, dents, rebar. |
| `shatter(point, velocity)` | Break now (locally if `break_radius` > 0). |
| `slice(plane, push)` | Cut along a global plane. |
| `strike(plane, point, sharpness, push, blunt_damage)` | Blade: cut or blunt blow. |
| `receive_impact(point, relative_velocity, mass)` | Crash damage (used by `ShatterImpactSource`). |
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
| `find_from_collider(collider)` | The `ShatterableMesh3D` behind a collider (intact mesh or piece). |
| `explode_at(context, point, radius, damage, force)` | Area damage and push. |
| `save_scene_state(root)`, `load_scene_state(root, state)` | Whole destruction state as a Dictionary. |
| `rebake_navigation(region, delay)` | Combined, delayed navmesh rebake. |
| `get_active_fragment_count()`, `clear_shared_cache()` | Budget and cache. |

**Signals**

- `broke(kind, point, strength, fragments)`: every action. `kind` is
  `shatter`, `partial`, `collapse`, `slice`, `blunt`, `crack`, `deflect`,
  `dent`, `tear` or `overload`.
- `shattered(fragments)`, `restored`.

**Groups**: `mesh_shatterer` (all), `mesh_shatterer_restorable`
(e.g. `get_tree().call_group(ShatterableMesh3D.RESTORE_GROUP, "restore")`).

## Helper nodes and resources

| Class | Use |
|---|---|
| `ShatterWeakPoint` | Child of a `ShatterableMesh3D`: radius, damage multiplier, optional damage types. Red sphere in the editor; in game hidden unless `visible_in_game` or `ShatterWeakPoint.set_all_visible(tree, true)`. |
| `ShatterImpactSource` | Child of any `RigidBody3D` (car, thrown barrel): it does crash damage. |
| `ShatterSaveState` | Resource with `capture(root)`, `apply(root)`, `save_to(path)`, `load_from(path)`. |
| `FractureData` | Baked fracture (meshes, hulls, volumes). Share it between identical objects. |
| `ShatterEffects` | Built-in particle bursts per material and action. |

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
- **Save/load** includes cut and dented shapes, pieces, home positions, rewind
  recordings and rod damage. Pieces hanging on rods are loaded as loose pieces.
- **Carried pieces** (games that pick things up) simply move; debris that
  moves stops blocking the navmesh and is not frozen by LOD while near.
- **Support check** happens at break time: chunk walls show their graph (H in
  the demo); precise and dented meshes check support when a hole is cut.

## Performance

- The heavy geometry work runs in worker threads and in the C++ kernel;
  objects can be prepared in advance (bake, `precompute_on_ready`).
- Breaking a prepared object: roughly 1–20 ms depending on the piece count.
  Concave pieces get their compound collision in the background.
- Dented meshes are subdivided (`dent_resolution`); a dent costs a few ms, a
  cut through a 6500-triangle door about 45 ms. Use coarser resolution for
  large surfaces.
- Weight costs nothing extra: each piece's mass comes from the volume that is
  computed anyway.
- Keep the number of loose pieces down with `max_active_fragments`,
  `freeze_after_rest`, `small_fragment_volume` and LOD.

## Demo

Open `addons/mesh_shatterer/demo/demo_scene.tscn` and run it (F6). Every test
body has a label with its settings.

| Key | Action |
|---|---|
| WASD, Space, mouse | Move, jump, look |
| Left click | Shoot (throws a carried body) |
| F | Normal / heavy ammo (penetration strength 1 / 4) |
| Right click, mouse wheel | Sword slash, tilt the cut |
| Q / R | Lower / raise the sword's sharpness |
| E | Grenade |
| T | Pick up / drop a loose body (up to 150 kg; heavy ones follow slowly) |
| V | Show / hide weak points (hidden by default) |
| G | Restore everything |
| H | Support graph of chunk walls |
| N | Navigation mesh |
| K / L | Save / load the destruction state |
| Esc | Release the mouse |

Test areas: the front rows (basic shapes, materials, partial walls, implosion,
door frame, restore styles), two walled yards with walkers (wall A: navmesh
ignores rubble, wall B: rubble blocks it), the row behind the start (damage
types, cut marks, LOD, dented metal door with a weak lock, rubber block) and
the area behind that (plank with a 120 kg limit and weights, light/heavy/too
heavy crates, reinforced concrete wall, wall with weak points).

## Native kernel

The geometry code also exists as a C++ GDExtension (`native/`). It is used
automatically when `addons/mesh_shatterer/bin` contains a library for your
platform; otherwise the GDScript version runs. It works with the standard
Godot build (no .NET needed). Building on Windows needs git, CMake and Visual
Studio (C++ workload):

```powershell
native/build.ps1
```

This fetches godot-cpp and builds debug and release libraries into
`addons/mesh_shatterer/bin`. A running editor keeps the old library loaded:
restart it afterwards. `FractureData.use_native = false` switches to GDScript
for comparison. `.github/workflows/build.yml` builds Windows, Linux and macOS
libraries on GitHub.

## Tests

```powershell
tests/run_tests.ps1 -Godot "C:\Godot\godot.exe"
```

`tests/run_tests.gd` checks the geometry kernel, `tests/scene_tests.gd` runs
the demo level and checks the features together (impacts, explosions, rewind,
self-repair, save/load, navigation, damage types, dents, rebar, weak points,
load, weight, carrying).

## Layout

| Path | Purpose |
|---|---|
| `core/shatter_geometry.gd` | Triangle soup, mesh import/export, volume/centroid |
| `core/shatter_slicer.gd` | Plane clipping with capped cuts (supports holes) |
| `core/voronoi_fracture.gd` | Seed generation and Voronoi cells |
| `core/fracture_data.gd` | Baked fracture resource, partial breaking, support |
| `core/shatter_simplify.gd` | Merges flat regions to keep triangle counts low |
| `core/shatter_dent.gd` | Subdivision and dents |
| `core/shatter_rebar.gd` | Rod layout, damage and drawing |
| `core/shatter_save_state.gd` | Save resource |
| `nodes/shatterable_mesh_3d.gd` | The main node |
| `nodes/shatter_weak_point.gd`, `nodes/shatter_impact_source.gd` | Helper nodes |
| `nodes/shatter_effects.gd`, `nodes/shatter_debug_view.gd` | Particles, preview and support graph |
| `native/` | C++ kernel source |
| `demo/` | Test level with a first-person player |

## License

MIT, see `LICENSE`.
