@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterBreakStyle
extends Resource
## One way a [GAMSShatterableMesh3D] can break (crumble, splinter, cubes, ...).
## Put as many as you like into [member GAMSShatterableMesh3D.break_styles];
## a weapon picks one by [member name]:
## [code]mesh.hit(point, velocity, damage, type, strength, &"crumble")[/code].
## Every setting left at "keep" uses the mesh's own value. Styles don't get in
## each other's way: each break works on what is left of the mesh.

## What weapons ask for, e.g. "crumble" or "splinter".
@export var name: StringName = &""

@export_group("Pieces")
## -1 = keep the mesh's pattern.
@export_enum("Keep:-1", "Random:0", "Spider Web:1", "Inverse Spider Web:2", "Grid:3", "Layers:4", "Bricks:5")
var fracture_pattern := -1
## 0 = keep.
@export_range(0, 256) var fragment_count := 0
## -1 = keep.
@export_range(-1.0, 1.0) var uniformity := -1.0
## (0, 0, 0) = keep. Values below 1 make longer pieces along that axis
## (splinters: (1, 0.25, 1)).
@export var fracture_grain := Vector3.ZERO
## Grid / layers / bricks. (0, 0, 0) = keep.
@export var pattern_cells := Vector3i.ZERO
## Grid / layers / bricks. -1 = keep.
@export var pattern_cell_size := -1.0
## Grid / layers / bricks. -1 = keep.
@export var pattern_jitter := -1.0

@export_group("Reach")
## How much breaks: -1 = keep, 0 = the whole mesh, > 0 = only this far
## around the hit (crumbling).
@export var break_radius := -1.0
## Local breaks: -1 = keep, 0 = pre-computed chunks, 1 = precise (computed at
## the hit; needed when this style uses another pattern or piece count).
@export_enum("Keep:-1", "Chunks:0", "Precise:1") var partial_mode := -1
## Pieces smaller than this (cubic units) vanish after a while. -1 = keep.
@export var small_fragment_volume := -1.0

@export_group("Feel")
## Hit points a hit with this style costs, times this.
@export var damage_multiplier := 1.0
## Particle effect (see GAMSShatterEffects.EffectMaterial). -1 = keep.
@export var effect_material := -1
## Empty = keep the mesh's sounds.
@export var break_sounds: Array[AudioStream] = []

## Settings that change how the mesh is cut into pieces (the pre-computed
## fracture can't be used then).
const FRACTURE_KEYS := [&"fracture_pattern", &"fragment_count", &"uniformity", &"fracture_grain",
		&"pattern_cells", &"pattern_cell_size", &"pattern_jitter"]


## The mesh settings this style sets (name -> value), without the "keep" ones.
func get_overrides() -> Dictionary:
	var o := {}
	if fracture_pattern >= 0:
		o[&"fracture_pattern"] = fracture_pattern
	if fragment_count > 0:
		o[&"fragment_count"] = fragment_count
	if uniformity >= 0.0:
		o[&"uniformity"] = uniformity
	if fracture_grain != Vector3.ZERO:
		o[&"fracture_grain"] = fracture_grain
	if pattern_cells != Vector3i.ZERO:
		o[&"pattern_cells"] = pattern_cells
	if pattern_cell_size >= 0.0:
		o[&"pattern_cell_size"] = pattern_cell_size
	if pattern_jitter >= 0.0:
		o[&"pattern_jitter"] = pattern_jitter
	if break_radius >= 0.0:
		o[&"break_radius"] = break_radius
	if partial_mode >= 0:
		o[&"partial_mode"] = partial_mode
	if small_fragment_volume >= 0.0:
		o[&"small_fragment_volume"] = small_fragment_volume
	if effect_material >= 0:
		o[&"effect_material"] = effect_material
	if not break_sounds.is_empty():
		o[&"break_sounds"] = break_sounds
	return o


## True if this style cuts the mesh differently from its own settings.
func changes_fracture() -> bool:
	var o := get_overrides()
	for k in FRACTURE_KEYS:
		if o.has(k):
			return true
	return false


## Sets this style's values on [param mesh]; returns the old ones for
## [method restore].
func apply_to(mesh: Object) -> Dictionary:
	var old := {}
	var o := get_overrides()
	for k: StringName in o:
		if k in mesh:
			old[k] = mesh.get(k)
			mesh.set(k, o[k])
	return old


## Puts back the values [method apply_to] returned.
static func restore(mesh: Object, old: Dictionary) -> void:
	for k: StringName in old:
		mesh.set(k, old[k])
