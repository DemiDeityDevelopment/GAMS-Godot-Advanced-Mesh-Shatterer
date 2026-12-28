@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterableMesh3D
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
## &"notch" (a blade cut in without cutting through, see [method notch]),
## &"dent" (a [member deformable] mesh was pushed in), &"tear" (a piece tore
## out of a dented mesh), &"punch" (a hole punched, see [method punch]) or
## &"overload" (too much weight, see [member max_load]).
## [param strength] is the impact speed (0 if unknown).
signal broke(kind: StringName, point: Vector3, strength: float, fragments: Array[RigidBody3D])
## Emitted when [method restore] has finished and the mesh is whole again.
signal restored
## Emitted for every new loose piece (break, cut, notch, tear, collapse), e.g.
## to drop loot, count score or attach your own scripts. Nothing listens by
## default: connect it in your game.
signal fragment_spawned(body: RigidBody3D)

## Group that every restorable GAMSShatterableMesh3D joins, for
## get_tree().call_group(GAMSShatterableMesh3D.RESTORE_GROUP, "restore").
const RESTORE_GROUP := &"mesh_shatterer_restorable"
## Group of all GAMSShatterableMesh3D nodes at runtime.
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

## What a piece flying home does when a wall (anything static) is in its
## way, see [member restore_blocked].
enum RestoreBlocked {
	## Flies straight through.
	BLOCKED_PASS_THROUGH,
	## Stops at the wall and comes home once the way is free (e.g. the wall
	## was destroyed); after [member restore_wait_limit] seconds it passes
	## through after all (0 = waits for ever). The repair waits for it.
	BLOCKED_WAIT,
	## Flies over the wall in an arc.
	BLOCKED_GO_AROUND,
}

## What parts cut off do right after the cut, see [member cut_parts_rest].
enum CutRest {
	## The tool decides (the rest_parts argument of [method slice] and
	## [method strike], e.g. a switch on the sword).
	CUT_REST_TOOL,
	## Cut parts always stay where they are until something disturbs them.
	CUT_REST_ALWAYS,
	## Cut parts always fall right away (also if the tool wants them to rest).
	CUT_REST_NEVER,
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

enum AnchorMode {
	## Parts that still reach down to the mesh's lowest point stay.
	ANCHOR_GROUND,
	## Parts that still touch a painted anchor region stay.
	ANCHOR_REGIONS,
	## Either of the two.
	ANCHOR_BOTH,
}

enum FracturePattern {
	## Voronoi pieces spread over the whole mesh.
	PATTERN_RANDOM,
	## Spider web of rings and rays around the hit point.
	PATTERN_RADIAL,
	## Inverted spider web: a big piece at the hit point, ever smaller shards
	## towards the edges (and those fall out first).
	PATTERN_RADIAL_INVERSE,
	## Straight cuts on a grid: box-shaped pieces (cubes with
	## [member pattern_cell_size]), the mesh's surface trims the outer ones.
	PATTERN_GRID,
	## Parallel slabs (plywood, slate, a stack of plates).
	PATTERN_LAYERS,
	## Rows of bricks, every other row shifted by half a brick.
	PATTERN_BRICKS,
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

## All settings from a file (see [GAMSShatterProfile]): this mesh becomes an exact
## copy of the one the profile was saved from, and follows the file while
## linked (those settings are hidden here, see [member profile_overrides]).
## "Save as Profile" creates one from this mesh.
@export var profile: GAMSShatterProfile:
	set(value):
		profile = value
		if profile != null:
			profile.apply_to(self, profile_overrides)
		notify_property_list_changed()
## Settings that keep this mesh's own value although a profile is linked
## (names as in the inspector, e.g. "hit_points"). In the editor, "Override a
## setting..." adds one and "Use profile" gives it back.
@export var profile_overrides := PackedStringArray():
	set(value):
		profile_overrides = value
		notify_property_list_changed()
@export_tool_button("Save as Profile", "Save") var _save_profile_button := _save_as_profile
@export_tool_button("Unlink Profile (keep values)", "Unlinked") var _unlink_profile_button := _unlink_profile

## Applies a set of matching settings. Change single values afterwards to fine-tune.
@export var preset := Preset.PRESET_CUSTOM:
	set(value):
		preset = value
		# Only when picked in the inspector, not when a scene loads (that
		# would overwrite values tuned after choosing the preset).
		if value != Preset.PRESET_CUSTOM and is_node_ready():
			_apply_preset(value)

## Other ways this mesh can break, each a [GAMSShatterBreakStyle] with a name
## (crumble, splinter, cubes, ...). A weapon picks one:
## [code]hit(point, velocity, damage, type, strength, &"crumble")[/code];
## without a name (or an unknown one) the mesh's own settings apply.
@export var break_styles: Array[GAMSShatterBreakStyle] = []

## What it is made of, shared with other meshes (see [GAMSShatterMaterial]). Its
## values replace the matching settings below when the game starts.
@export var shatter_material: GAMSShatterMaterial
@export_tool_button("Apply Material Now", "Load") var _apply_material_button := _apply_material_in_editor

## Off: the inspector hides rarely needed fine-tuning settings (see
## [constant ADVANCED_SETTINGS]) while they have their default value. Only
## the inspector changes; every setting still works from code and profiles.
@export var show_all_settings := false:
	set(value):
		show_all_settings = value
		notify_property_list_changed()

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
## Random pieces, or a spider web around the hit point (rings of shards,
## like safety glass, ice or a stone slab hit hard). The web is computed at
## the moment of the hit.
@export var fracture_pattern := FracturePattern.PATTERN_RANDOM
## Grid / layers / bricks: pieces along local X, Y and Z (layers use Y,
## bricks are rows along Y of bricks along X, Z bricks deep).
@export var pattern_cells := Vector3i(4, 4, 4)
## Grid / layers / bricks: > 0 makes every cell this size (in the mesh's
## units) instead, so the pieces are real cubes whatever the mesh's shape.
@export_range(0.0, 10.0, 0.01, "or_greater") var pattern_cell_size := 0.0
## Grid / layers / bricks: 0 = perfectly straight cuts, 1 = seeds moved by up
## to a whole cell (more natural, less regular).
@export_range(0.0, 1.0) var pattern_jitter := 0.0
## Grid / layers / bricks: turns the whole layout (degrees), e.g. slanted
## layers or a grid that isn't aligned with the mesh.
@export var pattern_rotation := Vector3.ZERO
## Grid / layers / bricks: the layout stays where it was on the whole mesh,
## also for what is left after breaks and for parts that were cut off, so
## their bricks line up with the original. Off = every part lays out its own
## pattern in its own bounds.
@export var pattern_follows_original := true
## Spider web: number of rings and of shards per ring.
@export_range(1, 12) var radial_rings := 4
@export_range(3, 32) var radial_rays := 10
## Spider web: the shards first stay in place and fall out one after another
## within this many seconds (the ones at the impact first). 0 = all at once.
@export var crack_hold_time := 0.0
## With [member crack_hold_time]: the pieces still in place feel gravity
## too. Parts that no longer hang together with a piece resting on something
## solid (a pillar, the ground) fall at once, e.g. a bridge middle once both
## ends are gone or cut off. false: what is left stands as if glued in place.
@export var crumble_gravity := false
## With [member crumble_gravity]: how far (metres) what is left may stick out
## past its last support before it breaks off.
@export_range(0.0, 10.0, 0.05, "or_greater") var crumble_overhang := 1.5
## Material for the inner (broken) faces, e.g. a StandardMaterial3D with an
## albedo texture. Falls back to the first surface's material.
@export var interior_material: Material
## Scale of the planar UVs on the inner faces (higher = texture repeats more).
@export var interior_uv_scale := 1.0
## Baked result. Created by the "Bake Fracture" button.
@export var fracture_data: GAMSFractureData
## Makes every piece watertight right after it is cut out: corners that
## nearly meet are joined, T-junctions split and any hole left in a cut face
## is filled, so no piece has gaps (a few ms per break; off = as before).
@export var repair_pieces := true
## Compute the fracture in a background thread on ready if nothing is baked.
@export var precompute_on_ready := true
## Once the fracture is ready, also build the pieces' collision shapes
## (one mesh per frame), so even the first break doesn't build any. The
## shapes are shared by every break of this fracture (see GAMSShatterPool).
@export var prepare_pieces_on_ready := true
## Take loose pieces from the shared piece pool and give them back instead
## of creating and freeing them (see [GAMSShatterPool]; off = as before).
@export var use_piece_pool := true
## Adds this many empty pieces to the shared piece pool on ready (see
## [GAMSShatterPool]), so the first breaks don't create nodes. 0 = none.
@export var pool_prewarm := 0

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
## A part cut off a locally breaking mesh (a wall) keeps breaking locally
## once it is loose: single pieces still break off, and pieces that lose
## their connection to the rest drop away (instead of the next hit breaking
## the whole part).
@export var keep_local_breaks := true
## How partial breaking works, see [enum PartialMode].
@export var partial_mode := PartialMode.PARTIAL_CHUNKS
## Partial breaking on a static mesh: parts that are no longer connected to
## the bottom of the mesh (its lowest point in the world) lose support and fall.
@export var support_check := true
## What holds a static mesh in place when it is cut, notched or partly
## broken: the ground (everything that still reaches down to the mesh's
## lowest point stays), painted anchor regions (everything that still
## touches one stays: a sign on a wall, a lamp on a ceiling), or both.
@export var anchor_mode := AnchorMode.ANCHOR_GROUND:
	set(value):
		anchor_mode = value
		update_editor_rebar_preview()
		update_configuration_warnings()
## Anchor regions (boxes in the mesh's own space), painted with the toolbar's
## "Paint Anchor" tool. Used when [member anchor_mode] is Regions or Both.
@export var anchor_regions: Array[AABB] = []:
	set(value):
		anchor_regions = value
		update_editor_rebar_preview()
		update_configuration_warnings()
## Size of an anchor region painted with one click.
@export var anchor_paint_size := 0.3
## Chunk walls: how much each link of the support graph (the mortar between
## two pieces) carries, in kg; bigger contacts carry more. The weight of the
## pieces above flows down through the links, and an overloaded link gives
## way: a wall with a big hole sags in under its own weight. 0 = links never
## give way (only the support check).
@export var link_strength := 0.0
## Share of a link's strength a hit takes from the links around it (cracks
## spread, the wall gets weaker where it was hit).
@export_range(0.0, 1.0) var link_wear := 0.25
## Chunk walls: hit points of every piece. A hit damages the pieces around it
## (less further away) and only the ones without hit points break out.
## 0 = as before: the hits per spot count and the whole spot breaks.
@export var piece_hit_points := 0.0
## Painted regions (mesh space) that make pieces and links in them weaker or
## stronger, with the factor of the same index in [member strength_factors]
## (toolbar: "Paint Strength").
@export var strength_regions: Array[AABB] = []:
	set(value):
		strength_regions = value
		update_editor_rebar_preview()
@export var strength_factors := PackedFloat32Array():
	set(value):
		strength_factors = value
		update_editor_rebar_preview()
## Factor and size of a strength region painted with one click (below 1 =
## weaker, e.g. crumbly mortar; above 1 = stronger).
@export var strength_paint_factor := 0.3
@export var strength_paint_size := 0.5
## Support check: parts whose centre of mass is outside the area they stand
## on tip over too (e.g. half an arch).
@export var topple_check := true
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
## Cuts: speed given to parts cut off, at right angles to the cut, in units
## per second. Positive pushes them away from the cut (the parts spring
## apart), negative pulls them towards it (they fall back against the rest).
## Adds to the push of the blade (the push_velocity of [method slice]).
@export_range(-20.0, 20.0, 0.1, "or_greater", "or_less") var cut_push := 0.0
## Cuts: whether parts cut off stay in place (start at rest, so a clean cut
## can't be seen until something knocks the part, a shot hits it or what it
## stands on breaks away) or fall right away. A push (the blade's or
## [member cut_push]) always moves them. See [enum CutRest].
@export var cut_parts_rest := CutRest.CUT_REST_TOOL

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
## Friction and bounce of the pieces (and of the intact rigid body), e.g.
## slippery ice or bouncy rubber. Empty = the engine default.
@export var fragment_physics_material: PhysicsMaterial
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
## RigidBody3D with a [GAMSShatterImpactSource] child (cars, thrown objects).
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
## Bullets (piercing hits) leave holes: a decal where they hit.
@export var bullet_holes := false
@export var bullet_hole_size := 0.08
## Tint of the hole: dark for wood or stone, light for glass (cracked star).
@export var bullet_hole_color := Color(0.06, 0.05, 0.05, 0.95)
## Hole image (alpha = hole). Empty = a generated one.
@export var bullet_hole_texture: Texture2D
## Oldest holes disappear beyond this number.
@export var max_bullet_holes := 40
## Show crack decals where the mesh was hit but didn't break yet.
@export var show_cracks := true
@export var crack_size := 0.7
## Crack image (black lines on transparent). Empty = a generated one.
@export var crack_texture: Texture2D
## Built-in particles (no assets needed): dust, shards, splinters or sparks
## in the style of the material, sized by the kind of damage.
@export var effect_material := GAMSShatterEffects.EffectMaterial.NONE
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
## Creaking while the mesh is overloaded (see [member overload_delay]).
@export var strain_sounds: Array[AudioStream] = []
## A hinge ([GAMSShatterHinge]) tore off.
@export var hinge_sounds: Array[AudioStream] = []
## Broken pieces hitting something (the floor, each other).
@export var debris_impact_sounds: Array[AudioStream] = []
## Pieces slower than this make no impact sound.
@export var debris_impact_min_speed := 2.5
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
@export var rebar := false:
	set(value):
		rebar = value
		update_editor_rebar_preview()
## Layout of the rods in the wall's plane.
@export var rebar_pattern := GAMSShatterRebar.Pattern.PATTERN_GRID:
	set(value):
		rebar_pattern = value
		update_editor_rebar_preview()
## Distance between rods along the wall's length (x) and height (y).
@export var rebar_spacing := Vector2(0.35, 0.35):
	set(value):
		rebar_spacing = value
		update_editor_rebar_preview()
## Shifts the pattern within the wall.
@export var rebar_offset := Vector2.ZERO:
	set(value):
		rebar_offset = value
		update_editor_rebar_preview()
## Rod layers across the wall's thickness.
@export_range(1, 3) var rebar_layers := 1:
	set(value):
		rebar_layers = value
		update_editor_rebar_preview()
@export var rebar_thickness := 0.025:
	set(value):
		rebar_thickness = value
		update_editor_rebar_preview()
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
## Rods only inside these boxes (local space), e.g. painted in the editor with
## the Mesh Shatterer toolbar. Empty = rods everywhere.
@export var rebar_regions: Array[AABB] = []:
	set(value):
		rebar_regions = value
		update_editor_rebar_preview()
## Size of a box painted with the "Paint Rebar" tool.
@export var rebar_paint_size := 0.6

@export_group("Load")
## Weight (kg) this mesh can carry. Everything resting on top counts, also
## what is stacked on that (up to [member load_height]); characters count
## with their [code]ms_mass[/code] meta. Damage lowers the limit (with
## [member hit_points] > 1: by the share of hit points lost). Too much
## weight breaks the mesh. 0 = no limit.
@export var max_load := 0.0:
	set(value):
		max_load = value
		update_configuration_warnings()
## Where the weight lies counts (like a real plank): [member max_load] is
## what it carries in the middle between its supports; nearer a support it
## carries more (right above one, almost anything), on an overhanging end
## (a diving board) less. Several weights add up by where they lie. The
## supports are found under the mesh by itself; resting on something along
## its whole length, it never breaks from weight. It breaks where it bends
## most. false: only the total weight counts.
@export var load_leverage := false:
	set(value):
		load_leverage = value
		update_configuration_warnings()
## With [member load_leverage]: an overloaded mesh lying on more than two
## supports breaks only up to the supports around the spot that gave way.
## It is cut above those supports; only the overloaded part shatters, the
## rest stays whole on its supports and keeps carrying. An overhanging end
## on a mesh with other supports breaks off at its support.
@export var break_to_support := false:
	set(value):
		break_to_support = value
		update_configuration_warnings()
## How high above the mesh stacked bodies still count.
@export var load_height := 3.0
## Seconds between load checks.
@export var load_check_interval := 0.25
## Overloaded meshes creak and crack for this long before they give way
## (take the weight off in time and nothing happens). 0 = break at once.
@export var overload_delay := 2.0

@export_group("Fragment Budget")
## Upper limit for loose fragments of all GAMSShatterableMesh3D nodes together.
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
## Cuts, notches and punches of meshes with at least this many triangles
## are computed on a worker thread: no hitch in the game, the result shows a
## frame or two later. The call then returns no bodies (the [signal broke]
## signal brings them). 0 = always right away.
@export var background_cut_triangles := 2000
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
## Only small pieces count down: a piece at least as big as a usual piece of
## this mesh may always break again, so big chunks keep breaking
## like the mesh itself and only splinters stop.
@export_range(0, 4) var fragment_shatter_depth := 0
## Piece count when a fragment breaks again.
@export_range(2, 64) var refracture_count := 5
## Fragments smaller than this volume (after scaling) don't break again.
@export var min_refracture_volume := 0.002

@export_group("Restore")
## Keep track of all pieces (also pieces of pieces) so [method restore] can
## fly them back and rebuild the mesh. The node is hidden, not freed, when it breaks.
@export var restorable := false:
	set(value):
		restorable = value
		update_configuration_warnings()
## How the pieces get back, see [enum RestoreStyle].
@export var restore_style := RestoreStyle.RESTORE_FLY_BACK:
	set(value):
		restore_style = value
		update_configuration_warnings()
## Seconds the pieces take to fly back ([constant RESTORE_FLY_BACK]).
@export var restore_duration := 1.5
## The pieces stay solid on their way home: they push loose objects and
## the player aside and can't be walked through. Walls and other static
## things don't stop them (they pass through). false: they fly home without
## collision.
@export var restore_keeps_collision := false:
	set(value):
		restore_keeps_collision = value
		update_configuration_warnings()
## What a piece does when a wall is between it and its home
## ([constant RESTORE_FLY_BACK]), see [enum RestoreBlocked].
@export var restore_blocked := RestoreBlocked.BLOCKED_PASS_THROUGH:
	set(value):
		restore_blocked = value
		update_configuration_warnings()
## [constant BLOCKED_WAIT]: seconds a piece waits at a wall before it passes
## through. 0 = it waits until the way is free. [constant BLOCKED_GO_AROUND]:
## seconds a piece tries to climb past a wall (or to come down onto its
## home) before it passes through (0 = until 30 m up, or 10 s above its home).
@export_range(0.0, 60.0, 0.5, "or_greater") var restore_wait_limit := 5.0
## Repairs itself this many seconds after the last damage (crack, break or
## cut). 0 = only when [method restore] is called.
@export var auto_restore_delay := 0.0:
	set(value):
		auto_restore_delay = value
		update_configuration_warnings()
## [constant RESTORE_REWIND]: how many seconds of motion are recorded at most.
@export var rewind_max_time := 8.0
## [constant RESTORE_REWIND]: playback speed (1 = the same speed as the
## destruction, 2 = twice as fast).
@export var rewind_speed := 1.0
## Rigid meshes: [method restore] (G in the demo) also brings the body back
## to [member home_position] / [member home_rotation], whether it broke or just
## rolled away. Both zero = the place where it started.
@export var return_to_home := false
## Global position the body returns to.
@export var home_position := Vector3.ZERO
## Global rotation (degrees) the body returns to.
@export var home_rotation := Vector3.ZERO
@export_tool_button("Use Current Position", "ToolMove") var _use_position_button := _use_current_position
@export_tool_button("Use Current Rotation", "ToolRotate") var _use_rotation_button := _use_current_rotation

@export_group("Save & Load")
## Included in [method save_scene_state] / [GAMSShatterSaveState] together with
## all its pieces. Off: this mesh is left as it is when a state is loaded.
@export var persist_state := true
## Storage for this mesh alone, used by [method save_state] and [method load_state].
@export var state_resource: GAMSShatterSaveState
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
## With [member debris_blocks_navigation]: resting pieces lower than this
## (in metres, as they lie) don't block, agents step over them; only bigger
## chunks do. 0 = every piece blocks.
@export var navigation_debris_min_height := 0.3
## With [member debris_blocks_navigation]: pieces smaller than this (cubic
## metres, by their bounding box) never block: agents kick them aside.
@export var navigation_debris_min_volume := 0.02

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
## Runtime: this mesh may show the outlines of the pieces it breaks into
## (turned on for all such meshes with [method set_outline_view], the demo's
## O key). Green = still in place, red = fallen out, turning from green to red
## = about to fall out ([member crack_hold_time]).
@export var debug_fracture_outlines := false:
	set(value):
		debug_fracture_outlines = value
		_update_outline_view()

@export_tool_button("Bake Fracture", "Edit") var _bake_button := bake
@export_tool_button("Preview Break", "Play") var _preview_break_button := preview_break
@export_tool_button("Clear Bake", "Remove") var _clear_button := clear_bake

const _OWNER_META := &"shatterable_mesh_3d"
## Collision hulls of loose pieces are shrunk by this factor (see _spawn_fragments).
const FRAGMENT_HULL_SCALE := 0.96
## Pre-split chunks are drawn this much larger than they are, so the
## sub-pixel gaps between neighbours don't show as hairline cracks.
const CHUNK_OVERLAP := 1.002

var _task_id := -1
var _pending_cells: Array[GAMSShatterGeometry] = []
var _pending_prepared := {}
var _task_out: Array = []
var _static_body: StaticBody3D
var _rigid_body: RigidBody3D
## True if this node created [member _rigid_body] (and owns it).
var _owns_rigid_body := false


## True if the rigid body belongs to this mesh (made by it, or the body of a
## piece this plugin spawned): its collision shapes may be replaced. A
## RigidBody3D you made yourself keeps its own shapes.
func _body_is_ours() -> bool:
	return _rigid_body != null and is_instance_valid(_rigid_body) and (_owns_rigid_body or _rigid_body.has_meta(&"ms_fragment"))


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
## The precise break still running was made before a restore: its result is
## thrown away when it is done (restore doesn't wait for it).
var _partial_stale := false
## Counts the restores of this mesh (restore root); a precise break of a
## piece started before the last one is thrown away too.
var _restore_generation := 0
var _partial_generation := 0


func _generation_root() -> GAMSShatterableMesh3D:
	return _restore_root if _restore_root != null and is_instance_valid(_restore_root) else self
## Geometry of the intact part, with surface ids of the original mesh.
var _base_geom: GAMSShatterGeometry
## Active material per surface of the original mesh.
var _base_materials: Array[Material] = []

# Partial breaking (chunks) state.
var _chunk_data: GAMSFractureData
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
var _restore_root: GAMSShatterableMesh3D
## Home transform of this node's body, in the restore root's frame.
var _home_local := Transform3D()
## [body, home transform in root frame] for every piece of this root.
var _restore_items: Array = []
var _restoring := false
var _saved_layers := Vector2i(-1, -1)

## Shared fracture results: key -> Array[GAMSFractureData].
static var _shared := {}
## Shared computations in flight: key -> int.
static var _shared_pending := {}


## Drops all shared fracture results (e.g. when changing levels).
static func clear_shared_cache() -> void:
	_shared.clear()
	_shared_pending.clear()


## Returns the GAMSShatterableMesh3D behind a collider from a ray or contact,
## or null. Works for generated colliders, user-provided rigid bodies and
## a GAMSShatterableMesh3D that is a child of the hit body.
static func find_from_collider(collider: Object) -> GAMSShatterableMesh3D:
	if collider == null:
		return null
	if collider.has_meta(_OWNER_META):
		var o: Object = collider.get_meta(_OWNER_META)
		return o as GAMSShatterableMesh3D if is_instance_valid(o) else null
	if collider is Node:
		for c in (collider as Node).get_children():
			if c is GAMSShatterableMesh3D:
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
	return _partial_task >= 0 or _cut_task >= 0


func _ready() -> void:
	if Engine.is_editor_hint():
		update_editor_rebar_preview.call_deferred()
		return
	if shatter_material != null:
		shatter_material.apply_to(self)
	add_to_group(ALL_GROUP)
	if outline_view_on and debug_fracture_outlines:
		_update_outline_view.call_deferred()
	if restorable or return_to_home:
		add_to_group(RESTORE_GROUP)
	if load_state_on_ready and state_resource != null and not state_resource.is_empty():
		load_state.call_deferred()
	if return_to_home and home_position == Vector3.ZERO and home_rotation == Vector3.ZERO:
		home_position = global_position
		home_rotation = global_rotation_degrees
	if rebar and mesh != null:
		_init_rebar()
	if pool_prewarm > 0:
		GAMSShatterPool.prewarm(pool_prewarm)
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
				var own := _user_rigid_body()
				if own != null:
					_attach_rigid_body(own)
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
## The mesh placed in the scene that this piece came from (null for that mesh).
var _origin: GAMSShatterableMesh3D


## Deformable pieces (cut halves) waiting for their subdivision.
static var _dent_queue: Array = []


static func _drain_precompute_queue() -> void:
	var frame := Engine.get_physics_frames()
	if frame == _precompute_frame:
		return
	_precompute_frame = frame
	while not _dent_queue.is_empty():
		var d: Variant = _dent_queue.pop_front()
		if is_instance_valid(d) and (d as Node).is_inside_tree() and not (d as GAMSShatterableMesh3D)._is_shattered 				and (d as GAMSShatterableMesh3D)._dent == null:
			(d as GAMSShatterableMesh3D)._init_dent()
			return
	while not _precompute_queue.is_empty():
		var n: Variant = _precompute_queue.pop_front()
		if is_instance_valid(n) and (n as Node).is_inside_tree() and not (n as GAMSShatterableMesh3D)._is_shattered:
			(n as GAMSShatterableMesh3D)._start_precompute()
			return


## Turns the finished background work into a GAMSFractureData (main thread).
func _data_from_pending() -> GAMSFractureData:
	var data := GAMSFractureData.from_prepared(_source_mesh(), _pending_prepared)
	if _pending_prepared.has("concave"):
		_concave_cache = 1 if _pending_prepared["concave"] else 0
	var parts: Array = _pending_prepared.get("parts", [])
	if parts.size() == data.get_fragment_count():
		data.collision_parts = parts
	_pending_cells = []
	_pending_prepared = {}
	return data


func _uses_prefracture() -> bool:
	return not deformable and not fracture_at_impact and not _is_radial() and (break_radius <= 0.0 or partial_mode == PartialMode.PARTIAL_CHUNKS)


func _start_precompute() -> void:
	if not shatterable or mesh == null or not (_uses_prefracture() or _breaks_whole_when_hit()) or _has_valid_data():
		return
	if share_fracture:
		_share_key = "%d|%d|%d|%.4f|%.4f|%.4f|%s|%d|%s|%.4f|%.4f|%s" % [mesh.get_instance_id(), fragment_count,
				random_seed, fragment_count_variance, uniformity, interior_uv_scale, fracture_grain,
				fracture_pattern, pattern_cells, pattern_cell_size, pattern_jitter, pattern_rotation]
		var wanted := 1 if random_seed != 0 else shared_variants
		var have: int = (_shared.get(_share_key, []) as Array).size() + int(_shared_pending.get(_share_key, 0))
		if have >= wanted:
			return # Reuse a shared result at shatter time.
		_shared_pending[_share_key] = int(_shared_pending.get(_share_key, 0)) + 1
		_share_registered = true
	if precompute_on_ready:
		# Read the mesh here; only the pure geometry work runs on the worker.
		var geom := GAMSShatterGeometry.from_mesh(mesh)
		var c := fragment_count
		var s := random_seed
		var uvs := interior_uv_scale
		var cv := fragment_count_variance
		var un := uniformity
		var grain := fracture_grain
		var known_concave := _concave_cache
		var rp := repair_pieces
		var bricks := fracture_pattern == FracturePattern.PATTERN_BRICKS
		var seeds := _pattern_seeds(geom) if _is_pattern() and not bricks else PackedVector3Array()
		var pc := pattern_cells
		var ps := pattern_cell_size
		var pj := pattern_jitter
		var pr := pattern_rotation
		var pf := _pattern_frame()
		# The worker writes only into [code]out[/code], never into this node:
		# a piece may be freed while its preparation still runs (waiting for
		# it then stalled the frame by up to 200 ms when many pieces were
		# freed at once, e.g. after restoring).
		var out := []
		_task_out = out
		_task_id = WorkerThreadPool.add_task(func() -> void:
			var cells: Array[GAMSShatterGeometry]
			if bricks:
				cells = GAMSFractureData.cells_from_bricks(geom, pc, ps, pj, pr, s, uvs, pf)
			elif not seeds.is_empty():
				cells = GAMSFractureData.cells_from_seeds(geom, seeds, uvs)
			else:
				cells = GAMSFractureData.compute_cells_grained(geom, grain, c, s, uvs, Vector3.INF, 0.0, 0.0, cv, un)
			var prepared := GAMSFractureData.prepare_cells(cells, rp)
			# Also the expensive collision work for concave meshes (torus, rock).
			var concave := known_concave == 1 or (known_concave < 0 and not geom.is_roughly_convex())
			prepared["concave"] = concave
			if concave:
				prepared["parts"] = GAMSFractureData.compound_hulls(cells)
			out.append(prepared)
			out.append(cells))


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_drop_task()
		_drop_cut()
		_drop_refracture()


func _exit_tree() -> void:
	# The fracture preparation keeps running (it touches nothing of this
	# node); it is collected when the node comes back or is freed.
	_wait_shown_repair()
	_drop_cut()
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
	if prepare_pieces_on_ready and not _pieces_prepared and _pieces_frame != Engine.get_physics_frames() and not Engine.is_editor_hint() and _uses_prefracture() and _has_valid_data():
		_pieces_frame = Engine.get_physics_frames() # one mesh per frame
		_pieces_prepared = true
		prepare_pieces()
	if _cut_task >= 0 and WorkerThreadPool.is_task_completed(_cut_task):
		_settle_cut()
	if _refrac_task >= 0 and _refrac_for != _base_geom and WorkerThreadPool.is_task_completed(_refrac_task):
		_drop_refracture() # for a shape that changed again meanwhile
	if _refrac_task < 0 and _refrac_for != _base_geom and _wants_refracture():
		_start_refracture()
	if _partial_task >= 0 and WorkerThreadPool.is_task_completed(_partial_task):
		_finish_partial()
	if _shown_repair_task >= 0 and WorkerThreadPool.is_task_completed(_shown_repair_task):
		_finish_shown_repair()
	if fracture_data != null and _chunk_data == null and (_prepare_step >= 0 or _prepared_for != fracture_data):
		_prepare_chunks_step()
	if _recording:
		_record(delta)
	if _dent != null:
		_update_dent(delta)
	if max_load > 0.0 and not _is_shattered and not _restoring and not Engine.is_editor_hint():
		_load_timer += delta
		if _load_timer >= load_check_interval:
			_load_timer = 0.0
			_check_load()
	if _last_damage_time >= 0.0:
		_last_damage_time += delta
	if auto_restore_delay > 0.0 and restorable and _restore_root == null and not _restoring \
			and (_is_damaged() or _damage > 0.0) and _last_damage_time >= 0.0 \
			and _last_damage_time >= auto_restore_delay:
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
	hull.points = _thicken_hull(pts)
	return hull


## A RigidBody3D of the game's own that carries this mesh (its parent).
func _user_rigid_body() -> RigidBody3D:
	return get_parent() as RigidBody3D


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
	if fragment_physics_material != null and body.physics_material_override == null:
		body.physics_material_override = fragment_physics_material
	if total_mass > 0.0:
		body.mass = total_mass
	body.set_meta(_OWNER_META, self)
	if break_impact_speed > 0.0 or impact_damage:
		body.contact_monitor = true
		body.max_contacts_reported = maxi(body.max_contacts_reported, 4)
		body.body_entered.connect(_on_body_entered)


func _on_body_entered(other: Node) -> void:
	if _is_shattered or _busy_restoring() or _age < impact_grace_time:
		return
	var other_velocity := Vector3.ZERO
	if other is RigidBody3D:
		other_velocity = (other as RigidBody3D).linear_velocity
	var speed := (_prev_velocity - other_velocity).length()
	if break_impact_speed > 0.0 and speed >= break_impact_speed:
		# Contact position isn't available here; the body centre is close enough.
		shatter.call_deferred(_rigid_body.global_position - _prev_velocity.normalized() * 0.1)
	elif impact_damage and not (other is RigidBody3D and GAMSShatterableMesh3D.find_from_collider(other) == null 			and (other as Node).get_node_or_null("GAMSShatterImpactSource") != null):
		# Bodies with their own GAMSShatterImpactSource report the hit themselves.
		var m := (other as RigidBody3D).mass if other is RigidBody3D else _rigid_body.mass
		receive_impact.call_deferred(_rigid_body.global_position, _prev_velocity - other_velocity, m)


## Computes the fracture now and stores it in [member fracture_data].
func bake() -> void:
	if mesh == null:
		push_warning("GAMSShatterableMesh3D: no mesh to bake.")
		return
	var t0 := Time.get_ticks_msec()
	var data := _build(Vector3.INF)
	print("GAMSShatterableMesh3D: baked %d fragments in %d ms." % [
			data.get_fragment_count(), Time.get_ticks_msec() - t0])
	_set_fracture_data_undoable(data, "Bake Fracture")


## Plays the break in the editor (or in game, without touching the real mesh):
## the pieces fly apart like with [member explosion_speed], fall and come
## back. Nothing is changed or saved.
func preview_break() -> void:
	if mesh == null or not is_inside_tree():
		return
	if _break_preview != null and is_instance_valid(_break_preview):
		return # already playing
	var data := fracture_data if _has_valid_data() else _build(Vector3.INF)
	if data == null or data.get_fragment_count() == 0:
		return
	_break_preview = Node3D.new()
	_break_preview.name = "BreakPreview"
	add_child(_break_preview, false, Node.INTERNAL_MODE_BACK)
	RenderingServer.instance_set_visible(get_instance(), false)
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var box := mesh.get_aabb()
	var centre := box.get_center()
	var floor_y := box.position.y
	var gravity := global_transform.basis.inverse() * Vector3(0, -9.8, 0)
	var speed := maxf(absf(explosion_speed), 2.0)
	var rng := RandomNumberGenerator.new()
	var pieces: Array = []
	for i in data.get_fragment_count():
		var mi := MeshInstance3D.new()
		mi.mesh = data.meshes[i]
		var smap: PackedInt32Array = data.surface_maps[i]
		for k in smap.size():
			mi.set_surface_override_material(k, interior if smap[k] < 0 else _material_for_source(smap[k]))
		_break_preview.add_child(mi)
		var start := data.offsets[i]
		var dir := (start - centre).normalized() if start.distance_to(centre) > 1e-4 else Vector3.UP
		var vel := global_transform.basis.inverse() * (global_transform.basis * dir).normalized() * speed 				+ Vector3(rng.randf_range(-0.5, 0.5), 1.5, rng.randf_range(-0.5, 0.5))
		var spin := Vector3(rng.randf_range(-6, 6), rng.randf_range(-6, 6), rng.randf_range(-6, 6))
		pieces.append([mi, start, vel, spin])
	var step := func(t: float) -> void:
		for p: Array in pieces:
			var pos: Vector3 = p[1] + p[2] * t + gravity * 0.5 * t * t
			pos.y = maxf(pos.y, floor_y)
			(p[0] as MeshInstance3D).position = pos
			(p[0] as MeshInstance3D).rotation = p[3] * t
	var tween := create_tween()
	tween.tween_method(step, 0.0, 1.4, 1.4)
	tween.tween_interval(0.6)
	tween.tween_callback(func() -> void:
		if is_instance_valid(_break_preview):
			_break_preview.queue_free()
		_break_preview = null
		RenderingServer.instance_set_visible(get_instance(), true))


var _break_preview: Node3D


func clear_bake() -> void:
	_set_fracture_data_undoable(null, "Clear Bake")


## Editor button: copy the material's values into this mesh (Ctrl+Z undoes it).
func _apply_material_in_editor() -> void:
	if shatter_material == null:
		push_warning("GAMSShatterableMesh3D: no shatter_material assigned.")
		return
	var ur: Object = null
	if Engine.is_editor_hint() and Engine.has_singleton(&"EditorInterface"):
		ur = Engine.get_singleton(&"EditorInterface").call(&"get_editor_undo_redo")
	if ur == null:
		shatter_material.apply_to(self)
		return
	ur.call(&"create_action", "Apply Shatter Material", UndoRedo.MERGE_DISABLE, self)
	for p in shatter_material.get_property_list():
		if not (p["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var prop: StringName = p["name"]
		var value: Variant = shatter_material.get(prop)
		if GAMSShatterMaterial.OPTIONAL.has(prop) and value == null or not (prop in self):
			continue
		ur.call(&"add_do_property", self, prop, value)
		ur.call(&"add_undo_property", self, prop, get(prop))
	ur.call(&"commit_action")


func _use_current_position() -> void:
	_set_property_undoable(&"home_position", global_position, "Use Current Position")


func _use_current_rotation() -> void:
	_set_property_undoable(&"home_rotation", global_rotation_degrees, "Use Current Rotation")


func _set_property_undoable(prop: StringName, value: Variant, action: String) -> void:
	var ur: Object = null
	if Engine.is_editor_hint() and Engine.has_singleton(&"EditorInterface"):
		ur = Engine.get_singleton(&"EditorInterface").call(&"get_editor_undo_redo")
	if ur == null:
		set(prop, value)
		return
	ur.call(&"create_action", action, UndoRedo.MERGE_DISABLE, self)
	ur.call(&"add_do_property", self, prop, value)
	ur.call(&"add_undo_property", self, prop, get(prop))
	ur.call(&"commit_action")


## In the editor the change goes through the undo history (Ctrl+Z).
func _set_fracture_data_undoable(data: GAMSFractureData, action: String) -> void:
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
## [param style]: the name of one of [member break_styles] (empty = the
## mesh's own settings).
func shatter(impact_point: Variant = null, impact_velocity := Vector3.ZERO, style: StringName = &"") -> Array[RigidBody3D]:
	var st := get_break_style(style)
	if st == null:
		return _shatter_core(impact_point, impact_velocity)
	var old := st.apply_to(self)
	var outer := _active_style
	_active_style = st
	var bodies := _shatter_core(impact_point, impact_velocity)
	_active_style = outer
	GAMSShatterBreakStyle.restore(self, old)
	return bodies


func _shatter_core(impact_point: Variant, impact_velocity: Vector3) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	_settle_cut()
	if not shatterable or _is_shattered or _busy_restoring() or _source_mesh() == null or not is_inside_tree():
		return bodies
	var gt := global_transform
	var impact_global: Vector3 = gt.origin if impact_point == null else impact_point

	if break_radius > 0.0:
		if partial_mode == PartialMode.PARTIAL_CHUNKS:
			return _break_chunks(impact_global, impact_velocity)
		# The style goes with the hit: the break is computed later.
		_partial_queue.append([impact_global, impact_velocity, -1.0, _active_style, _blast])
		if _partial_task < 0:
			_start_partial()
		return bodies

	var data := _get_data(gt.affine_inverse() * impact_global)
	if data == null or data.get_fragment_count() == 0:
		return bodies
	_remember_original()
	bodies = _spawn_fragments(data, impact_global, impact_velocity, crack_hold_time <= 0.0)
	_release_at.clear()
	_release_turn.clear()
	_held.clear()
	if crack_hold_time > 0.0:
		_hold_and_release(bodies, impact_global, impact_velocity)
	_finish_shattered()
	_emit_break(&"shatter", impact_global, impact_velocity.length(), bodies)
	return bodies


## Marks the mesh as fully broken: frees it, or hides it if restorable.
func _finish_shattered() -> void:
	_is_shattered = true
	_update_debug_view.call_deferred()
	_stop_home_tween() # broken on the way home: stays where it broke
	if restorable and _restore_root == null:
		_set_intact_enabled(false)
		return
	if not _held.is_empty() and (free_after_shatter or (_rigid_body != null and _owns_rigid_body)):
		# Pieces still fall out one by one (their timers run on this node):
		# hide now, free once they are all out.
		_set_intact_enabled(false)
		if _static_body != null:
			_static_body.collision_layer = 0
		if _rigid_body != null:
			_rigid_body.freeze = true
		var doomed: Node = _rigid_body if _rigid_body != null and (free_after_shatter or _owns_rigid_body) else self
		get_tree().create_timer(crack_hold_time + 1.0).timeout.connect(doomed.queue_free)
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
		if body is RigidBody3D and not _flying_home:
			(body as RigidBody3D).freeze = false


# A material_override paints every surface, the broken ones too. Once the
# mesh has broken faces it is moved to the outer surfaces only (they already
# use it, see _material_for_source), so cut and broken faces look the same.
var _saved_material_override: Material


func _hide_material_override() -> void:
	if material_override != null:
		_saved_material_override = material_override
		material_override = null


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
	_wear_links(local, radius, 1.0)
	return _break_chunk_list(picked, impact_global, impact_velocity)


## Breaks the chunks [param picked] out (with a burst) and lets whatever
## loses its hold fall.
func _break_chunk_list(picked: Array[int], impact_global: Vector3, impact_velocity: Vector3) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	bodies = _spawn_fragments(_release_chunks(picked), impact_global, impact_velocity)
	_update_debug_view.call_deferred()
	var loose_bodies: Array[RigidBody3D] = []
	var loose: Array[int] = []
	if _uses_support():
		loose = _unsupported_chunks()
	elif keep_local_breaks and _body_is_ours():
		loose = _detached_chunks()
	if not loose.is_empty():
		# No burst: these just lost their support (or their hold) and drop.
		loose_bodies = _release_loose_chunks(loose, impact_global, null)
	loose_bodies.append_array(_settle_links(impact_global, null))
	if _body_is_ours() and _rigid_body != null and is_instance_valid(_rigid_body):
		_update_chunk_mass()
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


## Lowest height that anchors parts (the ground), or NAN when only anchor
## regions hold the mesh.
func _support_anchor_y() -> float:
	return NAN if anchor_mode == AnchorMode.ANCHOR_REGIONS else _anchor_height()


## The painted anchor regions that count (none in ground mode).
func _support_regions() -> Array[AABB]:
	return anchor_regions if anchor_mode != AnchorMode.ANCHOR_GROUND else ([] as Array[AABB])


func _support_tolerance() -> float:
	return maxf(1e-4, (global_transform.basis * _source_mesh().get_aabb().size).length() * 1e-3)


func _uses_support() -> bool:
	return support_check and body_mode == BodyMode.BODY_STATIC


## Removes the given chunks from the intact mesh and returns their data.
func _release_chunks(indices: Array[int]) -> GAMSFractureData:
	var sub := GAMSFractureData.new()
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


## Drops chunks that lost their hold. With [member keep_local_breaks] the
## ones still joined to each other fall as one part (bricks stay bricks and
## the part can be broken further); otherwise every chunk falls on its own.
func _release_loose_chunks(loose: Array[int], at: Vector3, plane: Variant) -> Array[RigidBody3D]:
	var rods := _rods_by_chunk_group(loose)
	if not keep_local_breaks or loose.size() < 2:
		var made := _spawn_fragments(_release_chunks(loose), at, Vector3.ZERO, false, false, plane)
		_carry_rods_singles(made, loose, rods)
		return made
	var in_set := {}
	for i in loose:
		in_set[i] = true
	var bodies: Array[RigidBody3D] = []
	var singles: Array[int] = []
	var seen := {}
	for start in loose:
		if seen.has(start):
			continue
		var group: Array[int] = []
		var stack: Array[int] = [start]
		seen[start] = true
		while not stack.is_empty():
			var c: int = stack.pop_back()
			group.append(c)
			for nb in _chunk_neighbors[c]:
				if in_set.has(nb) and not seen.has(nb):
					seen[nb] = true
					stack.append(nb)
		if group.size() == 1:
			singles.append(group[0])
		else:
			var part := _spawn_chunk_group(group, at, plane)
			if not part.is_empty():
				_attach_rods(part[0], _rods_inside(rods, group))
			bodies.append_array(part)
	if not singles.is_empty():
		var made := _spawn_fragments(_release_chunks(singles), at, Vector3.ZERO, false, false, plane)
		_carry_rods_singles(made, singles, rods)
		bodies.append_array(made)
	return bodies


## Rod segments of [param chunks]' concrete: for each living segment the
## chunks it runs through (only segments that run through these chunks).
func _rods_by_chunk_group(chunks: Array[int]) -> Dictionary:
	var out := {}
	if _rebar == null or _chunk_data == null:
		return out
	if _rebar_chunk_count != _chunk_data.get_fragment_count():
		_map_rebar_chunks()
	var in_set := {}
	for c in chunks:
		in_set[c] = true
	for i in _rebar.segment_count():
		if not _rebar.is_alive(i) or _rebar_seg_chunks[i].is_empty():
			continue
		var all_in := true
		for c in _rebar_seg_chunks[i]:
			if not in_set.has(c) and c < _chunk_nodes.size() and _chunk_nodes[c] != null:
				all_in = false # also held by concrete that stays
				break
		if all_in:
			out[i] = _rebar_seg_chunks[i]
	return out


## The segments of [param rods] that run only through [param group].
func _rods_inside(rods: Dictionary, group: Array[int]) -> PackedInt32Array:
	var in_set := {}
	for c in group:
		in_set[c] = true
	var segs := PackedInt32Array()
	for i: int in rods:
		var inside := false
		for c in rods[i]:
			if in_set.has(c):
				inside = true
				break
		if inside:
			segs.append(i)
	return segs


## Single falling chunks take their rods along (each segment goes with the
## chunk whose centre is nearest to it).
func _carry_rods_singles(bodies: Array[RigidBody3D], chunks: Array[int], rods: Dictionary) -> void:
	if rods.is_empty() or bodies.is_empty():
		return
	var per_body := {}
	for i: int in rods:
		var mid := global_transform * ((_rebar.seg_a[i] + _rebar.seg_b[i]) * 0.5)
		var best: RigidBody3D = null
		var best_d := INF
		for b in bodies:
			if not is_instance_valid(b):
				continue
			var d := b.global_position.distance_to(mid)
			if d < best_d:
				best_d = d
				best = b
		if best != null:
			if not per_body.has(best):
				per_body[best] = PackedInt32Array()
			(per_body[best] as PackedInt32Array).append(i)
	for b: RigidBody3D in per_body:
		_attach_rods(b, per_body[b])


## Moves rod segments [param segs] from the wall to the falling [param body]
## (shown there, gone from the wall). They are back with the wall on restore.
func _attach_rods(body: RigidBody3D, wanted: PackedInt32Array) -> void:
	if wanted.is_empty() or _rebar == null or _rebar.multimesh == null or not is_instance_valid(body):
		return
	# A segment a piece hangs on stays with the wall (the piece keeps hanging).
	var segs := PackedInt32Array()
	for i in wanted:
		if _rebar.is_alive(i) and (_rebar_joints.get(i, []) as Array).is_empty():
			segs.append(i)
	if segs.is_empty():
		return
	var to_body := body.global_transform.affine_inverse() * global_transform
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _rebar.multimesh.mesh
	mm.instance_count = segs.size()
	for k in segs.size():
		var i := segs[k]
		mm.set_instance_transform(k, to_body * _rebar.multimesh.get_instance_transform(i))
		_rebar.health[i] = 0.0
	var node := MultiMeshInstance3D.new()
	node.name = "Rebar"
	node.multimesh = mm
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.layers = layers
	body.add_child(node)
	_on_rebar_cut(segs)


## One loose part made of several chunks: a rigid GAMSShatterableMesh3D that
## starts in chunk mode with exactly these chunks.
func _spawn_chunk_group(group: Array[int], at: Vector3, plane: Variant) -> Array[RigidBody3D]:
	var sub := _release_chunks(group)
	var center := Vector3.ZERO
	var total := 0.0
	for k in sub.get_fragment_count():
		center += sub.offsets[k] * sub.volumes[k]
		total += sub.volumes[k]
	center = center / maxf(total, 1e-9)
	# One mesh of all chunks (shown until the part's chunks take over) and
	# the hull points of all of them (its first collision shape).
	# One surface per material (a mesh holds at most 256 surfaces: a big part
	# of a wall has more chunks than that).
	var merged := ArrayMesh.new()
	var smap := PackedInt32Array()
	var hull := PackedVector3Array()
	var shifted := GAMSFractureData.new()
	var by_surface := {} # original surface id -> [arrays, ...]
	for k in sub.get_fragment_count():
		var shift := sub.offsets[k] - center
		var m := sub.meshes[k]
		for sidx in m.get_surface_count():
			var arr := m.surface_get_arrays(sidx)
			var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			for j in v.size():
				v[j] += shift
			arr[Mesh.ARRAY_VERTEX] = v
			var key: int = sub.surface_maps[k][sidx] if sidx < sub.surface_maps[k].size() else -1
			if not by_surface.has(key):
				by_surface[key] = []
			(by_surface[key] as Array).append(arr)
		for p in sub.hulls[k]:
			hull.append(p + shift)
		shifted.meshes.append(sub.meshes[k])
		shifted.offsets.append(shift)
		shifted.volumes.append(sub.volumes[k])
		shifted.hulls.append(sub.hulls[k])
		shifted.surface_maps.append(sub.surface_maps[k])
	for key: int in by_surface:
		merged.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _concat_arrays(by_surface[key]))
		smap.append(key)
	var one := GAMSFractureData.new()
	one.meshes.append(merged)
	one.offsets.append(center)
	one.volumes.append(total)
	one.hulls.append(GAMSFractureData.reduce_hull(hull))
	one.surface_maps.append(smap)
	var bodies := _spawn_fragments(one, at, Vector3.ZERO, false, true, plane)
	for b in bodies:
		var part := b.get_node_or_null("Mesh") as GAMSShatterableMesh3D
		if part == null:
			continue
		# The part breaks into exactly these chunks, not a new fracture.
		part._drop_task()
		part._pending_cells.clear()
		shifted.source_mesh = part.mesh
		part.fracture_data = shifted
		part._activate_chunks.call_deferred(shifted)
	return bodies


## Surface arrays of the same format joined into one.
static func _concat_arrays(list: Array) -> Array:
	var out: Array = (list[0] as Array).duplicate()
	if list.size() == 1:
		return out
	for slot in Mesh.ARRAY_MAX:
		if out[slot] == null:
			continue
		if slot == Mesh.ARRAY_INDEX:
			var idx := PackedInt32Array()
			var base := 0
			for a: Array in list:
				var ia: PackedInt32Array = a[Mesh.ARRAY_INDEX]
				for i in ia:
					idx.append(i + base)
				base += (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			out[slot] = idx
			continue
		var joined: Variant = (list[0] as Array)[slot].duplicate()
		for n in range(1, list.size()):
			var part: Variant = (list[n] as Array)[slot]
			if part == null:
				continue
			joined.append_array(part)
		out[slot] = joined
	return out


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
	if topple_check:
		loose.append_array(_toppling_chunks(loose, axis))
	return loose


## A loose part (rigid body) breaking in chunks: every chunk that is no longer
## connected to the biggest group of chunks falls off on its own.
func _detached_chunks() -> Array[int]:
	var n := _chunk_nodes.size()
	var group := PackedInt32Array()
	group.resize(n)
	group.fill(-1)
	var sizes: Array[float] = []
	for start in n:
		if _chunk_nodes[start] == null or group[start] >= 0:
			continue
		var id := sizes.size()
		var volume := 0.0
		var stack: Array[int] = [start]
		group[start] = id
		while not stack.is_empty():
			var c: int = stack.pop_back()
			volume += _chunk_data.volumes[c]
			for nb in _chunk_neighbors[c]:
				if nb < n and _chunk_nodes[nb] != null and group[nb] < 0:
					group[nb] = id
					stack.append(nb)
		sizes.append(volume)
	if sizes.size() <= 1:
		return []
	var keep := 0
	for g in sizes.size():
		if sizes[g] > sizes[keep]:
			keep = g
	var out: Array[int] = []
	for i in n:
		if _chunk_nodes[i] != null and group[i] != keep:
			out.append(i)
	return out


## The loose part weighs what is left of it.
func _update_chunk_mass() -> void:
	var volume := 0.0
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] != null:
			volume += _chunk_data.volumes[i]
	var scl := global_transform.basis.get_scale()
	if volume > 0.0:
		_rigid_body.mass = maxf(0.01, volume * absf(scl.x * scl.y * scl.z) * get_effective_density())


## Parts that are still connected to the ground but would tip over: their
## centre of mass lies outside the area they stand on (half an arch after one
## foot is gone, a wall standing on a sliver).
func _toppling_chunks(loose: Array[int], axis: Vector3) -> Array[int]:
	var n := _chunk_nodes.size()
	var gone := {}
	for i in loose:
		gone[i] = true
	var seen := PackedByteArray()
	seen.resize(n)
	var u := axis.cross(Vector3.RIGHT if absf(axis.x) < 0.9 else Vector3.FORWARD).normalized()
	var v := axis.cross(u).normalized()
	var out: Array[int] = []
	for start in n:
		if _chunk_nodes[start] == null or gone.has(start) or seen[start] == 1:
			continue
		# One connected part.
		var part: Array[int] = []
		var stack: Array[int] = [start]
		seen[start] = 1
		while not stack.is_empty():
			var c: int = stack.pop_back()
			part.append(c)
			for nb in _chunk_neighbors[c]:
				if _chunk_nodes[nb] != null and not gone.has(nb) and seen[nb] == 0:
					seen[nb] = 1
					stack.append(nb)
		var mass := 0.0
		var com := Vector3.ZERO
		var foot := PackedVector2Array()
		for c in part:
			var vol := maxf(_chunk_data.volumes[c], 1e-9)
			mass += vol
			com += _chunk_data.offsets[c] * vol
			if _chunk_anchored[c] == 1:
				for hp in _chunk_data.hulls[c]:
					var p := hp + _chunk_data.offsets[c]
					foot.append(Vector2(p.dot(u), p.dot(v)))
		if foot.size() < 3 or mass <= 0.0:
			continue
		com /= mass
		var hull := Geometry2D.convex_hull(foot)
		var c2 := Vector2(com.dot(u), com.dot(v))
		if hull.size() >= 3 and not Geometry2D.is_point_in_polygon(c2, hull):
			# Allow a little margin: distance to the footprint edge.
			var near := INF
			for k in hull.size() - 1:
				near = minf(near, c2.distance_to(Geometry2D.get_closest_point_to_segment(c2, hull[k], hull[k + 1])))
			if near > _support_tolerance() * 50.0:
				out.append_array(part)
	return out


## Face neighbours and anchors (chunks touching the ground) for the chunks.
func _build_chunk_graph(data: GAMSFractureData) -> void:
	_plane_cache.clear()
	var key := [_height_axis(), _support_anchor_y(), _support_tolerance(), _support_regions().duplicate()]
	var graph: Dictionary
	if _prepared_for == data and _prepared_graph_key == key:
		# A copy: the chunk lists grow and are cleared later (cuts, restore).
		graph = _prepared_graph.duplicate(true)
	else:
		# Not cached: the prepared graph belongs to _prepared_for only.
		graph = GAMSFractureData.support_graph(data, key[0], key[1], key[2], key[3], _is_pattern())
	_chunk_neighbors = graph["neighbors"]
	_chunk_anchored = graph["anchored"]
	_reset_strength(data)


#region Support strength (links and pieces)

var _link_health := {} # Vector2i(a, b) a < b -> 0..1 (wear from hits)
var _link_load := {} # Vector2i -> kg it carried at the last check
var _link_capacity := {} # Vector2i -> kg it can carry (set_link_strength)
var _piece_health := PackedFloat32Array()
var _piece_area_ref := 1.0


func _reset_strength(data: GAMSFractureData) -> void:
	_link_health.clear()
	_link_load.clear()
	_link_capacity.clear()
	_piece_health.resize(data.get_fragment_count())
	var mean := 0.0
	for i in data.get_fragment_count():
		_piece_health[i] = piece_hit_points * _strength_factor_at(data.offsets[i])
		mean += data.volumes[i]
	mean /= maxf(1.0, data.get_fragment_count())
	_piece_area_ref = maxf(1e-9, pow(mean, 2.0 / 3.0))


## Factor of the painted strength regions at [param local] (mesh space).
func _strength_factor_at(local: Vector3) -> float:
	var f := 1.0
	for k in strength_regions.size():
		if strength_regions[k].has_point(local):
			f *= strength_factors[k] if k < strength_factors.size() else 1.0
	return f


static func _link_key(a: int, b: int) -> Vector2i:
	return Vector2i(mini(a, b), maxi(a, b))


## kg the link between chunks [param a] and [param b] can carry now (wear
## and painted regions included). INF when links don't give way.
func get_link_capacity(a: int, b: int) -> float:
	var key := _link_key(a, b)
	var base: float
	if _link_capacity.has(key):
		base = _link_capacity[key]
	else:
		if link_strength <= 0.0:
			return INF
		var area := pow(minf(_chunk_data.volumes[a], _chunk_data.volumes[b]), 2.0 / 3.0) / _piece_area_ref
		base = link_strength * clampf(area, 0.2, 5.0) \
				* _strength_factor_at((_chunk_data.offsets[a] + _chunk_data.offsets[b]) * 0.5)
	return base * float(_link_health.get(key, 1.0))


## kg the link carried at the last load check (0 if unknown).
func get_link_load(a: int, b: int) -> float:
	return float(_link_load.get(_link_key(a, b), 0.0))


## Sets how much one link carries (kg), e.g. a weak joint in a script.
func set_link_strength(a: int, b: int, kg: float) -> void:
	_link_capacity[_link_key(a, b)] = kg


## Sets the hit points of one piece (chunk index).
func set_piece_hit_points(i: int, hp: float) -> void:
	if i >= 0 and i < _piece_health.size():
		_piece_health[i] = hp


## Remaining hit points of one piece (chunk index), or -1.
func get_piece_hit_points(i: int) -> float:
	return _piece_health[i] if i >= 0 and i < _piece_health.size() else -1.0


## Hits wear down the links around [param local] (mesh space).
func _wear_links(local: Vector3, radius: float, amount: float) -> void:
	if link_wear <= 0.0 or radius <= 0.0:
		return
	# A hit as strong as a piece's hit points wears a link by link_wear.
	amount = minf(amount / maxf(piece_hit_points, 1.0), 1.0)
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] == null:
			continue
		for j in _chunk_neighbors[i]:
			if j <= i or j >= _chunk_nodes.size() or _chunk_nodes[j] == null:
				continue
			var mid := (_chunk_data.offsets[i] + _chunk_data.offsets[j]) * 0.5
			var d := mid.distance_to(local)
			if d < radius * 1.5:
				var key := _link_key(i, j)
				var fall := 1.0 - d / (radius * 1.5)
				_link_health[key] = maxf(0.0, float(_link_health.get(key, 1.0)) - link_wear * amount * fall)


## Lets the weight of every piece flow down through the links and breaks
## the overloaded ones. Returns how many broke.
func _check_link_loads() -> int:
	_link_load.clear()
	if link_strength <= 0.0 and _link_capacity.is_empty():
		return 0
	var n := _chunk_nodes.size()
	var scl := global_transform.basis.get_scale()
	var kg_per_volume := absf(scl.x * scl.y * scl.z) * get_effective_density()
	# Steps to the ground for every piece; the weight flows along the
	# shortest ways down (straight down, diagonally through the bond, or
	# sideways around a hole), split evenly.
	var dist := PackedInt32Array()
	dist.resize(n)
	dist.fill(1 << 30)
	var queue: Array[int] = []
	for i in n:
		if _chunk_nodes[i] != null and _chunk_anchored[i] == 1:
			dist[i] = 0
			queue.append(i)
	var head := 0
	while head < queue.size():
		var c := queue[head]
		head += 1
		for j in _chunk_neighbors[c]:
			if j < n and _chunk_nodes[j] != null and dist[j] > dist[c] + 1:
				dist[j] = dist[c] + 1
				queue.append(j)
	var load := PackedFloat32Array()
	load.resize(n)
	for i in n:
		if _chunk_nodes[i] != null:
			load[i] = _chunk_data.volumes[i] * kg_per_volume
	# Farthest first, so every piece passes on everything resting on it.
	for k in range(queue.size() - 1, -1, -1):
		var i := queue[k]
		if dist[i] == 0:
			continue # the ground takes it
		var to: Array[int] = []
		for j in _chunk_neighbors[i]:
			if j < n and _chunk_nodes[j] != null and dist[j] == dist[i] - 1:
				to.append(j)
		if to.is_empty():
			continue
		var share := load[i] / to.size()
		for j in to:
			load[j] += share
			var key := _link_key(i, j)
			_link_load[key] = float(_link_load.get(key, 0.0)) + share
	var broken := 0
	for key: Vector2i in _link_load:
		if float(_link_load[key]) > get_link_capacity(key.x, key.y):
			_chunk_neighbors[key.x].erase(key.y)
			_chunk_neighbors[key.y].erase(key.x)
			broken += 1
	return broken


## After links broke: whatever lost its hold falls (several rounds, the load
## moves on to the remaining links).
func _settle_links(at: Vector3, plane: Variant) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	for round in 6:
		if _check_link_loads() == 0:
			break
		var loose: Array[int] = []
		if _uses_support():
			loose = _unsupported_chunks()
		elif keep_local_breaks and _body_is_ours():
			loose = _detached_chunks()
		if not loose.is_empty():
			bodies.append_array(_release_loose_chunks(loose, at, plane))
	return bodies

#endregion


# Work for the first hit done ahead of time (support graph and collision
# shapes of the chunks), so the first hit into a wall of many pieces doesn't
# stall the game. Runs a little each physics frame once the fracture is ready.
var _prepared_for: GAMSFractureData
var _prepared_graph := {}
var _prepared_graph_key: Array = []
var _prepared_shapes: Array[ConvexPolygonShape3D] = []
var _prepare_step := 0
const _PREPARE_SHAPES_PER_FRAME := 40


func _prepare_chunks_step() -> void:
	if Engine.is_editor_hint() or break_radius <= 0.0 or partial_mode != PartialMode.PARTIAL_CHUNKS 			or not is_inside_tree() or _source_mesh() == null:
		_prepared_for = fracture_data
		_prepare_step = -1 # not needed
		return
	if _prepared_for != fracture_data:
		_prepared_for = fracture_data
		_prepared_shapes.clear()
		_prepared_graph_key = []
		_prepare_step = 0
	if _prepare_step < 0:
		return
	var n := fracture_data.get_fragment_count()
	if _prepare_step == 0:
		_prepared_graph_key = [_height_axis(), _support_anchor_y(), _support_tolerance(), _support_regions().duplicate()]
		_prepared_graph = GAMSFractureData.support_graph(fracture_data, _prepared_graph_key[0],
				_prepared_graph_key[1], _prepared_graph_key[2], _prepared_graph_key[3], _is_pattern())
		_prepare_step = 1
		return
	if _static_body == null:
		_prepare_step = -2
		return
	var end := mini(n, _prepared_shapes.size() + _PREPARE_SHAPES_PER_FRAME)
	for i in range(_prepared_shapes.size(), end):
		var shape := ConvexPolygonShape3D.new()
		shape.points = _thicken_hull(fracture_data.hulls[i])
		_prepared_shapes.append(shape)
	if _prepared_shapes.size() >= n:
		_prepare_step = -2 # done


## Replaces the single mesh by one MeshInstance3D (and collision shape) per
## pre-fractured piece, so pieces can be released one by one.
func _activate_chunks(data: GAMSFractureData) -> void:
	_remember_original()
	_chunk_data = data
	_chunk_root = Node3D.new()
	_chunk_root.name = "Chunks"
	add_child(_chunk_root)
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var holder: CollisionObject3D = _static_body
	if holder == null and _body_is_ours():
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
				if _prepared_for == data and i < _prepared_shapes.size():
					shape = _prepared_shapes[i]
				else:
					shape.points = _thicken_hull(data.hulls[i])
				col.position = data.offsets[i]
			else:
				var pts: PackedVector3Array = data.hulls[i].duplicate()
				for k in pts.size():
					pts[k] = scale_basis * pts[k]
				shape.points = _thicken_hull(pts)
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
	_settle_cut()
	var hit: Array = _partial_queue.pop_front()
	var st: GAMSShatterBreakStyle = hit[3] if hit.size() > 3 else null
	var old := st.apply_to(self) if st != null else {}
	var gt := global_transform
	var impact_local := gt.affine_inverse() * (hit[0] as Vector3)
	if _shown_repair_task >= 0:
		_finish_shown_repair()
	_sync_dent_geom()
	# An earlier partial break left T-junctions: cut a repaired copy.
	var repair := _base_geom != null and _geom_needs_repair
	var repair_region := _repair_region
	if _base_geom == null:
		_remember_original()
		_base_geom = GAMSShatterGeometry.from_mesh(mesh)
	var geom := _base_geom
	var local_radius := _local_break_radius()
	if hit.size() > 2 and float(hit[2]) > 0.0: # a tear (deformation): its own radius
		var scl := gt.basis.get_scale()
		local_radius = float(hit[2]) / maxf(0.001, minf(scl.x, minf(scl.y, scl.z)))
	var count := fragment_count
	# A narrow piece (a beam, a strip between holes) is thin in two ways: the
	# break can only cut it into slices one behind the other. Slices no
	# thinner than the piece is wide.
	var sides := [geom.get_aabb().size.x, geom.get_aabb().size.y, geom.get_aabb().size.z]
	sides.sort()
	if sides[1] < local_radius * 1.5 and sides[1] > 1e-4:
		count = mini(count, maxi(2, ceili(minf(sides[2], local_radius * 2.0) / sides[1])))
	var seed_value := random_seed
	var uvs := interior_uv_scale
	var anchor_y := _support_anchor_y() if _uses_support() else NAN
	var regions := _support_regions() if _uses_support() else ([] as Array[AABB])
	var axis := _height_axis()
	_partial_hit = hit
	var simplify := not deformable
	var rp := repair_pieces
	_partial_generation = _generation_root()._restore_generation
	_partial_task = WorkerThreadPool.add_task(func() -> void:
		if repair:
			geom = _repaired(geom, repair_region)
		var res := GAMSFractureData.compute_partial(geom, impact_local, local_radius, count, seed_value, uvs,
				anchor_y, axis, simplify, regions)
		var cells: Array[GAMSShatterGeometry] = _drop_slivers(res["cells"], local_radius)
		res["cells"] = cells
		res["prepared"] = GAMSFractureData.prepare_cells(cells, rp)
		# What stays has T-junctions (and hairline gaps) where flat regions
		# were merged near the break: repaired here, so the shown mesh is
		# closed too, not only the next cut.
		var rem: GAMSShatterGeometry = res.get("remaining")
		if rp and not cells.is_empty() and rem != null and not rem.open_surface:
			res["remaining"] = _repaired(rem, AABB(impact_local, Vector3.ZERO).grow(local_radius * 3.0))
			res["repaired"] = true
		_partial_result = res)
	if st != null:
		GAMSShatterBreakStyle.restore(self, old)


## Leaves out thin plates among the pieces of a partial break. They come
## from cells cut by an earlier hole's edge (only a thin skin of the cell is
## still there) and would fly off like sheets of paper. They count as dust.
static func _drop_slivers(cells: Array[GAMSShatterGeometry], radius: float) -> Array[GAMSShatterGeometry]:
	var out: Array[GAMSShatterGeometry] = []
	for c in cells:
		if c.open_surface:
			out.append(c)
			continue
		var area := c.get_area()
		var size := c.get_aabb().get_longest_axis_size()
		# Thickness of a plate: 2 * volume / surface (a cube gives a third).
		var thick := 2.0 * absf(c.get_volume()) / area if area > 1e-12 else 0.0
		if thick < radius * 0.1 and thick < size * 0.12:
			continue
		out.append(c)
	return out


func _finish_partial() -> void:
	WorkerThreadPool.wait_for_task_completion(_partial_task)
	_partial_task = -1
	var res := _partial_result
	_partial_result = {}
	if _partial_generation != _generation_root()._restore_generation:
		_partial_stale = true # restored meanwhile (this piece or the whole)
		_partial_queue.clear()
	if _partial_stale:
		_partial_stale = false
		if not _partial_queue.is_empty() and is_inside_tree() and not _is_shattered:
			_start_partial()
		return
	if not is_inside_tree() or _is_shattered or _busy_restoring():
		return
	var cells: Array[GAMSShatterGeometry] = res.get("cells", [] as Array[GAMSShatterGeometry])
	var remaining: GAMSShatterGeometry = res.get("remaining")
	var bodies: Array[RigidBody3D] = []
	if not cells.is_empty():
		var data := GAMSFractureData.from_prepared(_source_mesh(), res["prepared"])
		# The pieces fly, sound and look like the hit's style.
		var st: GAMSShatterBreakStyle = _partial_hit[3] if _partial_hit.size() > 3 else null
		var old := st.apply_to(self) if st != null else {}
		_blast = _partial_hit[4] if _partial_hit.size() > 4 else []
		bodies = _spawn_fragments(data, _partial_hit[0], _partial_hit[1])
		_blast = []
		if st != null:
			GAMSShatterBreakStyle.restore(self, old)
	if remaining == null:
		_finish_shattered()
	elif not cells.is_empty():
		_base_geom = remaining
		if res.get("repaired", false):
			_geom_needs_repair = false # (the worker repaired what was pending, too)
		else:
			# Merged flat regions only near the break.
			var at := global_transform.affine_inverse() * (_partial_hit[0] as Vector3)
			_add_repair_region(AABB(at, Vector3.ZERO).grow(_local_break_radius() * 3.0))
		_apply_remaining(remaining)
	_emit_break(&"tear" if _partial_hit.size() > 2 and float(_partial_hit[2]) > 0.0 else &"partial", _partial_hit[0], (_partial_hit[1] as Vector3).length(), bodies)
	if not _is_shattered and not _partial_queue.is_empty():
		_start_partial()


## Replaces this mesh with what stayed intact after a partial break.
func _apply_remaining(remaining: GAMSShatterGeometry) -> void:
	_update_debug_view.call_deferred()
	_hide_material_override()
	var interior := interior_material if interior_material != null else _material_for_source(0)
	if deformable and _dent != null:
		# Keep denting what is left (subdivided again where the cut made big faces).
		_dent.build(remaining, _local_dent_resolution())
		_dent_source = remaining
		_dent_proxy_for = -1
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
	elif _body_is_ours() and _rigid_body != null:
		for c in _rigid_body.get_children():
			if c is CollisionShape3D:
				(c as CollisionShape3D).shape = _scaled_hull(mesh)
				break
		# What is left weighs less (a notch cut a part off).
		var scl := global_transform.basis.get_scale()
		_rigid_body.mass = maxf(0.01, remaining.get_volume() * absf(scl.x * scl.y * scl.z) * get_effective_density())

#endregion


#region Slicing

## Cuts the mesh in two along [param plane] (global space), like a blade.
## Static meshes with [member support_check] keep the half that still stands
## on the ground and drop the rest; otherwise both halves become rigid bodies.
## Halves keep all settings: they can be cut, shattered and restored again.
## [param push_velocity] is added to the pieces that come loose (e.g. the
## blade's swing direction), so a cut-off top slides off instead of resting.
## Returns the new rigid bodies.
func slice(plane: Plane, push_velocity := Vector3.ZERO, rest_parts := false) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	var rest := cut_parts_rest == CutRest.CUT_REST_ALWAYS or (cut_parts_rest == CutRest.CUT_REST_TOOL and rest_parts)
	_settle_cut()
	if not sliceable or _is_shattered or _busy_restoring() or _source_mesh() == null or not is_inside_tree():
		return bodies
	var local_plane := global_transform.affine_inverse() * plane
	if _chunk_data == null and break_radius > 0.0 and partial_mode == PartialMode.PARTIAL_CHUNKS 			and _uses_support() and _uses_prefracture() and _base_geom == null:
		# A wall that breaks in chunks is cut chunk by chunk too: what still
		# stands stays (with its support graph), what lost its hold falls as
		# one part. Same as cutting it after a hit.
		var data := _get_data(Vector3.INF)
		if data != null and data.get_fragment_count() > 0:
			_activate_chunks(data)
	if _chunk_data != null:
		return _slice_chunks(local_plane, plane, push_velocity, rest)
	if _partial_task >= 0:
		_finish_partial() # apply a pending precise break first
		if _is_shattered:
			return bodies
	_remember_original()
	var bg := _cut_in_background(_base_geom if _base_geom != null else GAMSShatterGeometry.from_mesh(_source_mesh()))
	if bg:
		_take_shown_repair()
	_sync_dent_geom()
	var geom: GAMSShatterGeometry
	var repair_region: Variant = null # repaired on the worker (not here)
	if bg and _base_geom != null and _geom_needs_repair and _repaired_for != _base_geom:
		geom = _base_geom
		repair_region = _repair_region
	else:
		geom = _cuttable_geometry()
	var mark_box := global_transform * geom.get_aabb()
	var uvs := interior_uv_scale
	var support := _uses_support()
	var anchor := _support_anchor_y() if support else NAN
	var tol := _support_tolerance() if support else 0.0
	var regions := _support_regions() if support else ([] as Array[AABB])
	var axis := _height_axis()
	var both_free := free_standing_halves
	var rp := repair_pieces
	# Everything below touches no node: it can run on a worker thread.
	var work := func() -> Dictionary:
		if repair_region != null:
			geom = GAMSShatterableMesh3D._repaired(geom, repair_region)
		var halves := GAMSFractureData.slice_geometry(geom, local_plane, uvs)
		if halves[0] == null or halves[1] == null:
			return {} # The blade missed.
		var stay: GAMSShatterGeometry = null
		var fall: Array[GAMSShatterGeometry] = []
		var grounded_halves := 0
		if support:
			for h: GAMSShatterGeometry in halves:
				# Only standing on the ground lets both halves topple; a half
				# held by an anchor region (wall, ceiling) stays where it is.
				if not is_nan(anchor) and GAMSFractureData.lowest_height(h, axis) <= anchor + tol and not GAMSFractureData.points_in_regions(h.positions, regions, tol):
					grounded_halves += 1
		if support and not (both_free and grounded_halves == 2):
			var parts: Array[GAMSShatterGeometry] = []
			for h: GAMSShatterGeometry in halves:
				parts.append_array(GAMSFractureData.split_components(h))
			stay = GAMSFractureData._pick_supported(parts, fall, anchor, axis, regions)
		else:
			# Both halves stand on their own (or nothing is static): free them.
			for h: GAMSShatterGeometry in halves:
				fall.append_array(GAMSFractureData.split_components(h))
		if stay != null and not fall.is_empty():
			stay.weld()
		return {"stay": stay, "fall": GAMSFractureData.prepare_cells(fall, rp) if not fall.is_empty() else {}}
	var finish := _finish_slice.bind(local_plane, plane, push_velocity, mark_box, rest)
	if bg:
		_start_cut(work, finish)
		return bodies
	return finish.call(work.call())


## Main-thread part of a cut: the new mesh and the loose halves.
func _finish_slice(res: Dictionary, local_plane: Plane, plane: Plane, push_velocity: Vector3,
		mark_box: AABB, rest := false) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if res.is_empty():
		return bodies
	if _rebar != null:
		_on_rebar_cut(_rebar.cut_by_plane(local_plane))
	var stay: GAMSShatterGeometry = res["stay"]
	var fall_empty := (res["fall"] as Dictionary).is_empty()
	if not fall_empty:
		var data := GAMSFractureData.from_prepared(_source_mesh(), res["fall"])
		bodies = _spawn_fragments(data, global_transform.origin, Vector3.ZERO, false, true, plane)
		for b in bodies:
			b.linear_velocity += push_velocity
		_apply_cut_push(bodies, plane, rest and push_velocity.is_zero_approx())
	if stay == null:
		_finish_shattered()
	elif fall_empty:
		# Every part still holds (e.g. a shelf cut across on its wall): the
		# mesh stays as it is, only the cut mark shows. Re-joining the halves
		# would leave their cut faces inside and pile up triangles.
		pass
	else:
		_base_geom = stay
		_geom_needs_repair = false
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
		blunt_damage := 1.0, forward := Vector3.ZERO, depth := INF, length := 1.0,
		width := 0.03, rest_parts := false) -> Array[RigidBody3D]:
	if _is_shattered and sharpness >= cut_resistance and _cut_crumble(plane):
		return [] as Array[RigidBody3D]
	if sharpness >= cut_resistance:
		# A held piece of a crumbling mesh is cut: the cut stops the crumbling
		# on its far side (the piece itself is cut as usual).
		var own := _crumble_owner()
		if own != null and own._cut_crumble(plane):
			return [] as Array[RigidBody3D]
	if sharpness >= cut_resistance:
		if sliceable and forward != Vector3.ZERO and depth < INF:
			# The blade only goes in so far: a notch instead of a full cut.
			return notch(plane, point, forward, depth, length, width, push_velocity)
		if sliceable:
			return slice(plane, push_velocity, rest_parts)
		# Sharp enough, but this mesh can't be cut: a sharp hit.
		return hit(point, push_velocity, blunt_damage, DamageType.DAMAGE_SHARP)
	# Blunt blow: knock loose rigid bodies around and do damage.
	if _rigid_body != null and not _rigid_body.freeze:
		_rigid_body.apply_impulse(push_velocity * _rigid_body.mass * 0.5, point - _rigid_body.global_position)
	var made := hit(point, push_velocity, blunt_damage, DamageType.DAMAGE_BLUNT)
	if damage_multiplier(DamageType.DAMAGE_BLUNT) > 0.0 and blunt_damage >= blunt_resistance:
		_emit_break(&"blunt", point, push_velocity.length(), made)
	return made


## Cuts a notch into the mesh, like a blade that only goes in [param depth]
## deep: a thin box of [param width] around [param plane] (global), starting at
## [param point] and going in along [param forward], [param length] long
## across. The notch stays visible; notches that enclose a part cut it out
## (it falls, or what lost its support falls). Pieces can be notched, cut and
## broken again. Returns the bodies of parts that came off.
func notch(plane: Plane, point: Vector3, forward: Vector3, depth := 0.3, length := 0.6,
		width := 0.03, push_velocity := Vector3.ZERO) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if not sliceable or _is_shattered or _busy_restoring() or _source_mesh() == null or not is_inside_tree():
		return bodies
	# Build the notch box in world space (so skewed or stretched meshes get
	# a real box), then bring its planes and corners into local space.
	var inv := global_transform.affine_inverse()
	var n_w := plane.normal.normalized()
	var f_w := forward - n_w * forward.dot(n_w)
	if f_w.length_squared() < 1e-8:
		return slice(plane, push_velocity)
	f_w = f_w.normalized()
	var side_w := n_w.cross(f_w).normalized()
	var p_w := plane.project(point)
	var margin := 0.05
	var half0 := Vector3(width * 0.5, (depth + margin) * 0.5, length * 0.5)
	var axes_w: Array[Vector3] = [n_w, f_w, side_w]
	# The box in local space, with a hair of randomness (see below).
	var make_box := func(jitter: bool) -> Array:
		var hw := half0
		if jitter:
			hw *= Vector3(randf_range(1.0005, 1.002), randf_range(1.0005, 1.002), randf_range(1.0005, 1.002))
		var cw := p_w - f_w * margin + f_w * hw.y
		var pl: Array[Plane] = []
		for pw in GAMSShatterNotch.box_planes(cw, axes_w, hw):
			pl.append(inv * pw)
		var co := PackedVector3Array()
		for c in GAMSShatterNotch.box_corners(cw, axes_w, hw):
			co.append(inv * c)
		return [pl, co, cw, hw]
	var box_data: Array = make_box.call(false)
	var planes: Array[Plane] = box_data[0]
	var corners: PackedVector3Array = box_data[1]
	var center_w: Vector3 = box_data[2]
	var half_w: Vector3 = box_data[3]
	if _chunk_data != null:
		return _notch_chunks(planes, point, push_velocity)
	return _carve_convex(planes, corners, point, push_velocity, plane, AABB(center_w, Vector3.ZERO).grow(maxf(half_w.y, half_w.z)), &"notch")


## Punches a hole in the shape of [param face] (a convex polygon in world
## space, e.g. the sharp face of a cube) into this mesh: the face's outline is
## pushed along [param direction] for [param depth] (INF = right through),
## [param clearance] wider all round. What was in its way comes out as a
## loose plug flying with [param push_velocity]; parts that lose their
## support fall. Used by [GAMSShatterPunch]. Like a notch, it can be restored.
func punch(face: PackedVector3Array, direction: Vector3, depth := INF, push_velocity := Vector3.ZERO,
		clearance := 0.0) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	if not sliceable or _is_shattered or _busy_restoring() or _source_mesh() == null or not is_inside_tree() \
			or face.size() < 3 or direction.length_squared() < 1e-10:
		return bodies
	var dir := direction.normalized()
	var c := Vector3.ZERO
	for q in face:
		c += q
	c /= face.size()
	# The outline flat on the face plane, sorted around its centre.
	var u := Vector3.ZERO
	var pts: Array[Vector3] = []
	for q in face:
		var f := q - dir * (q - c).dot(dir)
		pts.append(f)
		if u == Vector3.ZERO and (f - c).length_squared() > 1e-10:
			u = (f - c).normalized()
	if u == Vector3.ZERO:
		return bodies
	var v := dir.cross(u)
	pts.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		return atan2((a - c).dot(v), (a - c).dot(u)) < atan2((b - c).dot(v), (b - c).dot(u)))
	var back := 0.05 # starts a little behind the face
	var reach := depth
	if is_inf(depth):
		reach = 0.0
		var box := global_transform * _source_mesh().get_aabb()
		for k in 8:
			reach = maxf(reach, (box.get_endpoint(k) - c).dot(dir))
		reach += 0.05
	if reach <= 0.0:
		return bodies
	var planes_w: Array[Plane] = [Plane(dir, c + dir * reach), Plane(-dir, c - dir * back)]
	var corners_w := PackedVector3Array()
	for k in pts.size():
		var a := pts[k]
		var b := pts[(k + 1) % pts.size()]
		var n := (b - a).cross(dir)
		if n.length_squared() < 1e-12:
			continue
		n = n.normalized()
		if n.dot(a - c) < 0.0:
			n = -n
		planes_w.append(Plane(n, a + n * clearance))
		var out := (a - c).normalized() * clearance * 1.5
		corners_w.append(a + out + dir * reach)
		corners_w.append(a + out - dir * back)
	var inv := global_transform.affine_inverse()
	var planes: Array[Plane] = []
	for pw in planes_w:
		planes.append(inv * pw)
	var corners := PackedVector3Array()
	var mark := AABB(corners_w[0], Vector3.ZERO)
	for cw in corners_w:
		corners.append(inv * cw)
		mark = mark.expand(cw)
	if _chunk_data != null:
		return _notch_chunks(planes, c, push_velocity)
	return _carve_convex(planes, corners, c, push_velocity, Plane(dir, c), mark, &"punch", true)


## The mesh minus a convex shape ([param planes], outward normals, and its
## [param corners]), all local. Parts that lose their support fall; with
## [param plug] what was inside the shape comes out as loose pieces.


func _carve_convex(planes: Array[Plane], corners: PackedVector3Array, point: Vector3, push_velocity: Vector3,
		plane: Plane, mark_box: AABB, kind: StringName, plug := false) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	_settle_cut()
	if _partial_task >= 0:
		_finish_partial()
		if _is_shattered:
			return bodies
	_remember_original()
	var bg := _cut_in_background(_base_geom if _base_geom != null else GAMSShatterGeometry.from_mesh(_source_mesh()))
	if bg:
		_take_shown_repair()
	elif _shown_repair_task >= 0:
		_finish_shown_repair()
	_sync_dent_geom()
	# (Notches carve the shape as it is: they build their walls locally and
	# long chains of them must not change the rest.)
	var geom := _base_geom if _base_geom != null else GAMSShatterGeometry.from_mesh(_source_mesh())
	var region := AABB(corners[0], Vector3.ZERO)
	for c in corners:
		region = region.expand(c)
	region = region.grow(region.size.length() * 0.1 + 1e-3)
	var uvs := interior_uv_scale
	var dent := deformable
	var anchor := _support_anchor_y() if _uses_support() else NAN
	var regions := _support_regions() if _uses_support() else ([] as Array[AABB])
	var axis := _height_axis()
	var rp := repair_pieces
	# Everything below touches no node: it can run on a worker thread.
	var work := func() -> Dictionary:
		var carved := GAMSShatterNotch.carve(geom, planes, corners, uvs, -3, dent)
		if carved == null:
			return {} # the blade didn't reach the mesh
		# The flat faces the carve split up, joined again (only around the
		# carve): without this every further notch or punch splits them more,
		# and a long chain of cuts ends with hundreds of thousands of triangles.
		carved = GAMSShatterableMesh3D._merged_flat(carved, region)
		var plugs: Array[GAMSShatterGeometry] = []
		if plug:
			var inner: GAMSShatterGeometry = geom
			# The same box as the carve: a face lying on an existing face (an
			# earlier punch at the same place) is moved out a hair, otherwise
			# the plug's cut outlines have gaps and its caps are missing.
			var plug_planes := GAMSShatterNotch.moved_planes(inner, planes, corners)
			if not geom.open_surface and GAMSFractureData.native_available() \
					and ClassDB.class_has_method(&"GAMSShatterKernel", &"clip_convex"):
				var r: Variant = ClassDB.class_call_static(&"GAMSShatterKernel", &"clip_convex", inner.to_dict(), plug_planes, uvs)
				inner = GAMSShatterGeometry.from_dict(r) if r != null else null
			else:
				for pl in plug_planes:
					var halves := GAMSFractureData.slice_geometry(inner, pl, uvs)
					inner = halves[0]
					if inner == null or inner.is_empty():
						break
			if inner != null and not inner.is_empty():
				plugs = GAMSFractureData.split_components(inner)
		var parts := GAMSFractureData.split_components(carved)
		var fall: Array[GAMSShatterGeometry] = []
		var stay := GAMSFractureData._pick_supported(parts, fall, anchor, axis, regions)
		if stay != null:
			stay.weld()
		return {"stay": stay,
			"fall": GAMSFractureData.prepare_cells(fall, rp) if not fall.is_empty() else {},
			"plugs": GAMSFractureData.prepare_cells(plugs, rp) if not plugs.is_empty() else {}}
	var finish := _finish_carve.bind(planes, region, point, push_velocity, plane, mark_box, kind)
	if bg:
		_start_cut(work, finish)
		return bodies
	return finish.call(work.call())


## Main-thread part of a notch, punch or pocket: the new mesh and the loose parts.
func _finish_carve(res: Dictionary, planes: Array[Plane], region: AABB, point: Vector3,
		push_velocity: Vector3, plane: Plane, mark_box: AABB, kind: StringName) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	_notch_region = region
	if res.is_empty():
		return bodies
	_note_root_change()
	if _rebar != null:
		_on_rebar_cut(_rebar.cut_by_box(planes))
		_update_rebar_support.call_deferred()
	var stay: GAMSShatterGeometry = res["stay"]
	if not (res["fall"] as Dictionary).is_empty():
		var data := GAMSFractureData.from_prepared(_source_mesh(), res["fall"])
		bodies = _spawn_fragments(data, point, Vector3.ZERO, false, true, plane)
		for b in bodies:
			b.linear_velocity += push_velocity * 0.5
		_apply_cut_push(bodies, plane)
	if not (res["plugs"] as Dictionary).is_empty():
		var pd := GAMSFractureData.from_prepared(_source_mesh(), res["plugs"])
		for b in _spawn_fragments(pd, point, Vector3.ZERO, false, true, plane):
			b.linear_velocity = push_velocity
			bodies.append(b)
	if stay == null:
		_finish_shattered()
	else:
		# The slot's walls meet the old faces in T-junctions (closed meshes;
		# open surfaces aren't capped, so they don't matter there), with
		# hairline gaps the shown mesh would keep until the next cut: it is
		# repaired in the background and swapped in when done.
		if not stay.open_surface:
			_add_repair_region(_notch_region)
		_base_geom = stay
		_apply_remaining(stay)
		if not stay.open_surface and repair_pieces:
			_start_shown_repair()
		fracture_data = null
	if kind == &"notch":
		_add_cut_marks(plane, bodies, mark_box)
	_emit_break(kind, point, push_velocity.length(), bodies)
	return bodies


#region Cuts in the background

var _cut_task := -1
var _cut_result := []
var _cut_finish: Callable
var _cut_generation := 0


## True if a cut of [param geom] is computed on a worker thread (see
## [member background_cut_triangles]).
func _cut_in_background(geom: GAMSShatterGeometry) -> bool:
	return _right_away == 0 and background_cut_triangles > 0 and geom.triangle_count() >= background_cut_triangles \
			and not Engine.is_editor_hint() and is_inside_tree()


static var _right_away := 0


## Calls [param job] with every cut, notch and punch in it done right away
## (not on a worker thread, see [member background_cut_triangles]), and
## returns what it returns. For code that needs the new bodies at once:
## [codeblock]
## var parts: Array = GAMSShatterableMesh3D.cut_right_away(func(): return wall.slice(plane))
## [/codeblock]
static func cut_right_away(job: Callable) -> Variant:
	_right_away += 1
	var r: Variant = job.call()
	_right_away -= 1
	return r


## Runs [param work] (returns a Dictionary, touches no node) on a worker
## thread; [param finish] gets its result on the main thread when it is done.
func _start_cut(work: Callable, finish: Callable) -> void:
	var out := []
	_cut_result = out
	_cut_finish = finish
	_cut_generation = _generation_root()._restore_generation
	_cut_task = WorkerThreadPool.add_task(func() -> void:
		out.append(work.call()))


## Applies a cut still being computed (waits for it). Every other change of
## the mesh calls this first, so cuts happen in order.
func _settle_cut() -> void:
	if _cut_task < 0:
		return
	WorkerThreadPool.wait_for_task_completion(_cut_task)
	_cut_task = -1
	var res: Dictionary = _cut_result[0] if not _cut_result.is_empty() else {}
	var finish := _cut_finish
	_cut_result = []
	_cut_finish = Callable()
	if _cut_generation != _generation_root()._restore_generation or not is_inside_tree() \
			or _is_shattered or _busy_restoring():
		return # restored meanwhile: the cut is gone
	finish.call(res)


## Leaves a cut still being computed unapplied (restore, leaving the tree).
func _drop_cut() -> void:
	if _cut_task < 0:
		return
	if WorkerThreadPool.is_task_completed(_cut_task):
		WorkerThreadPool.wait_for_task_completion(_cut_task)
	else:
		_collect_later(_cut_task)
	_cut_task = -1
	_cut_result = []
	_cut_finish = Callable()

#endregion


## [param g] with its split flat faces inside [param region] joined again.
static func _merged_flat(g: GAMSShatterGeometry, region: AABB) -> GAMSShatterGeometry:
	var out: GAMSShatterGeometry
	if GAMSFractureData.native_available() and ClassDB.class_has_method(&"GAMSShatterKernel", &"merge_coplanar"):
		out = GAMSShatterGeometry.from_dict(ClassDB.class_call_static(&"GAMSShatterKernel", &"merge_coplanar", g.to_dict(), region))
	else:
		out = GAMSShatterSimplify.merge_coplanar(g, region)
	out.open_surface = g.open_surface
	return out


## Chunk walls: a notch removes the chunks it runs through.
func _notch_chunks(planes: Array[Plane], point: Vector3, push_velocity: Vector3) -> Array[RigidBody3D]:
	var picked: Array[int] = []
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] == null:
			continue
		var c := _chunk_data.offsets[i]
		var inside := true
		for p in planes:
			if p.distance_to(c) > 0.0:
				inside = false
				break
		if inside:
			picked.append(i)
	var bodies: Array[RigidBody3D] = []
	if picked.is_empty():
		return bodies
	bodies = _spawn_fragments(_release_chunks(picked), point, push_velocity, false)
	if _uses_support():
		var loose := _unsupported_chunks()
		if not loose.is_empty():
			bodies.append_array(_spawn_fragments(_release_chunks(loose), point, Vector3.ZERO, false))
	if _rebar != null:
		_on_rebar_cut(_rebar.cut_by_box(planes))
		_update_rebar_support.call_deferred()
	if not _chunk_nodes.any(func(c: Variant) -> bool: return c != null):
		_finish_shattered()
	_emit_break(&"notch", point, push_velocity.length(), bodies)
	return bodies


## Chunk mode: cuts every chunk the plane passes through. The halves become
## new chunks, then the support check drops whatever lost its hold.
func _slice_chunks(local_plane: Plane, global_plane: Plane, push_velocity: Vector3, rest := false) -> Array[RigidBody3D]:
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
		var halves := GAMSFractureData.slice_geometry(geom, local_plane, interior_uv_scale)
		_release_chunk_silently(i)
		var made: Array[int] = []
		for h in halves:
			if h != null and h.get_volume() > 1e-9:
				var added := _add_chunk(h)
				if added >= 0:
					made.append(added)
		if made.size() == 2:
			siblings[Vector2i(made[0], made[1])] = true
		new_chunks.append_array(made)
	_link_new_chunks(new_chunks, siblings, local_plane)
	_update_debug_view.call_deferred()
	if _uses_support():
		var loose := _unsupported_chunks()
		if not loose.is_empty():
			bodies = _release_loose_chunks(loose, global_transform.origin, global_plane)
		bodies.append_array(_settle_links(global_transform.origin, global_plane))
		for b in bodies:
			b.linear_velocity += push_velocity
		_apply_cut_push(bodies, global_plane, rest and push_velocity.is_zero_approx())
	else:
		# A loose part made of chunks (a piece of a wall that fell as one):
		# nothing holds it in place, so the cut splits it. The smaller side
		# comes off (as connected groups); the rest stays this body.
		var front: Array[int] = []
		var back: Array[int] = []
		for i in _chunk_nodes.size():
			if _chunk_nodes[i] == null:
				continue
			var centre := Vector3.ZERO
			var hull: PackedVector3Array = _chunk_data.hulls[i]
			for p in hull:
				centre += p
			centre = centre / maxf(1.0, hull.size()) + _chunk_data.offsets[i]
			(front if local_plane.distance_to(centre) > 0.0 else back).append(i)
		if not front.is_empty() and not back.is_empty():
			var off := front if front.size() <= back.size() else back
			bodies = _release_loose_chunks(off, global_transform.origin, global_plane)
			var away := global_plane.normal * (1.0 if off == front else -1.0)
			for b in bodies:
				b.linear_velocity += push_velocity + (Vector3.ZERO if rest else away * 0.5)
			_apply_cut_push(bodies, global_plane, rest and push_velocity.is_zero_approx())
	if not _chunk_nodes.any(func(n: Variant) -> bool: return n != null):
		_finish_shattered()
	_add_cut_marks(global_plane, bodies, global_transform * _source_mesh().get_aabb())
	_emit_break(&"slice", global_plane.project(global_transform.origin), push_velocity.length(), bodies)
	return bodies


## A piece (this mesh rides on a fragment body) that is held at rest gets
## going again when hit.
func _wake_rested_body() -> void:
	var rb := get_parent() as RigidBody3D
	if rb != null and rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC and rb.has_meta(&"ms_fragment"):
		rb.freeze = false
		rb.sleeping = false


## [member cut_push]: parts cut off move away from (or towards) the cut.
func _apply_cut_push(bodies: Array[RigidBody3D], plane: Plane, rest := false) -> void:
	if is_zero_approx(cut_push):
		if rest:
			# Stay exactly in place until something disturbs them: held like
			# a piece that came to rest (a body would settle a few mm into
			# what it stands on, a visible jolt). A hit on it, or what holds
			# it breaking away, lets it go.
			for b in bodies:
				if is_instance_valid(b):
					b.linear_velocity = Vector3.ZERO
					b.angular_velocity = Vector3.ZERO
					b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
					b.freeze = true
		return
	for b in bodies:
		if not is_instance_valid(b):
			continue
		var side := 1.0 if plane.distance_to(b.global_position) >= 0.0 else -1.0
		b.linear_velocity += plane.normal * side * cut_push


## Chunk data may be shared with other instances: copy before changing it.
func _own_chunk_data() -> void:
	if _chunk_data.has_meta(&"owned"):
		return
	var d := GAMSFractureData.new()
	d.meshes = _chunk_data.meshes.duplicate()
	d.offsets = _chunk_data.offsets.duplicate()
	d.volumes = _chunk_data.volumes.duplicate()
	d.hulls = _chunk_data.hulls.duplicate()
	d.surface_maps = _chunk_data.surface_maps.duplicate()
	d.source_mesh = _chunk_data.source_mesh
	d.set_meta(&"owned", true)
	_chunk_data = d


## Chunk i as geometry in this node's local space, with original surface ids.
func _chunk_geometry(i: int) -> GAMSShatterGeometry:
	var g := GAMSShatterGeometry.from_mesh(_chunk_data.meshes[i])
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
func _add_chunk(g: GAMSShatterGeometry) -> int:
	var one := GAMSFractureData.from_cells(_source_mesh(), [g] as Array[GAMSShatterGeometry])
	if one.meshes.is_empty():
		return -1 # a sliver too thin to make a mesh from: dropped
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
		shape.points = _thicken_hull(one.hulls[0])
		col.position = one.offsets[0]
		col.shape = shape
		_static_body.add_child(col)
	_chunk_shapes.append(col)
	_chunk_neighbors.append(PackedInt32Array())
	var pts := PackedVector3Array()
	for p in one.hulls[0]:
		pts.append(p + one.offsets[0])
	_chunk_anchored.append(1 if GAMSFractureData.points_supported(pts, _support_anchor_y(), _height_axis(),
			_support_regions(), _support_tolerance()) else 0)
	_piece_health.append(piece_hit_points * _strength_factor_at(one.offsets[0]))
	return i


## Connects new chunks to touching chunks (they share part of a face).
## Contact inside the cut plane doesn't count: the blade separated those.
func _link_new_chunks(new_chunks: Array[int], siblings: Dictionary, cut: Plane) -> void:
	var tol := maxf(1e-5, _source_mesh().get_aabb().size.length() * 2e-5)
	for a in new_chunks:
		var box_a := _chunk_box(a).grow(tol)
		var side_a := cut.distance_to(_chunk_box(a).get_center())
		for b in _chunk_nodes.size():
			if b == a or _chunk_nodes[b] == null:
				continue
			# Pieces on opposite sides of the cut can only touch in the cut
			# itself (or along an edge of it): the blade separated them.
			if side_a * cut.distance_to(_chunk_box(b).get_center()) < 0.0:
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
	# Straight from the mesh arrays; one plane per flat face (quantized key).
	var mesh_i: Mesh = _chunk_data.meshes[i]
	var off: Vector3 = _chunk_data.offsets[i]
	var planes: Array = []
	var seen := {}
	for sidx in mesh_i.get_surface_count():
		var arr := mesh_i.surface_get_arrays(sidx)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var tri_count := idx.size() / 3 if not idx.is_empty() else v.size() / 3
		for t in tri_count:
			var a := v[idx[t * 3]] if not idx.is_empty() else v[t * 3]
			var b := v[idx[t * 3 + 1]] if not idx.is_empty() else v[t * 3 + 1]
			var c := v[idx[t * 3 + 2]] if not idx.is_empty() else v[t * 3 + 2]
			# Godot meshes wind clockwise: (c - a) x (b - a) points out.
			var n := (c - a).cross(b - a)
			if n.length_squared() < 1e-12:
				continue
			n = n.normalized()
			var pl := Plane(n, a + off)
			var key := Vector4i(roundi(n.x * 5000.0), roundi(n.y * 5000.0), roundi(n.z * 5000.0), roundi(pl.d * 5000.0))
			if seen.has(key):
				continue
			seen[key] = true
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
func _spawn_fragments(data: GAMSFractureData, impact_global: Vector3, impact_velocity: Vector3, with_burst := true,
		whole_copies := false, slice_plane: Variant = null) -> Array[RigidBody3D]:
	var bodies: Array[RigidBody3D] = []
	var gt := global_transform
	var explosion_center := impact_global
	if explosion_origin != ExplosionOrigin.ORIGIN_IMPACT_POINT:
		explosion_center = gt * _source_mesh().get_aabb().get_center()
	var imploding := with_burst and explosion_speed < 0.0 and implosion_time > 0.0
	# An outside explosion (see [method blast]) is weighed against this
	# mesh's own burst, piece by piece: the stronger one wins.
	var outside: Array = _blast if with_burst else []
	var implode_bodies: Array[RigidBody3D] = []

	var parent := _piece_host(_rigid_body.get_parent() if _rigid_body != null else get_parent())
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
	# Size of a usual piece of the intact mesh: pieces at least as big as
	# that may always break again (see fragment_shatter_depth).
	if _piece_ref_volume <= 0.0 and fragment_shatter_depth > 0 and _source_mesh() != null:
		_piece_ref_volume = absf(GAMSShatterGeometry.from_mesh(_source_mesh()).get_volume()) * volume_scale \
				/ float(maxi(1, fragment_count))
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var root := _restore_owner()
	if root != null and root != self and root.restore_style == RestoreStyle.RESTORE_REWIND 			and _rigid_body != null and root._track_of.has(_rigid_body.get_instance_id()):
		var own: RewindTrack = root._track_of[_rigid_body.get_instance_id()]
		if own.ghost_mesh == null:
			# (A part breaking in chunks has no mesh of its own any more.)
			var look := mesh if mesh != null else _source_mesh()
			own.ghost_mesh = look
			own.ghost_materials.clear()
			for k in look.get_surface_count():
				own.ghost_materials.append(get_active_material(k) if mesh != null else _material_for_source(k))
			own.ghost_local = _rigid_body.global_transform.affine_inverse() * global_transform
			own.break_time = root._clock
	# The root itself breaks again after an earlier cut or break: remember its
	# current look, so a rewind shows it whole before going further back.
	var root_ghost: RewindTrack = null
	if _root_change_noted:
		_root_change_noted = false # the change was already remembered
	elif root == self and restore_style == RestoreStyle.RESTORE_REWIND and not _tracks.is_empty() 			and _chunk_data == null and mesh != null and visible:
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
	if root == self and restore_style == RestoreStyle.RESTORE_REWIND and root_ghost != null:
		_last_root_break = _clock
	elif root == self and restore_style == RestoreStyle.RESTORE_REWIND and _tracks.is_empty():
		_last_root_break = 0.0

	for i in data.get_fragment_count():
		var volume := data.volumes[i] * volume_scale
		var big := _piece_ref_volume > 0.0 and volume >= _piece_ref_volume and shatterable
		var can_break := fragment_shatter_depth > 0 or big or (whole_copies and shatterable)
		var can_cut := fragments_sliceable or whole_copies
		var refracturable := (can_break or can_cut) and volume >= min_refracture_volume
		# Plain pieces come from the pool (see GAMSShatterPool); pieces that can
		# break or be cut again are full GAMSShatterableMesh3D nodes.
		var pooled := GAMSShatterPool.enabled and use_piece_pool and not refracturable
		var body := GAMSShatterPool.acquire() if pooled else RigidBody3D.new()
		body.name = "%s_Fragment%d" % [name, i]
		body.collision_layer = _fragment_layer()
		body.collision_mask = _fragment_mask()
		var impact_source := body.get_node_or_null("ImpactSource") as GAMSShatterImpactSource
		if impact_source == null:
			impact_source = GAMSShatterImpactSource.new()
			impact_source.name = "ImpactSource"
			body.add_child(impact_source)
		impact_source.grace_time = 0.3
		impact_source.impact_sounds = debris_impact_sounds
		impact_source.sound_min_speed = debris_impact_min_speed
		impact_source.sound_volume_db = break_sound_volume_db - 6.0
		body.set_meta(&"ms_fragment", true)
		body.set_meta(&"ms_owner", root if root != null else self)
		body.mass = maxf(0.01, volume * get_effective_density())

		for shape in _fragment_shapes(data, i, scale_basis):
			var col := CollisionShape3D.new()
			col.shape = shape
			body.add_child(col)

		var smap: PackedInt32Array = data.surface_maps[i]
		var mi: MeshInstance3D
		if refracturable:
			mi = _make_child_shatterable(whole_copies, big)
			(mi as GAMSShatterableMesh3D).shatterable = can_break
			(mi as GAMSShatterableMesh3D).sliceable = can_cut
			var frame := _pattern_frame()
			if frame.has_volume():
				# The piece's own space is ours moved to its centre.
				(mi as GAMSShatterableMesh3D)._pattern_box = AABB(frame.position - data.offsets[i], frame.size)
		elif pooled:
			mi = body.get_node("Mesh") as MeshInstance3D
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
		if mi.get_parent() == null:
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
			if mi is GAMSShatterableMesh3D:
				(mi as GAMSShatterableMesh3D)._restore_root = root
				(mi as GAMSShatterableMesh3D)._home_local = home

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
		var piece_implodes := imploding
		if not outside.is_empty():
			# The blast's speed here (weaker further out) plus the own one
			# (negative = implosion). Positive: it flies away from the blast.
			var from_blast := center_global - (outside[0] as Vector3)
			var net := burst + float(outside[2]) * clampf(1.0 - from_blast.length() / float(outside[1]), 0.0, 1.0)
			if net >= 0.0:
				dir = from_blast.normalized() if from_blast.length_squared() > 1e-8 else Vector3.UP
				burst = net
				piece_implodes = false
			else:
				burst = net
		if burst < 0.0:
			if piece_implodes:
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
			_fade_later(body, fragment_lifetime, fade_out_time)
		elif small_fragment_volume > 0.0 and volume < small_fragment_volume:
			_fade_later(body, small_fragment_lifetime, fade_out_time)
		if lod_distance > 0.0:
			body.set_meta(&"ms_lod", Vector3(lod_distance, lod_remove_volume, volume))
		if debris_blocks_navigation:
			body.set_meta(&"ms_nav_debris", true)
			body.set_meta(&"ms_nav_min_height", navigation_debris_min_height)
			body.set_meta(&"ms_nav_min_volume", navigation_debris_min_volume)
			_watch_nav_debris(body)
		if freeze_after_rest > 0.0:
			body.can_sleep = true
			body.sleeping_state_changed.connect(_on_fragment_sleep.bind(body, freeze_after_rest))
		if piece_implodes:
			implode_bodies.append(body)
		elif _rebar != null and rebar_hold_pieces:
			_pin_to_rebar(body, data.offsets[i], data.hulls[i])
		if fragment_physics_material != null:
			body.physics_material_override = fragment_physics_material
		bodies.append(body)
		fragment_spawned.emit(body)
		# Pieces of pieces: tell the original mesh too.
		if _origin != null and is_instance_valid(_origin) and _origin != self:
			_origin.fragment_spawned.emit(body)
	if implode_bodies.size() > 1:
		_run_implosion(get_tree(), implode_bodies, implosion_time, implosion_rebound,
				explosion_origin == ExplosionOrigin.ORIGIN_MESH_AXIS)
	_register_fragments(bodies)
	return bodies


## Lets the pieces fly through each other into the centre, then restores
## gravity and collisions (and bursts them out again with [member implosion_rebound]).
## Static: a mesh that frees itself when it breaks (a cut-off part) would
## otherwise stop this half-way and leave the pieces floating without gravity.
static func _run_implosion(tree: SceneTree, bodies: Array[RigidBody3D], time: float, rebound: float, axis: bool) -> void:
	for a in bodies.size():
		for b in range(a + 1, bodies.size()):
			bodies[a].add_collision_exception_with(bodies[b])
	await tree.create_timer(time, false, true).timeout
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


## All loose fragments, oldest first (shared by every GAMSShatterableMesh3D).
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
		_free_fragment(b)
		return
	var tween := b.create_tween()
	for c in b.get_children():
		if c is Node3D:
			tween.parallel().tween_property(c, "scale", Vector3.ONE * 0.01, duration).set_ease(Tween.EASE_IN)
	tween.finished.connect(_free_fragment.bind(b))


## A piece is done: back to the pool (GAMSShatterPool), or freed.
static func _free_fragment(body: RigidBody3D) -> void:
	if not is_instance_valid(body):
		return
	if not GAMSShatterPool.release(body):
		body.queue_free()


## Fades [param body] out after [param delay] seconds, unless it went back to
## the pool and was reused meanwhile.
func _fade_later(body: RigidBody3D, delay: float, duration: float) -> void:
	var gen := GAMSShatterPool.generation(body)
	# By id: the game may have freed the piece before the timer fires.
	var id := body.get_instance_id()
	get_tree().create_timer(delay).timeout.connect(func() -> void:
		var piece := instance_from_id(id) as RigidBody3D
		if piece != null and GAMSShatterPool.generation(piece) == gen and not GAMSShatterPool.is_in_pool(piece):
			fade_out_fragment(piece, duration))


## Collision shapes of piece [param i], built once per fracture and scale and
## then shared by every piece made from it (breaking the same object again,
## or identical objects sharing their fracture, costs no shape building).
func _fragment_shapes(data: GAMSFractureData, i: int, scale_basis: Basis) -> Array[Shape3D]:
	var key := "%d|%s" % [i, scale_basis.get_scale()]
	var cached: Variant = data.shape_cache.get(key)
	if cached != null:
		return cached
	var shapes: Array[Shape3D] = []
	for hull in _collision_hulls(data, i):
		var shape := ConvexPolygonShape3D.new()
		var pts: PackedVector3Array = hull.duplicate()
		# Slightly smaller than the piece, so pieces that fit their hole
		# exactly don't jam against their neighbours.
		for k in pts.size():
			pts[k] = scale_basis * (pts[k] * FRAGMENT_HULL_SCALE)
		shape.points = _thicken_hull(pts)
		shapes.append(shape)
	data.shape_cache[key] = shapes
	return shapes


var _pieces_prepared := false
static var _pieces_frame := -1


## Builds the collision shapes of every piece ahead of time (see
## [method _fragment_shapes]); the "Prepare Pieces" button and
## [member prepare_pieces_on_ready] use it.
func prepare_pieces() -> void:
	var data := _get_data(Vector3.INF) if not _is_radial() else null
	if data == null:
		return
	var scale_basis := Basis.from_scale(global_transform.basis.get_scale() if is_inside_tree() else scale)
	for i in data.get_fragment_count():
		_fragment_shapes(data, i, scale_basis)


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
static func _thicken_hull(pts: PackedVector3Array, min_thickness := 0.01) -> PackedVector3Array:
	# Physics engines (Jolt) can't build a hull from flat, needle-like or tiny
	# point sets; give them at least min_thickness in every direction.
	if pts.is_empty():
		return pts
	pts = _weld_points(pts)
	var a := pts[0]
	var b := a
	for p in pts:
		if p.distance_squared_to(a) > b.distance_squared_to(a):
			b = p
	var u := (b - a).normalized() if b.distance_squared_to(a) > 1e-16 else Vector3.RIGHT
	var c := a
	var best := 0.0
	for p in pts:
		var area := u.cross(p - a).length_squared()
		if area > best:
			best = area
			c = p
	var n := u.cross(c - a)
	if n.length_squared() < 1e-16:
		n = u.cross(Vector3.UP if absf(u.y) < 0.9 else Vector3.RIGHT)
	n = n.normalized()
	var w := n.cross(u).normalized()
	var out := pts
	for axis in [n, w, u]:
		var lo := INF
		var hi := -INF
		for p in out:
			var d: float = axis.dot(p)
			lo = minf(lo, d)
			hi = maxf(hi, d)
		if hi - lo >= min_thickness:
			continue
		var off: Vector3 = axis * (min_thickness - (hi - lo)) * 0.5
		var grown := PackedVector3Array()
		grown.resize(out.size() * 2)
		for k in out.size():
			grown[k] = out[k] - off
			grown[k + out.size()] = out[k] + off
		out = grown
	return out


## Merges points that lie in the same thousandth of the set's size (corners
## that appear several times, or almost: Jolt can fail on such clusters).
static func _weld_points(pts: PackedVector3Array) -> PackedVector3Array:
	var lo := pts[0]
	var hi := pts[0]
	for p in pts:
		lo = lo.min(p)
		hi = hi.max(p)
	var inv := 1.0 / maxf((hi - lo).length() * 1e-3, 1e-5)
	var seen := {}
	var out := PackedVector3Array()
	for p in pts:
		var key := Vector3i((p * inv).round())
		if not seen.has(key):
			seen[key] = true
			out.append(p)
	return out


## Watches a piece of debris: once it has come to rest it gets a navigation
## obstacle, when it moves again the obstacle goes. Uses the speed instead of
## the sleep state, because piles (or a character leaning on them) often never
## fall asleep.
static func _watch_nav_debris(body: RigidBody3D) -> void:
	var still := 0.0
	var gen := GAMSShatterPool.generation(body)
	while is_instance_valid(body) and body.is_inside_tree():
		await body.get_tree().create_timer(0.25, false, true).timeout
		if not is_instance_valid(body) or not body.is_inside_tree() or GAMSShatterPool.generation(body) != gen:
			return
		var resting := body.collision_layer != 0 and (body.freeze or (
				body.linear_velocity.length() < 0.15 and body.angular_velocity.length() < 0.4))
		still = still + 0.25 if resting else 0.0
		if still >= 0.5:
			_set_nav_obstacle(body, _nav_tall_enough(body))
		elif still == 0.0:
			_set_nav_obstacle(body, false)


## True if the resting piece is big enough to block the navmesh: taller than
## its owner's navigation_debris_min_height (low rubble is stepped over) and
## bigger than navigation_debris_min_volume (small bits are kicked aside).
static func _nav_tall_enough(body: RigidBody3D) -> bool:
	var min_h: float = body.get_meta(&"ms_nav_min_height") if body.has_meta(&"ms_nav_min_height") else 0.0
	var min_v: float = body.get_meta(&"ms_nav_min_volume") if body.has_meta(&"ms_nav_min_volume") else 0.0
	if min_h <= 0.0 and min_v <= 0.0:
		return true
	var top := -INF
	var bottom := INF
	var volume := 0.0
	for c in body.get_children():
		if c is VisualInstance3D:
			var vi := c as VisualInstance3D
			var bb := vi.global_transform * vi.get_aabb()
			top = maxf(top, bb.end.y)
			bottom = minf(bottom, bb.position.y)
			var s := vi.global_basis.get_scale()
			volume = maxf(volume, vi.get_aabb().get_volume() * absf(s.x * s.y * s.z))
	if top == -INF:
		return true
	return top - bottom >= min_h and volume >= min_v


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
func _collision_hulls(data: GAMSFractureData, i: int) -> Array[PackedVector3Array]:
	var hulls: Array[PackedVector3Array] = [data.hulls[i]]
	if not _source_is_concave():
		return hulls
	var count := data.get_fragment_count()
	if data.collision_parts.size() != count:
		data.collision_parts.resize(count)
	var parts: Variant = data.collision_parts[i]
	if parts == null:
		# Not prepared in the background (e.g. a bake): compute and keep it.
		# (Only the corners count: the faces straight from the mesh, in the
		# winding the pieces are built with.)
		var corners := GAMSShatterGeometry.new()
		corners.positions = data.meshes[i].get_faces()
		corners.surfaces.resize(corners.positions.size() / 3)
		parts = GAMSFractureData.compound_hull_of(corners)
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
	if _source_mesh() != null and bool(_source_mesh().get_meta(GAMSShatterGeometry.OPEN_META, false)):
		return false # open surfaces: thin hulls
	if _concave_cache < 0:
		var g := _base_geom if _base_geom != null else GAMSShatterGeometry.from_mesh(_source_mesh())
		_concave_cache = 0 if g.is_roughly_convex() else 1
	return _concave_cache == 1


## A GAMSShatterableMesh3D for a fragment, so it can break again. It uses the
## fragment's RigidBody3D (its parent) as its body.
func _make_child_shatterable(whole := false, big := false) -> GAMSShatterableMesh3D:
	var c := GAMSShatterableMesh3D.new()
	c._piece_ref_volume = _piece_ref_volume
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
	c.cut_push = cut_push
	c.cut_parts_rest = cut_parts_rest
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
	c.navigation_debris_min_height = navigation_debris_min_height
	c.navigation_debris_min_volume = navigation_debris_min_volume
	c.update_navigation = false # loose pieces don't change the navmesh
	c.impact_damage = impact_damage
	c.min_impact_speed = min_impact_speed
	c.impact_energy_per_hit_point = impact_energy_per_hit_point
	c.fragment_lifetime = fragment_lifetime
	c.free_after_shatter = true
	# A big piece keeps its depth: only small pieces count down, so big
	# chunks break like the mesh itself and only splinters stop.
	c.fragment_shatter_depth = fragment_shatter_depth if whole else (maxi(fragment_shatter_depth, 0) if big else fragment_shatter_depth - 1)
	c.refracture_count = refracture_count
	c.min_refracture_volume = min_refracture_volume
	c.slice_separation = slice_separation
	c.cut_resistance = cut_resistance
	c.background_cut_triangles = background_cut_triangles
	c.fragment_physics_material = fragment_physics_material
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
	# Loose pieces carry nothing special; a part cut off whole keeps the
	# plank's strength (its cross-section did not change).
	c.max_load = max_load if whole else 0.0
	c.load_leverage = load_leverage
	c.dent_springback = dent_springback
	c.springback_time = springback_time
	c.dent_heal_rate = dent_heal_rate
	c.bullet_holes = bullet_holes
	c.bullet_hole_size = bullet_hole_size
	c.bullet_hole_color = bullet_hole_color
	c.bullet_hole_texture = bullet_hole_texture
	c.lod_distance = lod_distance
	if whole and keep_local_breaks and break_radius > 0.0:
		c.break_radius = break_radius
		c.partial_mode = partial_mode
		c.keep_local_breaks = true
		c.support_check = support_check
		c.topple_check = topple_check
		c.link_strength = link_strength
		c.link_wear = link_wear
		c.piece_hit_points = piece_hit_points
	if whole:
		c.break_styles = break_styles
		c.debug_support_view = debug_support_view
		c.debug_fracture_outlines = debug_fracture_outlines
	c.lod_remove_volume = lod_remove_volume
	c.fragment_visibility_range = fragment_visibility_range
	c.fragments_sliceable = fragments_sliceable
	c.fracture_grain = fracture_grain
	c.fracture_pattern = FracturePattern.PATTERN_RANDOM if not whole else fracture_pattern
	c.radial_rings = radial_rings
	c.radial_rays = radial_rays
	c.crack_hold_time = crack_hold_time if whole else 0.0
	c.crumble_gravity = crumble_gravity
	c.crumble_overhang = crumble_overhang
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
	c.debris_impact_sounds = debris_impact_sounds
	c.debris_impact_min_speed = debris_impact_min_speed
	c.strain_sounds = strain_sounds
	c.sound_pitch_variance = sound_pitch_variance
	c.break_sound = break_sound
	c.break_sound_volume_db = break_sound_volume_db
	c.effect_lifetime = effect_lifetime
	c.max_active_fragments = max_active_fragments
	c.small_fragment_volume = small_fragment_volume
	c.small_fragment_lifetime = small_fragment_lifetime
	c.freeze_after_rest = freeze_after_rest
	c.fade_out_time = fade_out_time
	c.pattern_cells = pattern_cells
	c.pattern_cell_size = pattern_cell_size
	c.pattern_jitter = pattern_jitter
	c.pattern_rotation = pattern_rotation
	c.pattern_follows_original = pattern_follows_original
	c.free_standing_halves = free_standing_halves
	# Pieces of a convex mesh are convex too: skip the check for them.
	if _concave_cache == 0:
		c._concave_cache = 0
	c._lazy_precompute = true
	c._origin = _origin if _origin != null and is_instance_valid(_origin) else self
	return c

#endregion


#region Restore

## Flies every piece back to where it belongs over [param duration] seconds
## (default [member restore_duration]) and rebuilds the original mesh.
## Only works with [member restorable] on. Pieces freed in the meantime
## (e.g. by [member fragment_lifetime]) simply reappear at the end.
func restore(duration := -1.0) -> void:
	if not restorable and return_to_home and _restore_root == null and _rigid_body != null 			and is_instance_valid(_rigid_body) and not _restoring:
		_send_body_home(duration if duration >= 0.0 else restore_duration)
		return
	if not restorable or _restore_root != null or _restoring:
		return
	# Another script takes over (e.g. [GAMSShatterMorph]); it returns false to let
	# the normal restore run.
	if restore_override.is_valid() and restore_override.call(duration if duration >= 0.0 else restore_duration):
		return
	# Torn-off hinges: put the mesh back where it hung first.
	for c in get_children():
		if c is GAMSShatterHinge:
			(c as GAMSShatterHinge).repair()
	# A rigid mesh that rolled or fell away goes home too.
	if return_to_home and _rigid_body != null and is_instance_valid(_rigid_body):
		_send_body_home(duration if duration >= 0.0 else restore_duration)
	if duration < 0.0:
		duration = restore_duration
	_restore_generation += 1
	_drop_cut()
	# Drop any precise break still in progress. Not waited for (it can take
	# a while on a big mesh): its result is thrown away when it is done.
	if _partial_task >= 0:
		if WorkerThreadPool.is_task_completed(_partial_task):
			WorkerThreadPool.wait_for_task_completion(_partial_task)
			_partial_task = -1
			_partial_result = {}
		else:
			_partial_stale = true
	_partial_queue.clear()

	var bodies: Array[RigidBody3D] = []
	var starts: Array[Transform3D] = []
	var targets: Array[Transform3D] = [] # home relative to this mesh (it may still move)
	for item: Array in _restore_items:
		var obj: Variant = item[0]
		if not is_instance_valid(obj) or (obj as Node).is_queued_for_deletion() or GAMSShatterPool.is_in_pool(obj):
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
		if not restore_keeps_collision:
			body.collision_layer = 0
			body.collision_mask = 0
		bodies.append(body)
		starts.append(body.global_transform)
		targets.append(item[1] as Transform3D)
	_restore_in_flight = _restore_items.duplicate()
	_restore_items.clear()
	if bodies.is_empty() and not _is_damaged():
		_clear_tracks()
		return
	_restoring = true
	_restore_bodies = bodies
	if not restore_sounds.is_empty():
		_play_sound(restore_sounds.pick_random(), global_position)
	if restore_style == RestoreStyle.RESTORE_REWIND and not _tracks.is_empty() and duration > 0.0:
		_play_rewind(bodies, starts, targets)
		return
	_clear_tracks()
	if bodies.is_empty() or duration <= 0.0:
		_finish_restore(bodies)
		return
	if restore_blocked != RestoreBlocked.BLOCKED_PASS_THROUGH:
		_fly_home_around_walls(bodies, starts, targets, duration)
		return
	var step := func(t: float) -> void:
		var e := ease(t, -2.2) # smooth in and out
		var now := _root_frame() # follows the mesh if it moves meanwhile
		for k in bodies.size():
			if is_instance_valid(bodies[k]):
				bodies[k].global_transform = starts[k].interpolate_with(now * targets[k], e)
	var tween := create_tween()
	tween.tween_method(step, 0.0, 1.0, duration)
	tween.finished.connect(_finish_restore.bind(bodies))


## The flight home when walls count ([member restore_blocked]): every piece
## on its own, over walls or waiting at them. [param homes] are relative to
## this mesh.
func _fly_home_around_walls(bodies: Array[RigidBody3D], starts: Array[Transform3D], homes: Array[Transform3D], duration: float) -> void:
	var path := func(k: int, u: float, now: Transform3D) -> Transform3D:
		return starts[k].interpolate_with(now * homes[k], ease(u, -2.2))
	_move_home(bodies, starts, homes, duration, path, Callable())


## Moves every piece along [param path] (k, progress 0..1, this mesh's frame
## now -> pose) over [param duration] seconds, each piece on its own clock:
## with [member restore_blocked] a piece waits at walls or goes over them.
## [param each_step] (overall progress) runs every frame. Then the mesh is whole.
func _move_home(bodies: Array[RigidBody3D], starts: Array[Transform3D], homes: Array[Transform3D], duration: float, path: Callable, each_step: Callable) -> void:
	var generation := _restore_generation
	var walls := restore_blocked != RestoreBlocked.BLOCKED_PASS_THROUGH
	var around := restore_blocked == RestoreBlocked.BLOCKED_GO_AROUND
	var n := bodies.size()
	var probes: Array[Shape3D] = [] # a slightly smaller copy of each piece's shape
	var probe_xf: Array[Transform3D] = []
	var overs: Array[Vector3] = [] # go around: [height, from, to] (x = NAN: straight)
	var ignores: Array[Dictionary] = [] # per piece: what it lies in / sits against at home
	var progress := PackedFloat32Array()
	var waited := PackedFloat32Array()
	var through := PackedByteArray()
	progress.resize(n)
	waited.resize(n)
	through.resize(n)
	var ours := {}
	for b in bodies:
		ours[b.get_rid()] = true
	var frame := _root_frame()
	for k in n:
		var shape_xf := _probe_shape(bodies[k]) if walls else [null, Transform3D()]
		probes.append(shape_xf[0])
		probe_xf.append(shape_xf[1])
		var skip := ours.duplicate()
		if probes[k] != null:
			# What it lies in or on (the floor below too) where it starts and
			# where it ends up does not count.
			for xf: Transform3D in [starts[k], frame * homes[k]]:
				for low in [0.0, 0.35]:
					for rid in _static_hits(probes[k], xf.translated(Vector3.DOWN * low) * probe_xf[k], skip):
						skip[rid] = true
		ignores.append(skip)
		overs.append(_over_walls(probes[k], probe_xf[k], func(u: float, f: Transform3D) -> Transform3D: return path.call(k, u, f), frame, skip) if around and probes[k] != null else Vector3(NAN, 0, 0))
	var pose_at := func(k: int, u: float, now: Transform3D) -> Transform3D:
		var xf: Transform3D = path.call(k, u, now)
		var o: Vector3 = overs[k]
		if not is_nan(o.x):
			# Up to the wall's height before it, across, down after it.
			var w := 1.0
			const RAMP := 0.18
			if u < o.y:
				w = clampf(1.0 - (o.y - u) / RAMP, 0.0, 1.0)
			elif u > o.z:
				w = clampf(1.0 - (u - o.z) / RAMP, 0.0, 1.0)
			w = smoothstep(0.0, 1.0, w)
			xf.origin.y = lerpf(xf.origin.y, maxf(xf.origin.y, o.x), w)
		return xf
	var climb := PackedFloat32Array() # go around: extra height while climbing a wall it hit
	climb.resize(n)
	const CLIMB_SPEED := 3.0 # m/s
	const MAX_CLIMB := 30.0 # m
	var overall := 0.0
	while true:
		await get_tree().physics_frame
		if generation != _restore_generation or not is_inside_tree():
			return
		var step := get_physics_process_delta_time() / maxf(duration, 0.01)
		var now := _root_frame()
		overall = minf(1.0, overall + step)
		var done := overall >= 1.0
		var dt := get_physics_process_delta_time()
		for k in n:
			var b := bodies[k]
			if not is_instance_valid(b) or (progress[k] >= 1.0 and climb[k] <= 0.0):
				continue
			var u := minf(1.0, progress[k] + step)
			var next: Transform3D = (pose_at.call(k, u, now) as Transform3D).translated(Vector3.UP * climb[k])
			var check := walls and through[k] == 0 and probes[k] != null
			if check and _moves_into_wall(probes[k], b.global_transform, next, probe_xf[k], ignores[k]):
				waited[k] += dt
				if around:
					# The planned way over was not high enough (or a wall was
					# missed): climb up the wall where it is, then go on. A
					# piece that can't get past (its home is walled in) gives
					# up after restore_wait_limit (or 30 m up) and passes through.
					climb[k] += CLIMB_SPEED * dt
					b.global_transform = b.global_transform.translated(Vector3.UP * CLIMB_SPEED * dt)
					if (restore_wait_limit > 0.0 and waited[k] >= restore_wait_limit) or climb[k] > MAX_CLIMB:
						through[k] = 1
				elif restore_wait_limit > 0.0 and waited[k] >= restore_wait_limit:
					through[k] = 1
				done = false
				continue
			# Past the wall: come down from the climb again as far as it can.
			if climb[k] > 0.0:
				var lower := maxf(0.0, climb[k] - CLIMB_SPEED * dt)
				var down := next.translated(Vector3.DOWN * (climb[k] - lower))
				if not check or not _moves_into_wall(probes[k], next, down, probe_xf[k], ignores[k]):
					next = down
					climb[k] = lower
				else:
					# Something static sits on its home: it can't come down.
					# Give up after a while and pass through to its place.
					waited[k] += dt
					if waited[k] >= (restore_wait_limit if restore_wait_limit > 0.0 else 10.0):
						through[k] = 1
			progress[k] = u
			b.global_transform = next
			if u < 1.0 or climb[k] > 0.0:
				done = false
		if each_step.is_valid():
			each_step.call(overall)
		if done:
			break
	_finish_restore(bodies)


# Go around: [height to fly at, progress where the walls start, where they
# end] for the path, or x = NAN if no wall is in the way.
func _over_walls(shape: Shape3D, shape_xf: Transform3D, path: Callable, frame: Transform3D, skip: Dictionary) -> Vector3:
	var space := get_world_3d().direct_space_state
	var top := -INF
	var from := INF
	var to := -INF
	const SAMPLES := 128 # (a fast piece crosses a thin wall in a short part of its way)
	# Coarse steps first, each swept as a motion (which finds thin walls
	# too); only steps that touch something are sampled finely. (128
	# queries for every piece took 0.3 to 0.4 s for 50 pieces.)
	const COARSE := 16
	const FINE := SAMPLES / COARSE
	var ex: Array[RID] = []
	ex.assign(skip.keys())
	var sweep := PhysicsShapeQueryParameters3D.new()
	sweep.shape = shape
	sweep.collide_with_areas = false
	sweep.exclude = ex
	var candidates: Array[int] = []
	var prev: Transform3D = path.call(0.0, frame)
	for c in COARSE:
		var nxt: Transform3D = path.call(float(c + 1) / COARSE, frame)
		sweep.transform = prev * shape_xf
		sweep.motion = (nxt * shape_xf).origin - sweep.transform.origin
		var hit := space.cast_motion(sweep)
		if hit.is_empty() or hit[0] < 1.0 or _blocked_at(shape, nxt * shape_xf, skip):
			for j in range(1, FINE + 1):
				candidates.append(c * FINE + j)
		prev = nxt
	for i in candidates:
		if i >= SAMPLES:
			continue
		var u := float(i) / SAMPLES
		var xf: Transform3D = path.call(u, frame)
		if not _blocked_at(shape, xf * shape_xf, skip):
			continue
		from = minf(from, u)
		to = maxf(to, u)
		# How high must it be here to clear the wall? Lower the piece onto it
		# from high above.
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = shape
		q.transform = (xf * shape_xf).translated(Vector3.UP * 30.0)
		q.motion = Vector3.DOWN * 30.0
		q.collide_with_areas = false
		q.exclude = ex
		var safe := space.cast_motion(q)
		if not safe.is_empty() and safe[0] < 1.0:
			top = maxf(top, xf.origin.y + 30.0 * (1.0 - safe[0]))
	if top == -INF:
		return Vector3(NAN, 0, 0)
	# (The probe is a little smaller than the piece: some room on top.)
	# (Its height from the points: get_debug_mesh() builds a whole hull mesh,
	# 5 ms a piece.)
	var height := 0.0
	if shape is ConvexPolygonShape3D:
		var lo := INF
		var hi := -INF
		for p in (shape as ConvexPolygonShape3D).points:
			lo = minf(lo, p.y)
			hi = maxf(hi, p.y)
		height = hi - lo if hi >= lo else 0.0
	else:
		height = shape.get_debug_mesh().get_aabb().size.y
	var room := height * 0.25 + 0.1
	return Vector3(top + room, from - 0.5 / SAMPLES, to + 0.5 / SAMPLES)


# A piece's shape, shrunk a little (so it doesn't count the floor or a wall
# it only touches), and where it sits on the body: [Shape3D, Transform3D].
func _probe_shape(body: RigidBody3D) -> Array:
	for c in body.get_children():
		if c is CollisionShape3D and (c as CollisionShape3D).shape != null:
			var col := c as CollisionShape3D
			var pts := PackedVector3Array()
			if col.shape is ConvexPolygonShape3D:
				pts = (col.shape as ConvexPolygonShape3D).points
			else:
				var mi := body.get_node_or_null("Mesh") as MeshInstance3D
				if mi != null and mi.mesh != null:
					var box := mi.get_aabb()
					for e in 8:
						pts.append(col.transform.affine_inverse() * (mi.transform * box.get_endpoint(e)))
			if pts.is_empty():
				return [col.shape, col.transform]
			var centre := Vector3.ZERO
			for p in pts:
				centre += p
			centre /= pts.size()
			var small := PackedVector3Array()
			for p in pts:
				small.append(centre + (p - centre) * 0.75)
			var hull := ConvexPolygonShape3D.new()
			hull.points = small
			hull.margin = 0.001 # (the default margin would touch the floor again)
			return [hull, col.transform]
	return [null, Transform3D()]


# True if something static (a wall) overlaps the shape at xf.
func _blocked_at(shape: Shape3D, xf: Transform3D, skip: Dictionary) -> bool:
	return not _static_hits(shape, xf, skip).is_empty()


# True if the shape would get into a wall (something static) going from
# [param from] to [param to]. Something it already touches (the floor it
# lies on, a corner grazing it) does not hold it up.
func _moves_into_wall(shape: Shape3D, from: Transform3D, to: Transform3D, shape_xf: Transform3D, skip: Dictionary) -> bool:
	var ahead := _static_hits(shape, to * shape_xf, skip)
	if ahead.is_empty():
		return false
	var now := _static_hits(shape, from * shape_xf, skip)
	var new_hits: Array[RID] = []
	for rid in ahead:
		if not now.has(rid):
			new_hits.append(rid)
	if new_hits.is_empty():
		return false
	# Only a floor below (a tilting piece grazing it with a corner)? That
	# does not stop it either: a wall faces sideways.
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = to * shape_xf
	q.collide_with_areas = false
	var exclude: Array[RID] = []
	exclude.assign(skip.keys())
	exclude.append_array(now)
	q.exclude = exclude
	var rest := get_world_3d().direct_space_state.get_rest_info(q)
	return rest.is_empty() or (rest["normal"] as Vector3).y < 0.7


# The static things (walls, floor) the shape at xf overlaps, except skip.
func _static_hits(shape: Shape3D, xf: Transform3D, skip: Dictionary) -> Array[RID]:
	var out: Array[RID] = []
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = xf
	q.collide_with_areas = false
	for h in get_world_3d().direct_space_state.intersect_shape(q, 8):
		if skip.has(h["rid"]):
			continue
		var c: Object = h["collider"]
		if c is StaticBody3D or c is CSGShape3D or c is GridMap:
			out.append(h["rid"])
	return out


## True while this mesh, or the mesh whose restore brings it back (cut
## halves, pieces that broke again), is being restored: hits, cuts and
## explosions don't affect it then.
func _busy_restoring() -> bool:
	return _restoring or (_restore_root != null and is_instance_valid(_restore_root) and _restore_root._restoring)


## If set, [method restore] calls it first with the duration; when it returns
## true it handled the restore itself (see [GAMSShatterMorph]).
var restore_override: Callable
## The pieces of the repair under way ([method _finish_restore] only
## completes that one).
var _restore_bodies: Array = []
## [body, home] of the pieces on their way home (saved with the state, so a
## state saved during a repair goes on with it when loaded).
var _restore_in_flight: Array = []


## The loose pieces that [method restore] would bring back, with the pose
## each one had in the whole object: [[RigidBody3D, Transform3D home], ...].
## Home is relative to this mesh's position and rotation (not its scale).
func get_restorable_fragments() -> Array:
	var out: Array = []
	for item: Array in _restore_items:
		var obj: Variant = item[0]
		if is_instance_valid(obj) and not (obj as Node).is_queued_for_deletion() and not GAMSShatterPool.is_in_pool(obj):
			out.append([obj, item[1]])
	return out


## Makes this mesh whole again with a different shape (and its materials):
## the loose pieces are forgotten (free them yourself), damage, cuts and
## rewind recordings are cleared and the fracture is computed anew.
func replace_mesh(new_mesh: Mesh) -> void:
	_join_task()
	_pending_cells.clear()
	_restore_items.clear()
	_clear_tracks()
	fracture_data = null
	_share_key = ""
	_share_registered = false
	_prepared_for = null
	_original_mesh = new_mesh
	_original_overrides.clear()
	_reset_intact()
	for k in mesh.get_surface_count():
		set_surface_override_material(k, null)
	_restoring = false
	_start_precompute()
	restored.emit()
	_repair_joints()


# True while the rigid body is moved home (it must stay frozen until then).
var _flying_home := false
var _home_tween: Tween
var _home_was_frozen := false


func _stop_home_tween() -> void:
	if _home_tween != null and _home_tween.is_valid():
		_home_tween.kill()
	_home_tween = null
	_flying_home = false


## The pose [member home_position] / [member home_rotation] describe.
func get_home_transform() -> Transform3D:
	return Transform3D(Basis.from_euler(home_rotation * (PI / 180.0)), home_position)


func _send_body_home(duration: float) -> void:
	var body := _rigid_body
	var home := get_home_transform()
	if body.global_transform.is_equal_approx(home) and not _flying_home:
		return
	# Frozen or not before the first flight home (a second G during the flight
	# must not take the flight's own freeze for the body's real state).
	if not _flying_home:
		_home_was_frozen = body.freeze
	var was_frozen := _home_was_frozen
	_stop_home_tween()
	if _is_shattered or not visible or duration <= 0.0:
		# Broken: put the body there right away, the pieces fly to it.
		body.global_transform = home
		body.linear_velocity = Vector3.ZERO
		body.angular_velocity = Vector3.ZERO
		if not _is_shattered:
			body.freeze = was_frozen
			_repair_joints.call_deferred()
		return
	var start := body.global_transform
	body.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	body.freeze = true
	_flying_home = true
	var tween := create_tween()
	_home_tween = tween
	tween.tween_method(func(t: float) -> void:
		if is_instance_valid(body):
			body.global_transform = start.interpolate_with(home, ease(t, -2.2)), 0.0, 1.0, duration)
	tween.finished.connect(func() -> void:
		_flying_home = false
		_home_tween = null
		if is_instance_valid(body) and not _is_shattered:
			body.freeze = was_frozen
			body.linear_velocity = Vector3.ZERO
			body.angular_velocity = Vector3.ZERO
		_repair_joints())


func _finish_restore(bodies: Array[RigidBody3D]) -> void:
	if not is_same(bodies, _restore_bodies):
		return # this repair was called off (a saved state was loaded meanwhile)
	_restore_bodies = []
	_restore_in_flight = []
	for b in bodies:
		if is_instance_valid(b):
			_free_fragment(b)
	# Whole again exactly at home (the body may have been nudged meanwhile).
	if return_to_home and _owns_rigid_body and _rigid_body != null and is_instance_valid(_rigid_body) and not _flying_home:
		_rigid_body.global_transform = get_home_transform()
		_rigid_body.linear_velocity = Vector3.ZERO
		_rigid_body.angular_velocity = Vector3.ZERO
	_reset_intact()
	_restoring = false
	restored.emit()
	_repair_joints()


## Joints to this mesh hold again once both parts are whole.
func _repair_joints() -> void:
	if not is_inside_tree():
		return
	for j in get_tree().get_nodes_in_group(GAMSShatterJoint.GROUP):
		var joint := j as GAMSShatterJoint
		if joint.connects(self) and not joint.is_holding():
			var other_ok := true
			for m in [joint._mesh_a, joint._mesh_b]:
				if m != null and is_instance_valid(m) and m != self and (m.is_shattered() or m._restoring):
					other_ok = false
			if other_ok:
				joint.repair()
	_request_navigation_update()


#region Save and load

## Snapshot of the GAMSShatterableMesh3D nodes under [param scene_root] (all with
## [member persist_state], or only those in [param only]) and of their loose
## pieces: shape, materials, position, velocity, settings, plus home positions
## and rewind recordings so [method restore] still works after loading.
## Keep it in a [GAMSShatterSaveState] or store it with FileAccess.store_var().
static func save_scene_state(scene_root: Node, only: Array = []) -> Dictionary:
	var roots := _state_roots(scene_root, only)
	var pieces: Array = []
	var index_of := {}
	for b in _active_fragments:
		if not is_instance_valid(b) or (b as Node).is_queued_for_deletion() or not scene_root.is_ancestor_of(b):
			continue
		var owner_node: Variant = (b as Node).get_meta(&"ms_owner") if (b as Node).has_meta(&"ms_owner") else null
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
	for sm: GAMSShatterableMesh3D in roots:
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
	for sm: GAMSShatterableMesh3D in roots:
		if not partial or meshes.has(str(scene_root.get_path_to(sm))):
			touched.append(sm)
	# Remove the current pieces of everything we are about to load.
	var keep: Array = []
	for b in _active_fragments:
		if not is_instance_valid(b):
			continue
		var owner_node: Variant = (b as Node).get_meta(&"ms_owner") if (b as Node).has_meta(&"ms_owner") else null
		var owner_ok := owner_node != null and is_instance_valid(owner_node)
		var mine := scene_root.is_ancestor_of(b) and ((owner_ok and touched.has(owner_node)) or (not owner_ok and not partial))
		if mine:
			(b as Node).queue_free()
		else:
			keep.append(b)
	_active_fragments = keep
	for sm: GAMSShatterableMesh3D in touched:
		# A repair under way is called off: the loaded state counts.
		sm._restoring = false
		sm._restore_generation += 1 # stops a repair's piece mover still running
		for c in sm.get_children():
			if c is GAMSShatterMorph:
				(c as GAMSShatterMorph).cancel()
		sm._restore_bodies = []
		sm._restore_in_flight = []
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
				if owner_node is GAMSShatterableMesh3D and (owner_node as GAMSShatterableMesh3D).debris_blocks_navigation:
					b.set_meta(&"ms_nav_debris", true)
					b.set_meta(&"ms_nav_min_height", (owner_node as GAMSShatterableMesh3D).navigation_debris_min_height)
					b.set_meta(&"ms_nav_min_volume", (owner_node as GAMSShatterableMesh3D).navigation_debris_min_volume)
					_watch_nav_debris(b)
	for sm: GAMSShatterableMesh3D in touched:
		var key := str(scene_root.get_path_to(sm))
		if meshes.has(key) and (meshes[key] as Dictionary).has("restore"):
			sm._load_restore_links(meshes[key]["restore"], made)
			if (meshes[key]["restore"] as Dictionary).get("restoring", false):
				sm.restore.call_deferred() # saved during a repair: it goes on
	for b in made:
		if b != null:
			_active_fragments.append(b)


## Saves this mesh (and its pieces) into [member state_resource].
func save_state() -> void:
	if state_resource == null:
		state_resource = GAMSShatterSaveState.new()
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
		var sm := n as GAMSShatterableMesh3D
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
	for it: Array in _restore_items + (_restore_in_flight if _restoring else []):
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
	return {"items": items, "tracks": tracks, "clock": _clock, "frame_times": _frame_times, "frame_poses": _frame_poses,
			"restoring": _restoring}


func _load_restore_links(d: Dictionary, bodies: Array[RigidBody3D]) -> void:
	_restore_items.clear()
	for it: Array in d.get("items", []):
		var idx: int = it[0]
		if idx < bodies.size() and bodies[idx] != null:
			_restore_items.append([bodies[idx], it[1]])
			var child := bodies[idx].get_node_or_null("Mesh") as GAMSShatterableMesh3D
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
	_frame_times = d.get("frame_times", PackedFloat32Array([0.0]))
	_frame_poses.assign(d.get("frame_poses", [_root_frame()]))


func _save_intact() -> Dictionary:
	_settle_cut()
	_sync_dent_geom()
	var d := {"shattered": _is_shattered, "damage": _damage}
	if _rigid_body != null and is_instance_valid(_rigid_body):
		d["body"] = {"xf": _rigid_body.global_transform, "lv": _rigid_body.linear_velocity,
				"av": _rigid_body.angular_velocity, "sleeping": _rigid_body.sleeping}
	if _rebar != null:
		d["rebar"] = _rebar.health
	var decals: Array = []
	for list: Array in [_holes, _cut_decals, _cracks]:
		for dec: Variant in list:
			if is_instance_valid(dec):
				var dd := dec as Decal
				decals.append({"kind": "hole" if list == _holes else ("cut" if list == _cut_decals else "crack"),
						"xf": dd.transform, "size": dd.size, "color": dd.modulate,
						"fade": Vector2(dd.upper_fade, dd.lower_fade)})
	if not decals.is_empty():
		d["decals"] = decals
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
	_drop_cut()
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
	if d.has("body") and _rigid_body != null and is_instance_valid(_rigid_body):
		var bd: Dictionary = d["body"]
		_rigid_body.global_transform = bd.get("xf", _rigid_body.global_transform)
		_rigid_body.linear_velocity = bd.get("lv", Vector3.ZERO)
		_rigid_body.angular_velocity = bd.get("av", Vector3.ZERO)
		_rigid_body.sleeping = bd.get("sleeping", false)
	for rec: Dictionary in d.get("decals", []):
		_load_decal(rec)
	if _rebar != null and d.has("rebar") and (d["rebar"] as PackedFloat32Array).size() == _rebar.segment_count():
		_rebar.health = d["rebar"]
		for i in _rebar.segment_count():
			_rebar.hide_segment(i)
	if d.has("chunks"):
		_remember_original()
		var data := GAMSFractureData.new()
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
		_base_geom = GAMSShatterGeometry.from_dict(d["geometry"])
		_geom_needs_repair = true # may come from a partial break
		_repair_region = AABB()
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
	var rec := {"surfaces": surfaces, "interior": m.get_meta(GAMSShatterGeometry.INTERIOR_META, PackedInt32Array()),
			"open": m.get_meta(GAMSShatterGeometry.OPEN_META) if m.has_meta(GAMSShatterGeometry.OPEN_META) else null}
	m.set_meta(&"ms_record", rec)
	return rec


static func _mesh_from_record(r: Dictionary) -> ArrayMesh:
	var m := ArrayMesh.new()
	for arrays: Array in r["surfaces"]:
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var ids: PackedInt32Array = r["interior"]
	if not ids.is_empty():
		m.set_meta(GAMSShatterGeometry.INTERIOR_META, ids)
	if r.get("open") != null:
		m.set_meta(GAMSShatterGeometry.OPEN_META, r["open"])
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
		if mi is GAMSShatterableMesh3D:
			rec["settings"] = (mi as GAMSShatterableMesh3D)._settings_snapshot()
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
		shape.points = _thicken_hull(pts)
		col.shape = shape
		b.add_child(col)
	var src := GAMSShatterImpactSource.new()
	src.grace_time = 0.3
	b.add_child(src)
	var mi: MeshInstance3D
	if rec.has("settings"):
		var sm := GAMSShatterableMesh3D.new()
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


# Names of the stored script settings (the same for every node of this
# script: listed once, get_property_list() is slow with hundreds of pieces).
static var _setting_names: Array[StringName] = []


func _settings_snapshot() -> Dictionary:
	if not _settings_cache.is_empty():
		return _settings_cache
	if _setting_names.is_empty():
		for p in get_property_list():
			if (p["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE) and (p["usage"] & PROPERTY_USAGE_STORAGE):
				_setting_names.append(StringName(p["name"]))
	var d := {}
	for pname in _setting_names:
		var v: Variant = get(pname)
		match typeof(v):
			TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_VECTOR3, TYPE_STRING, TYPE_STRING_NAME, TYPE_COLOR:
				d[pname] = v
			TYPE_OBJECT:
				if v is Material:
					d[pname] = "res:" + _material_path(v)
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
	_settings_cache = d # (these are its settings now: the next save needs no new list)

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
		GAMSShatterableMesh3D.rebake_navigation(region, navigation_rebake_delay)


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
			GAMSShatterableMesh3D.rebake_navigation(region, 0.0), CONNECT_ONE_SHOT)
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
## Where this mesh stood while the pieces were recorded (on a moving cart it
## moves): a rewind replays the pieces relative to where it stands now.
var _frame_times := PackedFloat32Array()
var _frame_poses: Array[Transform3D] = []
var _track_of := {}
var _clock := 0.0
var _recording := false
var _sample_accum := 0.0
## Game seconds since the last damage (-1 = none). Counted per frame so it follows time_scale and pause.
var _last_damage_time := -1.0
const _SAMPLE_INTERVAL := 1.0 / 30.0


func _start_track(body: RigidBody3D, spawn: Transform3D, parent_body: RigidBody3D) -> void:
	if not _recording:
		if _tracks.is_empty():
			_clock = 0.0
		_recording = true
	if _tracks.is_empty():
		_frame_times = PackedFloat32Array([_clock])
		_frame_poses = [_root_frame()]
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
	_frame_times.append(_clock)
	_frame_poses.append(_root_frame())
	if not any_moving:
		_recording = false


var _last_root_break := 0.0


## Moment (on the rewind clock) of a change without moving pieces: the clock
## only runs while something moves, so changes in between get a short step.
func _timeline_mark(step := 0.6) -> float:
	if restore_style != RestoreStyle.RESTORE_REWIND or not restorable or _restore_root != null:
		return 0.0
	if not _recording:
		_clock += step
	return _clock


## Before the mesh itself changes (a notch, a cut that keeps it standing):
## remember how it looks, so a rewind shows the steps in reverse.
func _note_root_change() -> void:
	if restore_style != RestoreStyle.RESTORE_REWIND or not restorable or _restore_root != null 			or _chunk_data != null or mesh == null or not visible:
		return
	var at := _timeline_mark()
	if _tracks.is_empty():
		_frame_times = PackedFloat32Array([at])
		_frame_poses = [_root_frame()]
	var g := RewindTrack.new()
	g.root_ghost = true
	g.spawn_time = _last_root_break
	g.times.append(at)
	g.poses.append(global_transform)
	g.resting = true
	g.ghost_mesh = mesh
	for k in mesh.get_surface_count():
		g.ghost_materials.append(get_active_material(k))
	g.break_time = at
	_tracks.append(g)
	_last_root_break = at
	_root_change_noted = true


var _root_change_noted := false


func _clear_tracks() -> void:
	_last_root_break = 0.0
	_frame_times.clear()
	_frame_poses.clear()
	_tracks.clear()
	_track_of.clear()
	_recording = false
	_clock = 0.0


## Plays the recorded motion backwards: every piece retraces its path at the
## original speed; pieces of pieces merge back into their parent piece at the
## moment they broke off from it. If the mesh moved since it broke, the whole
## recording drifts along with it while it plays, so the pieces end up where
## the mesh is now. [param homes] are relative to this mesh.
func _play_rewind(bodies: Array[RigidBody3D], starts: Array[Transform3D], homes: Array[Transform3D]) -> void:
	_recording = false
	var t_end := 0.0
	for tr: RewindTrack in _tracks:
		t_end = maxf(t_end, tr.times[tr.times.size() - 1])
	t_end = minf(t_end, rewind_max_time)
	# The recording ends where the pieces and the mesh are now (a piece on a
	# cart may have ridden on unrecorded, asleep): a short last step.
	var now0 := _root_frame()
	var moved_on := not _frame_poses.is_empty() and not _frame_poses[_frame_poses.size() - 1].is_equal_approx(now0)
	for k in bodies.size():
		var tr: RewindTrack = _track_of.get(bodies[k].get_instance_id())
		if tr != null and not tr.poses.is_empty() and not tr.poses[tr.poses.size() - 1].is_equal_approx(starts[k]):
			moved_on = true
	if moved_on:
		var gap := 0.25
		for k in bodies.size():
			var tr: RewindTrack = _track_of.get(bodies[k].get_instance_id())
			if tr != null and tr.times[tr.times.size() - 1] <= t_end:
				tr.times.append(t_end + gap)
				tr.poses.append(starts[k])
		_frame_times.append(t_end + gap)
		_frame_poses.append(now0)
		t_end += gap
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
	# If the mesh moved since it broke (a cart drove on), the pieces must end
	# up where it is now. A piece that rode along with it (lies on the cart)
	# retraces its path relative to the mesh: it stays on the cart. Every
	# other piece retraces its own path and takes the shift along on its way:
	# bit by bit as it flies back (while it lies still in the recording, it
	# lies still in the rewind too), so it is relative to the mesh when home.
	var first := _frame_at(0.0)
	var riders := {}
	var lengths := {} # track -> [times, path length from the start up to each]
	for tr: RewindTrack in _tracks:
		var along := PackedFloat32Array([0.0])
		for i in range(1, tr.poses.size()):
			along.append(along[i - 1] + tr.poses[i].origin.distance_to(tr.poses[i - 1].origin))
		lengths[tr] = along
		if tr.poses.size() < 3:
			continue
		var t_a := lerpf(tr.spawn_time, tr.times[tr.times.size() - 1], 0.5)
		var t_b: float = tr.times[tr.times.size() - 1]
		var rel_a := _frame_at(t_a).affine_inverse() * tr.pose_at(t_a)
		var rel_b := _frame_at(t_b).affine_inverse() * tr.pose_at(t_b)
		var rel_moved := rel_a.origin.distance_to(rel_b.origin)
		var world_moved := tr.pose_at(t_a).origin.distance_to(tr.pose_at(t_b).origin)
		if rel_moved < 0.15 and world_moved > rel_moved + 0.3:
			riders[tr] = true
	var relocate := func(tr: RewindTrack, pose: Transform3D, t: float, u: float, now: Transform3D) -> Transform3D:
		if riders.has(tr):
			return now * _frame_at(t).affine_inverse() * pose
		if now.is_equal_approx(first):
			return pose
		# How much of its way home the piece has covered (by path length).
		var done := u
		var along: PackedFloat32Array = lengths.get(tr, PackedFloat32Array())
		if along.size() > 1 and along[along.size() - 1] > 0.05:
			var total := along[along.size() - 1]
			var at := total
			if t <= tr.times[0]:
				at = 0.0
			elif t < tr.times[tr.times.size() - 1]:
				var hi := tr.times.bsearch(t)
				var lo := hi - 1
				at = lerpf(along[lo], along[hi], (t - tr.times[lo]) / maxf(1e-6, tr.times[hi] - tr.times[lo]))
			# A piece that hardly flew can't take a long shift along in its
			# short flight (it would dart): it moves over all the time then.
			var shift := (now * first.affine_inverse() * tr.poses[0]).origin.distance_to(tr.poses[0].origin)
			done = lerpf(u, 1.0 - at / total, clampf(total / maxf(shift, 0.001), 0.0, 1.0))
		return first.interpolate_with(now, smoothstep(0.0, 1.0, done)) * first.affine_inverse() * pose
	var path := func(k: int, u: float, now: Transform3D) -> Transform3D:
		var tr: RewindTrack = tracks[k]
		if tr == null:
			return starts[k].interpolate_with(now * homes[k], u)
		var t := t_end * (1.0 - u)
		var target: Transform3D = relocate.call(tr, tr.pose_at(t), t, u, now)
		var w := clampf(u * duration / blend, 0.0, 1.0)
		return starts[k].interpolate_with(target, w) if w < 1.0 else target
	var each_step := func(u: float) -> void:
		var t := t_end * (1.0 - u)
		var now := _root_frame()
		for k in bodies.size():
			if is_instance_valid(bodies[k]) and tracks[k] != null:
				bodies[k].visible = not _merged_into_ghost(tracks[k], t)
		if latest_root_ghost >= 0.0 and not _is_shattered:
			visible = t >= latest_root_ghost # the current look comes last
		# Bullet holes and cut marks appear in the order they were made.
		for d: Variant in _holes + _cut_decals:
			if is_instance_valid(d):
				(d as Node3D).visible = t >= float((d as Node).get_meta(&"ms_time", 0.0))
		for gi: Array in ghosts:
			var tr: RewindTrack = gi[0]
			var g: MeshInstance3D = gi[1]
			g.visible = t < tr.break_time and not _merged_into_ghost(tr, t) and (not tr.root_ghost or t >= tr.spawn_time)
			if g.visible:
				g.global_transform = (relocate.call(tr, tr.pose_at(t), t, u, now) as Transform3D) * tr.ghost_local
	restored.connect(func() -> void:
		for gi: Array in ghosts:
			if is_instance_valid(gi[1]):
				(gi[1] as Node).queue_free()
		_clear_tracks(), CONNECT_ONE_SHOT)
	if restore_blocked == RestoreBlocked.BLOCKED_PASS_THROUGH:
		var step := func(u: float) -> void:
			var now := _root_frame()
			for k in bodies.size():
				if is_instance_valid(bodies[k]):
					bodies[k].global_transform = path.call(k, u, now)
			each_step.call(u)
		var tween := create_tween()
		tween.tween_method(step, 0.0, 1.0, duration)
		tween.finished.connect(_finish_restore.bind(bodies))
	else:
		_move_home(bodies, starts, homes, duration, path, each_step)


## Where loose pieces go: next to the mesh, but not inside a physics body
## (a moving platform, a cart): pieces in there would ride along with it
## instead of falling.
static func _piece_host(start: Node) -> Node:
	var n := start
	while n is CollisionObject3D and n.get_parent() != null:
		n = n.get_parent()
	return n


## Where this mesh stood at [param t] on the rewind clock.
func _frame_at(t: float) -> Transform3D:
	if _frame_poses.is_empty():
		return _root_frame()
	var last := _frame_times.size() - 1
	if t <= _frame_times[0]:
		return _frame_poses[0]
	if t >= _frame_times[last]:
		return _frame_poses[last]
	var hi := _frame_times.bsearch(t)
	var lo := hi - 1
	return _frame_poses[lo].interpolate_with(_frame_poses[hi], (t - _frame_times[lo]) / maxf(1e-6, _frame_times[hi] - _frame_times[lo]))


## True while the piece of [param tr] is shown as part of its parent's ghost.
static func _merged_into_ghost(tr: RewindTrack, t: float) -> bool:
	return tr.parent != null and tr.parent.ghost_mesh != null and t < tr.spawn_time

#endregion


func _is_damaged() -> bool:
	return _is_shattered or _original_mesh != null or not _cracks.is_empty() or not _holes.is_empty()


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
	if _saved_material_override != null:
		material_override = _saved_material_override
		_saved_material_override = null
	_base_geom = null
	_geom_needs_repair = false
	_base_materials.clear()
	if deformable and _dent != null:
		_init_dent()
	if _rebar != null:
		_rebar.reset()
		_rebar_joints.clear()
		_rebar_chunk_count = -1
	var holder: CollisionObject3D = _static_body
	if holder == null and _body_is_ours():
		holder = _rigid_body
	if holder != null:
		for c in holder.get_children():
			if c is CollisionShape3D:
				c.queue_free()
		var col := CollisionShape3D.new()
		col.shape = mesh.create_trimesh_shape() if holder == _static_body else _scaled_hull(mesh)
		holder.add_child(col)
		if holder == _rigid_body:
			_rigid_body.mass = maxf(0.01, get_total_mass())
	_is_shattered = false
	_set_intact_enabled(true)
	# The support view (H) follows: whole again = the graph of the chunks again.
	_update_debug_view.call_deferred()


func _restore_owner() -> GAMSShatterableMesh3D:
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
## [param style]: the name of one of [member break_styles] (empty = the
## mesh's own settings).
func hit(point: Vector3, velocity := Vector3.ZERO, damage := 1.0,
		type := DamageType.DAMAGE_GENERIC, strength := -1.0, style: StringName = &"") -> Array[RigidBody3D]:
	_wake_rested_body()
	if _is_shattered and _restart_crumble(point, velocity):
		return [] as Array[RigidBody3D]
	var crumbling := _crumble_owner()
	if crumbling != null and crumbling._restart_crumble(point, velocity):
		return [] as Array[RigidBody3D]
	var st := get_break_style(style)
	if st == null:
		return _hit_core(point, velocity, damage, type, strength)
	var old := st.apply_to(self)
	var outer := _active_style
	_active_style = st
	var bodies := _hit_core(point, velocity, damage * st.damage_multiplier, type, strength)
	_active_style = outer
	GAMSShatterBreakStyle.restore(self, old)
	return bodies


## The break style named [param style_name], or null.
func get_break_style(style_name: StringName) -> GAMSShatterBreakStyle:
	if style_name == &"":
		return null
	for st in break_styles:
		if st != null and st.name == style_name:
			return st
	return null


# The style of the break in progress (its values are set on the mesh meanwhile).
var _active_style: GAMSShatterBreakStyle


func _hit_core(point: Vector3, velocity: Vector3, damage: float, type: DamageType, strength: float) -> Array[RigidBody3D]:
	_settle_cut()
	if not shatterable or _is_shattered or _busy_restoring():
		return [] as Array[RigidBody3D]
	if (strength if strength >= 0.0 else damage) < damage_resistance(type):
		damage = 0.0
	damage *= damage_multiplier(type) * weak_point_factor(point, type)
	if damage <= 0.0:
		_emit_break(&"deflect", point, velocity.length(), [] as Array[RigidBody3D])
		return [] as Array[RigidBody3D]
	if bullet_holes and type == DamageType.DAMAGE_PIERCING:
		_add_bullet_hole(point, velocity)
	var hinge_hit := false
	for c in get_children():
		if c is GAMSShatterHinge and (c as GAMSShatterHinge).is_attached() 				and (c as Node3D).global_position.distance_to(point) <= (c as GAMSShatterHinge).radius:
			hinge_hit = true
			if (c as GAMSShatterHinge).take_damage(point, damage):
				_emit_break(&"hinge", (c as Node3D).global_position, velocity.length(), [] as Array[RigidBody3D])
	if hinge_hit:
		damage *= 0.25 # the hinge took most of it
	# Joints to other parts near the hit wear down too.
	for j in get_tree().get_nodes_in_group(GAMSShatterJoint.GROUP):
		if (j as GAMSShatterJoint).connects(self):
			(j as GAMSShatterJoint).take_damage(point, damage)
	if _rebar != null:
		_damage_rebar(point, damage, type)
	elif _rigid_body != null and _rigid_body.has_meta(&"ms_rebar_wall"):
		# A piece hanging on a rod: the hit shakes the rod too.
		var wall: Variant = _rigid_body.get_meta(&"ms_rebar_wall")
		if is_instance_valid(wall) and (wall as GAMSShatterableMesh3D)._rebar != null:
			(wall as GAMSShatterableMesh3D)._damage_rebar(point, damage, type)
	if deformable and _dent != null:
		_apply_dent(point, velocity, damage)
		return [] as Array[RigidBody3D]
	if piece_hit_points > 0.0 and break_radius > 0.0 and partial_mode == PartialMode.PARTIAL_CHUNKS \
			and not _active_style_changes_fracture():
		return _hit_pieces(point, velocity, damage)
	_damage += damage
	var enough := _damage + 1e-6 >= hit_points
	if break_radius > 0.0 and hit_points > 1.0:
		# Walls that break locally count the hits per spot.
		enough = _add_spot_damage(point, damage)
	if not enough:
		# A mesh with a single hit point has no "damaged" stage to show: a
		# hit too weak to break it (the edge of a blast) leaves no crack.
		if show_cracks and hit_points > 1.0:
			_add_crack(point, velocity)
		_emit_break(&"crack", point, velocity.length(), [] as Array[RigidBody3D])
		return [] as Array[RigidBody3D]
	if break_radius <= 0.0:
		_clear_cracks()
	return shatter(point, velocity)


func _active_style_changes_fracture() -> bool:
	return _active_style != null and _active_style.changes_fracture()


## Chunk walls with [member piece_hit_points]: the hit damages the pieces
## around it; the ones out of hit points break out, the links around wear.
func _hit_pieces(point: Vector3, velocity: Vector3, damage: float) -> Array[RigidBody3D]:
	if _chunk_data == null:
		var data := _get_data(Vector3.INF)
		if data == null or data.get_fragment_count() == 0:
			return [] as Array[RigidBody3D]
		_activate_chunks(data)
	_damage += damage
	_last_damage_time = 0.0
	var local := global_transform.affine_inverse() * point
	var radius := _local_break_radius()
	var nearest := -1
	var nearest_d := INF
	var out: Array[int] = []
	for i in _chunk_nodes.size():
		if _chunk_nodes[i] == null:
			continue
		var d := _chunk_data.offsets[i].distance_to(local)
		if d < nearest_d:
			nearest_d = d
			nearest = i
		if d <= radius and i < _piece_health.size():
			_piece_health[i] -= damage * (1.0 - 0.5 * d / maxf(radius, 1e-6))
			if _piece_health[i] <= 0.0:
				out.append(i)
	if out.is_empty() and nearest >= 0 and nearest_d > radius and nearest < _piece_health.size():
		# Nothing within the radius: the nearest piece takes the hit.
		_piece_health[nearest] -= damage
		if _piece_health[nearest] <= 0.0:
			out.append(nearest)
	_wear_links(local, radius, damage)
	if out.is_empty():
		if show_cracks:
			_add_crack(point, velocity)
		_emit_break(&"crack", point, velocity.length(), [] as Array[RigidBody3D])
		var settled := _settle_links(point, null)
		_update_debug_view.call_deferred()
		return settled
	return _break_chunk_list(out, point, velocity)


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


## Damage factor of the [GAMSShatterWeakPoint] children at [param point] (global).
func weak_point_factor(point: Vector3, type: DamageType) -> float:
	var f := 1.0
	for c in get_children():
		if c is GAMSShatterWeakPoint:
			f = maxf(f, (c as GAMSShatterWeakPoint).factor_for(point, type))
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
## Called by [GAMSShatterImpactSource]; call it yourself for custom impacts.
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


## Area damage, e.g. a grenade: every GAMSShatterableMesh3D within [param radius]
## of [param point] takes up to [param damage] hit points (less further away),
## and loose rigid bodies in the radius are pushed with up to [param force]
## (velocity change in units per second). Returns the new fragments.
## How much further than its damage radius an explosion's blast wave reaches.
const SHOCKWAVE_REACH := 2.0
## An explosion's [code]force[/code] is the speed it gives a body of this mass
## (kg) at the centre; lighter bodies fly further, heavier ones less.
const SHOCKWAVE_MASS := 20.0


## Pushes every loose rigid body within [param radius] of [param point] away
## with an impulse of up to [param impulse] (kg·m/s, less further out), so
## light things fly and heavy ones barely move. Nothing breaks. Resting and
## frozen pieces are woken up. [param skip] lists bodies to leave alone.
static func shockwave(context: Node, point: Vector3, radius: float, impulse: float, skip: Array = []) -> void:
	var world := context.get_viewport().world_3d if context.get_viewport() != null else null
	if world == null or radius <= 0.0:
		return
	var sphere := SphereShape3D.new()
	sphere.radius = radius
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = sphere
	q.transform = Transform3D(Basis(), point)
	var seen := {}
	for hit_info in world.direct_space_state.intersect_shape(q, 256):
		var rb := hit_info["collider"] as RigidBody3D
		if rb == null or seen.has(rb) or skip.has(rb) or rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_KINEMATIC:
			continue
		seen[rb] = true
		var away := rb.global_position - point
		var f := maxf(0.0, 1.0 - away.length() / radius)
		if f <= 0.0:
			continue
		if rb.freeze:
			rb.freeze = false
			_set_nav_obstacle(rb, false)
		var dir := away.normalized() if away.length_squared() > 1e-6 else Vector3.UP
		# A little upwards, like a real blast.
		dir = (dir + Vector3.UP * 0.3).normalized()
		# Light things fly, but not faster than a few times the blast speed.
		var dv := minf(impulse * f / maxf(rb.mass, 0.01), impulse / SHOCKWAVE_MASS * 2.5)
		rb.linear_velocity += dir * dv


## An explosion at [param point] (global) acting on this mesh over its whole
## reach, not at one spot: the parts of the mesh within [param radius] take
## [param damage] (less further out) and break where it is enough (chunks,
## precise breaks, rods), all at once. What comes loose flies outwards with
## up to [param force]. Returns the new bodies. [method explode_at] calls this
## for every mesh nearby.
func blast(point: Vector3, radius: float, damage := 3.0, force := 8.0) -> Array[RigidBody3D]:
	var made: Array[RigidBody3D] = []
	if radius <= 0.0 or _is_shattered or (mesh == null and _chunk_data == null) or _source_mesh() == null:
		return made
	var box := global_transform * _source_mesh().get_aabb()
	var closest := point.clamp(box.position, box.end)
	if closest.distance_to(point) > radius:
		return made
	if break_radius > 0.0 and partial_mode != PartialMode.PARTIAL_CHUNKS and _chunk_data == null and not deformable:
		# Precise breaks: one break as big as the blast's reach on the mesh
		# (several small ones would be computed one after the other).
		var falloff := 1.0 - closest.distance_to(point) / radius
		var old := break_radius
		var old_count := fragment_count
		var scl0 := global_transform.basis.get_scale()
		break_radius = maxf(break_radius, radius * falloff * 0.6 / maxf(0.001, (scl0.x + scl0.y + scl0.z) / 3.0))
		# As many pieces per area as a normal break: a big break with the
		# usual count would split into a few long slabs.
		# Only the area the break really covers counts: on a narrow piece
		# (a beam, a strip left between holes) many pieces would all be thin
		# slices one behind the other.
		var ext := (mesh.get_aabb() if mesh != null else AABB()).size
		var sides := [ext.x, ext.y, ext.z]
		sides.sort()
		var covered := minf(sides[1], break_radius * 2.0) * minf(sides[2], break_radius * 2.0)
		var usual := maxf(1e-6, minf(sides[1], old * 2.0) * minf(sides[2], old * 2.0))
		fragment_count = clampi(roundi(old_count * covered / usual), old_count, BLAST_MAX_PIECES)
		if sides[2] <= break_radius * 2.0:
			# The blast covers the whole piece: it shatters as a whole (no
			# break region that would only cut it into slices).
			break_radius = 0.0
			fragment_count = old_count
		var dir0 := (closest - point).normalized() if closest.distance_to(point) > 1e-4 else Vector3.UP
		_blast = [point, radius, force]
		made = hit(closest, dir0 * force * falloff * 2.0, damage * falloff, DamageType.DAMAGE_EXPLOSIVE)
		_blast = []
		break_radius = old
		fragment_count = old_count
		return made
	# Where it acts: the closest spot first, then spots over the mesh within
	# the reach, about one break apart (nearest first). One hit is enough for
	# a mesh that breaks as a whole.
	var spots: Array[Vector3] = [closest]
	var reach := box.intersection(AABB(point - Vector3.ONE * radius, Vector3.ONE * radius * 2.0))
	var scl := global_transform.basis.get_scale()
	var step := maxf(radius * 0.3, break_radius * 1.2 * (scl.x + scl.y + scl.z) / 3.0)
	if (break_radius > 0.0 or deformable) and reach.size.length() > 1e-4:
		var n := Vector3i((reach.size / step).ceil()).max(Vector3i.ONE)
		var extra: Array[Vector3] = []
		for x in n.x:
			for y in n.y:
				for z in n.z:
					var q := reach.position + reach.size * (Vector3(x, y, z) + Vector3.ONE * 0.5) / Vector3(n)
					if q.distance_to(point) <= radius and q.distance_to(closest) > step * 0.5:
						extra.append(q)
		extra.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.distance_squared_to(point) < b.distance_squared_to(point))
		spots.append_array(extra.slice(0, BLAST_MAX_SPOTS - 1))
	for q in spots:
		if _is_shattered or not is_inside_tree():
			break
		var falloff := 1.0 - q.distance_to(point) / radius
		if falloff <= 0.0:
			continue
		var dir := (q - point).normalized() if q.distance_to(point) > 1e-4 else Vector3.UP
		# (The pieces' speed: the blast against the mesh's own burst, see
		# _spawn_fragments.)
		_blast = [point, radius, force]
		var got := hit(q, dir * force * falloff * 2.0, damage * falloff, DamageType.DAMAGE_EXPLOSIVE)
		_blast = []
		made.append_array(got)
		if break_radius <= 0.0 and not deformable:
			break # breaks as a whole (or not at all): one hit decides
	return made


## Volume of a usual piece of the intact (top) mesh, in world units; 0 =
## not known yet. Pieces at least that big may always break again.
var _piece_ref_volume := 0.0

## Most spots one explosion acts on per mesh (see [method blast]).
const BLAST_MAX_SPOTS := 10
## Most pieces one explosion breaks out of a precise wall at once.
const BLAST_MAX_PIECES := 60

## The explosion acting right now ([method blast]): [point, radius, force]
## (global), or empty.
var _blast: Array = []


static func explode_at(context: Node, point: Vector3, radius: float, damage := 3.0, force := 8.0) -> Array[RigidBody3D]:
	var made: Array[RigidBody3D] = []
	var tree := context.get_tree()
	for n in tree.get_nodes_in_group(ALL_GROUP):
		var target := n as GAMSShatterableMesh3D
		if target == null or not is_instance_valid(target) or target.is_shattered() or target.mesh == null and target._chunk_data == null:
			continue
		var box := target.global_transform * target._source_mesh().get_aabb()
		var closest := point.clamp(box.position, box.end)
		var dist := closest.distance_to(point)
		if dist > radius:
			continue
		made.append_array(target.blast(point, radius, damage, force))
	# The blast wave pushes everything loose further out than it does damage.
	shockwave(context, point, radius * SHOCKWAVE_REACH, force * SHOCKWAVE_MASS, made)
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
	_last_damage_time = 0.0
	if _restore_root != null and is_instance_valid(_restore_root):
		_restore_root._last_damage_time = 0.0
	var harmless := kind in [&"crack", &"deflect", &"dent", &"overload", &"strain", &"hinge"]
	if not harmless:
		shattered.emit(bodies)
	broke.emit(kind, point, strength, bodies)
	if not harmless:
		_request_navigation_update()
		_wake_neighbours.call_deferred()
	_spawn_effect(kind, point, strength)


## Bodies resting on this mesh fall asleep; wake them after a change, so a
## table top falls when a leg breaks.
func _wake_neighbours() -> void:
	if not is_inside_tree() or _source_mesh() == null:
		return
	var box := global_transform * _source_mesh().get_aabb()
	var shape := BoxShape3D.new()
	shape.size = box.size + Vector3.ONE * 0.1
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), box.get_center())
	for hit_info in get_world_3d().direct_space_state.intersect_shape(q, 64):
		var rb := hit_info["collider"] as RigidBody3D
		if rb == null:
			continue
		if rb.freeze and rb.freeze_mode == RigidBody3D.FREEZE_MODE_STATIC and rb.has_meta(&"ms_fragment") \
				and rb.global_position.y > box.position.y + 0.1:
			# A piece that came to rest on this mesh (and was frozen after a
			# while, e.g. a part cut off that stayed in place): let it fall.
			# Rubble on the floor around it stays frozen.
			rb.freeze = false
		if rb.sleeping and not rb.freeze:
			rb.sleeping = false


func _spawn_effect(kind: StringName, point: Vector3, strength: float) -> void:
	if not is_inside_tree():
		return
	var host: Node = get_tree().current_scene if get_tree().current_scene != null else get_tree().root
	var particles := GAMSShatterEffects.create(effect_material, kind, strength)
	if particles != null:
		host.add_child(particles)
		particles.global_position = point
	var minor := kind in [&"crack", &"deflect", &"dent", &"strain", &"hinge"]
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
		&"slice", &"notch":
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
		&"strain":
			return strain_sounds
		&"hinge":
			return hinge_sounds
		&"debris":
			return debris_impact_sounds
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


var _holes: Array = []
static var _generated_hole: Texture2D


func _add_bullet_hole(point: Vector3, velocity: Vector3) -> void:
	if not is_inside_tree():
		return
	var decal := Decal.new()
	decal.texture_albedo = bullet_hole_texture if bullet_hole_texture != null else _hole_image()
	decal.modulate = bullet_hole_color
	decal.size = Vector3(bullet_hole_size, bullet_hole_size * 0.8, bullet_hole_size)
	decal.cull_mask = layers | CUT_MARK_LAYER
	decal.upper_fade = 0.0
	decal.lower_fade = 0.0
	var dir := velocity.normalized() if velocity.length_squared() > 1e-6 else (global_position - point).normalized()
	if dir.length_squared() < 1e-6:
		dir = Vector3.FORWARD
	var up := -dir
	var side := up.cross(Vector3.UP if absf(up.y) < 0.95 else Vector3.RIGHT).normalized()
	add_child(decal)
	decal.global_transform = Transform3D(Basis(side, up, side.cross(up)).rotated(up, randf() * TAU), point)
	decal.scale = Vector3.ONE / global_transform.basis.get_scale()
	decal.set_meta(&"ms_time", _timeline_mark(0.15))
	_holes.append(decal)
	while _holes.size() > max_bullet_holes:
		var old: Variant = _holes.pop_front()
		if is_instance_valid(old):
			(old as Node).queue_free()


## A generated hole: dark core, jagged torn rim, faint cracks around.
static func _hole_image() -> Texture2D:
	if _generated_hole != null:
		return _generated_hole
	var size := 128
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var c := Vector2(size, size) * 0.5
	var spikes: Array[float] = []
	for k in 24:
		spikes.append(rng.randf_range(0.8, 1.25))
	for y in size:
		for x in size:
			var d := Vector2(x, y) - c
			var ang := fposmod(d.angle(), TAU) / TAU * spikes.size()
			var jag: float = lerpf(spikes[int(ang) % spikes.size()], spikes[(int(ang) + 1) % spikes.size()], ang - floorf(ang))
			var r := d.length() / (size * 0.5)
			var core := 0.22 * jag
			if r < core:
				img.set_pixel(x, y, Color(1, 1, 1, 1.0))
			elif r < core * 1.8:
				img.set_pixel(x, y, Color(1, 1, 1, 0.55 * (1.0 - (r - core) / (core * 0.8))))
	# A few short cracks.
	for k in 6:
		var a := rng.randf() * TAU
		var p := c + Vector2(cos(a), sin(a)) * size * 0.2
		for s in 30:
			a += rng.randf_range(-0.35, 0.35)
			p += Vector2(cos(a), sin(a))
			if p.x >= 0 and p.y >= 0 and p.x < size and p.y < size:
				img.set_pixel(int(p.x), int(p.y), Color(1, 1, 1, 0.7))
	_generated_hole = ImageTexture.create_from_image(img)
	return _generated_hole


## Recreates a saved bullet hole, cut mark or crack.
func _load_decal(rec: Dictionary) -> void:
	var dec := Decal.new()
	match String(rec.get("kind", "")):
		"hole":
			dec.texture_albedo = bullet_hole_texture if bullet_hole_texture != null else _hole_image()
			dec.cull_mask = layers | CUT_MARK_LAYER
			_holes.append(dec)
		"cut":
			dec.texture_albedo = cut_mark_texture if cut_mark_texture != null else _cut_mark_image()
			dec.cull_mask = CUT_MARK_LAYER
			layers |= CUT_MARK_LAYER
			_cut_decals.append(dec)
		_:
			dec.texture_albedo = crack_texture if crack_texture != null else _crack_image()
			dec.cull_mask = layers
			_cracks.append(dec)
	dec.size = rec.get("size", Vector3.ONE * 0.1)
	dec.modulate = rec.get("color", Color.WHITE)
	var fade: Vector2 = rec.get("fade", Vector2.ZERO)
	dec.upper_fade = fade.x
	dec.lower_fade = fade.y
	add_child(dec)
	dec.transform = rec.get("xf", Transform3D())


func _clear_cracks() -> void:
	for h in _holes:
		if is_instance_valid(h):
			(h as Node).queue_free()
	_holes.clear()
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
			d.set_meta(&"ms_time", _clock)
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


#region Spider web

# Release time of a held piece that a cut saved: it stays until hit again.
const _KEPT := 1 << 62
var _hold_impact := Vector3.ZERO
# Held piece id -> its current release timer (older timers do nothing).
var _release_turn := {}


## A cut through the still-held pieces while they fall out one by one:
## the pieces on the other side of the cut (away from the hit) stay, as if
## the spreading break had been cut off. True if any piece was saved.
func _cut_crumble(plane: Plane) -> bool:
	var impact_side := plane.distance_to(_hold_impact)
	var saved := false
	for id: int in _held.keys():
		var piece := instance_from_id(id) as RigidBody3D
		if piece == null or not piece.freeze:
			continue
		# Pieces the blade goes through are cut along it: the far part stays
		# (a clean cut face), the near part drops out.
		if _cut_held_piece(piece, plane, impact_side):
			saved = true
			continue
		if int(_release_at.get(id, 0)) == _KEPT:
			continue
		if plane.distance_to(piece.global_position) * impact_side < 0.0:
			_release_at[id] = _KEPT
			_release_turn[id] = int(_release_turn.get(id, 0)) + 1
			saved = true
	if saved:
		_check_hold_support.call_deferred()
	return saved


## Cuts a held piece the plane goes through: the piece keeps the part on
## the far side of the cut (seen from the hit) and stays; the near part
## falls as a piece of its own. False if the plane misses the piece.
func _cut_held_piece(piece: RigidBody3D, plane: Plane, impact_side: float) -> bool:
	var mi := piece.get_node_or_null("Mesh") as MeshInstance3D
	if mi == null or mi.mesh == null:
		return false
	var box := mi.global_transform * mi.get_aabb()
	var lo := INF
	var hi := -INF
	for c in 8:
		var dist := plane.distance_to(box.get_endpoint(c))
		lo = minf(lo, dist)
		hi = maxf(hi, dist)
	if lo > -0.005 or hi < 0.005:
		return false
	var geom := GAMSShatterGeometry.from_mesh(mi.mesh)
	var local_plane := mi.global_transform.affine_inverse() * plane
	var halves := GAMSFractureData.slice_geometry(geom, local_plane, interior_uv_scale)
	if halves[0] == null or halves[1] == null:
		return false
	var interior := interior_material if interior_material != null else _material_for_source(0)
	var mats: Array = []
	for sidx in mi.mesh.get_surface_count():
		mats.append(mi.get_active_material(sidx))
	var parts: Array = [] # [ArrayMesh, materials, far side?]
	for h: GAMSShatterGeometry in halves:
		var am := h.to_array_mesh()
		var smap := h.get_output_surface_map()
		var hm: Array = []
		for sidx in smap.size():
			hm.append(interior if smap[sidx] < 0 else (mats[smap[sidx]] if smap[sidx] < mats.size() else interior))
		var centre := mi.global_transform * h.get_aabb().get_center()
		parts.append([am, hm, plane.distance_to(centre) * impact_side < 0.0])
	if parts[0][2] == parts[1][2]:
		return false
	var id := piece.get_instance_id()
	for part: Array in parts:
		if part[2]:
			# The far part: this piece, kept in place.
			_set_piece_mesh(piece, mi, part[0], part[1])
			_release_at[id] = _KEPT
			_release_turn[id] = int(_release_turn.get(id, 0)) + 1
			continue
		# The near part drops out as a new piece.
		var body := RigidBody3D.new()
		body.mass = piece.mass * 0.5
		body.collision_layer = piece.collision_layer
		body.collision_mask = piece.collision_mask
		body.physics_material_override = piece.physics_material_override
		var nm := MeshInstance3D.new()
		nm.name = "Mesh"
		body.add_child(nm)
		var col := CollisionShape3D.new()
		body.add_child(col)
		piece.get_parent().add_child(body)
		body.global_transform = piece.global_transform
		nm.transform = mi.transform
		_set_piece_mesh(body, nm, part[0], part[1])
		body.linear_velocity = _hold_push * 0.3
		restored.connect(body.queue_free, CONNECT_ONE_SHOT)
		get_tree().create_timer(maxf(fragment_lifetime, 4.0) if fragment_lifetime > 0.0 else 8.0).timeout.connect(func() -> void:
			if is_instance_valid(body):
				body.queue_free())
	return true


static func _set_piece_mesh(body: RigidBody3D, mi: MeshInstance3D, am: ArrayMesh, mats: Array) -> void:
	mi.mesh = am
	for sidx in mats.size():
		mi.set_surface_override_material(sidx, mats[sidx])
	for c in body.get_children():
		if c is CollisionShape3D:
			# Only the hull's corners (the raw vertices repeat every corner
			# once per face, which Jolt can fail to build a hull from).
			var pts := (am.create_convex_shape(true, false) as ConvexPolygonShape3D).points
			for k in pts.size():
				pts[k] = mi.transform * pts[k]
			var hull := ConvexPolygonShape3D.new()
			hull.points = _thicken_hull(pts)
			(c as CollisionShape3D).shape = hull
			break


## The crumbling mesh a loose piece belongs to (null if none).
func _crumble_owner() -> GAMSShatterableMesh3D:
	var body := get_parent()
	if body == null or not body.has_meta(&"ms_holder"):
		return null
	var o: Variant = body.get_meta(&"ms_holder")
	if not is_instance_valid(o) or not (o is GAMSShatterableMesh3D):
		return null
	var own := o as GAMSShatterableMesh3D
	return own if own != self and not own._held.is_empty() else null


## A hit on pieces a cut saved: they start falling out again, from there.
func _restart_crumble(point: Vector3, velocity: Vector3) -> bool:
	var kept: Array[RigidBody3D] = []
	for id: int in _held.keys():
		if int(_release_at.get(id, 0)) != _KEPT:
			continue
		var piece := instance_from_id(id) as RigidBody3D
		if piece != null and piece.freeze and piece.collision_layer != 0:
			kept.append(piece)
	if kept.is_empty():
		return false
	_hold_and_release(kept, point, velocity)
	return true


# Held pieces (instance ids) still in their place.
var _held := {}
var _hold_push := Vector3.ZERO


## Keeps the shards in place and lets them fall out one after another,
## nearest to the impact first.
func _hold_and_release(bodies: Array[RigidBody3D], impact: Vector3, velocity: Vector3) -> void:
	_hold_impact = impact
	var order := bodies.duplicate()
	var outside_first := fracture_pattern == FracturePattern.PATTERN_RADIAL_INVERSE
	order.sort_custom(func(a: RigidBody3D, b: RigidBody3D) -> bool:
		var da := a.global_position.distance_squared_to(impact)
		var db := b.global_position.distance_squared_to(impact)
		return da > db if outside_first else da < db)
	var push := velocity.normalized() * minf(velocity.length() * 0.05, 1.5)
	_hold_push = push
	for k in order.size():
		var b: RigidBody3D = order[k]
		b.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		b.freeze = true
		b.linear_velocity = Vector3.ZERO
		b.angular_velocity = Vector3.ZERO
		# The first ones go right away, the outer ones later (some randomness).
		var t := crack_hold_time * pow(float(k) / maxf(1.0, order.size() - 1), 1.3) * randf_range(0.7, 1.0)
		# By id: the piece may be gone (restore, budget) before the timer fires.
		var id := b.get_instance_id()
		b.set_meta(&"ms_holder", self)
		_held[id] = true
		_release_at[id] = Time.get_ticks_msec() + int(t * 1000.0)
		var turn := int(_release_turn.get(id, 0)) + 1
		_release_turn[id] = turn
		get_tree().create_timer(t).timeout.connect(func() -> void:
			# Saved by a cut, or held again by a later hit: not yet.
			if int(_release_turn.get(id, 0)) != turn:
				return
			_release_held(id, push)
			_check_hold_support())


## Lets a held piece fall.
func _release_held(id: int, push: Vector3) -> void:
	_held.erase(id)
	_release_turn[id] = int(_release_turn.get(id, 0)) + 1
	_release_at[id] = mini(int(_release_at.get(id, 0)), Time.get_ticks_msec())
	var piece := instance_from_id(id) as RigidBody3D
	if piece != null and piece.freeze and piece.collision_layer != 0:
		piece.freeze = false
		piece.linear_velocity = push + Vector3(randf_range(-0.3, 0.3), 0.0, randf_range(-0.3, 0.3))
		piece.angular_velocity = Vector3(randf_range(-2, 2), randf_range(-2, 2), randf_range(-2, 2))


## [member crumble_gravity]: held pieces that no longer hang together with a
## piece resting on something solid (not a piece of this mesh) fall now.
func _check_hold_support() -> void:
	if not crumble_gravity or _held.is_empty() or not is_inside_tree():
		return
	var ids: Array = []
	var boxes: Array[AABB] = []
	for id: int in _held.keys():
		var piece := instance_from_id(id) as RigidBody3D
		if piece == null or not piece.is_inside_tree():
			_held.erase(id)
			continue
		var mi := piece.get_node_or_null("Mesh") as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		ids.append(id)
		boxes.append(mi.global_transform * mi.get_aabb())
	var space := get_world_3d().direct_space_state
	var supported := {}
	var queue: Array[int] = []
	for i in ids.size():
		# Something solid right under it (or touching it at the side)?
		var box := boxes[i]
		var shape := BoxShape3D.new()
		shape.size = box.size + Vector3(0.04, 0.04, 0.04)
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = shape
		q.transform = Transform3D(Basis(), box.get_center() + Vector3.DOWN * 0.03)
		q.collide_with_areas = false
		for h in space.intersect_shape(q, 16):
			var c: Object = h["collider"]
			if c is RigidBody3D and ((c as Node).has_meta(&"ms_fragment") or (c as Node).has_meta(&"ms_owner")):
				continue
			if c is Node and (c as Node).has_meta(_OWNER_META) and (c as Node).get_meta(_OWNER_META) == self:
				continue
			if c is CharacterBody3D or c is RigidBody3D:
				continue
			supported[i] = true
			queue.append(i)
			break
	# Groups of held pieces that touch each other.
	var group := PackedInt32Array()
	group.resize(ids.size())
	group.fill(-1)
	var groups := 0
	for start in ids.size():
		if group[start] >= 0:
			continue
		group[start] = groups
		var todo: Array[int] = [start]
		while not todo.is_empty():
			var i: int = todo.pop_back()
			var grown := boxes[i].grow(0.03)
			for j in ids.size():
				if group[j] < 0 and grown.intersects(boxes[j]):
					group[j] = groups
					todo.append(j)
		groups += 1
	for g in groups:
		var members: Array[int] = []
		var anchors: Array[int] = []
		var ext := AABB()
		for i in ids.size():
			if group[i] == g:
				ext = boxes[i] if members.is_empty() else ext.merge(boxes[i])
				members.append(i)
				if supported.has(i):
					anchors.append(i)
		# Along the group's long side: what is held from both sides stays,
		# what sticks out past the last support more than crumble_overhang
		# breaks off.
		var axis := Vector3.RIGHT if ext.size.x >= ext.size.z else Vector3.BACK
		var lo := INF
		var hi := -INF
		for i in anchors:
			var at := boxes[i].get_center().dot(axis)
			lo = minf(lo, at)
			hi = maxf(hi, at)
		for i in members:
			var at := boxes[i].get_center().dot(axis)
			var out := maxf(lo - at, at - hi)
			if anchors.is_empty() or out > crumble_overhang:
				_release_held(ids[i], _hold_push * 0.3)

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
		_world_volume = absf(GAMSShatterGeometry.from_mesh(src).get_volume() * scl.x * scl.y * scl.z)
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

var _rebar: GAMSShatterRebar
## Segment index -> Array of PinJoint3D holding pieces on it.
var _rebar_joints := {}
var _rebar_node: MultiMeshInstance3D


func _init_rebar() -> void:
	_rebar = GAMSShatterRebar.new()
	_rebar.build(mesh.get_aabb(), rebar_pattern, rebar_spacing, rebar_offset, rebar_layers,
			rebar_thickness, rebar_strength, rebar_regions)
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


## Editor: show the rods (and painted rod regions) of this mesh, see
## [member show_rebar_in_editor].
static var show_rebar_in_editor := true
var _editor_rebar: MultiMeshInstance3D


var _editor_anchors: Node3D
var _editor_strength: Node3D


func _make_region_preview(regions: Array[AABB], color: Color) -> Node3D:
	var root := Node3D.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = color
	mat.no_depth_test = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	for r in regions:
		var box := BoxMesh.new()
		box.size = r.size
		box.material = mat
		var mi := MeshInstance3D.new()
		mi.mesh = box
		mi.position = r.get_center()
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mi)
	return root


func update_editor_rebar_preview() -> void:
	if not Engine.is_editor_hint() or not is_inside_tree():
		return
	if _editor_rebar != null and is_instance_valid(_editor_rebar):
		_editor_rebar.queue_free()
		_editor_rebar = null
	if _editor_anchors != null and is_instance_valid(_editor_anchors):
		_editor_anchors.queue_free()
		_editor_anchors = null
	if show_rebar_in_editor and mesh != null and not anchor_regions.is_empty():
		_editor_anchors = _make_region_preview(anchor_regions,
				Color(0.2, 1.0, 0.45, 0.35) if anchor_mode != AnchorMode.ANCHOR_GROUND else Color(0.5, 0.5, 0.5, 0.2))
		add_child(_editor_anchors, false, Node.INTERNAL_MODE_BACK)
	if _editor_strength != null and is_instance_valid(_editor_strength):
		_editor_strength.queue_free()
		_editor_strength = null
	if show_rebar_in_editor and mesh != null and not strength_regions.is_empty():
		_editor_strength = Node3D.new()
		for k in strength_regions.size():
			var fac := strength_factors[k] if k < strength_factors.size() else 1.0
			var col := Color(1.0, 0.5, 0.1, 0.3) if fac < 1.0 else Color(0.3, 0.5, 1.0, 0.3)
			var one: Array[AABB] = [strength_regions[k]]
			_editor_strength.add_child(_make_region_preview(one, col))
		add_child(_editor_strength, false, Node.INTERNAL_MODE_BACK)
	if not rebar or not show_rebar_in_editor or mesh == null:
		return
	var preview := GAMSShatterRebar.new()
	preview.build(mesh.get_aabb(), rebar_pattern, rebar_spacing, rebar_offset, rebar_layers,
			rebar_thickness, rebar_strength, rebar_regions)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.45, 0.15)
	mat.no_depth_test = true # visible through the mesh
	_editor_rebar = MultiMeshInstance3D.new()
	_editor_rebar.multimesh = preview.make_multimesh(mat)
	_editor_rebar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_editor_rebar, false, Node.INTERNAL_MODE_BACK)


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
var _strain_time := -1.0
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
	# (The mesh as it is now: a cut leaves less of it.)
	var box := global_transform * (mesh if mesh != null else _source_mesh()).get_aabb()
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
	var weights: Array = [] # [kg, world position]
	for hit_info in get_world_3d().direct_space_state.intersect_shape(q, 64):
		var c: Object = hit_info["collider"]
		if c == null or seen.has(c) or c == _static_body:
			continue
		seen[c] = true
		if c is RigidBody3D:
			var rb := c as RigidBody3D
			# Falling things do impact damage instead; only resting weight counts.
			# A carried body (meta "ms_carried") weighs on its carrier instead.
			if rb.collision_layer != 0 and rb.linear_velocity.length() < 1.5 and not rb.has_meta(&"ms_carried"):
				total += rb.mass
				weights.append([rb.mass, rb.global_position])
		elif c is Node and (c as Node).has_meta(&"ms_mass"):
			total += float((c as Node).get_meta(&"ms_mass"))
			if c is Node3D:
				weights.append([float((c as Node).get_meta(&"ms_mass")), (c as Node3D).global_position])
	_current_load = total
	var top_point := Vector3(box.get_center().x, top, box.get_center().z)
	var support_cuts: Array = [] # [Plane] above the supports around the break
	if load_leverage and not weights.is_empty():
		# Weight as felt by the plank: what one weight in the middle would
		# have to be to bend it as much as all of them do where they lie.
		var lever := _leverage_load(weights)
		if lever.size() >= 2:
			total = lever[0]
			top_point = lever[1]
		if lever.size() >= 3:
			support_cuts = lever[2]
		_current_load = total
	if total <= get_load_capacity():
		_strain_time = -1.0 # relieved in time
		return
	if overload_delay > 0.0:
		if _strain_time < 0.0:
			_strain_time = 0.0
		else:
			_strain_time += load_check_interval
		if _strain_time < overload_delay:
			# Creaking and growing cracks: a warning before it gives way.
			_emit_break(&"strain", top_point, total, [] as Array[RigidBody3D])
			if show_cracks and _cracks.size() < 8:
				var spread := 0.15 if load_leverage else 0.5 # (with leverage: where it bends most)
				var spot := top_point + Vector3(randf_range(-spread, spread) * box.size.x, 0.0, randf_range(-0.4, 0.4) * box.size.z)
				_add_crack(spot, Vector3.DOWN)
			return
	_strain_time = -1.0
	_emit_break(&"overload", top_point, total, [] as Array[RigidBody3D])
	_clear_cracks()
	if break_to_support and not support_cuts.is_empty():
		_break_to_supports(support_cuts, top_point)
		return
	shatter(top_point, Vector3.DOWN * 2.0)


## [member break_to_support]: cuts the mesh at [param cuts] (planes above
## supports) and shatters only the part around [param spot].
func _break_to_supports(cuts: Array, spot: Vector3) -> void:
	var target: GAMSShatterableMesh3D = self
	for plane: Plane in cuts:
		var parts := target.slice(plane)
		var next: GAMSShatterableMesh3D = null
		for body in parts:
			if not is_instance_valid(body):
				continue
			for c in body.get_children():
				if c is GAMSShatterableMesh3D:
					var centre: Vector3 = (c as GAMSShatterableMesh3D).global_transform * (c as GAMSShatterableMesh3D).mesh.get_aabb().get_center()
					if plane.is_point_over(centre) == plane.is_point_over(spot):
						next = c
		if next == null:
			return
		target = next
	target.shatter(spot, Vector3.DOWN * 2.0)

## [member load_leverage]: [equivalent load in the middle (kg), top point
## where it bends most], or [] if the mesh rests on nothing found (then the
## plain total counts). The mesh is treated as a beam along its longest
## horizontal side, lying on whatever is right under it.
func _leverage_load(weights: Array) -> Array:
	# The mesh as it is now (a cut leaves a shorter piece).
	var shape_mesh := mesh if mesh != null else _source_mesh()
	var aabb := shape_mesh.get_aabb()
	var xf := global_transform
	# The beam axis: the longer of the mesh's two sides that lie flattest.
	var axes := [Vector3.RIGHT * aabb.size.x, Vector3.UP * aabb.size.y, Vector3.BACK * aabb.size.z]
	var best := -1.0
	var local_axis := Vector3.RIGHT
	for a: Vector3 in axes:
		var w := xf.basis * a
		var flat := Vector2(w.x, w.z).length()
		if absf(w.normalized().y) < 0.6 and flat > best:
			best = flat
			local_axis = a
	if best <= 0.01:
		return [] # standing upright: only the total counts
	var world_axis := xf.basis * local_axis
	var length := world_axis.length()
	var dir := world_axis / length
	# The underside: the face whose normal points down most.
	var down_local := Vector3.ZERO
	var lowest := INF
	for n: Vector3 in [Vector3.UP, Vector3.DOWN, Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD]:
		if absf(n.dot(local_axis.normalized())) > 0.5:
			continue
		var wy := (xf.basis * n).normalized().y
		if wy < lowest:
			lowest = wy
			down_local = n
	var centre_local := aabb.get_center()
	var half_extent := (aabb.size * 0.5 * down_local.abs())
	var under_local := centre_local + down_local * (half_extent.x + half_extent.y + half_extent.z)
	var start_local := under_local - local_axis * 0.5
	var start := xf * start_local
	# Supports: what is right under the mesh, sampled along its length.
	const SAMPLES := 32
	var space := get_world_3d().direct_space_state
	var exclude: Array[RID] = []
	if _static_body != null:
		exclude.append(_static_body.get_rid())
	if _rigid_body != null:
		exclude.append(_rigid_body.get_rid())
	var held := PackedByteArray()
	held.resize(SAMPLES)
	var any := false
	for i in SAMPLES:
		var at := xf * (start_local + local_axis * (float(i) + 0.5) / SAMPLES)
		var ray := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 0.05, at + Vector3.DOWN * 0.12)
		ray.exclude = exclude
		var hit := space.intersect_ray(ray)
		if not hit.is_empty():
			var c: Object = hit["collider"]
			if c is StaticBody3D or c is CSGShape3D or c is GridMap or (c is RigidBody3D and (c as RigidBody3D).freeze):
				held[i] = 1
				any = true
	if not any:
		return []
	# Support groups as [from, to] along the beam (metres from its start).
	var groups: Array[Vector2] = []
	var i := 0
	while i < SAMPLES:
		if held[i] == 0:
			i += 1
			continue
		var j := i
		while j + 1 < SAMPLES and held[j + 1] == 1:
			j += 1
		groups.append(Vector2(length * float(i) / SAMPLES, length * float(j + 1) / SAMPLES))
		i = j + 1
	# Where each weight lies along the beam.
	var loads: Array[Vector2] = [] # (position, kg)
	for w: Array in weights:
		var p: Vector3 = w[1]
		loads.append(Vector2(clampf((p - start).dot(dir), 0.0, length), w[0]))
	# Bending at a point y: in a span between two supports like a beam on two
	# supports; on an end hanging over, like a diving board.
	var bend_at := func(y: float) -> float:
		var lo := -INF # inner edge of the support before y
		var hi := INF # inner edge of the support after y
		for g in groups:
			if g.x <= y and y <= g.y:
				return 0.0 # right on a support
			if g.y < y:
				lo = maxf(lo, g.y)
			if g.x > y:
				hi = minf(hi, g.x)
		var m := 0.0
		if lo > -INF and hi < INF:
			var span := hi - lo
			for l in loads:
				if l.x <= lo or l.x >= hi:
					continue
				m += l.y * ((y - lo) * (hi - l.x) if y <= l.x else (l.x - lo) * (hi - y)) / span
		elif lo > -INF: # overhang past the last support
			for l in loads:
				if l.x > y:
					m += l.y * (l.x - y)
		else: # overhang before the first support
			for l in loads:
				if l.x < y:
					m += l.y * (y - l.x)
		return m
	var worst := 0.0
	var worst_at := length * 0.5
	var points: Array[float] = []
	for l in loads:
		points.append(l.x)
	for g in groups: # (an overhang bends most at its support)
		points.append(g.x - 0.001)
		points.append(g.y + 0.001)
	for y in points:
		if y < 0.0 or y > length:
			continue
		var m: float = bend_at.call(y)
		if m > worst:
			worst = m
			worst_at = y
	# What max_load means: one weight in the middle of the longest span (or,
	# with no span, of the whole length).
	var ref := 0.0
	for k in range(1, groups.size()):
		ref = maxf(ref, groups[k].x - groups[k - 1].y)
	if ref <= 0.0:
		ref = length
	var equivalent := worst / (ref * 0.25)
	var thickness := 2.0 * (half_extent.x + half_extent.y + half_extent.z)
	var spot := xf * (start_local + local_axis * (worst_at / length) - down_local * thickness)
	# Where to cut for break_to_support: above the supports around the spot
	# that gives way, where more supported plank lies beyond them.
	var cuts: Array = []
	var before := -1 # support group before the spot
	var after := -1
	for k in groups.size():
		if groups[k].y < worst_at:
			before = k
		elif groups[k].x > worst_at and after < 0:
			after = k
	if before >= 0 and (before > 0 or after < 0):
		var at := start + dir * ((groups[before].x + groups[before].y) * 0.5)
		cuts.append(Plane(dir, at))
	if after >= 0 and (after < groups.size() - 1 or before < 0):
		var at := start + dir * ((groups[after].x + groups[after].y) * 0.5)
		cuts.append(Plane(dir, at))
	if groups.size() < 2:
		cuts.clear() # one support: nothing else would hold the rest
	return [equivalent, spot, cuts]

#endregion


#region Deformation

var _dent: GAMSShatterDent
var _dent_mesh: ArrayMesh
var _dent_dirty := false
## [local position, damage] of the spots that were dented.
var _dent_spots: Array = []
var _dent_collision_pending := false
# Collision of a dented mesh: a coarser copy of the surface that follows the
# dents of the fine one (building physics shapes from every small triangle is
# slow, especially with Jolt).
var _dent_source: GAMSShatterGeometry
var _dent_proxy_base := PackedVector3Array()
var _dent_proxy_tris := PackedInt32Array()
var _dent_proxy_map := PackedInt32Array()
var _dent_proxy_for := -1
## Collision triangles are this many times larger than the dent triangles.
const DENT_COLLISION_COARSENESS := 3.0


func _local_dent_resolution() -> float:
	var scl := global_transform.basis.get_scale() if is_inside_tree() else scale
	return maxf(0.005, dent_resolution / maxf(0.001, maxf(scl.x, maxf(scl.y, scl.z))))


## Subdivides the mesh for denting (at start and after a restore).
func _init_dent() -> void:
	var mats: Array = []
	for s in mesh.get_surface_count():
		mats.append(get_active_material(s))
	_dent = GAMSShatterDent.new()
	_dent_source = GAMSShatterGeometry.from_mesh(mesh)
	_dent_proxy_for = -1
	_dent.build(_dent_source, _local_dent_resolution())
	if body_mode == BodyMode.BODY_STATIC and not Engine.is_editor_hint():
		# Now (while loading) rather than at the first hit.
		_dent_proxy_for = _dent.positions.size() * 7919 + _dent.triangles.size()
		_build_dent_proxy()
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
	# Rebuilding the surfaces in place drops the surface materials (the
	# instance resizes its list to 0 surfaces and back): set them every time,
	# or the cut faces lose theirs on the next dent.
	materials = true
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
			if _dent == null:
				col.shape = mesh.create_trimesh_shape()
				return
			var shape := ConcavePolygonShape3D.new()
			shape.set_faces(_dent_collision_faces())
			col.shape = shape


## Triangles for the collision of the dented mesh (coarse copy, dented like the mesh).
func _dent_collision_faces() -> PackedVector3Array:
	var key := _dent.positions.size() * 7919 + _dent.triangles.size()
	if _dent_proxy_for != key:
		_dent_proxy_for = key
		_build_dent_proxy()
	var faces := PackedVector3Array()
	faces.resize(_dent_proxy_tris.size())
	var offs := _dent.offsets
	if _dent_proxy_map.is_empty():
		# No coarser copy: use the dent mesh itself.
		var pos := _dent.positions
		for i in _dent_proxy_tris.size():
			faces[i] = pos[_dent_proxy_tris[i]]
		return faces
	var moved := PackedVector3Array()
	moved.resize(_dent_proxy_base.size())
	for v in moved.size():
		moved[v] = _dent_proxy_base[v] + offs[_dent_proxy_map[v]]
	for i in _dent_proxy_tris.size():
		faces[i] = moved[_dent_proxy_tris[i]]
	return faces


const DENT_PROXY_MIN_TRIS := 20000


func _build_dent_proxy() -> void:
	_dent_proxy_map = PackedInt32Array()
	_dent_proxy_base = PackedVector3Array()
	_dent_proxy_tris = _dent.triangles
	if _dent_source == null:
		return
	# The coarse copy only splits the shape's faces, so it has at least as
	# many triangles as the shape: after cuts (many small faces) it can't be
	# much coarser, and building it just to find out took up to half a second.
	if _dent_source.triangle_count() * 2 > _dent.triangles.size() / 3:
		return
	# Up to this size the dent mesh itself is cheap enough as collision; the
	# coarse copy is built in script and took a few hundred ms on the frame
	# it was needed.
	if _dent.triangles.size() / 3 <= DENT_PROXY_MIN_TRIS:
		return
	var res := _local_dent_resolution() * DENT_COLLISION_COARSENESS
	var coarse := GAMSShatterDent.new()
	coarse.build(_dent_source, res)
	if coarse.triangles.size() * 2 > _dent.triangles.size():
		return # not much coarser (e.g. after a cut): use the dent mesh
	# Each coarse vertex follows the nearest vertex of the dent mesh. The dent
	# mesh's own offsets are measured from the shape at build time, which is
	# also where the coarse copy was built.
	var cell := res
	var grid := {}
	var rest := _dent.positions.duplicate()
	for v in rest.size():
		rest[v] -= _dent.offsets[v]
		var k := Vector3i((rest[v] / cell).floor())
		var bucket: Array = grid.get(k, [])
		if bucket.is_empty():
			grid[k] = bucket
		bucket.append(v)
	var map := PackedInt32Array()
	map.resize(coarse.positions.size())
	for c in coarse.positions.size():
		var p := coarse.positions[c]
		var kc := Vector3i((p / cell).floor())
		var best := -1
		var best_d := INF
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var list: Variant = grid.get(kc + Vector3i(dx, dy, dz))
					if list == null:
						continue
					for v: int in list:
						var d := rest[v].distance_squared_to(p)
						if d < best_d:
							best_d = d
							best = v
		if best < 0:
			return # should not happen; fall back to the dent mesh
		map[c] = best
	_dent_proxy_base = coarse.positions
	_dent_proxy_tris = coarse.triangles
	_dent_proxy_map = map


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

var _debug_view: GAMSShatterDebugView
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
	_debug_view = GAMSShatterDebugView.new()
	add_child(_debug_view) # not owned: never saved with the scene
	var materials: Array = []
	for s in mesh.get_surface_count():
		materials.append(get_active_material(s))
	var interior := interior_material if interior_material != null else get_active_material(0)
	_debug_view.show_pieces(data, materials, interior, preview_spread)
	if show_support_graph:
		var graph := GAMSFractureData.support_graph(data, _height_axis(), _support_anchor_y(), _support_tolerance(), _support_regions(), _is_pattern())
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


## Whether the piece outlines are shown (all meshes, see
## [member debug_fracture_outlines]).
static var outline_view_on := false
var _outline_view: GAMSShatterOutlineView
# Loose piece instance id -> Time.get_ticks_msec() when it leaves the mesh.
var _release_at := {}


## Runtime: shows or hides the piece outlines of every mesh with
## [member debug_fracture_outlines].
static func set_outline_view(on: bool) -> void:
	outline_view_on = on
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.call_group(ALL_GROUP, &"_update_outline_view")


func _update_outline_view() -> void:
	if Engine.is_editor_hint() or not is_inside_tree():
		return
	var wanted := outline_view_on and debug_fracture_outlines
	if not wanted:
		if _outline_view != null and is_instance_valid(_outline_view):
			_outline_view.queue_free()
		_outline_view = null
		return
	if _outline_view == null or not is_instance_valid(_outline_view):
		# In the scene, not under the mesh: the mesh (and a loose part's body)
		# is hidden or freed when it breaks.
		_outline_view = GAMSShatterOutlineView.new(self)
		var holder := get_tree().current_scene if get_tree().current_scene != null else get_parent()
		holder.add_child.call_deferred(_outline_view)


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
		_debug_view = GAMSShatterDebugView.new()
		add_child(_debug_view)
	if _chunk_data == null:
		# Not hit yet: show the graph of the chunks it will break into.
		var data := _get_data(Vector3.INF)
		if data == null or data.get_fragment_count() == 0:
			return
		var graph := GAMSFractureData.support_graph(data, _height_axis(), _support_anchor_y(), _support_tolerance(), _support_regions(), _is_pattern())
		_debug_view.show_graph(data.offsets, graph["neighbors"], graph["anchored"], PackedByteArray(), _marker_size())
		return
	var alive := PackedByteArray()
	alive.resize(_chunk_nodes.size())
	for i in _chunk_nodes.size():
		alive[i] = 1 if _chunk_nodes[i] != null else 0
	var link_tint := Callable()
	var point_tint := Callable()
	if link_strength > 0.0 or not _link_capacity.is_empty():
		if _link_load.is_empty():
			_check_link_loads()
		# Green = plenty left, yellow = half used, red = about to give way.
		link_tint = func(a: int, b: int) -> Color:
			var cap := get_link_capacity(a, b)
			var used := get_link_load(a, b) / cap if cap > 0.0 and cap < INF else 0.0
			used = maxf(used, 1.0 - float(_link_health.get(_link_key(a, b), 1.0)))
			return _strength_color(1.0 - used)
	if piece_hit_points > 0.0:
		point_tint = func(i: int) -> Color:
			var full := piece_hit_points * _strength_factor_at(_chunk_data.offsets[i])
			return _strength_color(_piece_health[i] / full if full > 0.0 and i < _piece_health.size() else 1.0)
	_debug_view.show_graph(_chunk_data.offsets, _chunk_neighbors, _chunk_anchored, alive, _marker_size(),
			link_tint, point_tint)


static func _strength_color(left: float) -> Color:
	left = clampf(left, 0.0, 1.0)
	if left > 0.5:
		return Color(1.0, 0.85, 0.2).lerp(Color(0.3, 0.95, 0.4), (left - 0.5) * 2.0)
	return Color(1.0, 0.2, 0.15).lerp(Color(1.0, 0.85, 0.2), left * 2.0)


func _apply_preset(p: Preset) -> void:
	match p:
		Preset.PRESET_STONE:
			effect_material = GAMSShatterEffects.EffectMaterial.STONE
			fragment_count = 18
			uniformity = 0.5
			fragment_count_variance = 0.2
			fracture_grain = Vector3.ONE
			explosion_speed = 2.5
			random_spin = 3.0
			density = 250.0
		Preset.PRESET_GLASS:
			effect_material = GAMSShatterEffects.EffectMaterial.GLASS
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
			effect_material = GAMSShatterEffects.EffectMaterial.WOOD
			fragment_count = 14
			uniformity = 0.6
			fragment_count_variance = 0.2
			fracture_grain = Vector3(1.0, 0.25, 1.0)
			explosion_speed = 2.0
			random_spin = 4.0
			density = 60.0
		Preset.PRESET_CONCRETE_WALL:
			effect_material = GAMSShatterEffects.EffectMaterial.STONE
			fragment_count = 140
			uniformity = 0.7
			fracture_grain = Vector3.ONE
			break_radius = 0.6
			partial_mode = PartialMode.PARTIAL_CHUNKS
			support_check = true
			explosion_speed = 1.5
			density = 240.0
		Preset.PRESET_CERAMIC:
			effect_material = GAMSShatterEffects.EffectMaterial.CERAMIC
			fragment_count = 8
			uniformity = 0.8
			fragment_count_variance = 0.25
			fracture_grain = Vector3.ONE
			explosion_speed = 2.0
			random_spin = 5.0
			density = 200.0
		Preset.PRESET_METAL:
			effect_material = GAMSShatterEffects.EffectMaterial.METAL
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

## The current shape, ready to be cut or broken: after earlier breaks a copy
## whose T-junctions are repaired (otherwise cuts can't close their faces and
## the pieces get holes). The stored shape itself stays as it is.
func _cuttable_geometry() -> GAMSShatterGeometry:
	if _shown_repair_task >= 0:
		_finish_shown_repair() # (already under way: wait for it)
	if _base_geom == null:
		return GAMSShatterGeometry.from_mesh(_source_mesh())
	if not _geom_needs_repair:
		return _base_geom
	if _repaired_for != _base_geom:
		_repaired_for = _base_geom
		_repaired_geom = _repaired(_base_geom, _repair_region)
	return _repaired_geom


var _shown_repair_task := -1
var _shown_repair_for: GAMSShatterGeometry
var _shown_repair_out: Array = []


## Repairs the shape (where it has T-junctions) on a worker thread; the
## result replaces the shown mesh when ready, unless the shape changed
## meanwhile (then the next cut repairs it as before).
func _start_shown_repair() -> void:
	_wait_shown_repair()
	if not _geom_needs_repair or _base_geom == null:
		return
	var g := _base_geom
	var region := _repair_region
	var out := [null]
	_shown_repair_for = g
	_shown_repair_out = out
	_shown_repair_task = WorkerThreadPool.add_task(func() -> void:
		out[0] = _repaired(g, region))


## A cut on a worker thread is about to start: a finished shown repair is
## taken as the shape (no new mesh, the cut makes one), one still running is
## left to finish unused (the cut's own repair region covers it again).
func _take_shown_repair() -> void:
	if _shown_repair_task < 0:
		return
	if WorkerThreadPool.is_task_completed(_shown_repair_task):
		WorkerThreadPool.wait_for_task_completion(_shown_repair_task)
		var fixed: GAMSShatterGeometry = _shown_repair_out[0] if not _shown_repair_out.is_empty() else null
		if fixed != null and _base_geom == _shown_repair_for:
			_base_geom = fixed
			_repaired_for = fixed
			_repaired_geom = fixed
			_geom_needs_repair = false
	else:
		_collect_later(_shown_repair_task)
	_shown_repair_task = -1
	_shown_repair_out = []


func _wait_shown_repair() -> void:
	if _shown_repair_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_shown_repair_task)
		_shown_repair_task = -1


func _finish_shown_repair() -> void:
	_wait_shown_repair()
	var fixed: GAMSShatterGeometry = _shown_repair_out[0] if not _shown_repair_out.is_empty() else null
	_shown_repair_out = []
	if fixed == null or _base_geom != _shown_repair_for or _is_shattered or _busy_restoring():
		return
	_base_geom = fixed
	_repaired_for = fixed
	_repaired_geom = fixed
	_geom_needs_repair = false
	_apply_remaining(fixed)


## Marks [param region] (mesh space) as having T-junctions, on top of the ones
## not repaired yet (several notches or breaks before the next cut).
func _add_repair_region(region: AABB) -> void:
	if not _geom_needs_repair:
		_repair_region = region
	elif _repair_region.has_volume():
		_repair_region = _repair_region.merge(region)
	_geom_needs_repair = true


# Only what a partial break leaves has T-junctions (flat regions merged).
var _geom_needs_repair := false
## Where the T-junctions are (mesh space); empty = anywhere.
var _repair_region := AABB()
var _notch_region := AABB()
var _repaired_for: GAMSShatterGeometry
var _repaired_geom: GAMSShatterGeometry


static func _repaired(g: GAMSShatterGeometry, region := AABB()) -> GAMSShatterGeometry:
	var copy := g.duplicate_geometry()
	# Also tiny gaps (not just T-junctions): a cut through a leaky shape
	# can't close its faces, and the pieces would pass the leak on.
	copy.repair_watertight(maxf(1e-6, copy.get_aabb().size.length() * 1e-5), not copy.open_surface, region)
	return copy


## Spider web patterns (computed at the moment of the hit).
func _is_radial() -> bool:
	return fracture_pattern == FracturePattern.PATTERN_RADIAL or fracture_pattern == FracturePattern.PATTERN_RADIAL_INVERSE


## Grid, layers or bricks.
func _is_pattern() -> bool:
	return fracture_pattern >= FracturePattern.PATTERN_GRID


## Pieces of a grid / layers / bricks pattern. Pure geometry (worker-safe).
func _pattern_cells(geom: GAMSShatterGeometry) -> Array[GAMSShatterGeometry]:
	if fracture_pattern == FracturePattern.PATTERN_BRICKS:
		return GAMSFractureData.cells_from_bricks(geom, pattern_cells, pattern_cell_size, pattern_jitter,
				pattern_rotation, random_seed, interior_uv_scale, _pattern_frame())
	return GAMSFractureData.cells_from_seeds(geom, _pattern_seeds(geom), interior_uv_scale)


# Box of the whole original mesh in this node's space (see
# pattern_follows_original); a cut-off part gets its parent's, moved.
var _pattern_box := AABB()


func _pattern_frame() -> AABB:
	if not pattern_follows_original:
		return AABB()
	if _pattern_box.has_volume():
		return _pattern_box
	return _source_mesh().get_aabb() if _source_mesh() != null else AABB()


func _pattern_seeds(geom: GAMSShatterGeometry) -> PackedVector3Array:
	var rng := RandomNumberGenerator.new()
	if random_seed != 0:
		rng.seed = random_seed
	else:
		rng.randomize()
	var frame := _pattern_frame()
	return GAMSVoronoiFracture.generate_pattern_seeds(frame if frame.has_volume() else geom.get_aabb(), fracture_pattern - FracturePattern.PATTERN_GRID,
			pattern_cells, pattern_cell_size, pattern_jitter, pattern_rotation, rng)


func _build(impact_local: Vector3) -> GAMSFractureData:
	# After a cut or partial break the current shape lives in _base_geom
	# (with surface ids of the original mesh, so materials still match).
	var geom := _cuttable_geometry()
	if _is_pattern():
		return GAMSFractureData.from_cells(_source_mesh(), _pattern_cells(geom), repair_pieces)
	if _is_radial():
		var rng := RandomNumberGenerator.new()
		if random_seed != 0:
			rng.seed = random_seed
		else:
			rng.randomize()
		var at := impact_local if impact_local != Vector3.INF else geom.get_aabb().get_center()
		var seeds := GAMSVoronoiFracture.generate_radial_seeds(geom.get_aabb(), at, radial_rings, radial_rays, rng,
				fracture_pattern == FracturePattern.PATTERN_RADIAL_INVERSE)
		return GAMSFractureData.from_cells(_source_mesh(), GAMSFractureData.cells_from_seeds(geom, seeds, interior_uv_scale), repair_pieces)
	var cells := GAMSFractureData.compute_cells_grained(geom, fracture_grain, fragment_count, random_seed,
			interior_uv_scale, impact_local, impact_bias, impact_radius, fragment_count_variance, uniformity)
	return GAMSFractureData.from_cells(_source_mesh(), cells, repair_pieces)


func _get_data(impact_local: Vector3) -> GAMSFractureData:
	if fracture_at_impact or _is_radial() or (_active_style != null and _active_style.changes_fracture()):
		return _build(impact_local)
	if _has_valid_data():
		return fracture_data
	_join_task()
	_sync_dent_geom()
	if _base_geom != null:
		# The shape changed (cut or partly broken): fracture what is left
		# (worked out in the background already, see _start_refracture).
		var ready := _take_refracture()
		return ready if ready != null else _build(Vector3.INF)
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


# The fracture of the changed shape (after a cut, a hole, a partial
# break), worked out on a worker thread while nothing happens, so the next
# break does not have to compute it in its own frame (0.2 to 0.3 s on a
# carved wall of 140 chunks).
var _refrac_for: GAMSShatterGeometry
var _refrac_key := ""
var _refrac_task := -1
var _refrac_out: Array = []


func _refracture_key() -> String:
	return "%d|%d|%.4f|%.4f|%.4f|%.4f|%d|%s|%.4f|%.4f" % [fragment_count, random_seed, interior_uv_scale,
			fragment_count_variance, uniformity, impact_bias, int(repair_pieces), fracture_grain, impact_radius,
			float(_geom_needs_repair)]


func _wants_refracture() -> bool:
	return precompute_on_ready and shatterable and not Engine.is_editor_hint() and _base_geom != null \
			and not _is_shattered and (_uses_prefracture() or _breaks_whole_when_hit()) and not _is_pattern() and _dent == null \
			and (_active_style == null or not _active_style.changes_fracture()) \
			and _partial_task < 0 and _cut_task < 0 and _shown_repair_task < 0 and _chunk_data == null


# A precisely breaking piece no bigger than one break: a hit (or blast)
# shatters it as a whole, with a full fracture of its shape.
func _breaks_whole_when_hit() -> bool:
	if deformable or fracture_at_impact or _is_radial() or break_radius <= 0.0:
		return false
	var box := _base_geom.get_aabb() if _base_geom != null else (mesh.get_aabb() if mesh != null else AABB())
	return box.size != Vector3.ZERO and box.size[box.size.max_axis_index()] <= break_radius * 2.0


func _start_refracture() -> void:
	var g := _base_geom
	var repair := _geom_needs_repair
	var region := _repair_region
	var grain := fracture_grain
	var count := fragment_count
	var seed_value := random_seed
	var uvs := interior_uv_scale
	var bias := impact_bias
	var rad := impact_radius
	var cv := fragment_count_variance
	var un := uniformity
	var rp := repair_pieces
	var out := []
	_refrac_for = g
	_refrac_key = _refracture_key()
	_refrac_out = out
	# (Touches nothing of this node: the node may be freed meanwhile.)
	_refrac_task = WorkerThreadPool.add_task(func() -> void:
		var geom := _repaired(g, region) if repair else g
		var cells := GAMSFractureData.compute_cells_grained(geom, grain, count, seed_value, uvs, Vector3.INF, bias, rad, cv, un)
		out.append(GAMSFractureData.prepare_cells(cells, rp)))


func _drop_refracture() -> void:
	if _refrac_task >= 0:
		if WorkerThreadPool.is_task_completed(_refrac_task):
			WorkerThreadPool.wait_for_task_completion(_refrac_task)
		else:
			_collect_later(_refrac_task)
	_refrac_task = -1
	_refrac_out = []
	_refrac_for = null


## The background fracture of the current shape, or null if there is none
## for it (it is then built now). One still running is waited for.
func _take_refracture() -> GAMSFractureData:
	if _refrac_for == null or _refrac_for != _base_geom or _refrac_key != _refracture_key():
		_drop_refracture()
		return null
	if _refrac_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_refrac_task)
		_refrac_task = -1
	var out := _refrac_out
	_refrac_out = []
	_refrac_for = null
	if out.is_empty():
		return null
	return GAMSFractureData.from_prepared(_source_mesh(), out[0])


func _share_result(data: GAMSFractureData) -> void:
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
		if _task_out.size() == 2:
			_pending_prepared = _task_out[0]
			_pending_cells = _task_out[1]
		_task_out = []


## Gives up the running preparation without waiting for it (its result is
## thrown away; the task is collected once it is done).
func _drop_task() -> void:
	if _task_id < 0:
		return
	if WorkerThreadPool.is_task_completed(_task_id):
		WorkerThreadPool.wait_for_task_completion(_task_id)
	else:
		_collect_later(_task_id)
	_task_id = -1
	_task_out = []
	if _share_registered:
		_shared_pending[_share_key] = maxi(0, int(_shared_pending.get(_share_key, 1)) - 1)
		_share_registered = false


static var _orphan_tasks: Array[int] = []


## Waits for [param task_id] once it is done (checked every frame), so a
## freed node's background work does not block the frame it is freed in.
static func _collect_later(task_id: int) -> void:
	if _orphan_tasks.is_empty():
		var tree := Engine.get_main_loop() as SceneTree
		if tree == null:
			WorkerThreadPool.wait_for_task_completion(task_id)
			return
		tree.process_frame.connect(_collect_orphans)
	_orphan_tasks.append(task_id)


static func _collect_orphans() -> void:
	for k in range(_orphan_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_orphan_tasks[k]):
			WorkerThreadPool.wait_for_task_completion(_orphan_tasks[k])
			_orphan_tasks.remove_at(k)
	if _orphan_tasks.is_empty():
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and tree.process_frame.is_connected(_collect_orphans):
			tree.process_frame.disconnect(_collect_orphans)

#endregion


## Inspector: also show the settings that come from a linked profile
## (read-only). Off: only the overridden ones are shown.
static var inspector_shows_profile_values := false


## Settings that come from a linked profile are not stored in the scene (the
## profile is the source) and are hidden in the inspector (or read-only with
## "Show all"); the ones in [member profile_overrides] stay editable.
## Fine-tuning settings the inspector hides unless [member show_all_settings]
## is on (or they were changed from their default).
const ADVANCED_SETTINGS := [
	&"fragment_count_variance", &"random_seed", &"pattern_follows_original", &"interior_uv_scale",
	&"crumble_overhang", &"repair_pieces", &"precompute_on_ready", &"prepare_pieces_on_ready",
	&"use_piece_pool", &"pool_prewarm",
	&"impact_bias", &"keep_local_breaks", &"anchor_paint_size", &"link_strength", &"link_wear",
	&"piece_hit_points", &"strength_paint_factor", &"strength_paint_size", &"support_max_span",
	&"impact_grace_time",
	&"explosion_falloff_radius", &"impact_push_radius", &"random_spin",
	&"fragments_inherit_layers", &"fragment_collision_layer", &"fragment_collision_mask",
	&"impact_energy_per_hit_point", &"bullet_hole_texture", &"max_bullet_holes", &"crack_texture",
	&"debris_impact_min_speed", &"break_sound_volume_db", &"sound_pitch_variance", &"effect_lifetime",
	&"dent_resolution", &"springback_time", &"tear_radius",
	&"rebar_offset", &"rebar_layers", &"rebar_slack", &"rebar_max_span", &"rebar_paint_size",
	&"load_height", &"load_check_interval",
	&"small_fragment_volume", &"small_fragment_lifetime", &"fade_out_time", &"lod_remove_volume",
	&"fragment_visibility_range",
	&"slice_separation", &"background_cut_triangles", &"cut_mark_width", &"cut_glow_time",
	&"cut_mark_lifetime", &"cut_mark_texture",
	&"min_refracture_volume",
	&"rewind_max_time", &"rewind_speed",
	&"navigation_rebake_delay", &"navigation_debris_min_height", &"navigation_debris_min_volume",
	&"shared_variants", &"preview_spread",
]


func _validate_property(property: Dictionary) -> void:
	var name := String(property["name"])
	if not show_all_settings and ADVANCED_SETTINGS.has(StringName(name)) and get_script() != null:
		var default: Variant = (get_script() as Script).get_property_default_value(StringName(name))
		var value: Variant = get(StringName(name))
		if typeof(value) == typeof(default) and value == default:
			property["usage"] = int(property["usage"]) & ~PROPERTY_USAGE_EDITOR
	if profile == null:
		return
	var covered := profile.covers(StringName(name)) \
			or (name.begins_with("surface_material_override/") and profile.covers(&"surface_overrides"))
	if covered and not profile_overrides.has(name):
		var usage := int(property["usage"]) & ~PROPERTY_USAGE_STORAGE
		if inspector_shows_profile_values:
			usage |= PROPERTY_USAGE_READ_ONLY
		else:
			usage &= ~PROPERTY_USAGE_EDITOR
		property["usage"] = usage


## Editor button: saves all settings of this mesh as a profile file and links it.
func _save_as_profile() -> void:
	var p := GAMSShatterProfile.capture(self)
	var dir := "res://shatter_profiles"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var scene_name := ""
	if is_inside_tree() and get_tree().edited_scene_root != null:
		scene_name = get_tree().edited_scene_root.name.to_snake_case() + "_"
	var path := "%s/%s%s.tres" % [dir, scene_name, String(name).to_snake_case()]
	var err := ResourceSaver.save(p, path)
	if err != OK:
		push_error("GAMSShatterableMesh3D: could not save the profile to %s (%s)." % [path, error_string(err)])
		return
	if Engine.is_editor_hint() and Engine.has_singleton(&"EditorInterface"):
		var fs: Object = Engine.get_singleton(&"EditorInterface").call(&"get_resource_filesystem")
		if fs != null:
			fs.call(&"update_file", path)
	profile = load(path)
	print("GAMSShatterableMesh3D: profile saved to ", path)


## Editor button: keep the current values on this mesh and drop the link.
func _unlink_profile() -> void:
	if profile == null:
		return
	profile.apply_to(self, profile_overrides)
	profile = null


func _get_configuration_warnings() -> PackedStringArray:
	var w := PackedStringArray()
	if mesh == null:
		w.append("Assign a closed (watertight) mesh to shatter.")
	elif fracture_data != null and fracture_data.source_mesh != mesh:
		w.append("The baked fracture belongs to a different mesh. Bake again.")
	if anchor_mode == AnchorMode.ANCHOR_REGIONS and anchor_regions.is_empty() and support_check:
		w.append("Anchor mode is Regions but no anchor region is painted: every part falls once it is cut.")
	if break_to_support and not load_leverage:
		w.append("Break to Support does nothing without Load Leverage (Load group).")
	if (load_leverage or break_to_support) and max_load <= 0.0:
		w.append("Load Leverage needs a Max Load above 0 (what the mesh carries in the middle).")
	if not restorable and (restore_keeps_collision or restore_blocked != RestoreBlocked.BLOCKED_PASS_THROUGH \
			or auto_restore_delay > 0.0 or restore_style == RestoreStyle.RESTORE_REWIND):
		w.append("The Restore settings do nothing while Restorable is off.")
	return w
