@tool
@icon("res://addons/mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name ShatterableMesh3D
extends MeshInstance3D
## A mesh that can break into physics fragments.
##
## Bake the fracture in the editor (inspector button) for instant shattering,
## or let it be computed in the background when the node enters the tree.
## Call [method shatter] to break it, or let it break on hard impacts in
## [constant BODY_RIGID] mode. With [member restorable] on, [method restore]
## flies all pieces back and rebuilds the mesh.

signal shattered(fragments: Array[RigidBody3D])
## Emitted for every kind of damage, for effects and sound:
## [param kind] is &"shatter", &"partial" (a piece broke off), &"slice",
## &"blunt" (a blade too dull to cut, see [method strike]), &"collapse"
## (pieces lost their support), &"crack" (hit, not broken yet) or
## &"deflect" (the hit's damage type does no damage, e.g. bullets on steel)
## &"dent" (a [member deformable] mesh was pushed in), &"tear" (a piece tore
## out of a dented mesh) or &"overload" (too much weight, see [member max_load]).
## [param strength] is the impact speed (0 if unknown).
signal broke(kind: StringName, point: Vector3, strength: float, fragments: Array[RigidBody3D])
## Emitted when [method restore] has finished and the mesh is whole again.
signal restored

## Group that every restorable ShatterableMesh3D joins, for
## get_tree().call_group(ShatterableMesh3D.RESTORE_GROUP, "restore").
const RESTORE_GROUP := &"mesh_shatterer_restorable"
## Group of all ShatterableMesh3D nodes at runtime.
const ALL_GROUP := &"mesh_shatterer"

enum BodyMode {
	## Intact mesh gets a static trimesh collider. It never moves.
	BODY_STATIC,
	## Intact mesh is a dynamic RigidBody3D. If the parent already is a
	## RigidBody3D, that body is used; otherwise one is created around this node.
	BODY_RIGID,
	## No collision. Only [method shatter] from code breaks it.
	BODY_NONE,
}

enum ExplosionOrigin {
	## Fragments fly away from the point that was hit.
	ORIGIN_IMPACT_POINT,
	## Fragments fly away from the mesh centre (classic explosion).
	ORIGIN_MESH_CENTER,
	## Fragments fly away from (or, imploding, towards) the vertical line
	## through the mesh centre: a building-demolition collapse.
	ORIGIN_MESH_AXIS,
}

enum RestoreStyle {
	## Pieces fly straight back in [member restore_duration] seconds.
	RESTORE_FLY_BACK,
	## Time runs backwards: pieces retrace the exact path they flew, at the
	## same speed, and arrive in the order they broke off.
	RESTORE_REWIND,
}

enum PartialMode {
	## The mesh is pre-split into [member fragment_count] chunks; a hit
	## releases the chunks within [member break_radius]. Instant, no work at
	## hit time. Use a high fragment count (50-200) for walls.
	PARTIAL_CHUNKS,
	## The area around each hit is cut out exactly at hit time, in the
	## background. Round holes anywhere, but takes a moment per hit.
	PARTIAL_PRECISE,
}

enum DamageType {
	## Unspecified damage (always multiplier 1).
	DAMAGE_GENERIC,
	## Clubs, fists, a blade too dull to cut (see [method strike]).
	DAMAGE_BLUNT,
	## Blades and claws that don't cut through.
	DAMAGE_SHARP,
	## Bullets and arrows.
	DAMAGE_PIERCING,
	## Grenades and blasts ([method explode_at]).
	DAMAGE_EXPLOSIVE,
	## Crashes: falling pieces and thrown bodies ([method receive_impact]).
	DAMAGE_IMPACT,
}

enum Preset {
	## Your own settings.
	PRESET_CUSTOM,
	## Medium chunks, fairly even.
	PRESET_STONE,
	## Many sharp, uneven shards flying fast.
	PRESET_GLASS,
	## Long splinters along the local Y axis.
	PRESET_WOOD,
	## Wall that crumbles where it's hit (instant chunks, support check).
	PRESET_CONCRETE_WALL,
	## Few big, even pieces.
	PRESET_CERAMIC,
	## Hard to break: bullets glance off with sparks, clubs barely dent it,
	## explosions work. Very hard to cut; cuts glow.
	PRESET_METAL,
}

## Applies a set of matching settings. Change single values afterwards to fine-tune.
@export var preset := Preset.PRESET_CUSTOM:
	set(value):
		preset = value
		# Only when picked in the inspector, not when a scene loads (that
		# would overwrite values tuned after choosing the preset).
		if value != Preset.PRESET_CUSTOM and is_node_ready():
			_apply_preset(value)

@export_group("Fracture")
## Off: [method shatter] is ignored (the mesh can still be cut with
## [method slice] if sliceable). Used for fragments that may not break again.
@export var shatterable := true
## Off: [method slice] is ignored.
@export var sliceable := true
## Number of pieces (Voronoi seed points). The actual count can be lower
## for meshes that don't fill their bounding box.
@export_range(2, 256) var fragment_count := 16
## Randomly varies the piece count by up to this fraction (0.25 = +-25%).
@export_range(0.0, 1.0) var fragment_count_variance := 0.0
## 0 = purely random cuts with very uneven piece sizes,
## 1 = evenly distributed cuts with similar piece sizes.
@export_range(0.0, 1.0) var uniformity := 0.3
## Fixed seed for a repeatable fracture. 0 = different every time.
@export var random_seed := 0
## Stretches the pieces: values below 1 make them longer along that local
## axis (wood: Vector3(1, 0.25, 1) gives splinters along Y).
@export var fracture_grain := Vector3.ONE
## Material for the inner (broken) faces, e.g. a StandardMaterial3D with an
## albedo texture. Falls back to the first surface's material.
@export var interior_material: Material
## Scale of the planar UVs on the inner faces (higher = texture repeats more).
@export var interior_uv_scale := 1.0
## Baked result. Created by the "Bake Fracture" button.
@export var fracture_data: FractureData
## Compute the fracture in a background thread on ready if nothing is baked.
@export var precompute_on_ready := true

@export_group("Impact")
## Fracture freshly around the impact point instead of using baked data
## (slower, computed at the moment of [method shatter]).
@export var fracture_at_impact := false
## Share of seed points clustered around the impact when [member fracture_at_impact] is on.
@export_range(0.0, 1.0) var impact_bias := 0.6
## Radius of the impact cluster. 0 = a quarter of the mesh size.
@export var impact_radius := 0.0
## Partial breaking: only the part within this radius of the hit breaks off,
## the rest stays intact (and can be hit again). 0 = the whole mesh breaks.
@export var break_radius := 0.0
## How partial breaking works, see [enum PartialMode].
@export var partial_mode := PartialMode.PARTIAL_CHUNKS
## Partial breaking on a static mesh: parts that are no longer connected to
## the bottom of the mesh (its lowest point in the world) lose support and fall.
@export var support_check := true
## How far pieces may hang sideways (in pieces) from something that carries
## them from below. A lintel spans between two posts, but when one post is
## gone the part further than this from the other post falls. -1 = any
## connection to the ground holds (no limit).
@export var support_max_span := 2

@export_group("Intact Body")
@export var body_mode := BodyMode.BODY_STATIC
@export_flags_3d_physics var intact_collision_layer := 1
@export_flags_3d_physics var intact_collision_mask := 1
## Rigid mode: shatter automatically when hitting something faster than this
## (units per second, relative speed). 0 = never break on impact.
@export var break_impact_speed := 0.0
## Rigid mode: ignore impacts for this long after spawning (seconds), so
## falling fragments don't break instantly on their first bounce.
@export var impact_grace_time := 0.3

@export_group("Forces")
## Where the burst comes from.
@export var explosion_origin := ExplosionOrigin.ORIGIN_IMPACT_POINT
## Speed given to fragments away from the origin, in units per second.
## Negative values make an implosion: pieces are pulled towards the origin.
@export_range(-50.0, 50.0, 0.1, "or_greater", "or_less") var explosion_speed := 3.0
## 0 = every fragment gets the full speed. Otherwise the speed fades to zero
## at this distance from the explosion origin.
@export var explosion_falloff_radius := 0.0
## Implosion ([member explosion_speed] < 0): for this many seconds the pieces
## ignore gravity and each other and all fly into the centre at once,
## arriving together. 0 = they just get pulled and collide on the way.
@export_range(0.0, 3.0) var implosion_time := 0.45
## Implosion: speed with which the pieces burst outwards again after
## [member implosion_time] (implode, then explode). 0 = they collapse into a pile.
@export var implosion_rebound := 0.0
## Share of the projectile's velocity passed to the fragments (pass it via
## [method shatter]'s impact_velocity). 1 = fragments near the hit get the full
## projectile speed.
@export_range(0.0, 2.0) var impact_push := 0.3
## Distance from the hit over which [member impact_push] fades to zero.
@export var impact_push_radius := 1.0
## Random spin added to each fragment, in radians per second.
@export var random_spin := 3.0

@export_group("Fragments")
## Mass = volume * density (kg per cubic unit). Also used for the intact rigid body.
@export var density := 100.0
## Weight of the whole intact mesh in kg, instead of volume * density.
## Pieces always get their share by volume (a quarter of the volume weighs a
## quarter). 0 = use [member density].
@export var total_mass := 0.0
## Fragments use the collision layer and mask of the intact mesh instead of
## [member fragment_collision_layer] / [member fragment_collision_mask].
@export var fragments_inherit_layers := true
@export_flags_3d_physics var fragment_collision_layer := 1
@export_flags_3d_physics var fragment_collision_mask := 1
## Seconds until fragments are freed. 0 keeps them forever.
@export var fragment_lifetime := 0.0
## Free this node after shattering (otherwise it is only hidden).
## Ignored when [member restorable] is on.
@export var free_after_shatter := true

@export_group("Damage & Effects")
## Hits needed (see [method hit]) before the mesh breaks. Until then each hit
## leaves a crack. 1 = breaks on the first hit.
@export var hit_points := 1.0
## Bodies crashing into this mesh do damage: falling fragments, and any
## RigidBody3D with a [ShatterImpactSource] child (cars, thrown objects).
@export var impact_damage := true
## Impacts slower than this (relative speed, units per second) do nothing.
@export var min_impact_speed := 6.0
## Kinetic energy (0.5 * mass * speed²) of an impact that costs one hit point.
@export var impact_energy_per_hit_point := 2000.0
@export_subgroup("Damage Types")
## Damage multipliers per [enum DamageType]: 2 = twice as fragile, 0.25 =
## takes four times as many hits, 0 = immune (the hit only shows sparks).
@export_range(0.0, 5.0, 0.05, "or_greater") var blunt_multiplier := 1.0
@export_range(0.0, 5.0, 0.05, "or_greater") var sharp_multiplier := 1.0
@export_range(0.0, 5.0, 0.05, "or_greater") var piercing_multiplier := 1.0
@export_range(0.0, 5.0, 0.05, "or_greater") var explosive_multiplier := 1.0
@export_range(0.0, 5.0, 0.05, "or_greater") var impact_multiplier := 1.0
## Minimum strength per [enum DamageType], like [member cut_resistance] for
## blades: weaker hits glance off without damage (&"deflect"). The strength
## of a hit is its damage unless the caller passes its own (see [method hit]).
@export_range(0.0, 10.0, 0.1, "or_greater") var blunt_resistance := 0.0
@export_range(0.0, 10.0, 0.1, "or_greater") var sharp_resistance := 0.0
@export_range(0.0, 10.0, 0.1, "or_greater") var piercing_resistance := 0.0
@export_range(0.0, 10.0, 0.1, "or_greater") var explosive_resistance := 0.0
@export_range(0.0, 10.0, 0.1, "or_greater") var impact_resistance := 0.0
@export_subgroup("")
## Show crack decals where the mesh was hit but didn't break yet.
@export var show_cracks := true
@export var crack_size := 0.7
## Crack image (black lines on transparent). Empty = a generated one.
@export var crack_texture: Texture2D
## Built-in particles (no assets needed): dust, shards, splinters or sparks
## in the style of the material, sized by the kind of damage.
@export var effect_material := ShatterEffects.EffectMaterial.NONE
## Scene spawned where something breaks (e.g. your own particles), in
## addition to [member effect_material]. Freed after [member effect_lifetime] s.
@export var break_effect: PackedScene
## Sound played where something breaks. Use [member break_sounds] for variety.
@export var break_sound: AudioStream
@export_subgroup("Sounds")
## Every action plays a random sound from its list, if the list has any.
## Shatter and partial break (also collapse and tear when their own list is empty).
@export var break_sounds: Array[AudioStream] = []
## A hit only cracked the mesh.
@export var crack_sounds: Array[AudioStream] = []
## The mesh was cut.
@export var slice_sounds: Array[AudioStream] = []
## A blade too dull to cut hit it ([method strike]).
@export var blunt_sounds: Array[AudioStream] = []
## A hit glanced off (immune damage type or too weak for the resistance).
@export var deflect_sounds: Array[AudioStream] = []
## A [member deformable] mesh got a dent.
@export var dent_sounds: Array[AudioStream] = []
## A piece tore out of a dented mesh.
@export var tear_sounds: Array[AudioStream] = []
## Pieces fell off because they lost their support.
@export var collapse_sounds: Array[AudioStream] = []
## Too much weight on the mesh ([member max_load]); the break sound follows.
@export var overload_sounds: Array[AudioStream] = []
## [method restore] starts.
@export var restore_sounds: Array[AudioStream] = []
@export_subgroup("")
@export_range(-40.0, 12.0) var break_sound_volume_db := 0.0
## Random pitch change (0.15 = ±15 %) so repeated breaks don't sound the same.
@export_range(0.0, 0.5) var sound_pitch_variance := 0.12
@export var effect_lifetime := 4.0

@export_group("Deformation")
## Dents instead of cracks: hits push the surface in (metal doors, lockers,
## car bodies). Damage adds up per spot; at [member tear_damage] a piece tears
## out there. The mesh is subdivided automatically when the game starts, so a
## plain box works (no soft-body physics needed).
@export var deformable := false
## How far one hit point of damage pushes the surface in at the centre.
@export var dent_depth := 0.04
## Reach of one dent.
@export var dent_radius := 0.3
## Deepest a dent can get, in total.
@export var max_dent_depth := 0.15
## Damage that has to add up within [member dent_radius] before a piece
## tears out there. 0 = never tears.
@export var tear_damage := 6.0
## Size of the piece that tears out.
@export var tear_radius := 0.35
## Longest triangle edge after the automatic subdivision: smaller = rounder
## dents, more triangles.
@export var dent_resolution := 0.08
## Share of each dent that springs back (rubber, plastic, thin sheet metal).
## 0 = dents stay, 1 = they vanish completely.
@export_range(0.0, 1.0, 0.05) var dent_springback := 0.0
## Seconds the springing back takes.
@export var springback_time := 0.6
## Damage points per second that the dented spots recover. With this, a
## piece only tears out if the hits come fast enough. 0 = damage stays.
@export var dent_heal_rate := 0.0

@export_group("Reinforcement")
## Steel rods inside the mesh (reinforced concrete). They show in holes, and
## broken-off pieces that a rod runs through hang from it until the rod is
## cut (by damage nearby, explosions or a blade). Best with chunk walls.
@export var rebar := false
## Layout of the rods in the wall's plane.
@export var rebar_pattern := ShatterRebar.Pattern.PATTERN_GRID
## Distance between rods along the wall's length (x) and height (y).
@export var rebar_spacing := Vector2(0.35, 0.35)
## Shifts the pattern within the wall.
@export var rebar_offset := Vector2.ZERO
## Rod layers across the wall's thickness.
@export_range(1, 3) var rebar_layers := 1
@export var rebar_thickness := 0.025
## Damage a rod segment takes before it is cut (hits within the break radius count).
@export var rebar_strength := 3.0
## Broken-off pieces hang from rods running through them.
@export var rebar_hold_pieces := true
## How far a hanging piece can sag and slide on its rod.
@export var rebar_slack := 0.15
## Bare rods hold this many segments beyond the standing concrete; rods
## further out (or without any standing concrete) fall with their pieces.
@export_range(0, 10) var rebar_max_span := 2
## Rod material. Empty = dark rusty steel.
@export var rebar_material: Material

@export_group("Load")
## Weight (kg) this mesh can carry. Everything resting on top counts, also
## what is stacked on that (up to [member load_height]); characters count
## with their [code]ms_mass[/code] meta. Damage lowers the limit (with
## [member hit_points] > 1: by the share of hit points lost). Too much
## weight breaks the mesh. 0 = no limit.
@export var max_load := 0.0
## How high above the mesh stacked bodies still count.
@export var load_height := 3.0
## Seconds between load checks.
@export var load_check_interval := 0.25

@export_group("Fragment Budget")
## Upper limit for loose fragments of all ShatterableMesh3D nodes together.
## When exceeded, the oldest fragments shrink away. 0 = no limit.
@export var max_active_fragments := 400
## Fragments smaller than this volume (after scaling) shrink away after
## [member small_fragment_lifetime] seconds. 0 = keep small fragments.
@export var small_fragment_volume := 0.0005
@export var small_fragment_lifetime := 4.0
## Fragments that have been resting this long are frozen in place (much
## cheaper for physics; they can still be shot or cut). 0 = never freeze.
@export var freeze_after_rest := 2.0
## Duration of the shrink-away animation, in seconds.
@export var fade_out_time := 0.4
## Fragments farther from the camera than this are simplified: no shadow,
## frozen once they rest, and pieces smaller than [member lod_remove_volume]
## shrink away. Closer again: shadow and physics come back. 0 = off.
@export var lod_distance := 0.0
@export var lod_remove_volume := 0.002
## Fragments are not drawn beyond this distance (with a short fade). 0 = always.
@export var fragment_visibility_range := 0.0

@export_group("Slicing")
## Speed (units per second) that pushes the two halves of a cut apart.
@export var slice_separation := 0.6
## A static mesh cut so that both halves still stand on the ground (e.g. a
## vertical cut): true = both halves become rigid bodies and can topple,
## false = both stay static (the cut is then hardly visible).
@export var free_standing_halves := true
## How hard this mesh is to cut. A blade cuts it (see [method strike]) only
## if its sharpness is at least this value; a blunter blade hits it like a
## club instead (damage and a push, no cut). Rough scale: glass 1, wood 3,
## stone 6, metal 8, 0 = anything cuts it.
@export_range(0.0, 10.0, 0.5, "or_greater") var cut_resistance := 0.0
@export_subgroup("Cut Marks")
## Leave a mark along every cut: a dark line on the surface and on the fresh
## cut face, optionally glowing (hot metal, laser).
@export var cut_marks := false
## Colour (and opacity) of the mark.
@export var cut_mark_color := Color(0.12, 0.1, 0.09, 0.85)
## Width of the line the mark draws on the outside of the mesh.
@export var cut_mark_width := 0.04
## Glow right after the cut. Energy 0 = no glow.
@export var cut_glow_color := Color(1.0, 0.42, 0.08)
@export_range(0.0, 16.0, 0.1) var cut_glow_energy := 0.0
## Seconds until the glow has cooled down.
@export var cut_glow_time := 3.0
## Seconds until the mark disappears. 0 = it stays.
@export var cut_mark_lifetime := 0.0
## Mark texture (alpha = mark). Empty = a generated soft streak.
@export var cut_mark_texture: Texture2D
@export_subgroup("")

@export_group("Recursive Shattering")
## Fragments can be cut with [method slice] (independent of
## [member fragment_shatter_depth]).
@export var fragments_sliceable := true
## How many more times fragments can break again. 0 = fragments don't break again.
@export_range(0, 4) var fragment_shatter_depth := 0
## Piece count when a fragment breaks again.
@export_range(2, 64) var refracture_count := 5
## Fragments smaller than this volume (after scaling) don't break again.
@export var min_refracture_volume := 0.002

@export_group("Restore")
## Keep track of all pieces (also pieces of pieces) so [method restore] can
## fly them back and rebuild the mesh. The node is hidden, not freed, when it breaks.
@export var restorable := false
## How the pieces get back, see [enum RestoreStyle].
@export var restore_style := RestoreStyle.RESTORE_FLY_BACK
## Seconds the pieces take to fly back ([constant RESTORE_FLY_BACK]).
@export var restore_duration := 1.5
## Repairs itself this many seconds after the last damage (crack, break or
## cut). 0 = only when [method restore] is called.
@export var auto_restore_delay := 0.0
## [constant RESTORE_REWIND]: how many seconds of motion are recorded at most.
@export var rewind_max_time := 8.0
## [constant RESTORE_REWIND]: playback speed (1 = the same speed as the
## destruction, 2 = twice as fast).
@export var rewind_speed := 1.0

@export_group("Save & Load")
## Included in [method save_scene_state] / [ShatterSaveState] together with
## all its pieces. Off: this mesh is left as it is when a state is loaded.
@export var persist_state := true
## Storage for this mesh alone, used by [method save_state] and [method load_state].
@export var state_resource: ShatterSaveState
## Start in the condition stored in [member state_resource].
@export var load_state_on_ready := false

@export_group("Navigation")
## Rebake the navigation mesh after this mesh breaks, is cut or repaired, so
## agents can walk through new holes.
@export var update_navigation := true
## Region to rebake. Empty = the nearest NavigationRegion3D above this node.
@export_node_path("NavigationRegion3D") var navigation_region: NodePath
## Waits this long after a change before rebaking (changes in between are
## combined into one bake).
@export var navigation_rebake_delay := 0.3
## Resting debris of this mesh is an obstacle in the navigation mesh, so
## agents walk around rubble (and a hole full of rubble stays closed).
## Off: the navmesh ignores debris and agents walk through it.
@export var debris_blocks_navigation := false

@export_group("Reuse")
## Instances with the same mesh and fracture settings share computed results
## instead of each computing its own (and share the fragment meshes in memory).
@export var share_fracture := true
## With [member random_seed] 0: number of different fracture variants kept
## per mesh, picked at random so identical objects don't all break the same way.
@export_range(1, 8) var shared_variants := 3

@export_group("Preview & Debug")
## Editor: shows the fracture pieces pulled apart, plus the support graph.
@export var preview_fracture := false:
	set(value):
		preview_fracture = value
		_queue_preview()
## Editor preview: how far the pieces are pulled apart.
@export_range(0.0, 1.0) var preview_spread := 0.25:
	set(value):
		preview_spread = value
		_queue_preview()
## Shows which pieces hold which (lines), pieces on the ground (blue) and
## critical pieces that others rest on (red). In the editor preview, and at
## runtime for walls that break in chunks.
@export var show_support_graph := true:
	set(value):
		show_support_graph = value
		_queue_preview()
		_update_debug_view()
## Runtime: draw the support graph of the chunks in game (toggle with
## [method set_debug_view] or the demo's H key).
@export var debug_support_view := false:
	set(value):
		debug_support_view = value
		_update_debug_view()

@export_tool_button("Bake Fracture", "Edit") var _bake_button := bake
@export_tool_button("Clear Bake", "Remove") var _clear_button := clear_bake

const _OWNER_META := &"shatterable_mesh_3d"
## Collision hulls of loose pieces are shrunk by this factor (see _spawn_fragments).
const FRAGMENT_HULL_SCALE := 0.96
## Pre-split chunks are drawn this much larger than they are, so the
## sub-pixel gaps between neighbours don't show as hairline cracks.
const CHUNK_OVERLAP := 1.002

var _task_id := -1
var _pending_cells: Array[ShatterGeometry] = []
var _pending_prepared := {}
var _static_body: StaticBody3D
var _rigid_body: RigidBody3D
## True if this node created [member _rigid_body] (and owns it).
var _owns_rigid_body := false
var _prev_velocity := Vector3.ZERO
var _age := 0.0
var _is_shattered := false
var _share_key := ""
var _share_registered := false

# Partial breaking (precise) state.
var _partial_task := -1
var _partial_queue: Array = []
var _partial_hit: Array = []
var _partial_result := {}
## Geometry of the intact part, with surface ids of the original mesh.
var _base_geom: ShatterGeometry
## Active material per surface of the original mesh.
var _base_materials: Array[Material] = []

# Partial breaking (chunks) state.
var _chunk_data: FractureData
var _chunk_root: Node3D
var _chunk_nodes: Array = []
var _chunk_shapes: Array = []
## Per chunk: indices of chunks sharing a face with it.
var _chunk_neighbors: Array[PackedInt32Array] = []
## Per chunk: 1 if it touches the bottom of the mesh.
var _chunk_anchored := PackedByteArray()

# Restore state.
var _original_mesh: Mesh
var _original_overrides: Array = []
var _restore_root: ShatterableMesh3D
## Home transform of this node's body, in the restore root's frame.
var _home_local := Transform3D()
## [body, home transform in root frame] for every piece of this root.
var _restore_items: Array = []
var _restoring := false
var _saved_layers := Vector2i(-1, -1)

## Shared fracture results: key -> Array[FractureData].
static var _shared := {}
## Shared computations in flight: key -> int.
static var _shared_pending := {}


## Drops all shared fracture results (e.g. when changing levels).
static func clear_shared_cache() -> void:
	_shared.clear()
	_shared_pending.clear()


## Returns the ShatterableMesh3D behind a collider from a ray or contact,
## or null. Works for generated colliders, user-provided rigid bodies and
## a ShatterableMesh3D that is a child of the hit body.
static func find_from_collider(collider: Object) -> ShatterableMesh3D:
	if collider == null:
		return null
	if collider.has_meta(_OWNER_META):
		var o: Object = collider.get_meta(_OWNER_META)
		return o as ShatterableMesh3D if is_instance_valid(o) else null
	if collider is Node:
		for c in (collider as Node).get_children():
			if c is ShatterableMesh3D:
				return c
	return null


## The rigid body carrying this mesh in [constant BODY_RIGID] mode, else null.
func get_rigid_body() -> RigidBody3D:
	return _rigid_body


## True if the mesh has broken completely (it may be restorable).
func is_shattered() -> bool:
	return _is_shattered


## True while a precise partial break is being computed in the background.
func is_breaking() -> bool:
	return _partial_task >= 0


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	add_to_group(ALL_GROUP)
	if restorable:
		add_to_group(RESTORE_GROUP)
	if load_state_on_ready and state_resource != null and not state_resource.is_empty():
		load_state.call_deferred()
	if rebar and mesh != null:
		_init_rebar()
	if deformable and mesh != null:
		if _lazy_precompute:
			_dent_queue.append(self) # pieces: subdivide over the next frames
		else:
			_init_dent()
	if mesh != null:
		match body_mode:
			BodyMode.BODY_STATIC:
				_setup_static_body()
			BodyMode.BODY_RIGID:
				if get_parent() is RigidBody3D:
					_attach_rigid_body(get_parent())
				else:
					# The parent is busy adding us right now; reparent next idle frame.
					_setup_rigid_body.call_deferred()
	if _lazy_precompute:
		# Pieces: spread their background preparation over the next frames
		# instead of reading all their meshes in the frame they appear.
		_precompute_queue.append(self)
	else:
		_start_precompute()


## Fragments waiting for [method _start_precompute], one per physics frame.
static var _precompute_queue: Array = []
static var _precompute_frame := -1
var _lazy_precompute := false


## Deformable pieces (cut halves) waiting for their subdivision.
static var _dent_queue: Array = []


static func _drain_precompute_queue() -> void:
	var frame := Engine.get_physics_frames()
	if frame == _precompute_frame:
		return
	_precompute_frame = frame
	while not _dent_queue.is_empty():
		var d: Variant = _dent_queue.pop_front()
		if is_instance_valid(d) and (d as Node).is_inside_tree() and not (d as ShatterableMesh3D)._is_shattered 				and (d as ShatterableMesh3D)._dent == null:
			(d as ShatterableMesh3D)._init_dent()
			return
	while not _precompute_queue.is_empty():
		var n: Variant = _precompute_queue.pop_front()
		if is_instance_valid(n) and (n as Node).is_inside_tree() and not (n as ShatterableMesh3D)._is_shattered:
			(n as ShatterableMesh3D)._start_precompute()
			return


## Turns the finished background work into a FractureData (main thread).
func _data_from_pending() -> FractureData:
	var data := FractureData.from_prepared(_source_mesh(), _pending_prepared)
	if _pending_prepared.has("concave"):
		_concave_cache = 1 if _pending_prepared["concave"] else 0
	var parts: Array = _pending_prepared.get("parts", [])
	if parts.size() == data.get_fragment_count():
		data.collision_parts = parts
	_pending_cells = []
	_pending_prepared = {}
	return data


func _uses_prefracture() -> bool:
	return not deformable and not fracture_at_impact and (break_radius <= 0.0 or partial_mode == PartialMode.PARTIAL_CHUNKS)


func _start_precompute() -> void:
	if not shatterable or mesh == null or not _uses_prefracture() or _has_valid_data():
		return
	if share_fracture:
		_share_key = "%d|%d|%d|%.4f|%.4f|%.4f|%s" % [mesh.get_instance_id(), fragment_count,
				random_seed, fragment_count_variance, uniformity, interior_uv_scale, fracture_grain]
		var wanted := 1 if random_seed != 0 else shared_variants
		var have: int = (_shared.get(_share_key, []) as Array).size() + int(_shared_pending.get(_share_key, 0))
		if have >= wanted:
			return # Reuse a shared result at shatter time.
		_shared_pending[_share_key] = int(_shared_pending.get(_share_key, 0)) + 1
		_share_registered = true
	if precompute_on_ready:
		# Read the mesh here; only the pure geometry work runs on the worker.
		var geom := ShatterGeometry.from_mesh(mesh)
		var c := fragment_count
		var s := random_seed
		var uvs := interior_uv_scale
		var cv := fragment_count_variance
		var un := uniformity
		var grain := fracture_grain
		var known_concave := _concave_cache
		_task_id = WorkerThreadPool.add_task(func() -> void:
			var cells := FractureData.compute_cells_grained(geom, grain, c, s, uvs, Vector3.INF, 0.0, 0.0, cv, un)
			var prepared := FractureData.prepare_cells(cells)
			# Also the expensive collision work for concave meshes (torus, rock).
			var concave := known_concave == 1 or (known_concave < 0 and not geom.is_roughly_convex())
			prepared["concave"] = concave
			if concave:
				prepared["parts"] = FractureData.compound_hulls(cells)
			_pending_prepared = prepared
			_pending_cells = cells)


func _exit_tree() -> void:
	_join_task()
	if _partial_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_partial_task)
		_partial_task = -1


func _physics_process(delta: float) -> void:
	if not _precompute_queue.is_empty() or not _dent_queue.is_empty():
		_drain_precompute_queue()
	# Turn finished background work into meshes right away, so other
	# instances sharing this result can use it.
	if _task_id >= 0 and WorkerThreadPool.is_task_completed(_task_id):
		_join_task()
		if not _pending_cells.is_empty():
			fracture_data = _data_from_pending()
			_share_result(fracture_data)
	if _partial_task >= 0 and WorkerThreadPool.is_task_completed(_partial_task):
		_finish_partial()
	if _recording:
		_record(delta)
	if _dent != null:
		_update_dent(delta)
	if max_load > 0.0 and not _is_shattered and not _restoring and not Engine.is_editor_hint():
		_load_timer += delta
		if _load_timer >= load_check_interval:
			_load_timer = 0.0
			_check_load()
	if auto_restore_delay > 0.0 and restorable and _restore_root == null and not _restoring \
			and (_is_damaged() or _damage > 0.0) and _last_damage_time >= 0.0 \
			and Time.get_ticks_msec() / 1000.0 - _last_damage_time >= auto_restore_delay:
		restore()
	if _rigid_body == null:
		return
	_age += delta
	_prev_velocity = _rigid_body.linear_velocity


func _setup_static_body() -> void:
	_static_body = StaticBody3D.new()
	_static_body.name = "IntactCollision"
	_static_body.collision_layer = intact_collision_layer
	_static_body.collision_mask = intact_collision_mask
	_static_body.set_meta(_OWNER_META, self)
	var col := CollisionShape3D.new()
	col.shape = mesh.create_trimesh_shape()
	_static_body.add_child(col)
	add_child(_static_body)


func _scaled_hull(m: Mesh) -> ConvexPolygonShape3D:
	# Bodies stay unscaled, so the node's scale is baked into the points.
	var hull := m.create_convex_shape(true, false) as ConvexPolygonShape3D
	var scl := global_transform.basis.get_scale()
	var pts := hull.points
	for k in pts.size():
		pts[k] = pts[k] * scl
	hull.points = pts
	return hull


func _setup_rigid_body() -> void:
	if not is_inside_tree() or _is_shattered:
		return
	var gt := global_transform
	var scl := gt.basis.get_scale()
	var body := RigidBody3D.new()
	body.name = "%sBody" % name
	body.collision_layer = intact_collision_layer
	body.collision_mask = intact_collision_mask
	body.mass = maxf(0.01, get_total_mass())
	var col := CollisionShape3D.new()
	col.shape = _scaled_hull(mesh)
	body.add_child(col)

	get_parent().add_child(body)
	body.global_transform = Transform3D(Basis(gt.basis.get_rotation_quaternion()), gt.origin)
	reparent(body, false)
	transform = Transform3D(Basis.from_scale(scl), Vector3.ZERO)
	_owns_rigid_body = true
	_attach_rigid_body(body)


func _attach_rigid_body(body: RigidBody3D) -> void:
	_rigid_body = body
	if total_mass > 0.0:
		body.mass = total_mass
	body.set_meta(_OWNER_META, self)
	if break_impact_speed > 0.0 or impact_damage:
		body.contact_monitor = true
		body.max_contacts_reported = maxi(body.max_contacts_reported, 4)
		body.body_entered.connect(_on_body_entered)


func _on_body_entered(other: Node) -> void:
	if _is_shattered or _restoring or _age < impact_grace_time:
		return
	var other_velocity := Vector3.ZERO
	if other is RigidBody3D:
		other_velocity = (other as RigidBody3D).linear_velocity
	var speed := (_prev_velocity - other_velocity).length()
	if break_impact_speed > 0.0 and speed >= break_impact_speed:
		# Contact position isn't available here; the body centre is close enough.
		shatter.call_deferred(_rigid_body.global_position - _prev_velocity.normalized() * 0.1)
	elif impact_damage and not (other is RigidBody3D and ShatterableMesh3D.find_from_collider(other) == null 			and (other as Node).get_node_or_null("ShatterImpactSource") != null):
		# Bodies with their own ShatterImpactSource report the hit themselves.
		var m := (other as RigidBody3D).mass if other is RigidBody3D else _rigid_body.mass
		receive_impact.call_deferred(_rigid_body.global_position, _prev_velocity - other_velocity, m)


## Computes the fracture now and stores it in [member fracture_data].
func bake() -> void:
	if mesh == null:
		push_warning("ShatterableMesh3D: no mesh to bake.")
		return
	var t0 := Time.get_ticks_msec()
	var data := _build(Vector3.INF)
	print("ShatterableMesh3D: baked %d fragments in %d ms." % [
			data.get_fragment_count(), Time.get_ticks_msec() - t0])
	_set_fracture_data_undoable(data, "Bake Fracture")


func clear_bake() -> void:
	_set_fracture_data_undoable(null, "Clear Bake")


## In the editor the change goes through the undo history (Ctrl+Z).
func _set_fracture_data_undoable(data: FractureData, action: String) -> void:
	var ur: Object = null
	if Engine.is_editor_hint() and Engine.has_singleton(&"EditorInterface"):
		ur = Engine.get_singleton(&"EditorInterface").call(&"get_editor_undo_redo")
	if ur == null:
		fracture_data = data
		notify_property_list_changed()
		return
	ur.call(&"create_action", action, UndoRedo.MERGE_DISABLE, self)
	ur.call(&"add_do_property", self, &"fracture_data", data)
	ur.call(&"add_undo_property", self, &"fracture_data", fracture_data)
	ur.call(&"add_do_method", self, &"notify_property_list_changed")
	ur.call(&"add_undo_method", self, &"notify_property_list_changed")
	ur.call(&"add_do_method", self, &"_queue_preview")
	ur.call(&"add_undo_method", self, &"_queue_preview")
	ur.call(&"commit_action")


#region Shattering

## Breaks the mesh into rigid bodies, added next to this node (or next to its
## rigid body). [param impact_point] is in global space. [param impact_velocity]
## is the velocity of whatever hit it (see [member impact_push]).
## With [member break_radius] > 0 only the area around the hit breaks off. In
## [constant PARTIAL_PRECISE] mode that is computed in the background, so this
## returns an empty array and the fragments arrive with [signal shattered].
func shatter(impact_point: Variant = null, impact_velocity := Vector3.ZERO) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if not shatterable or _is_shattered or _restoring or _source_mesh() == null or not is_inside_tree():
		return bodies
	var gt := global_transform
	var impact_global: Vector3 = gt.origin if impact_point == null else impact_point

	if break_radius > 0.0:
		if partial_mode == PartialMode.PARTIAL_CHUNKS:
			return _break_chunks(impact_global, impact_velocity)
		_partial_queue.append([impact_global, impact_velocity])
		if _partial_task < 0:
			_start_partial()
		return bodies

	var data := _get_data(gt.affine_inverse() * impact_global)
	if data == null or data.get_fragment_count() == 0:
		return bodies
	_remember_original()
	bodies = _spawn_fragments(data, impact_global, impact_velocity)
	_finish_shattered()
	_emit_break(&"shatter", impact_global, impact_velocity.length(), bodies)
	return bodies


## Marks the mesh as fully broken: frees it, or hides it if restorable.
func _finish_shattered() -> void:
	_is_shattered = true
	if restorable and _restore_root == null:
		_set_intact_enabled(false)
		return
	if _static_body != null:
		_static_body.queue_free()
		_static_body = null
	if _rigid_body != null and (free_after_shatter or _owns_rigid_body):
		# Freeing the body also frees this node.
		_rigid_body.queue_free()
	elif free_after_shatter:
		queue_free()
	else:
		hide()


## Shows/hides the intact mesh and turns its collision on/off.
func _set_intact_enabled(enabled: bool) -> void:
	visible = enabled
	var body: CollisionObject3D = _static_body
	if body == null and _owns_rigid_body:
		body = _rigid_body
	if body == null:
		return
	if not enabled:
		if _saved_layers.x < 0:
			_saved_layers = Vector2i(body.collision_layer, body.collision_mask)
		body.collision_layer = 0
		body.collision_mask = 0
		if body is RigidBody3D:
			(body as RigidBody3D).freeze = true
	else:
		if _saved_layers.x >= 0:
			body.collision_layer = _saved_layers.x
			body.collision_mask = _saved_layers.y
			_saved_layers = Vector2i(-1, -1)
		if body is RigidBody3D:
			(body as RigidBody3D).freeze = false


func _remember_original() -> void:
	if _original_mesh != null:
		return
	_original_mesh = mesh
	_original_overrides.clear()
	_base_materials.clear()
	for s in mesh.get_surface_count():
		_original_overrides.append(get_surface_override_material(s))
		_base_materials.append(get_active_material(s))


## The undamaged mesh (the current one may have holes or be hidden).
func _source_mesh() -> Mesh:
	return _original_mesh if _original_mesh != null else mesh


func _material_for_source(s: int) -> Material:
	if not _base_materials.is_empty():
		return _base_materials[s] if s < _base_materials.size() else null
	return get_active_material(s)


func _local_break_radius() -> float:
	var scl := global_transform.basis.get_scale()
	return break_radius / maxf(0.001, minf(scl.x, minf(scl.y, scl.z)))

#endregion


#region Partial breaking: chunks

func _break_chunks(impact_global: Vector3, impact_velocity: Vector3) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if _chunk_data == null:
		var data := _get_data(Vector3.INF)
		if data == null or data.get_fragment_count() == 0:
			return bodies
		_activate_chunks(data)
	var local := global_transform.affine_inverse() * impact_global
	var radius := _local_break_radius()
	var picked: Array[int] = []
	var nearest := -1
	var nearest_d := INF
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] == null:
			continue
		var d := _chunk_data.offsets[i].distance_to(local)
		if d <= radius:
			picked.append(i)
		if d < nearest_d:
			nearest_d = d
			nearest = i
	if picked.is_empty() and nearest >= 0:
		picked.append(nearest)
	if picked.is_empty():
		return bodies

	bodies = _spawn_fragments(_release_chunks(picked), impact_global, impact_velocity)
	_update_debug_view.call_deferred()
	var loose_bodies: Array[RigidBody3D] = []
	if _uses_support():
		var loose := _unsupported_chunks()
		if not loose.is_empty():
			# No burst: these just lost their support and drop.
			loose_bodies = _spawn_fragments(_release_chunks(loose), impact_global, Vector3.ZERO, false)
	if not _chunk_nodes.any(func(n: Variant) -> bool: return n != null):
		_finish_shattered()
	if _rebar != null:
		_update_rebar_support.call_deferred()
	_emit_break(&"partial", impact_global, impact_velocity.length(), bodies)
	if not loose_bodies.is_empty():
		_emit_break(&"collapse", impact_global, 0.0, loose_bodies)
	bodies.append_array(loose_bodies)
	return bodies


## Local direction whose dot product with a local point gives its world height
## (plus a constant). Works for rotated and scaled meshes.
func _height_axis() -> Vector3:
	var b := global_transform.basis
	return Vector3(b.x.y, b.y.y, b.z.y)


## Lowest world height of the intact mesh, measured with _height_axis().
func _anchor_height() -> float:
	var box := _source_mesh().get_aabb()
	var axis := _height_axis()
	var low := INF
	for k in 8:
		low = minf(low, axis.dot(box.get_endpoint(k)))
	return low


func _support_tolerance() -> float:
	return maxf(1e-4, (global_transform.basis * _source_mesh().get_aabb().size).length() * 1e-3)


func _uses_support() -> bool:
	return support_check and body_mode == BodyMode.BODY_STATIC


## Removes the given chunks from the intact mesh and returns their data.
func _release_chunks(indices: Array[int]) -> FractureData:
	var sub := FractureData.new()
	for i in indices:
		sub.meshes.append(_chunk_data.meshes[i])
		sub.offsets.append(_chunk_data.offsets[i])
		sub.volumes.append(_chunk_data.volumes[i])
		sub.hulls.append(_chunk_data.hulls[i])
		sub.surface_maps.append(_chunk_data.surface_maps[i])
		(_chunk_nodes[i] as Node).queue_free()
		_chunk_nodes[i] = null
		if _chunk_shapes[i] != null:
			(_chunk_shapes[i] as Node).queue_free()
			_chunk_shapes[i] = null
	return sub


## Chunks still in place that aren't carried: no chain to an anchored chunk,
## or (with [member support_max_span]) more sideways steps away from a
## carrying chunk than allowed. Moving up onto a neighbour that rests on the
## current chunk is free; sideways or downward moves cost one step.
func _unsupported_chunks() -> Array[int]:
	var n := _chunk_nodes.size()
	var cost := PackedInt32Array()
	cost.resize(n)
	cost.fill(1 << 30)
	var axis := _height_axis()
	var limit := support_max_span if support_max_span >= 0 else (1 << 29)
	var front: Array[int] = []
	var back: Array[int] = []
	var any_anchor := false
	for i in n:
		if _chunk_nodes[i] != null and _chunk_anchored[i] == 1:
			cost[i] = 0
			front.append(i)
			any_anchor = true
	if not any_anchor:
		return [] # Nothing touches the ground any more: leave it to the caller.
	var tol := _support_tolerance()
	# 0-1 breadth-first search over the support graph.
	while not front.is_empty() or not back.is_empty():
		var c: int = front.pop_back() if not front.is_empty() else back.pop_front()
		var hc := axis.dot(_chunk_data.offsets[c])
		for nb in _chunk_neighbors[c]:
			if _chunk_nodes[nb] == null:
				continue
			# Resting on top of the current chunk = carried from below.
			var step := 0 if axis.dot(_chunk_data.offsets[nb]) > hc + tol * 20.0 else 1
			var nc := cost[c] + step
			if nc < cost[nb] and nc <= limit:
				cost[nb] = nc
				if step == 0:
					front.append(nb)
				else:
					back.append(nb)
	var loose: Array[int] = []
	for i in n:
		if _chunk_nodes[i] != null and cost[i] > limit:
			loose.append(i)
	return loose


## Face neighbours and anchors (chunks touching the ground) for the chunks.
func _build_chunk_graph(data: FractureData) -> void:
	_plane_cache.clear()
	var graph := FractureData.support_graph(data, _height_axis(), _anchor_height(), _support_tolerance())
	_chunk_neighbors = graph["neighbors"]
	_chunk_anchored = graph["anchored"]


## Replaces the single mesh by one MeshInstance3D (and collision shape) per
## pre-fractured piece, so pieces can be released one by one.
func _activate_chunks(data: FractureData) -> void:
	_remember_original()
	_chunk_data = data
	_chunk_root = Node3D.new()
	_chunk_root.name = "Chunks"
	add_child(_chunk_root)
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var holder: CollisionObject3D = _static_body
	if holder == null and _owns_rigid_body:
		holder = _rigid_body
	if holder != null:
		for c in holder.get_children():
			if c is CollisionShape3D:
				c.queue_free()
	var scale_basis := Basis.from_scale(global_transform.basis.get_scale())
	_chunk_nodes.clear()
	_chunk_shapes.clear()
	for i in data.get_fragment_count():
		var mi := MeshInstance3D.new()
		mi.mesh = data.meshes[i]
		mi.position = data.offsets[i]
		mi.scale = Vector3.ONE * CHUNK_OVERLAP
		mi.cast_shadow = cast_shadow
		mi.layers = layers
		var smap: PackedInt32Array = data.surface_maps[i]
		for s in smap.size():
			mi.set_surface_override_material(s, interior if smap[s] < 0 else _material_for_source(smap[s]))
		_chunk_root.add_child(mi)
		_chunk_nodes.append(mi)
		var col: CollisionShape3D = null
		if holder != null:
			col = CollisionShape3D.new()
			var shape := ConvexPolygonShape3D.new()
			if holder == _static_body:
				# The static body is our child, so it already has our scale.
				shape.points = data.hulls[i]
				col.position = data.offsets[i]
			else:
				var pts: PackedVector3Array = data.hulls[i].duplicate()
				for k in pts.size():
					pts[k] = scale_basis * pts[k]
				shape.points = pts
				col.position = scale_basis * data.offsets[i]
			col.shape = shape
			holder.add_child(col)
		_chunk_shapes.append(col)
	_build_chunk_graph(data)
	mesh = null
	_update_debug_view()

#endregion


#region Partial breaking: precise

func _start_partial() -> void:
	var hit: Array = _partial_queue.pop_front()
	var gt := global_transform
	var impact_local := gt.affine_inverse() * (hit[0] as Vector3)
	_sync_dent_geom()
	if _base_geom == null:
		_remember_original()
		_base_geom = ShatterGeometry.from_mesh(mesh)
	var geom := _base_geom
	var local_radius := _local_break_radius()
	if hit.size() > 2: # a tear (deformation): its own radius
		var scl := gt.basis.get_scale()
		local_radius = float(hit[2]) / maxf(0.001, minf(scl.x, minf(scl.y, scl.z)))
	var count := fragment_count
	var seed_value := random_seed
	var uvs := interior_uv_scale
	var anchor_y := _anchor_height() if _uses_support() else NAN
	var axis := _height_axis()
	_partial_hit = hit
	var simplify := not deformable
	_partial_task = WorkerThreadPool.add_task(func() -> void:
		var res := FractureData.compute_partial(geom, impact_local, local_radius, count, seed_value, uvs,
				anchor_y, axis, simplify)
		var cells: Array[ShatterGeometry] = res["cells"]
		res["prepared"] = FractureData.prepare_cells(cells)
		_partial_result = res)


func _finish_partial() -> void:
	WorkerThreadPool.wait_for_task_completion(_partial_task)
	_partial_task = -1
	var res := _partial_result
	_partial_result = {}
	if not is_inside_tree() or _is_shattered or _restoring:
		return
	var cells: Array[ShatterGeometry] = res.get("cells", [] as Array[ShatterGeometry])
	var remaining: ShatterGeometry = res.get("remaining")
	var bodies: Array[RigidBody3D] = []
	if not cells.is_empty():
		var data := FractureData.from_prepared(_source_mesh(), res["prepared"])
		bodies = _spawn_fragments(data, _partial_hit[0], _partial_hit[1])
	if remaining == null:
		_finish_shattered()
	elif not cells.is_empty():
		_base_geom = remaining
		_apply_remaining(remaining)
	_emit_break(&"tear" if _partial_hit.size() > 2 else &"partial", _partial_hit[0], (_partial_hit[1] as Vector3).length(), bodies)
	if not _is_shattered and not _partial_queue.is_empty():
		_start_partial()


## Replaces this mesh with what stayed intact after a partial break.
func _apply_remaining(remaining: ShatterGeometry) -> void:
	var interior := interior_material if interior_material != null else _material_for_source(0)
	if deformable and _dent != null:
		# Keep denting what is left (subdivided again where the cut made big faces).
		_dent.build(remaining, _local_dent_resolution())
		_dent_dirty = false
		_show_dent_mesh(true)
		return
	var smap := remaining.get_output_surface_map()
	mesh = remaining.to_array_mesh()
	for s in smap.size():
		set_surface_override_material(s, interior if smap[s] < 0 else _material_for_source(smap[s]))
	if _static_body != null:
		var col := _static_body.get_child(0) as CollisionShape3D
		col.shape = mesh.create_trimesh_shape()
	elif _owns_rigid_body and _rigid_body != null:
		for c in _rigid_body.get_children():
			if c is CollisionShape3D:
				(c as CollisionShape3D).shape = _scaled_hull(mesh)
				break

#endregion


#region Slicing

## Cuts the mesh in two along [param plane] (global space), like a blade.
## Static meshes with [member support_check] keep the half that still stands
## on the ground and drop the rest; otherwise both halves become rigid bodies.
## Halves keep all settings: they can be cut, shattered and restored again.
## [param push_velocity] is added to the pieces that come loose (e.g. the
## blade's swing direction), so a cut-off top slides off instead of resting.
## Returns the new rigid bodies.
func slice(plane: Plane, push_velocity := Vector3.ZERO) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if not sliceable or _is_shattered or _restoring or _source_mesh() == null or not is_inside_tree():
		return bodies
	var local_plane := global_transform.affine_inverse() * plane
	if _chunk_data != null:
		return _slice_chunks(local_plane, plane, push_velocity)
	if _partial_task >= 0:
		_finish_partial() # apply a pending precise break first
		if _is_shattered:
			return bodies
	_remember_original()
	_sync_dent_geom()
	var geom := _base_geom if _base_geom != null else ShatterGeometry.from_mesh(_source_mesh())
	var halves := FractureData.slice_geometry(geom, local_plane, interior_uv_scale)
	if halves[0] == null or halves[1] == null:
		return bodies # The blade missed.
	var mark_box := global_transform * geom.get_aabb()
	if _rebar != null:
		_on_rebar_cut(_rebar.cut_by_plane(local_plane))

	var stay: ShatterGeometry = null
	var fall: Array[ShatterGeometry] = []
	var grounded_halves := 0
	if _uses_support():
		var anchor := _anchor_height()
		var axis := _height_axis()
		var tol := _support_tolerance()
		for h: ShatterGeometry in halves:
			if FractureData.lowest_height(h, axis) <= anchor + tol:
				grounded_halves += 1
	if _uses_support() and not (free_standing_halves and grounded_halves == 2):
		var parts: Array[ShatterGeometry] = []
		for h: ShatterGeometry in halves:
			parts.append_array(FractureData.split_components(h))
		stay = FractureData._pick_supported(parts, fall, _anchor_height(), _height_axis())
	else:
		# Both halves stand on their own (or nothing is static): free them.
		for h: ShatterGeometry in halves:
			fall.append_array(FractureData.split_components(h))

	if not fall.is_empty():
		var data := FractureData.from_cells(_source_mesh(), fall)
		bodies = _spawn_fragments(data, global_transform.origin, Vector3.ZERO, false, true, plane)
		for b in bodies:
			b.linear_velocity += push_velocity
	if stay == null:
		_finish_shattered()
	else:
		stay.weld()
		_base_geom = stay
		_apply_remaining(stay)
		fracture_data = null
	_add_cut_marks(plane, bodies, mark_box)
	_emit_break(&"slice", plane.project(global_transform.origin), push_velocity.length(), bodies)
	return bodies


## A blade hits the mesh: [param plane] is the blade's cutting plane (global),
## [param point] where it hits, [param sharpness] how sharp it is. If the blade
## is at least as sharp as [member cut_resistance], the mesh is cut
## ([method slice]); otherwise it is a blunt blow: [param blunt_damage] hit
## points and a push with [param push_velocity], like a club.
## Returns the new rigid bodies (cut halves or fragments).
func strike(plane: Plane, point: Vector3, sharpness: float, push_velocity := Vector3.ZERO,
		blunt_damage := 1.0) -> Array[RigidBody3D]:
	if sharpness >= cut_resistance:
		if sliceable:
			return slice(plane, push_velocity)
		# Sharp enough, but this mesh can't be cut: a sharp hit.
		return hit(point, push_velocity, blunt_damage, DamageType.DAMAGE_SHARP)
	# Blunt blow: knock loose rigid bodies around and do damage.
	if _rigid_body != null and not _rigid_body.freeze:
		_rigid_body.apply_impulse(push_velocity * _rigid_body.mass * 0.5, point - _rigid_body.global_position)
	var made := hit(point, push_velocity, blunt_damage, DamageType.DAMAGE_BLUNT)
	if damage_multiplier(DamageType.DAMAGE_BLUNT) > 0.0 and blunt_damage >= blunt_resistance:
		_emit_break(&"blunt", point, push_velocity.length(), made)
	return made


## Chunk mode: cuts every chunk the plane passes through. The halves become
## new chunks, then the support check drops whatever lost its hold.
func _slice_chunks(local_plane: Plane, global_plane: Plane, push_velocity: Vector3) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if _rebar != null:
		_on_rebar_cut(_rebar.cut_by_plane(local_plane))
		_update_rebar_support.call_deferred()
	var crossed: Array[int] = []
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] == null:
			continue
		var dmin := INF
		var dmax := -INF
		for p in _chunk_data.hulls[i]:
			var d := local_plane.distance_to(p + _chunk_data.offsets[i])
			dmin = minf(dmin, d)
			dmax = maxf(dmax, d)
		if dmin < -1e-4 and dmax > 1e-4:
			crossed.append(i)
	if crossed.is_empty():
		return bodies
	_own_chunk_data()
	var new_chunks: Array[int] = []
	var siblings := {}
	for i in crossed:
		var geom := _chunk_geometry(i)
		var halves := FractureData.slice_geometry(geom, local_plane, interior_uv_scale)
		_release_chunk_silently(i)
		var made: Array[int] = []
		for h in halves:
			if h != null and h.get_volume() > 1e-9:
				made.append(_add_chunk(h))
		if made.size() == 2:
			siblings[Vector2i(made[0], made[1])] = true
		new_chunks.append_array(made)
	_link_new_chunks(new_chunks, siblings, local_plane)
	_update_debug_view.call_deferred()
	if _uses_support():
		var loose := _unsupported_chunks()
		if not loose.is_empty():
			bodies = _spawn_fragments(_release_chunks(loose), global_transform.origin, Vector3.ZERO,
					false, false, global_plane)
			for b in bodies:
				b.linear_velocity += push_velocity
	if not _chunk_nodes.any(func(n: Variant) -> bool: return n != null):
		_finish_shattered()
	_add_cut_marks(global_plane, bodies, global_transform * _source_mesh().get_aabb())
	_emit_break(&"slice", global_plane.project(global_transform.origin), push_velocity.length(), bodies)
	return bodies


## Chunk data may be shared with other instances: copy before changing it.
func _own_chunk_data() -> void:
	if _chunk_data.has_meta(&"owned"):
		return
	var d := FractureData.new()
	d.meshes = _chunk_data.meshes.duplicate()
	d.offsets = _chunk_data.offsets.duplicate()
	d.volumes = _chunk_data.volumes.duplicate()
	d.hulls = _chunk_data.hulls.duplicate()
	d.surface_maps = _chunk_data.surface_maps.duplicate()
	d.source_mesh = _chunk_data.source_mesh
	d.set_meta(&"owned", true)
	_chunk_data = d


## Chunk i as geometry in this node's local space, with original surface ids.
func _chunk_geometry(i: int) -> ShatterGeometry:
	var g := ShatterGeometry.from_mesh(_chunk_data.meshes[i])
	var smap: PackedInt32Array = _chunk_data.surface_maps[i]
	var interior := _source_mesh().get_surface_count()
	for t in g.triangle_count():
		var s := g.surfaces[t]
		g.surfaces[t] = interior if s >= smap.size() or smap[s] < 0 else smap[s]
	g.interior_surface = interior
	return g.translated(_chunk_data.offsets[i])


func _release_chunk_silently(i: int) -> void:
	(_chunk_nodes[i] as Node).queue_free()
	_chunk_nodes[i] = null
	if _chunk_shapes[i] != null:
		(_chunk_shapes[i] as Node).queue_free()
		_chunk_shapes[i] = null


## Adds a new chunk (geometry in local space) with mesh, collision and graph slot.
func _add_chunk(g: ShatterGeometry) -> int:
	var one := FractureData.from_cells(_source_mesh(), [g] as Array[ShatterGeometry])
	var i := _chunk_nodes.size()
	_chunk_data.meshes.append(one.meshes[0])
	_chunk_data.offsets.append(one.offsets[0])
	_chunk_data.volumes.append(one.volumes[0])
	_chunk_data.hulls.append(one.hulls[0])
	_chunk_data.surface_maps.append(one.surface_maps[0])
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var mi := MeshInstance3D.new()
	mi.mesh = one.meshes[0]
	mi.position = one.offsets[0]
	mi.scale = Vector3.ONE * CHUNK_OVERLAP
	mi.cast_shadow = cast_shadow
	mi.layers = layers
	var smap: PackedInt32Array = one.surface_maps[0]
	for s in smap.size():
		mi.set_surface_override_material(s, interior if smap[s] < 0 else _material_for_source(smap[s]))
	_chunk_root.add_child(mi)
	_chunk_nodes.append(mi)
	var col: CollisionShape3D = null
	if _static_body != null:
		col = CollisionShape3D.new()
		var shape := ConvexPolygonShape3D.new()
		shape.points = one.hulls[0]
		col.position = one.offsets[0]
		col.shape = shape
		_static_body.add_child(col)
	_chunk_shapes.append(col)
	_chunk_neighbors.append(PackedInt32Array())
	var bottom := _anchor_height()
	var axis := _height_axis()
	var tol := _support_tolerance()
	var low := INF
	for p in one.hulls[0]:
		low = minf(low, axis.dot(p + one.offsets[0]))
	_chunk_anchored.append(1 if low <= bottom + tol else 0)
	return i


## Connects new chunks to touching chunks (they share part of a face).
## Contact inside the cut plane doesn't count: the blade separated those.
func _link_new_chunks(new_chunks: Array[int], siblings: Dictionary, cut: Plane) -> void:
	var tol := maxf(1e-5, _source_mesh().get_aabb().size.length() * 2e-5)
	for a in new_chunks:
		var box_a := _chunk_box(a).grow(tol)
		for b in _chunk_nodes.size():
			if b == a or _chunk_nodes[b] == null:
				continue
			if siblings.has(Vector2i(mini(a, b), maxi(a, b))):
				continue
			if _chunk_neighbors[a].has(b):
				continue
			if not box_a.intersects(_chunk_box(b)):
				continue
			if _touching(a, b, tol, cut) or _touching(b, a, tol, cut):
				_chunk_neighbors[a].append(b)
				_chunk_neighbors[b].append(a)


func _chunk_box(i: int) -> AABB:
	var pts: PackedVector3Array = _chunk_data.hulls[i]
	var box := AABB(pts[0] + _chunk_data.offsets[i], Vector3.ZERO)
	for p in pts:
		box = box.expand(p + _chunk_data.offsets[i])
	return box


## True if chunk a touches the surface of chunk b over an area (at least
## three of a's corners on b's surface, not all on one line).
func _touching(a: int, b: int, tol: float, cut: Plane) -> bool:
	var planes := _chunk_planes(b)
	var on := PackedVector3Array()
	for p in _chunk_data.hulls[a]:
		var q: Vector3 = p + _chunk_data.offsets[a]
		if absf(cut.distance_to(q)) <= tol * 10.0:
			continue
		var worst := -INF
		for pl: Plane in planes:
			worst = maxf(worst, pl.distance_to(q))
			if worst > tol:
				break
		if worst <= tol and worst >= -tol:
			on.append(q)
	return _spans_area(on, tol)


## True if the points don't all lie on one line (they share a face, not an edge).
static func _spans_area(pts: PackedVector3Array, tol: float) -> bool:
	if pts.size() < 3:
		return false
	var a := pts[0]
	var b := a
	for p in pts:
		if p.distance_to(a) > b.distance_to(a):
			b = p
	var ab := b - a
	if ab.length() <= tol:
		return false
	for p in pts:
		if ab.cross(p - a).length() / ab.length() > tol * 4.0:
			return true
	return false


var _plane_cache := {}


## Face planes of a (convex) chunk, in this node's local space.
func _chunk_planes(i: int) -> Array:
	if _plane_cache.has(i):
		return _plane_cache[i]
	var g := ShatterGeometry.from_mesh(_chunk_data.meshes[i]).translated(_chunk_data.offsets[i])
	var planes: Array = []
	for t in g.triangle_count():
		var a := g.positions[t * 3]
		var n := (g.positions[t * 3 + 1] - a).cross(g.positions[t * 3 + 2] - a)
		if n.length_squared() < 1e-12:
			continue
		var pl := Plane((n * g.winding_sign).normalized(), a)
		var dup := false
		for o: Plane in planes:
			if o.normal.dot(pl.normal) > 0.9999 and absf(o.d - pl.d) < 1e-4:
				dup = true
				break
		if not dup:
			planes.append(pl)
	_plane_cache[i] = planes
	return planes

#endregion


#region Fragments

## Creates one RigidBody3D per fragment and gives it its velocity.
## [param with_burst] false: pieces only drop (lost support, or cut).
## [param whole_copies] true: pieces are new whole objects (cut halves) that
## keep all settings, so they can break and be cut again.
## [param slice_plane] (global): halves are pushed apart along it.
func _spawn_fragments(data: FractureData, impact_global: Vector3, impact_velocity: Vector3, with_burst := true,
		whole_copies := false, slice_plane: Variant = null) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	var gt := global_transform
	var explosion_center := impact_global
	if explosion_origin != ExplosionOrigin.ORIGIN_IMPACT_POINT:
		explosion_center = gt * _source_mesh().get_aabb().get_center()
	var imploding := with_burst and explosion_speed < 0.0 and implosion_time > 0.0

	var parent := _rigid_body.get_parent() if _rigid_body != null else get_parent()
	var base_velocity := Vector3.ZERO
	var base_spin := Vector3.ZERO
	var body_origin := gt.origin
	if _rigid_body != null:
		base_velocity = _rigid_body.linear_velocity
		base_spin = _rigid_body.angular_velocity
		body_origin = _rigid_body.global_position

	var rot := Basis(gt.basis.get_rotation_quaternion())
	var scl := gt.basis.get_scale()
	var scale_basis := Basis.from_scale(scl)
	var volume_scale := absf(scl.x * scl.y * scl.z)
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var root := _restore_owner()
	if root != null and root != self and root.restore_style == RestoreStyle.RESTORE_REWIND 			and _rigid_body != null and root._track_of.has(_rigid_body.get_instance_id()):
		var own: RewindTrack = root._track_of[_rigid_body.get_instance_id()]
		if own.ghost_mesh == null:
			own.ghost_mesh = mesh
			own.ghost_materials.clear()
			for k in mesh.get_surface_count():
				own.ghost_materials.append(get_active_material(k))
			own.ghost_local = _rigid_body.global_transform.affine_inverse() * global_transform
			own.break_time = root._clock
	# The root itself breaks again after an earlier cut or break: remember its
	# current look, so a rewind shows it whole before going further back.
	var root_ghost: RewindTrack = null
	if root == self and restore_style == RestoreStyle.RESTORE_REWIND and not _tracks.is_empty() 			and _chunk_data == null and mesh != null and visible:
		root_ghost = RewindTrack.new()
		root_ghost.root_ghost = true
		root_ghost.spawn_time = _last_root_break
		root_ghost.times.append(_clock)
		root_ghost.poses.append(global_transform)
		root_ghost.resting = true
		root_ghost.ghost_mesh = mesh
		for k in mesh.get_surface_count():
			root_ghost.ghost_materials.append(get_active_material(k))
		root_ghost.break_time = _clock
		_tracks.append(root_ghost)
	if root == self and restore_style == RestoreStyle.RESTORE_REWIND:
		_last_root_break = _clock if not _tracks.is_empty() else 0.0

	for i in data.get_fragment_count():
		var body := RigidBody3D.new()
		body.name = "%s_Fragment%d" % [name, i]
		body.collision_layer = _fragment_layer()
		body.collision_mask = _fragment_mask()
		var impact_source := ShatterImpactSource.new()
		impact_source.grace_time = 0.3
		body.add_child(impact_source)
		body.set_meta(&"ms_fragment", true)
		body.set_meta(&"ms_owner", root if root != null else self)
		var volume := data.volumes[i] * volume_scale
		body.mass = maxf(0.01, volume * get_effective_density())

		for hull in _collision_hulls(data, i):
			var shape := ConvexPolygonShape3D.new()
			var pts: PackedVector3Array = hull.duplicate()
			# Slightly smaller than the piece, so pieces that fit their hole
			# exactly don't jam against their neighbours.
			for k in pts.size():
				pts[k] = scale_basis * (pts[k] * FRAGMENT_HULL_SCALE)
			shape.points = _thicken_hull(pts)
			var col := CollisionShape3D.new()
			col.shape = shape
			body.add_child(col)

		var smap: PackedInt32Array = data.surface_maps[i]
		var mi: MeshInstance3D
		var can_break := fragment_shatter_depth > 0 or (whole_copies and shatterable)
		var can_cut := fragments_sliceable or whole_copies
		if (can_break or can_cut) and volume >= min_refracture_volume:
			mi = _make_child_shatterable(whole_copies)
			(mi as ShatterableMesh3D).shatterable = can_break
			(mi as ShatterableMesh3D).sliceable = can_cut
		else:
			mi = MeshInstance3D.new()
		mi.name = "Mesh"
		mi.mesh = data.meshes[i]
		mi.transform = Transform3D(scale_basis, Vector3.ZERO)
		mi.cast_shadow = cast_shadow
		mi.layers = layers
		if fragment_visibility_range > 0.0:
			mi.visibility_range_end = fragment_visibility_range
			mi.visibility_range_end_margin = minf(2.0, fragment_visibility_range * 0.1)
			mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		for s in smap.size():
			mi.set_surface_override_material(s, interior if smap[s] < 0 else _material_for_source(smap[s]))
		body.add_child(mi)

		var center_global := gt * data.offsets[i]
		var spawn := Transform3D(rot, center_global)
		if root != null:
			# Remember where this piece belongs, relative to the restore root.
			var home: Transform3D
			if root == self:
				home = _root_frame().affine_inverse() * spawn
			else:
				home = _home_local * (_rigid_body.global_transform.affine_inverse() * spawn)
			root._restore_items.append([body, home])
			if root.restore_style == RestoreStyle.RESTORE_REWIND:
				root._start_track(body, spawn, _rigid_body if root != self else null)
				if root_ghost != null:
					var tr: RewindTrack = root._track_of[body.get_instance_id()]
					tr.parent = root_ghost
					tr.local = root_ghost.poses[0].affine_inverse() * spawn
			if mi is ShatterableMesh3D:
				(mi as ShatterableMesh3D)._restore_root = root
				(mi as ShatterableMesh3D)._home_local = home

		parent.add_child(body)
		body.global_transform = spawn

		var origin := explosion_center
		if explosion_origin == ExplosionOrigin.ORIGIN_MESH_AXIS:
			origin.y = center_global.y # nearest point on the vertical axis
		var away := center_global - origin
		var dir := away.normalized() if away.length_squared() > 1e-8 else Vector3.UP
		var burst := explosion_speed if with_burst else 0.0
		if explosion_falloff_radius > 0.0:
			burst *= clampf(1.0 - away.length() / explosion_falloff_radius, 0.0, 1.0)
		if burst < 0.0:
			if imploding:
				# Everything arrives at the centre at the same moment.
				burst = -away.length() / implosion_time
				body.gravity_scale = 0.0
			else:
				# Don't overshoot the centre by much.
				burst = -minf(-burst, away.length() * 4.0)
		var push := Vector3.ZERO
		if impact_push > 0.0 and impact_velocity != Vector3.ZERO:
			var falloff := 1.0
			if impact_push_radius > 0.0:
				falloff = clampf(1.0 - center_global.distance_to(impact_global) / impact_push_radius, 0.0, 1.0)
			push = impact_velocity * impact_push * falloff
		# Keep the intact body's motion (incl. rotation) and add burst and push.
		if slice_plane is Plane:
			var sp: Plane = slice_plane
			push += sp.normal * signf(sp.distance_to(center_global)) * slice_separation * 0.5
		body.linear_velocity = base_velocity + base_spin.cross(center_global - body_origin) + dir * burst + push
		var spin := random_spin if with_burst else random_spin * 0.1
		body.angular_velocity = base_spin + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * spin

		if fragment_lifetime > 0.0:
			get_tree().create_timer(fragment_lifetime).timeout.connect(fade_out_fragment.bind(body, fade_out_time))
		elif small_fragment_volume > 0.0 and volume < small_fragment_volume:
			get_tree().create_timer(small_fragment_lifetime).timeout.connect(fade_out_fragment.bind(body, fade_out_time))
		if lod_distance > 0.0:
			body.set_meta(&"ms_lod", Vector3(lod_distance, lod_remove_volume, volume))
		if debris_blocks_navigation:
			body.set_meta(&"ms_nav_debris", true)
			_watch_nav_debris(body)
		if freeze_after_rest > 0.0:
			body.can_sleep = true
			body.sleeping_state_changed.connect(_on_fragment_sleep.bind(body, freeze_after_rest))
		if _rebar != null and rebar_hold_pieces and not imploding:
			_pin_to_rebar(body, data.offsets[i], data.hulls[i])
		bodies.append(body)
	if imploding and bodies.size() > 1:
		_run_implosion(bodies, explosion_center)
	_register_fragments(bodies)
	return bodies


## Lets the pieces fly through each other into the centre, then restores
## gravity and collisions (and bursts them out again with [member implosion_rebound]).
func _run_implosion(bodies: Array[RigidBody3D], center: Vector3) -> void:
	for a in bodies.size():
		for b in range(a + 1, bodies.size()):
			bodies[a].add_collision_exception_with(bodies[b])
	var rebound := implosion_rebound
	var axis := explosion_origin == ExplosionOrigin.ORIGIN_MESH_AXIS
	await get_tree().create_timer(implosion_time, false, true).timeout
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	for a in bodies.size():
		var body := bodies[a]
		if not is_instance_valid(body):
			continue
		for b in range(a + 1, bodies.size()):
			if is_instance_valid(bodies[b]):
				body.remove_collision_exception_with(bodies[b])
		body.gravity_scale = 1.0
		if rebound > 0.0:
			var out := Vector3(rng.randfn(), rng.randfn() * (0.2 if axis else 1.0) + 0.3, rng.randfn()).normalized()
			body.linear_velocity = out * rebound * rng.randf_range(0.6, 1.2)
		else:
			body.linear_velocity *= 0.15 # the collapse is over: let them drop


## All loose fragments, oldest first (shared by every ShatterableMesh3D).
static var _active_fragments: Array = []


## Keeps the global fragment count within [member max_active_fragments].
func _register_fragments(bodies: Array[RigidBody3D]) -> void:
	_active_fragments = _active_fragments.filter(func(b: Variant) -> bool:
		return is_instance_valid(b) and not (b as Node).is_queued_for_deletion() and not (b as Node).has_meta(&"ms_fading"))
	_active_fragments.append_array(bodies)
	if lod_distance > 0.0 and not _lod_running and is_inside_tree():
		_run_lod(get_tree())
	if max_active_fragments <= 0:
		return
	var excess := _active_fragments.size() - max_active_fragments
	for k in maxi(0, excess):
		fade_out_fragment(_active_fragments[k], fade_out_time)
	if excess > 0:
		_active_fragments = _active_fragments.slice(excess)


static var _lod_running := false


## Every half second: fragments far from the camera lose their shadow, freeze
## once resting, and small ones shrink away; near again, they come back.
static func _run_lod(tree: SceneTree) -> void:
	_lod_running = true
	var idle := 0
	while idle < 4:
		await tree.create_timer(0.5, false, true).timeout
		var cam := tree.root.get_camera_3d()
		var any := false
		for b: Variant in _active_fragments.duplicate():
			if not is_instance_valid(b) or not (b as Node).has_meta(&"ms_lod") or (b as Node).has_meta(&"ms_fading"):
				continue
			any = true
			var body := b as RigidBody3D
			if cam == null or body.collision_layer == 0: # 0: flying home (restore)
				continue
			var lod: Vector3 = body.get_meta(&"ms_lod")
			var far := body.global_position.distance_to(cam.global_position) > lod.x
			if far:
				if lod.z < lod.y:
					fade_out_fragment(body, 0.4)
					continue
				if not body.has_meta(&"ms_far"):
					body.set_meta(&"ms_far", true)
					_set_shadows(body, false)
				if not body.freeze and body.linear_velocity.length() < 0.1 and body.angular_velocity.length() < 0.2:
					body.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
					body.freeze = true
					body.set_meta(&"ms_lod_frozen", true)
			elif body.has_meta(&"ms_far"):
				body.remove_meta(&"ms_far")
				_set_shadows(body, true)
				if body.has_meta(&"ms_lod_frozen"):
					body.remove_meta(&"ms_lod_frozen")
					body.freeze = false
		idle = 0 if any else idle + 1
	_lod_running = false


static func _set_shadows(body: Node, on: bool) -> void:
	for c in body.get_children():
		if c is GeometryInstance3D:
			var g := c as GeometryInstance3D
			if on:
				g.cast_shadow = g.get_meta(&"ms_shadow", g.cast_shadow)
			else:
				g.set_meta(&"ms_shadow", g.cast_shadow)
				g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Number of loose fragments currently alive (all nodes).
static func get_active_fragment_count() -> int:
	return _active_fragments.filter(func(b: Variant) -> bool: return is_instance_valid(b)).size()


## Shrinks a fragment away and frees it.
static func fade_out_fragment(body: Variant, duration := 0.4) -> void:
	if not is_instance_valid(body) or (body as Node).is_queued_for_deletion() or (body as Node).has_meta(&"ms_fading"):
		return
	var b := body as RigidBody3D
	b.set_meta(&"ms_fading", true)
	b.collision_layer = 0
	b.collision_mask = 0
	if duration <= 0.0 or not b.is_inside_tree():
		b.queue_free()
		return
	var tween := b.create_tween()
	for c in b.get_children():
		if c is Node3D:
			tween.parallel().tween_property(c, "scale", Vector3.ONE * 0.01, duration).set_ease(Tween.EASE_IN)
	tween.finished.connect(b.queue_free)


## Static so it keeps working after the node that spawned the fragment is gone.
static func _on_fragment_sleep(body: RigidBody3D, delay: float) -> void:
	if not is_instance_valid(body) or not body.sleeping or body.freeze:
		return
	await body.get_tree().create_timer(delay).timeout
	if is_instance_valid(body) and body.sleeping and not body.freeze:
		body.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		body.freeze = true


## Physics engines (Jolt) reject flat hulls. Gives sliver pieces a minimal
## thickness so they still get a collision shape.
static func _thicken_hull(pts: PackedVector3Array, min_thickness := 0.004) -> PackedVector3Array:
	if pts.size() < 3:
		return pts
	var a := pts[0]
	var b := a
	for p in pts:
		if p.distance_squared_to(a) > b.distance_squared_to(a):
			b = p
	var c := a
	var best := 0.0
	for p in pts:
		var area := (b - a).cross(p - a).length_squared()
		if area > best:
			best = area
			c = p
	var n := (b - a).cross(c - a)
	if n.length_squared() < 1e-20:
		return pts
	n = n.normalized()
	var lo := INF
	var hi := -INF
	for p in pts:
		var d := n.dot(p - a)
		lo = minf(lo, d)
		hi = maxf(hi, d)
	if hi - lo >= min_thickness:
		return pts
	var out := pts.duplicate()
	var off := n * (min_thickness - (hi - lo)) * 0.5
	for p in pts:
		out.append(p + off)
	for k in pts.size():
		out[k] = pts[k] - off
	return out


## Watches a piece of debris: once it has come to rest it gets a navigation
## obstacle, when it moves again the obstacle goes. Uses the speed instead of
## the sleep state, because piles (or a character leaning on them) often never
## fall asleep.
static func _watch_nav_debris(body: RigidBody3D) -> void:
	var still := 0.0
	while is_instance_valid(body) and body.is_inside_tree():
		await body.get_tree().create_timer(0.25, false, true).timeout
		if not is_instance_valid(body) or not body.is_inside_tree():
			return
		var resting := body.collision_layer != 0 and (body.freeze or (
				body.linear_velocity.length() < 0.15 and body.angular_velocity.length() < 0.4))
		still = still + 0.25 if resting else 0.0
		if still >= 0.5:
			_set_nav_obstacle(body, true)
		elif still == 0.0:
			_set_nav_obstacle(body, false)


## Physics layer used for navigation-only copies of resting debris. Nothing
## collides with it; navigation meshes parse it like any static collider.
const NAV_DEBRIS_LAYER := 1 << 31


## Adds (or removes) a static, non-colliding copy of the debris' shapes that
## the navigation mesh bakes as an obstacle, then rebakes the navmesh.
static func _set_nav_obstacle(body: RigidBody3D, on: bool) -> void:
	var proxy := body.get_node_or_null("NavObstacle") as StaticBody3D
	if on == (proxy != null):
		return
	if on:
		proxy = StaticBody3D.new()
		proxy.name = "NavObstacle"
		proxy.collision_layer = NAV_DEBRIS_LAYER
		proxy.collision_mask = 0
		for c in body.get_children():
			if c is CollisionShape3D:
				var copy := CollisionShape3D.new()
				copy.shape = (c as CollisionShape3D).shape
				copy.transform = (c as CollisionShape3D).transform
				proxy.add_child(copy)
		body.add_child(proxy)
	else:
		body.remove_child(proxy)
		proxy.queue_free()
	var n: Node = body.get_parent()
	while n != null and not (n is NavigationRegion3D):
		n = n.get_parent()
	if n != null:
		rebake_navigation(n, 0.5)


## Collision hulls for piece [param i]. Hollow pieces (torus arcs, halves of
## concave meshes) get several convex parts, so their hole stays open for
## physics; convex pieces use their single hull.
func _collision_hulls(data: FractureData, i: int) -> Array[PackedVector3Array]:
	var hulls: Array[PackedVector3Array] = [data.hulls[i]]
	if not _source_is_concave():
		return hulls
	var count := data.get_fragment_count()
	if data.collision_parts.size() != count:
		data.collision_parts.resize(count)
	var parts: Variant = data.collision_parts[i]
	if parts == null:
		# Not prepared in the background (e.g. a bake): compute and keep it.
		parts = FractureData.compound_hull_of(ShatterGeometry.from_mesh(data.meshes[i]))
		data.collision_parts[i] = parts
	if not (parts as Array).is_empty():
		hulls.clear()
		for h: PackedVector3Array in parts:
			hulls.append(h)
	return hulls


var _concave_cache := -1


## True if the mesh this node breaks is concave (cached).
func _source_is_concave() -> bool:
	if deformable:
		return false # dents are shallow: one hull per piece is enough
	if _concave_cache < 0:
		var g := _base_geom if _base_geom != null else ShatterGeometry.from_mesh(_source_mesh())
		_concave_cache = 0 if g.is_roughly_convex() else 1
	return _concave_cache == 1


## A ShatterableMesh3D for a fragment, so it can break again. It uses the
## fragment's RigidBody3D (its parent) as its body.
func _make_child_shatterable(whole := false) -> ShatterableMesh3D:
	var c := ShatterableMesh3D.new()
	c.body_mode = BodyMode.BODY_RIGID
	c.fragment_count = fragment_count if whole else refracture_count
	c.fragment_count_variance = fragment_count_variance
	c.uniformity = uniformity
	c.random_seed = 0
	c.interior_material = interior_material if interior_material != null else _material_for_source(0)
	c.interior_uv_scale = interior_uv_scale
	c.precompute_on_ready = precompute_on_ready
	c.fracture_at_impact = fracture_at_impact
	c.impact_bias = impact_bias
	c.impact_radius = 0.0
	c.intact_collision_layer = _fragment_layer()
	c.intact_collision_mask = _fragment_mask()
	c.break_impact_speed = break_impact_speed
	c.impact_grace_time = impact_grace_time
	c.density = get_effective_density() # pieces weigh their share of the original
	c.total_mass = 0.0
	c.explosion_speed = explosion_speed
	c.random_spin = random_spin
	c.explosion_origin = explosion_origin
	c.implosion_time = implosion_time
	c.implosion_rebound = implosion_rebound
	c.explosion_falloff_radius = explosion_falloff_radius
	c.impact_push = impact_push
	c.impact_push_radius = impact_push_radius
	c.share_fracture = false # every fragment mesh is unique
	c.fragment_collision_layer = _fragment_layer()
	c.fragment_collision_mask = _fragment_mask()
	c.fragments_inherit_layers = fragments_inherit_layers
	c.support_max_span = support_max_span
	c.debris_blocks_navigation = debris_blocks_navigation
	c.update_navigation = false # loose pieces don't change the navmesh
	c.impact_damage = impact_damage
	c.min_impact_speed = min_impact_speed
	c.impact_energy_per_hit_point = impact_energy_per_hit_point
	c.fragment_lifetime = fragment_lifetime
	c.free_after_shatter = true
	c.fragment_shatter_depth = fragment_shatter_depth if whole else fragment_shatter_depth - 1
	c.refracture_count = refracture_count
	c.min_refracture_volume = min_refracture_volume
	c.slice_separation = slice_separation
	c.cut_resistance = cut_resistance
	c.blunt_multiplier = blunt_multiplier
	c.sharp_multiplier = sharp_multiplier
	c.piercing_multiplier = piercing_multiplier
	c.explosive_multiplier = explosive_multiplier
	c.impact_multiplier = impact_multiplier
	c.blunt_resistance = blunt_resistance
	c.sharp_resistance = sharp_resistance
	c.piercing_resistance = piercing_resistance
	c.explosive_resistance = explosive_resistance
	c.impact_resistance = impact_resistance
	c.hit_points = 1.0 if hit_points <= 1.0 else maxf(1.0, hit_points * 0.5)
	c.cut_marks = cut_marks
	c.cut_mark_color = cut_mark_color
	c.cut_mark_width = cut_mark_width
	c.cut_glow_color = cut_glow_color
	c.cut_glow_energy = cut_glow_energy
	c.cut_glow_time = cut_glow_time
	c.cut_mark_lifetime = cut_mark_lifetime
	c.cut_mark_texture = cut_mark_texture
	c.deformable = deformable and whole
	c.dent_depth = dent_depth
	c.dent_radius = dent_radius
	c.max_dent_depth = max_dent_depth
	c.tear_damage = tear_damage
	c.tear_radius = tear_radius
	c.dent_resolution = dent_resolution
	c.max_load = 0.0 # loose pieces carry nothing special
	c.dent_springback = dent_springback
	c.springback_time = springback_time
	c.dent_heal_rate = dent_heal_rate
	c.lod_distance = lod_distance
	c.lod_remove_volume = lod_remove_volume
	c.fragment_visibility_range = fragment_visibility_range
	c.fragments_sliceable = fragments_sliceable
	c.fracture_grain = fracture_grain
	c.break_effect = break_effect
	c.effect_material = effect_material
	c.break_sounds = break_sounds
	c.crack_sounds = crack_sounds
	c.slice_sounds = slice_sounds
	c.blunt_sounds = blunt_sounds
	c.deflect_sounds = deflect_sounds
	c.dent_sounds = dent_sounds
	c.tear_sounds = tear_sounds
	c.collapse_sounds = collapse_sounds
	c.sound_pitch_variance = sound_pitch_variance
	c.break_sound = break_sound
	c.break_sound_volume_db = break_sound_volume_db
	c.effect_lifetime = effect_lifetime
	c.max_active_fragments = max_active_fragments
	c.small_fragment_volume = small_fragment_volume
	c.small_fragment_lifetime = small_fragment_lifetime
	c.freeze_after_rest = freeze_after_rest
	c.fade_out_time = fade_out_time
	c.free_standing_halves = free_standing_halves
	# Pieces of a convex mesh are convex too: skip the check for them.
	if _concave_cache == 0:
		c._concave_cache = 0
	c._lazy_precompute = true
	return c

#endregion


#region Restore

## Flies every piece back to where it belongs over [param duration] seconds
## (default [member restore_duration]) and rebuilds the original mesh.
## Only works with [member restorable] on. Pieces freed in the meantime
## (e.g. by [member fragment_lifetime]) simply reappear at the end.
func restore(duration := -1.0) -> void:
	if not restorable or _restore_root != null or _restoring:
		return
	if duration < 0.0:
		duration = restore_duration
	# Drop any precise break still in progress.
	if _partial_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_partial_task)
		_partial_task = -1
		_partial_result = {}
	_partial_queue.clear()

	var frame := _root_frame()
	var bodies: Array[RigidBody3D] = []
	var starts: Array[Transform3D] = []
	var targets: Array[Transform3D] = []
	for item: Array in _restore_items:
		var obj: Variant = item[0]
		if not is_instance_valid(obj) or (obj as Node).is_queued_for_deletion():
			continue
		var body := obj as RigidBody3D
		for c in body.get_children():
			if c is Joint3D:
				c.queue_free() # no longer hanging from a rod
		var proxy := body.get_node_or_null("NavObstacle")
		if proxy != null: # flying home: no obstacle any more (rebaked when done)
			body.remove_child(proxy)
			proxy.queue_free()
		body.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		body.freeze = true
		body.collision_layer = 0
		body.collision_mask = 0
		bodies.append(body)
		starts.append(body.global_transform)
		targets.append(frame * (item[1] as Transform3D))
	_restore_items.clear()
	if bodies.is_empty() and not _is_damaged():
		_clear_tracks()
		return
	_restoring = true
	if not restore_sounds.is_empty():
		_play_sound(restore_sounds.pick_random(), global_position)
	if restore_style == RestoreStyle.RESTORE_REWIND and not _tracks.is_empty() and not bodies.is_empty():
		_play_rewind(bodies, starts, targets)
		return
	_clear_tracks()
	if bodies.is_empty() or duration <= 0.0:
		_finish_restore(bodies)
		return
	var step := func(t: float) -> void:
		var e := ease(t, -2.2) # smooth in and out
		for k in bodies.size():
			if is_instance_valid(bodies[k]):
				bodies[k].global_transform = starts[k].interpolate_with(targets[k], e)
	var tween := create_tween()
	tween.tween_method(step, 0.0, 1.0, duration)
	tween.finished.connect(_finish_restore.bind(bodies))


func _finish_restore(bodies: Array[RigidBody3D]) -> void:
	for b in bodies:
		if is_instance_valid(b):
			b.queue_free()
	_reset_intact()
	_restoring = false
	restored.emit()
	_request_navigation_update()


#region Save and load

## Snapshot of the ShatterableMesh3D nodes under [param scene_root] (all with
## [member persist_state], or only those in [param only]) and of their loose
## pieces: shape, materials, position, velocity, settings, plus home positions
## and rewind recordings so [method restore] still works after loading.
## Keep it in a [ShatterSaveState] or store it with FileAccess.store_var().
static func save_scene_state(scene_root: Node, only: Array = []) -> Dictionary:
	var roots := _state_roots(scene_root, only)
	var pieces: Array = []
	var index_of := {}
	for b in _active_fragments:
		if not is_instance_valid(b) or (b as Node).is_queued_for_deletion() or not scene_root.is_ancestor_of(b):
			continue
		var owner_node: Variant = (b as Node).get_meta(&"ms_owner", null)
		var owner_ok := owner_node != null and is_instance_valid(owner_node)
		if owner_ok and not roots.has(owner_node):
			continue
		if not owner_ok and not only.is_empty():
			continue
		index_of[(b as Node).get_instance_id()] = pieces.size()
		var rec := _save_piece(scene_root, b)
		rec["owner"] = str(scene_root.get_path_to(owner_node)) if owner_ok else ""
		pieces.append(rec)
	var meshes := {}
	for sm: ShatterableMesh3D in roots:
		var d := sm._save_intact()
		d["restore"] = sm._save_restore_links(index_of)
		meshes[str(scene_root.get_path_to(sm))] = d
	return {"version": 2, "meshes": meshes, "pieces": pieces, "partial": not only.is_empty()}


## Restores a snapshot from [method save_scene_state] into the same scene.
static func load_scene_state(scene_root: Node, state: Dictionary) -> void:
	var meshes: Dictionary = state.get("meshes", {})
	var partial: bool = state.get("partial", false)
	var roots := _state_roots(scene_root, [])
	var touched: Array = []
	for sm: ShatterableMesh3D in roots:
		if not partial or meshes.has(str(scene_root.get_path_to(sm))):
			touched.append(sm)
	# Remove the current pieces of everything we are about to load.
	var keep: Array = []
	for b in _active_fragments:
		if not is_instance_valid(b):
			continue
		var owner_node: Variant = (b as Node).get_meta(&"ms_owner", null)
		var owner_ok := owner_node != null and is_instance_valid(owner_node)
		var mine := scene_root.is_ancestor_of(b) and ((owner_ok and touched.has(owner_node)) or (not owner_ok and not partial))
		if mine:
			(b as Node).queue_free()
		else:
			keep.append(b)
	_active_fragments = keep
	for sm: ShatterableMesh3D in touched:
		var key := str(scene_root.get_path_to(sm))
		sm._load_intact(meshes[key] if meshes.has(key) else {"gone": true})
	var made: Array[RigidBody3D] = []
	for rec: Dictionary in state.get("pieces", []):
		var b := _load_piece(scene_root, rec)
		made.append(b)
		if b != null and rec.get("owner", "") != "":
			var owner_node := scene_root.get_node_or_null(NodePath(rec["owner"]))
			if owner_node != null:
				b.set_meta(&"ms_owner", owner_node)
				if owner_node is ShatterableMesh3D and (owner_node as ShatterableMesh3D).debris_blocks_navigation:
					b.set_meta(&"ms_nav_debris", true)
					_watch_nav_debris(b)
	for sm: ShatterableMesh3D in touched:
		var key := str(scene_root.get_path_to(sm))
		if meshes.has(key) and (meshes[key] as Dictionary).has("restore"):
			sm._load_restore_links(meshes[key]["restore"], made)
	for b in made:
		if b != null:
			_active_fragments.append(b)


## Saves this mesh (and its pieces) into [member state_resource].
func save_state() -> void:
	if state_resource == null:
		state_resource = ShatterSaveState.new()
	state_resource.data = save_scene_state(_state_scene_root(), [self])
	state_resource.emit_changed()


## Loads this mesh (and its pieces) from [member state_resource].
func load_state() -> void:
	if state_resource != null and not state_resource.is_empty():
		load_scene_state(_state_scene_root(), state_resource.data)


func _state_scene_root() -> Node:
	var cs := get_tree().current_scene
	if cs != null and cs.is_ancestor_of(self):
		return cs
	return owner if owner != null else get_tree().root


static func _state_roots(scene_root: Node, only: Array) -> Array:
	var out: Array = []
	for n in scene_root.get_tree().get_nodes_in_group(ALL_GROUP):
		var sm := n as ShatterableMesh3D
		if sm == null or sm._restore_root != null or not sm.persist_state or not scene_root.is_ancestor_of(sm):
			continue
		if sm.get_parent() is RigidBody3D and (sm.get_parent() as Node).has_meta(&"ms_fragment"):
			continue # lives inside a loose piece: saved with the pieces
		if not only.is_empty() and not only.has(sm):
			continue
		out.append(sm)
	return out


## Home positions and rewind tracks, with pieces referred to by index.
func _save_restore_links(index_of: Dictionary) -> Dictionary:
	var items: Array = []
	for it: Array in _restore_items:
		var b: Variant = it[0]
		if is_instance_valid(b) and index_of.has((b as Node).get_instance_id()):
			items.append([index_of[(b as Node).get_instance_id()], it[1]])
	var track_index := {}
	for i in _tracks.size():
		track_index[_tracks[i]] = i
	var tracks: Array = []
	for tr: RewindTrack in _tracks:
		var piece := -1
		if is_instance_valid(tr.body) and index_of.has(tr.body.get_instance_id()):
			piece = index_of[tr.body.get_instance_id()]
		tracks.append({"piece": piece, "times": tr.times, "poses": tr.poses, "spawn": tr.spawn_time,
				"parent": track_index.get(tr.parent, -1), "local": tr.local, "resting": tr.resting,
				"ghost": _mesh_record(tr.ghost_mesh) if tr.ghost_mesh != null else {},
				"ghost_materials": tr.ghost_materials.map(func(m: Variant) -> String:
					return _material_path(m) if m is Material else ""),
				"ghost_local": tr.ghost_local, "break_time": tr.break_time, "root_ghost": tr.root_ghost})
	return {"items": items, "tracks": tracks, "clock": _clock}


func _load_restore_links(d: Dictionary, bodies: Array[RigidBody3D]) -> void:
	_restore_items.clear()
	for it: Array in d.get("items", []):
		var idx: int = it[0]
		if idx < bodies.size() and bodies[idx] != null:
			_restore_items.append([bodies[idx], it[1]])
			var child := bodies[idx].get_node_or_null("Mesh") as ShatterableMesh3D
			if child != null:
				child._restore_root = self
				child._home_local = it[1]
	_clear_tracks()
	var made: Array = []
	for td: Dictionary in d.get("tracks", []):
		var tr := RewindTrack.new()
		var idx: int = td["piece"]
		tr.body = bodies[idx] if idx >= 0 and idx < bodies.size() else null
		tr.times = td["times"]
		tr.poses.assign(td["poses"])
		tr.spawn_time = td["spawn"]
		tr.local = td["local"]
		tr.resting = true
		if not (td.get("ghost", {}) as Dictionary).is_empty():
			tr.ghost_mesh = _mesh_from_record(td["ghost"])
			for path: String in td.get("ghost_materials", []):
				tr.ghost_materials.append(load(path) if path != "" and ResourceLoader.exists(path) else null)
			tr.ghost_local = td.get("ghost_local", Transform3D())
			tr.break_time = td.get("break_time", INF)
			tr.root_ghost = td.get("root_ghost", false)
		made.append(tr)
		if tr.body != null:
			_track_of[tr.body.get_instance_id()] = tr
	var tracks: Array = d.get("tracks", [])
	for i in made.size():
		var p: int = tracks[i]["parent"]
		if p >= 0 and p < made.size():
			(made[i] as RewindTrack).parent = made[p]
	_tracks = made
	_clock = d.get("clock", 0.0)


func _save_intact() -> Dictionary:
	_sync_dent_geom()
	var d := {"shattered": _is_shattered, "damage": _damage}
	if _rebar != null:
		d["rebar"] = _rebar.health
	if _chunk_data != null:
		var chunks: Array = []
		for i in _chunk_nodes.size():
			if _chunk_nodes[i] != null:
				chunks.append({"mesh": _mesh_record(_chunk_data.meshes[i]), "offset": _chunk_data.offsets[i],
						"volume": _chunk_data.volumes[i], "hull": _chunk_data.hulls[i],
						"surface_map": _chunk_data.surface_maps[i]})
		d["chunks"] = chunks
	elif _base_geom != null:
		d["geometry"] = _base_geom.to_dict()
	return d


func _load_intact(d: Dictionary) -> void:
	if _partial_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_partial_task)
		_partial_task = -1
		_partial_result = {}
	_partial_queue.clear()
	_restore_items.clear()
	_clear_tracks()
	if _is_damaged() or _damage > 0.0:
		_reset_intact()
	if d.get("gone", false):
		_remember_original()
		_finish_shattered()
		return
	_damage = d.get("damage", 0.0)
	if _rebar != null and d.has("rebar") and (d["rebar"] as PackedFloat32Array).size() == _rebar.segment_count():
		_rebar.health = d["rebar"]
		for i in _rebar.segment_count():
			_rebar.hide_segment(i)
	if d.has("chunks"):
		_remember_original()
		var data := FractureData.new()
		data.source_mesh = _source_mesh()
		for c: Dictionary in d["chunks"]:
			data.meshes.append(_mesh_from_record(c["mesh"]))
			data.offsets.append(c["offset"])
			data.volumes.append(c["volume"])
			data.hulls.append(c["hull"])
			data.surface_maps.append(c["surface_map"])
		_activate_chunks(data)
		_chunk_data.set_meta(&"owned", true)
	elif d.has("geometry"):
		_remember_original()
		_base_geom = ShatterGeometry.from_dict(d["geometry"])
		_apply_remaining(_base_geom)
	if d.get("shattered", false):
		_finish_shattered()


static func _mesh_record(m: Mesh) -> Dictionary:
	# Piece meshes never change, so the record is built once and reused.
	if m.has_meta(&"ms_record"):
		return m.get_meta(&"ms_record")
	var surfaces: Array = []
	for s in m.get_surface_count():
		surfaces.append(m.surface_get_arrays(s))
	var rec := {"surfaces": surfaces, "interior": m.get_meta(ShatterGeometry.INTERIOR_META, PackedInt32Array())}
	m.set_meta(&"ms_record", rec)
	return rec


static func _mesh_from_record(r: Dictionary) -> ArrayMesh:
	var m := ArrayMesh.new()
	for arrays: Array in r["surfaces"]:
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var ids: PackedInt32Array = r["interior"]
	if not ids.is_empty():
		m.set_meta(ShatterGeometry.INTERIOR_META, ids)
	return m


static func _material_path(m: Material) -> String:
	return m.resource_path if m != null else ""


static func _save_piece(scene_root: Node, b: RigidBody3D) -> Dictionary:
	var mi := b.get_node_or_null("Mesh") as MeshInstance3D
	var rec := {
		"parent": str(scene_root.get_path_to(b.get_parent())), "transform": b.global_transform,
		"velocity": b.linear_velocity, "spin": b.angular_velocity, "mass": b.mass,
		"frozen": b.freeze, "layer": b.collision_layer, "mask": b.collision_mask, "hulls": [],
	}
	for c in b.get_children():
		if c is CollisionShape3D and (c as CollisionShape3D).shape is ConvexPolygonShape3D:
			rec["hulls"].append(((c as CollisionShape3D).shape as ConvexPolygonShape3D).points)
	if mi != null and mi.mesh != null:
		rec["mesh"] = _mesh_record(mi.mesh)
		rec["mesh_transform"] = mi.transform
		var mats: Array = []
		for s in mi.mesh.get_surface_count():
			mats.append(_material_path(mi.get_surface_override_material(s)))
		rec["materials"] = mats
		if mi is ShatterableMesh3D:
			rec["settings"] = (mi as ShatterableMesh3D)._settings_snapshot()
	return rec


static func _load_piece(scene_root: Node, rec: Dictionary) -> RigidBody3D:
	var parent := scene_root.get_node_or_null(NodePath(rec["parent"]))
	if parent == null or not rec.has("mesh"):
		return null
	var b := RigidBody3D.new()
	b.name = "LoadedFragment"
	b.mass = rec["mass"]
	b.collision_layer = rec["layer"]
	b.collision_mask = rec["mask"]
	b.set_meta(&"ms_fragment", true)
	for pts: PackedVector3Array in rec["hulls"]:
		var col := CollisionShape3D.new()
		var shape := ConvexPolygonShape3D.new()
		shape.points = pts
		col.shape = shape
		b.add_child(col)
	var src := ShatterImpactSource.new()
	src.grace_time = 0.3
	b.add_child(src)
	var mi: MeshInstance3D
	if rec.has("settings"):
		var sm := ShatterableMesh3D.new()
		sm._apply_settings(rec["settings"])
		mi = sm
	else:
		mi = MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _mesh_from_record(rec["mesh"])
	mi.transform = rec["mesh_transform"]
	var mats: Array = rec["materials"]
	for s in mats.size():
		if mats[s] != "" and ResourceLoader.exists(mats[s]):
			mi.set_surface_override_material(s, load(mats[s]))
	b.add_child(mi)
	parent.add_child(b)
	b.global_transform = rec["transform"]
	b.linear_velocity = rec["velocity"]
	b.angular_velocity = rec["spin"]
	if rec["frozen"]:
		b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		b.freeze = true
	return b


## Exported settings as plain values (for saving pieces that can still break).
var _settings_cache := {}


func _settings_snapshot() -> Dictionary:
	if not _settings_cache.is_empty():
		return _settings_cache
	var d := {}
	for p in get_property_list():
		if not (p["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE) or not (p["usage"] & PROPERTY_USAGE_STORAGE):
			continue
		var v: Variant = get(p["name"])
		match typeof(v):
			TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_VECTOR3, TYPE_STRING, TYPE_STRING_NAME, TYPE_COLOR:
				d[p["name"]] = v
			TYPE_OBJECT:
				if v is Material:
					d[p["name"]] = "res:" + _material_path(v)
	_settings_cache = d
	return d


func _apply_settings(d: Dictionary) -> void:
	for k in d:
		var v: Variant = d[k]
		if v is String and (v as String).begins_with("res:"):
			var path := (v as String).substr(4)
			if path != "" and ResourceLoader.exists(path):
				set(k, load(path))
			continue
		if k != "preset":
			set(k, v)

#endregion


#region Navigation

func _find_navigation_region() -> NavigationRegion3D:
	if not navigation_region.is_empty():
		return get_node_or_null(navigation_region) as NavigationRegion3D
	var n := get_parent()
	while n != null:
		if n is NavigationRegion3D:
			return n
		n = n.get_parent()
	if _restore_root != null and is_instance_valid(_restore_root):
		return _restore_root._find_navigation_region()
	return null


func _request_navigation_update() -> void:
	if not update_navigation or not is_inside_tree():
		return
	var region := _find_navigation_region()
	if region != null:
		ShatterableMesh3D.rebake_navigation(region, navigation_rebake_delay)


## Rebakes [param region] after [param delay] seconds. Changes that arrive
## while waiting or while a bake runs are merged into one more bake, so the
## final navmesh always matches the final geometry.
static func rebake_navigation(region: NavigationRegion3D, delay := 0.3) -> void:
	if region.navigation_mesh == null:
		return
	region.set_meta(&"ms_nav_dirty", true)
	if region.has_meta(&"ms_nav_scheduled"):
		return
	region.set_meta(&"ms_nav_scheduled", true)
	await region.get_tree().create_timer(delay).timeout
	if not is_instance_valid(region):
		return
	while region.is_baking():
		await region.bake_finished
		if not is_instance_valid(region):
			return
	region.remove_meta(&"ms_nav_scheduled")
	if not region.get_meta(&"ms_nav_dirty", false):
		return
	region.set_meta(&"ms_nav_dirty", false)
	region.bake_finished.connect(func() -> void:
		if is_instance_valid(region) and region.get_meta(&"ms_nav_dirty", false):
			ShatterableMesh3D.rebake_navigation(region, 0.0), CONNECT_ONE_SHOT)
	region.bake_navigation_mesh(true)

#endregion


#region Rewind

## Recorded motion of one piece (world transforms over time).
class RewindTrack:
	var body: RigidBody3D
	var times := PackedFloat32Array()
	var poses: Array[Transform3D] = []
	var spawn_time := 0.0
	## Track of the piece this one broke off from (pieces of pieces).
	var parent: RewindTrack
	## Pose relative to the parent piece at the moment it broke off.
	var local := Transform3D()
	var resting := false
	## The piece's own look when it broke apart (pieces of pieces): during a
	## rewind it is shown again instead of its fragments, so the pieces merge
	## back into a whole piece (otherwise transparent pieces show their seams).
	var ghost_mesh: Mesh
	var ghost_materials: Array = []
	var ghost_local := Transform3D()
	var break_time := INF
	## A past look of the root mesh itself (only shown from spawn_time on).
	var root_ghost := false

	func pose_at(t: float) -> Transform3D:
		if t < spawn_time and parent != null:
			return parent.pose_at(t) * local
		if poses.is_empty():
			return Transform3D()
		if t <= times[0]:
			return poses[0]
		var last := times.size() - 1
		if t >= times[last]:
			return poses[last]
		var hi := times.bsearch(t)
		var lo := hi - 1
		var f := (t - times[lo]) / maxf(1e-6, times[hi] - times[lo])
		return poses[lo].interpolate_with(poses[hi], f)


var _tracks: Array = []
var _track_of := {}
var _clock := 0.0
var _recording := false
var _sample_accum := 0.0
var _last_damage_time := -1.0
const _SAMPLE_INTERVAL := 1.0 / 30.0


func _start_track(body: RigidBody3D, spawn: Transform3D, parent_body: RigidBody3D) -> void:
	if not _recording:
		if _tracks.is_empty():
			_clock = 0.0
		_recording = true
	var tr := RewindTrack.new()
	tr.body = body
	tr.spawn_time = _clock
	tr.times.append(_clock)
	tr.poses.append(spawn)
	if parent_body != null and _track_of.has(parent_body.get_instance_id()):
		tr.parent = _track_of[parent_body.get_instance_id()]
		tr.local = parent_body.global_transform.affine_inverse() * spawn
	_tracks.append(tr)
	_track_of[body.get_instance_id()] = tr


func _record(delta: float) -> void:
	_clock += delta
	_sample_accum += delta
	if _sample_accum < _SAMPLE_INTERVAL:
		return
	_sample_accum = 0.0
	var any_moving := false
	for tr: RewindTrack in _tracks:
		if tr.resting or tr.times[tr.times.size() - 1] > rewind_max_time:
			continue
		if not is_instance_valid(tr.body) or tr.body.is_queued_for_deletion():
			tr.resting = true
			continue
		tr.times.append(_clock)
		tr.poses.append(tr.body.global_transform)
		if tr.body.sleeping or tr.body.freeze:
			tr.resting = true
		else:
			any_moving = true
	if not any_moving:
		_recording = false


var _last_root_break := 0.0


func _clear_tracks() -> void:
	_last_root_break = 0.0
	_tracks.clear()
	_track_of.clear()
	_recording = false
	_clock = 0.0


## Plays the recorded motion backwards: every piece retraces its path at the
## original speed; pieces of pieces merge back into their parent piece at the
## moment they broke off from it.
func _play_rewind(bodies: Array[RigidBody3D], starts: Array[Transform3D], homes: Array[Transform3D]) -> void:
	_recording = false
	var t_end := 0.0
	for tr: RewindTrack in _tracks:
		t_end = maxf(t_end, tr.times[tr.times.size() - 1])
	t_end = minf(t_end, rewind_max_time)
	var tracks: Array = []
	for b in bodies:
		tracks.append(_track_of.get(b.get_instance_id()))
	# Pieces that broke apart again come back as one piece (a "ghost" with
	# their mesh) once their fragments have reassembled.
	var ghosts: Array = [] # [track, MeshInstance3D]
	var latest_root_ghost := -1.0
	var host: Node = get_tree().current_scene if get_tree().current_scene != null else get_parent()
	for tr: RewindTrack in _tracks:
		if tr.ghost_mesh == null:
			continue
		if tr.root_ghost:
			latest_root_ghost = maxf(latest_root_ghost, tr.break_time)
		var g := MeshInstance3D.new()
		g.mesh = tr.ghost_mesh
		for k in tr.ghost_materials.size():
			g.set_surface_override_material(k, tr.ghost_materials[k])
		g.layers = layers
		g.visible = false
		host.add_child(g)
		ghosts.append([tr, g])
	var blend := 0.25 # seconds to move from where a piece lies now onto its recorded path
	var duration := maxf(0.3, t_end / maxf(0.05, rewind_speed))
	var step := func(u: float) -> void:
		var t := t_end * (1.0 - u)
		var w := clampf(u * duration / blend, 0.0, 1.0)
		for k in bodies.size():
			if not is_instance_valid(bodies[k]):
				continue
			var tr: RewindTrack = tracks[k]
			var target: Transform3D = tr.pose_at(t) if tr != null else starts[k].interpolate_with(homes[k], u)
			bodies[k].global_transform = starts[k].interpolate_with(target, w) if w < 1.0 else target
			if tr != null:
				bodies[k].visible = not _merged_into_ghost(tr, t)
		if latest_root_ghost >= 0.0 and not _is_shattered:
			visible = t >= latest_root_ghost # the current look comes last
		for gi: Array in ghosts:
			var tr: RewindTrack = gi[0]
			var g: MeshInstance3D = gi[1]
			g.visible = t < tr.break_time and not _merged_into_ghost(tr, t) and (not tr.root_ghost or t >= tr.spawn_time)
			if g.visible:
				g.global_transform = tr.pose_at(t) * tr.ghost_local
	var tween := create_tween()
	tween.tween_method(step, 0.0, 1.0, duration)
	tween.finished.connect(func() -> void:
		for gi: Array in ghosts:
			(gi[1] as Node).queue_free()
		_clear_tracks()
		_finish_restore(bodies))


## True while the piece of [param tr] is shown as part of its parent's ghost.
static func _merged_into_ghost(tr: RewindTrack, t: float) -> bool:
	return tr.parent != null and tr.parent.ghost_mesh != null and t < tr.spawn_time

#endregion


func _is_damaged() -> bool:
	return _is_shattered or _original_mesh != null


## Puts the original mesh, materials and collision back.
func _reset_intact() -> void:
	_damage = 0.0
	_hit_spots.clear()
	_last_damage_time = -1.0
	_clear_cracks()
	for d in _cut_decals:
		if is_instance_valid(d):
			d.queue_free()
	_cut_decals.clear()
	if _chunk_root != null:
		_chunk_root.queue_free()
		_chunk_root = null
	_chunk_data = null
	_chunk_nodes.clear()
	_chunk_shapes.clear()
	_chunk_neighbors.clear()
	if _original_mesh != null:
		mesh = _original_mesh
		for s in _original_overrides.size():
			set_surface_override_material(s, _original_overrides[s])
		_original_mesh = null
		_original_overrides.clear()
	_base_geom = null
	_base_materials.clear()
	if deformable and _dent != null:
		_init_dent()
	if _rebar != null:
		_rebar.reset()
		_rebar_joints.clear()
		_rebar_chunk_count = -1
	var holder: CollisionObject3D = _static_body
	if holder == null and _owns_rigid_body:
		holder = _rigid_body
	if holder != null:
		for c in holder.get_children():
			if c is CollisionShape3D:
				c.queue_free()
		var col := CollisionShape3D.new()
		col.shape = mesh.create_trimesh_shape() if holder == _static_body else _scaled_hull(mesh)
		holder.add_child(col)
	_is_shattered = false
	_set_intact_enabled(true)


func _restore_owner() -> ShatterableMesh3D:
	if _restore_root != null and is_instance_valid(_restore_root):
		return _restore_root
	return self if restorable else null


## This node's position and rotation without scale.
func _root_frame() -> Transform3D:
	var gt := global_transform
	return Transform3D(Basis(gt.basis.get_rotation_quaternion()), gt.origin)

#endregion


#region Damage and effects

var _damage := 0.0
var _cracks: Array[Decal] = []
static var _generated_crack: Texture2D


## Hits the mesh like a projectile would: costs [param damage] hit points.
## Breaks (shatter or partial break) when they run out, otherwise leaves a
## crack. [param point] and [param velocity] are in global space.
## [param type] scales the damage with this mesh's multiplier for it
## (see [method damage_multiplier]); at 0 the hit glances off (&"deflect").
## [param strength] (default: the damage) is compared with this mesh's
## resistance against [param type]; below it the hit glances off too.
func hit(point: Vector3, velocity := Vector3.ZERO, damage := 1.0,
		type := DamageType.DAMAGE_GENERIC, strength := -1.0) -> Array[RigidBody3D]:
	if not shatterable or _is_shattered or _restoring:
		return [] as Array[RigidBody3D]
	if (strength if strength >= 0.0 else damage) < damage_resistance(type):
		damage = 0.0
	damage *= damage_multiplier(type) * weak_point_factor(point, type)
	if damage <= 0.0:
		_emit_break(&"deflect", point, velocity.length(), [] as Array[RigidBody3D])
		return [] as Array[RigidBody3D]
	if _rebar != null:
		_damage_rebar(point, damage, type)
	elif _rigid_body != null and _rigid_body.has_meta(&"ms_rebar_wall"):
		# A piece hanging on a rod: the hit shakes the rod too.
		var wall: Variant = _rigid_body.get_meta(&"ms_rebar_wall")
		if is_instance_valid(wall) and (wall as ShatterableMesh3D)._rebar != null:
			(wall as ShatterableMesh3D)._damage_rebar(point, damage, type)
	if deformable and _dent != null:
		_apply_dent(point, velocity, damage)
		return [] as Array[RigidBody3D]
	_damage += damage
	var enough := _damage + 1e-6 >= hit_points
	if break_radius > 0.0 and hit_points > 1.0:
		# Walls that break locally count the hits per spot.
		enough = _add_spot_damage(point, damage)
	if not enough:
		if show_cracks:
			_add_crack(point, velocity)
		_emit_break(&"crack", point, velocity.length(), [] as Array[RigidBody3D])
		return [] as Array[RigidBody3D]
	if break_radius <= 0.0:
		_clear_cracks()
	return shatter(point, velocity)


## [local position, damage] per hit spot of a locally breaking mesh.
var _hit_spots: Array = []


## Adds damage to the spot at [param point]; true when it has run out of hit points.
func _add_spot_damage(point: Vector3, damage: float) -> bool:
	var local := global_transform.affine_inverse() * point
	var r := _local_break_radius()
	var spot: Array = []
	for sp: Array in _hit_spots:
		if (sp[0] as Vector3).distance_to(local) < r:
			spot = sp
			break
	if spot.is_empty():
		spot = [local, 0.0]
		_hit_spots.append(spot)
	spot[1] = float(spot[1]) + damage
	if float(spot[1]) + 1e-6 >= hit_points:
		_hit_spots.erase(spot)
		return true
	return false


## How much a hit of [param type] counts (see the Damage Types settings).
func damage_multiplier(type: DamageType) -> float:
	match type:
		DamageType.DAMAGE_BLUNT:
			return blunt_multiplier
		DamageType.DAMAGE_SHARP:
			return sharp_multiplier
		DamageType.DAMAGE_PIERCING:
			return piercing_multiplier
		DamageType.DAMAGE_EXPLOSIVE:
			return explosive_multiplier
		DamageType.DAMAGE_IMPACT:
			return impact_multiplier
	return 1.0


## Damage factor of the [ShatterWeakPoint] children at [param point] (global).
func weak_point_factor(point: Vector3, type: DamageType) -> float:
	var f := 1.0
	for c in get_children():
		if c is ShatterWeakPoint:
			f = maxf(f, (c as ShatterWeakPoint).factor_for(point, type))
	return f


## Minimum hit strength of [param type] that does any damage.
func damage_resistance(type: DamageType) -> float:
	match type:
		DamageType.DAMAGE_BLUNT:
			return blunt_resistance
		DamageType.DAMAGE_SHARP:
			return sharp_resistance
		DamageType.DAMAGE_PIERCING:
			return piercing_resistance
		DamageType.DAMAGE_EXPLOSIVE:
			return explosive_resistance
		DamageType.DAMAGE_IMPACT:
			return impact_resistance
	return 0.0


## A body of [param mass] crashed into this mesh at [param relative_velocity]
## (global). Does damage according to [member impact_energy_per_hit_point].
## Called by [ShatterImpactSource]; call it yourself for custom impacts.
func receive_impact(point: Vector3, relative_velocity: Vector3, mass: float) -> void:
	if not impact_damage:
		return
	var speed := relative_velocity.length()
	if speed < min_impact_speed:
		return
	var energy := 0.5 * mass * speed * speed
	var damage := energy / maxf(1.0, impact_energy_per_hit_point)
	if damage >= 0.05:
		hit(point, relative_velocity, damage, DamageType.DAMAGE_IMPACT)


## Area damage, e.g. a grenade: every ShatterableMesh3D within [param radius]
## of [param point] takes up to [param damage] hit points (less further away),
## and loose rigid bodies in the radius are pushed with up to [param force]
## (velocity change in units per second). Returns the new fragments.
static func explode_at(context: Node, point: Vector3, radius: float, damage := 3.0, force := 8.0) -> Array[RigidBody3D]:
	var made: Array[RigidBody3D] = []
	var tree := context.get_tree()
	for n in tree.get_nodes_in_group(ALL_GROUP):
		var target := n as ShatterableMesh3D
		if target == null or not is_instance_valid(target) or target.is_shattered() or target.mesh == null and target._chunk_data == null:
			continue
		var box := target.global_transform * target._source_mesh().get_aabb()
		var closest := point.clamp(box.position, box.end)
		var dist := closest.distance_to(point)
		if dist > radius:
			continue
		var falloff := 1.0 - dist / radius
		var dir := (closest - point).normalized() if dist > 1e-4 else Vector3.UP
		var got := target.hit(closest, dir * force * falloff * 2.0, damage * falloff, DamageType.DAMAGE_EXPLOSIVE)
		for b in got:
			b.linear_velocity += ((b.global_position - point).normalized()) * force * falloff
		made.append_array(got)
	# Push everything loose (fragments, crates) away.
	var space := context.get_viewport().world_3d.direct_space_state if context.get_viewport() != null else null
	if space != null:
		var sphere := SphereShape3D.new()
		sphere.radius = radius
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = sphere
		q.transform = Transform3D(Basis(), point)
		for hit_info in space.intersect_shape(q, 256):
			var rb := hit_info["collider"] as RigidBody3D
			if rb == null or made.has(rb) or rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_KINEMATIC:
				continue
			var d := rb.global_position.distance_to(point)
			var f := maxf(0.0, 1.0 - d / radius)
			if rb.freeze:
				rb.freeze = false
				_set_nav_obstacle(rb, false)
			rb.linear_velocity += (rb.global_position - point).normalized() * force * f
	return made


func _fragment_layer() -> int:
	return intact_collision_layer if fragments_inherit_layers else fragment_collision_layer


func _fragment_mask() -> int:
	return intact_collision_mask if fragments_inherit_layers else fragment_collision_mask


## Remaining hit points (see [member hit_points]).
func get_remaining_hit_points() -> float:
	if break_radius > 0.0 and hit_points > 1.0:
		# Locally breaking: the most damaged spot counts.
		var worst := 0.0
		for sp: Array in _hit_spots:
			worst = maxf(worst, float(sp[1]))
		return maxf(0.0, hit_points - worst)
	return maxf(0.0, hit_points - _damage)


func _emit_break(kind: StringName, point: Vector3, strength: float, bodies: Array[RigidBody3D]) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	_last_damage_time = now
	if _restore_root != null and is_instance_valid(_restore_root):
		_restore_root._last_damage_time = now
	var harmless := kind == &"crack" or kind == &"deflect" or kind == &"dent" or kind == &"overload"
	if not harmless:
		shattered.emit(bodies)
	broke.emit(kind, point, strength, bodies)
	if not harmless:
		_request_navigation_update()
	_spawn_effect(kind, point, strength)


func _spawn_effect(kind: StringName, point: Vector3, strength: float) -> void:
	if not is_inside_tree():
		return
	var host: Node = get_tree().current_scene if get_tree().current_scene != null else get_tree().root
	var particles := ShatterEffects.create(effect_material, kind, strength)
	if particles != null:
		host.add_child(particles)
		particles.global_position = point
	var minor := kind == &"crack" or kind == &"deflect" or kind == &"dent"
	if break_effect != null and not minor:
		var fx := break_effect.instantiate()
		host.add_child(fx)
		if fx is Node3D:
			(fx as Node3D).global_position = point
		get_tree().create_timer(effect_lifetime).timeout.connect(fx.queue_free)
	var pool: Array[AudioStream] = _sounds_for(kind)
	var stream: AudioStream = null
	if not pool.is_empty():
		stream = pool.pick_random()
	elif kind in [&"shatter", &"partial", &"collapse", &"tear"]:
		stream = break_sound
	_play_sound(stream, point)


func _sounds_for(kind: StringName) -> Array[AudioStream]:
	match kind:
		&"crack":
			return crack_sounds
		&"slice":
			return slice_sounds
		&"blunt":
			return blunt_sounds
		&"deflect":
			return deflect_sounds
		&"dent":
			return dent_sounds
		&"tear":
			return tear_sounds if not tear_sounds.is_empty() else break_sounds
		&"collapse":
			return collapse_sounds if not collapse_sounds.is_empty() else break_sounds
		&"overload":
			return overload_sounds
		&"restore":
			return restore_sounds
		&"shatter", &"partial":
			return break_sounds
	return [] as Array[AudioStream]


func _play_sound(stream: AudioStream, point: Vector3) -> void:
	if not is_inside_tree():
		return
	var host: Node = get_tree().current_scene if get_tree().current_scene != null else get_tree().root
	if stream != null:
		var player := AudioStreamPlayer3D.new()
		player.stream = stream
		player.volume_db = break_sound_volume_db
		player.pitch_scale = 1.0 + randf_range(-sound_pitch_variance, sound_pitch_variance)
		host.add_child(player)
		player.global_position = point
		player.play()
		player.finished.connect(player.queue_free)


func _add_crack(point: Vector3, velocity: Vector3) -> void:
	var decal := Decal.new()
	decal.texture_albedo = crack_texture if crack_texture != null else _crack_image()
	decal.size = Vector3(crack_size, crack_size * 0.6, crack_size)
	decal.cull_mask = layers
	decal.upper_fade = 0.0
	decal.lower_fade = 0.0
	# Project along the hit direction (or towards the centre if unknown).
	var dir := velocity.normalized() if velocity.length_squared() > 1e-6 else (global_position - point).normalized()
	if dir.length_squared() < 1e-6:
		dir = Vector3.FORWARD
	var up := -dir
	var side := up.cross(Vector3.UP if absf(up.y) < 0.95 else Vector3.RIGHT).normalized()
	var fwd := side.cross(up)
	var orient := Basis(side, up, fwd).rotated(up, randf() * TAU)
	add_child(decal)
	decal.global_transform = Transform3D(orient, point)
	decal.scale = Vector3.ONE / global_transform.basis.get_scale()
	_cracks.append(decal)


func _clear_cracks() -> void:
	for d in _cracks:
		if is_instance_valid(d):
			d.queue_free()
	_cracks.clear()


var _cut_decals: Array = []
static var _generated_cut_mark: Texture2D
static var _cut_glow_textures := {}

## Visual layer used only to receive cut marks: the mesh and its pieces get
## it, so a mark never paints the floor or neighbours.
const CUT_MARK_LAYER := 1 << 19


## Paints the cut along [param plane] onto the remaining mesh and the pieces
## (a thin decal box around the plane: the cut face plus a line around it).
func _add_cut_marks(plane: Plane, bodies: Array[RigidBody3D], box: AABB) -> void:
	if not cut_marks or not is_inside_tree():
		return
	var center := plane.project(box.get_center())
	var extent := box.size.length() * 1.05
	var n := plane.normal.normalized()
	var side := n.cross(Vector3.UP if absf(n.y) < 0.95 else Vector3.RIGHT).normalized()
	var basis := Basis(side, n, side.cross(n))
	var hosts: Array[Node3D] = []
	for b in bodies:
		hosts.append(b)
		for c in b.get_children():
			if c is VisualInstance3D:
				(c as VisualInstance3D).layers |= CUT_MARK_LAYER
	if not _is_shattered:
		hosts.append(self)
		layers |= CUT_MARK_LAYER
		if _chunk_root != null:
			for c in _chunk_root.get_children():
				if c is VisualInstance3D:
					(c as VisualInstance3D).layers |= CUT_MARK_LAYER
	var albedo := cut_mark_texture if cut_mark_texture != null else _cut_mark_image()
	for h in hosts:
		var d := Decal.new()
		d.texture_albedo = albedo
		d.modulate = cut_mark_color
		d.cull_mask = CUT_MARK_LAYER
		d.size = Vector3(extent, maxf(cut_mark_width, 0.002), extent)
		d.upper_fade = 0.15
		d.lower_fade = 0.15
		if cut_glow_energy > 0.0:
			d.texture_emission = _cut_glow_texture(cut_glow_color)
			d.emission_energy = cut_glow_energy
		h.add_child(d)
		d.global_transform = Transform3D(basis, center)
		if h == self:
			d.scale = Vector3.ONE / global_transform.basis.get_scale()
			_cut_decals.append(d)
		if cut_glow_energy <= 0.0 and cut_mark_lifetime <= 0.0:
			continue
		var tween := d.create_tween()
		if cut_glow_energy > 0.0:
			tween.tween_property(d, "emission_energy", 0.0, maxf(0.05, cut_glow_time)).set_ease(Tween.EASE_OUT)
		if cut_mark_lifetime > 0.0:
			tween.tween_interval(maxf(0.0, cut_mark_lifetime - (cut_glow_time if cut_glow_energy > 0.0 else 0.0)))
			tween.tween_property(d, "modulate:a", 0.0, 0.6)
			tween.tween_callback(d.queue_free)


## A generated mark texture: a soft, slightly streaky darkening.
static func _cut_mark_image() -> Texture2D:
	if _generated_cut_mark == null:
		_generated_cut_mark = ImageTexture.create_from_image(_streak_image(Color.WHITE))
	return _generated_cut_mark


static func _cut_glow_texture(color: Color) -> Texture2D:
	var key := color.to_html()
	if not _cut_glow_textures.has(key):
		_cut_glow_textures[key] = ImageTexture.create_from_image(_streak_image(color))
	return _cut_glow_textures[key]


static func _streak_image(color: Color) -> Image:
	var size := 128
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var noise := FastNoiseLite.new()
	noise.seed = 11
	noise.frequency = 0.05
	for y in size:
		for x in size:
			# Streaks along X (the blade's path), a little grain across.
			var v := 0.75 + 0.25 * noise.get_noise_2d(x * 0.15, y * 2.0)
			img.set_pixel(x, y, Color(color.r * v, color.g * v, color.b * v, clampf(v, 0.0, 1.0)))
	return img


## A generated crack texture: jagged lines branching out from the centre.
static func _crack_image() -> Texture2D:
	if _generated_crack != null:
		return _generated_crack
	var size := 256
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var draw_line := func(a: Vector2, b: Vector2, width: float) -> void:
		var steps := int(a.distance_to(b)) + 1
		for k in steps:
			var p := a.lerp(b, float(k) / steps)
			for dx in range(-int(width), int(width) + 1):
				for dy in range(-int(width), int(width) + 1):
					var q := Vector2i(int(p.x) + dx, int(p.y) + dy)
					if q.x >= 0 and q.y >= 0 and q.x < size and q.y < size and Vector2(dx, dy).length() <= width:
						img.set_pixelv(q, Color(0.05, 0.04, 0.03, 0.9))
	var branches: Array = []
	for i in 7:
		branches.append([Vector2(size / 2.0, size / 2.0), rng.randf() * TAU, 2.0, 0])
	while not branches.is_empty():
		var br: Array = branches.pop_back()
		var p: Vector2 = br[0]
		var ang: float = br[1]
		var width: float = br[2]
		var depth: int = br[3]
		var length := rng.randf_range(30.0, 70.0) / (1.0 + depth * 0.6)
		var segments := 5
		for k in segments:
			ang += rng.randf_range(-0.5, 0.5)
			var q := p + Vector2(cos(ang), sin(ang)) * length / segments
			draw_line.call(p, q, width)
			p = q
		if depth < 2 and width > 0.6:
			branches.append([p, ang + rng.randf_range(-0.8, 0.8), width * 0.6, depth + 1])
			if rng.randf() < 0.6:
				branches.append([p, ang + rng.randf_range(-1.2, 1.2), width * 0.5, depth + 1])
	_generated_crack = ImageTexture.create_from_image(img)
	return _generated_crack

#endregion


#region Weight

var _world_volume := -1.0


## Volume of the intact mesh in world units (cached).
func get_world_volume() -> float:
	if _world_volume < 0.0:
		var src := _source_mesh()
		if src == null:
			return 0.0
		var scl := global_transform.basis.get_scale() if is_inside_tree() else scale
		_world_volume = absf(ShatterGeometry.from_mesh(src).get_volume() * scl.x * scl.y * scl.z)
	return _world_volume


## Weight of the intact mesh in kg ([member total_mass] or volume * density).
func get_total_mass() -> float:
	return total_mass if total_mass > 0.0 else get_world_volume() * density


## kg per cubic unit that the pieces use, so their weights add up to the original.
func get_effective_density() -> float:
	if total_mass > 0.0:
		return total_mass / maxf(1e-6, get_world_volume())
	return density

#endregion


#region Reinforcement

var _rebar: ShatterRebar
## Segment index -> Array of PinJoint3D holding pieces on it.
var _rebar_joints := {}
var _rebar_node: MultiMeshInstance3D


func _init_rebar() -> void:
	_rebar = ShatterRebar.new()
	_rebar.build(mesh.get_aabb(), rebar_pattern, rebar_spacing, rebar_offset, rebar_layers,
			rebar_thickness, rebar_strength)
	var mat := rebar_material
	if mat == null:
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.32, 0.2, 0.14)
		m.metallic = 0.7
		m.roughness = 0.6
		mat = m
	_rebar_node = MultiMeshInstance3D.new()
	_rebar_node.name = "Rebar"
	_rebar_node.multimesh = _rebar.make_multimesh(mat)
	_rebar_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_rebar_node.layers = layers
	add_child(_rebar_node, false, Node.INTERNAL_MODE_BACK)


## How hard each damage type is on steel rods (blasts tear them, bullets
## and clubs need many hits).
const REBAR_DAMAGE := {
	DamageType.DAMAGE_EXPLOSIVE: 2.5,
	DamageType.DAMAGE_BLUNT: 0.5,
	DamageType.DAMAGE_PIERCING: 0.5,
	DamageType.DAMAGE_IMPACT: 0.5,
	DamageType.DAMAGE_SHARP: 0.25,
}


func _damage_rebar(point: Vector3, damage: float, type := DamageType.DAMAGE_GENERIC) -> void:
	var local := global_transform.affine_inverse() * point
	var r := maxf(_local_break_radius(), rebar_spacing.length() * 0.5)
	if type == DamageType.DAMAGE_EXPLOSIVE:
		r *= 1.5
	_on_rebar_cut(_rebar.damage(local, r, damage * float(REBAR_DAMAGE.get(type, 1.0))))
	_update_rebar_support.call_deferred()


## Rod segments no longer connected to standing wall or ground fall away
## (with the pieces hanging on them).
func _update_rebar_support() -> void:
	if _rebar == null or _chunk_data == null:
		return
	var count := _chunk_data.get_fragment_count()
	if _rebar_chunk_count != count:
		_map_rebar_chunks()
	var ok := _rebar.connected_to_anchor(func(i: int) -> bool:
		for c in _rebar_seg_chunks[i]:
			if c < _chunk_nodes.size() and _chunk_nodes[c] != null:
				return true # still embedded in concrete that stands
		return false, rebar_max_span)
	var lost := PackedInt32Array()
	for i in _rebar.segment_count():
		if _rebar.is_alive(i) and ok[i] == 0:
			_rebar.health[i] = 0.0
			lost.append(i)
	if not lost.is_empty():
		_on_rebar_cut(lost)


var _rebar_seg_chunks: Array[PackedInt32Array] = []
var _rebar_chunk_count := -1


## Which chunks each rod segment runs through.
func _map_rebar_chunks() -> void:
	_rebar_chunk_count = _chunk_data.get_fragment_count()
	_rebar_seg_chunks.clear()
	_rebar_seg_chunks.resize(_rebar.segment_count())
	for c in _rebar_chunk_count:
		var center := _chunk_data.offsets[c]
		var reach := 0.0
		for p in _chunk_data.hulls[c]:
			reach = maxf(reach, p.length())
		reach *= 0.7
		for i in _rebar.segment_count():
			var q := Geometry3D.get_closest_point_to_segment(center, _rebar.seg_a[i], _rebar.seg_b[i])
			if q.distance_to(center) <= reach:
				_rebar_seg_chunks[i].append(c)


## Hides cut segments and drops the pieces hanging on them.
func _on_rebar_cut(cut: PackedInt32Array) -> void:
	for i in cut:
		_rebar.hide_segment(i)
		for j: Variant in _rebar_joints.get(i, []):
			if is_instance_valid(j):
				var body := (j as Node).get_parent() as RigidBody3D
				(j as Node).queue_free()
				if body != null:
					body.sleeping = false
		_rebar_joints.erase(i)


## Hangs a freshly broken-off piece on the nearest rod running through it.
func _pin_to_rebar(body: RigidBody3D, center: Vector3, hull: PackedVector3Array) -> void:
	var reach := 0.0
	for p in hull:
		reach = maxf(reach, p.length())
	var found := _rebar.nearest(center, reach * 0.8)
	if found.is_empty():
		return
	var seg: int = found[0]
	# A loose hold: the piece can sag and swing a little on its rod.
	var joint := Generic6DOFJoint3D.new()
	joint.name = "RebarPin"
	body.add_child(joint)
	joint.global_position = global_transform * (found[1] as Vector3)
	for axis in ["x", "y", "z"]:
		joint.set("linear_limit_%s/enabled" % axis, true)
		joint.set("linear_limit_%s/upper_distance" % axis, rebar_slack)
		joint.set("linear_limit_%s/lower_distance" % axis, -rebar_slack)
		joint.set("angular_limit_%s/enabled" % axis, false)
	joint.node_a = joint.get_path_to(body)
	body.set_meta(&"ms_rebar_wall", self)
	if not _rebar_joints.has(seg):
		_rebar_joints[seg] = []
	(_rebar_joints[seg] as Array).append(joint)
	body.angular_damp = maxf(body.angular_damp, 1.5)

#endregion


#region Load

var _load_timer := 0.0
var _current_load := 0.0


## Weight currently resting on this mesh (kg), as of the last check.
func get_current_load() -> float:
	return _current_load


## Weight this mesh can carry right now (damage lowers it).
func get_load_capacity() -> float:
	var health := 1.0
	if hit_points > 1.0:
		health = clampf(get_remaining_hit_points() / hit_points, 0.0, 1.0)
	return max_load * health


func _check_load() -> void:
	if _source_mesh() == null or not is_inside_tree():
		return
	var box := global_transform * _source_mesh().get_aabb()
	var top := box.end.y
	var shape := BoxShape3D.new()
	shape.size = Vector3(box.size.x, load_height, box.size.z)
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), Vector3(box.get_center().x, top - 0.05 + load_height * 0.5, box.get_center().z))
	if _rigid_body != null:
		q.exclude = [_rigid_body.get_rid()]
	var total := 0.0
	var seen := {}
	for hit_info in get_world_3d().direct_space_state.intersect_shape(q, 64):
		var c: Object = hit_info["collider"]
		if c == null or seen.has(c) or c == _static_body:
			continue
		seen[c] = true
		if c is RigidBody3D:
			var rb := c as RigidBody3D
			# Falling things do impact damage instead; only resting weight counts.
			if rb.collision_layer != 0 and rb.linear_velocity.length() < 1.5:
				total += rb.mass
		elif c is Node and (c as Node).has_meta(&"ms_mass"):
			total += float((c as Node).get_meta(&"ms_mass"))
	_current_load = total
	if total > get_load_capacity():
		_emit_break(&"overload", Vector3(box.get_center().x, top, box.get_center().z), total, [] as Array[RigidBody3D])
		_clear_cracks()
		shatter(Vector3(box.get_center().x, top, box.get_center().z), Vector3.DOWN * 2.0)

#endregion


#region Deformation

var _dent: ShatterDent
var _dent_mesh: ArrayMesh
var _dent_dirty := false
## [local position, damage] of the spots that were dented.
var _dent_spots: Array = []
var _dent_collision_pending := false


func _local_dent_resolution() -> float:
	var scl := global_transform.basis.get_scale() if is_inside_tree() else scale
	return maxf(0.005, dent_resolution / maxf(0.001, maxf(scl.x, maxf(scl.y, scl.z))))


## Subdivides the mesh for denting (at start and after a restore).
func _init_dent() -> void:
	var mats: Array = []
	for s in mesh.get_surface_count():
		mats.append(get_active_material(s))
	_dent = ShatterDent.new()
	_dent.build(ShatterGeometry.from_mesh(mesh), _local_dent_resolution())
	_dent_spots.clear()
	_dent_dirty = false
	var m := _dent.to_mesh()
	var smap := _dent.get_output_surface_map()
	mesh = m
	for s in smap.size():
		var src := smap[s]
		var mat: Material = (interior_material if interior_material != null else (mats[0] if not mats.is_empty() else null)) \
				if src < 0 else (mats[src] if src < mats.size() else null)
		set_surface_override_material(s, mat)
	_dent_mesh = null


## Shows the current dent state (a separate mesh, so the original stays for restore).
func _show_dent_mesh(materials := false) -> void:
	if _dent_mesh == null or mesh != _dent_mesh:
		_dent_mesh = ArrayMesh.new()
		materials = true
	_dent.to_mesh(_dent_mesh)
	mesh = _dent_mesh
	if materials:
		var interior := interior_material if interior_material != null else _material_for_source(0)
		var smap := _dent.get_output_surface_map()
		for s in smap.size():
			set_surface_override_material(s, interior if smap[s] < 0 else _material_for_source(smap[s]))
	if _static_body != null and not _dent_collision_pending:
		_dent_collision_pending = true
		get_tree().create_timer(0.2).timeout.connect(_update_dent_collision)


func _update_dent_collision() -> void:
	_dent_collision_pending = false
	if _static_body != null and is_instance_valid(_static_body) and mesh != null and not _is_shattered:
		var col := _static_body.get_child(0) as CollisionShape3D
		if col != null:
			col.shape = mesh.create_trimesh_shape()


## The cutting and breaking code works on the dented shape.
func _sync_dent_geom() -> void:
	if _dent != null and _dent_dirty:
		_base_geom = _dent.to_geometry()
		_dent_dirty = false


var _relax_timer := 0.0


## Springback and healing of the dented spots.
func _update_dent(delta: float) -> void:
	if dent_heal_rate > 0.0 and not _dent_spots.is_empty():
		for sp: Array in _dent_spots.duplicate():
			sp[1] = float(sp[1]) - dent_heal_rate * delta
			if float(sp[1]) <= 0.0:
				_dent_spots.erase(sp)
	if not _dent.is_relaxing():
		return
	# A few mesh updates per second are enough for the eye.
	_relax_timer += delta
	if _relax_timer < 0.06:
		return
	var step := _relax_timer
	_relax_timer = 0.0
	var amount := 1.0 if springback_time <= 0.0 else clampf(1.0 - exp(-step * 3.0 / springback_time), 0.0, 1.0)
	_dent.relax(amount)
	_dent_dirty = true
	_show_dent_mesh()


func _apply_dent(point: Vector3, velocity: Vector3, damage: float) -> void:
	var local := global_transform.affine_inverse() * point
	var scl := global_transform.basis.get_scale()
	var s := maxf(0.001, minf(scl.x, minf(scl.y, scl.z)))
	var mats_ready := _original_mesh != null
	_remember_original()
	if not _dent.dent(local, dent_radius / s, dent_depth * damage / s, max_dent_depth / s, dent_springback):
		return
	_dent_dirty = true
	_show_dent_mesh(not mats_ready)
	_emit_break(&"dent", point, velocity.length(), [] as Array[RigidBody3D])
	if tear_damage <= 0.0:
		return
	# Damage adds up per spot; enough of it tears a piece out there.
	var r := dent_radius / s
	var spot: Array = []
	for sp: Array in _dent_spots:
		if (sp[0] as Vector3).distance_to(local) < r:
			spot = sp
			break
	if spot.is_empty():
		spot = [local, 0.0]
		_dent_spots.append(spot)
	spot[1] = float(spot[1]) + damage
	if float(spot[1]) >= tear_damage:
		_dent_spots.erase(spot)
		_partial_queue.append([point, velocity, tear_radius])
		if _partial_task < 0:
			_start_partial()

#endregion


#region Preview, debug view and presets

var _debug_view: ShatterDebugView
var _preview_queued := false


func _queue_preview() -> void:
	if not Engine.is_editor_hint() or _preview_queued:
		return
	_preview_queued = true
	_update_preview.call_deferred()


## Editor: (re)builds the exploded preview of the fracture.
func _update_preview() -> void:
	_preview_queued = false
	if not Engine.is_editor_hint() or not is_inside_tree():
		return
	if _debug_view != null:
		_debug_view.queue_free()
		_debug_view = null
	if not preview_fracture or mesh == null:
		return
	var data := fracture_data if _has_valid_data() else _build(Vector3.INF)
	_debug_view = ShatterDebugView.new()
	add_child(_debug_view) # not owned: never saved with the scene
	var materials: Array = []
	for s in mesh.get_surface_count():
		materials.append(get_active_material(s))
	var interior := interior_material if interior_material != null else get_active_material(0)
	_debug_view.show_pieces(data, materials, interior, preview_spread)
	if show_support_graph:
		var graph := FractureData.support_graph(data, _height_axis(), _anchor_height(), _support_tolerance())
		var pts := PackedVector3Array()
		var center := Vector3.ZERO
		for o in data.offsets:
			center += o
		center /= maxf(1.0, data.offsets.size())
		for o in data.offsets:
			pts.append(o + (o - center) * preview_spread)
		_debug_view.show_graph(pts, graph["neighbors"], graph["anchored"], PackedByteArray(), _marker_size())


func _marker_size() -> float:
	return clampf(_source_mesh().get_aabb().size.length() * 0.015, 0.02, 0.2)


## Runtime: turns the live support graph (chunk mode) on or off.
func set_debug_view(on: bool) -> void:
	debug_support_view = on


func _update_debug_view() -> void:
	if Engine.is_editor_hint() or not is_inside_tree():
		return
	var chunked := break_radius > 0.0 and partial_mode == PartialMode.PARTIAL_CHUNKS
	var wanted := debug_support_view and show_support_graph and chunked and not _is_shattered
	if not wanted:
		if _debug_view != null:
			_debug_view.queue_free()
			_debug_view = null
		return
	if _debug_view == null:
		_debug_view = ShatterDebugView.new()
		add_child(_debug_view)
	if _chunk_data == null:
		# Not hit yet: show the graph of the chunks it will break into.
		var data := _get_data(Vector3.INF)
		if data == null or data.get_fragment_count() == 0:
			return
		var graph := FractureData.support_graph(data, _height_axis(), _anchor_height(), _support_tolerance())
		_debug_view.show_graph(data.offsets, graph["neighbors"], graph["anchored"], PackedByteArray(), _marker_size())
		return
	var alive := PackedByteArray()
	alive.resize(_chunk_nodes.size())
	for i in _chunk_nodes.size():
		alive[i] = 1 if _chunk_nodes[i] != null else 0
	_debug_view.show_graph(_chunk_data.offsets, _chunk_neighbors, _chunk_anchored, alive, _marker_size())


func _apply_preset(p: Preset) -> void:
	match p:
		Preset.PRESET_STONE:
			effect_material = ShatterEffects.EffectMaterial.STONE
			fragment_count = 18
			uniformity = 0.5
			fragment_count_variance = 0.2
			fracture_grain = Vector3.ONE
			explosion_speed = 2.5
			random_spin = 3.0
			density = 250.0
		Preset.PRESET_GLASS:
			effect_material = ShatterEffects.EffectMaterial.GLASS
			fragment_count = 40
			uniformity = 0.05
			fragment_count_variance = 0.3
			fracture_grain = Vector3.ONE
			explosion_speed = 4.0
			random_spin = 9.0
			density = 250.0
			small_fragment_volume = 0.001
			small_fragment_lifetime = 3.0
		Preset.PRESET_WOOD:
			effect_material = ShatterEffects.EffectMaterial.WOOD
			fragment_count = 14
			uniformity = 0.6
			fragment_count_variance = 0.2
			fracture_grain = Vector3(1.0, 0.25, 1.0)
			explosion_speed = 2.0
			random_spin = 4.0
			density = 60.0
		Preset.PRESET_CONCRETE_WALL:
			effect_material = ShatterEffects.EffectMaterial.STONE
			fragment_count = 140
			uniformity = 0.7
			fracture_grain = Vector3.ONE
			break_radius = 0.6
			partial_mode = PartialMode.PARTIAL_CHUNKS
			support_check = true
			explosion_speed = 1.5
			density = 240.0
		Preset.PRESET_CERAMIC:
			effect_material = ShatterEffects.EffectMaterial.CERAMIC
			fragment_count = 8
			uniformity = 0.8
			fragment_count_variance = 0.25
			fracture_grain = Vector3.ONE
			explosion_speed = 2.0
			random_spin = 5.0
			density = 200.0
		Preset.PRESET_METAL:
			effect_material = ShatterEffects.EffectMaterial.METAL
			fragment_count = 6
			uniformity = 0.8
			fracture_grain = Vector3.ONE
			explosion_speed = 1.5
			random_spin = 2.0
			density = 780.0
			hit_points = 3.0
			blunt_multiplier = 0.25
			sharp_multiplier = 0.1
			piercing_multiplier = 0.5
			piercing_resistance = 3.0
			explosive_multiplier = 1.0
			impact_multiplier = 0.2
			cut_resistance = 9.0
			cut_marks = true
			cut_glow_energy = 6.0
	notify_property_list_changed()
	_queue_preview()

#endregion


#region Fracture data

func _build(impact_local: Vector3) -> FractureData:
	# After a cut or partial break the current shape lives in _base_geom
	# (with surface ids of the original mesh, so materials still match).
	var geom := _base_geom if _base_geom != null else ShatterGeometry.from_mesh(_source_mesh())
	var cells := FractureData.compute_cells_grained(geom, fracture_grain, fragment_count, random_seed,
			interior_uv_scale, impact_local, impact_bias, impact_radius, fragment_count_variance, uniformity)
	return FractureData.from_cells(_source_mesh(), cells)


func _get_data(impact_local: Vector3) -> FractureData:
	if fracture_at_impact:
		return _build(impact_local)
	if _has_valid_data():
		return fracture_data
	_join_task()
	_sync_dent_geom()
	if _base_geom != null:
		# The shape changed (cut or partly broken): fracture what is left.
		return _build(Vector3.INF)
	if not _pending_cells.is_empty():
		fracture_data = _data_from_pending()
		_share_result(fracture_data)
		return fracture_data
	if _share_key != "" and not _share_registered:
		var variants: Array = _shared.get(_share_key, [])
		if not variants.is_empty():
			fracture_data = variants.pick_random()
			return fracture_data
	fracture_data = _build(Vector3.INF)
	_share_result(fracture_data)
	return fracture_data


func _share_result(data: FractureData) -> void:
	if _share_key == "" or data == null or data.get_fragment_count() == 0:
		return
	if not _shared.has(_share_key):
		_shared[_share_key] = []
	(_shared[_share_key] as Array).append(data)
	if _share_registered:
		_shared_pending[_share_key] = maxi(0, int(_shared_pending.get(_share_key, 1)) - 1)
		_share_registered = false


func _has_valid_data() -> bool:
	# Pre-fractured data only fits the untouched mesh.
	return _base_geom == null and fracture_data != null and fracture_data.source_mesh == _source_mesh() \
			and fracture_data.get_fragment_count() > 0


func _join_task() -> void:
	if _task_id >= 0:
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_id = -1

#endregion


func _get_configuration_warnings() -> PackedStringArray:
	var w := PackedStringArray()
	if mesh == null:
		w.append("Assign a closed (watertight) mesh to shatter.")
	elif fracture_data != null and fracture_data.source_mesh != mesh:
		w.append("The baked fracture belongs to a different mesh. Bake again.")
	return w
