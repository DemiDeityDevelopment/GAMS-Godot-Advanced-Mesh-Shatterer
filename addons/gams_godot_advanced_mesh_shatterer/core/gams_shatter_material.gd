@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterMaterial
extends Resource
## What a [GAMSShatterableMesh3D] is made of, saved as its own resource (e.g.
## "steel.tres"), so many meshes share it: assign it to
## [member GAMSShatterableMesh3D.shatter_material]. Its values replace the mesh's
## own ones when the game starts; change the file and every mesh using it
## follows. Object-specific settings (piece count, restore, home position,
## navigation, ...) stay on the mesh. Ready-made ones are in
## [code]addons/gams_godot_advanced_mesh_shatterer/materials/[/code].

@export_group("Look")
## Inner (broken) faces. Empty = keep the mesh's own setting.
@export var interior_material: Material
@export var interior_uv_scale := 1.0
@export var effect_material := GAMSShatterEffects.EffectMaterial.NONE
## Pieces stretched along an axis (wood: (1, 0.25, 1)).
@export var fracture_grain := Vector3.ONE
## 0 = very uneven pieces, 1 = even ones.
@export_range(0.0, 1.0) var uniformity := 0.5

@export_group("Physics")
## kg per cubic unit.
@export var density := 100.0
## Friction and bounce of the pieces.
@export var fragment_physics_material: PhysicsMaterial

@export_group("Damage")
@export var hit_points := 1.0
@export var cut_resistance := 0.0
@export var blunt_multiplier := 1.0
@export var sharp_multiplier := 1.0
@export var piercing_multiplier := 1.0
@export var explosive_multiplier := 1.0
@export var impact_multiplier := 1.0
@export var blunt_resistance := 0.0
@export var sharp_resistance := 0.0
@export var piercing_resistance := 0.0
@export var explosive_resistance := 0.0
@export var impact_resistance := 0.0
@export var bullet_holes := false
@export var bullet_hole_color := Color(0.06, 0.05, 0.05, 0.95)
@export var bullet_hole_size := 0.08

@export_group("Deformation")
@export var deformable := false
@export var dent_depth := 0.04
@export var dent_radius := 0.3
@export var max_dent_depth := 0.15
@export var tear_damage := 6.0
@export var dent_springback := 0.0
@export var dent_heal_rate := 0.0

@export_group("Cut Marks")
@export var cut_marks := false
@export var cut_mark_color := Color(0.12, 0.1, 0.09, 0.85)
@export var cut_glow_color := Color(1.0, 0.42, 0.08)
@export var cut_glow_energy := 0.0

@export_group("Sounds")
@export var break_sounds: Array[AudioStream] = []
@export var crack_sounds: Array[AudioStream] = []
@export var slice_sounds: Array[AudioStream] = []
@export var blunt_sounds: Array[AudioStream] = []
@export var deflect_sounds: Array[AudioStream] = []
@export var dent_sounds: Array[AudioStream] = []
@export var debris_impact_sounds: Array[AudioStream] = []

## Properties that are only applied when set (null / empty keeps the mesh's).
const OPTIONAL := [&"interior_material", &"fragment_physics_material"]


## Copies these values onto [param mesh] (same property names).
func apply_to(mesh: Object) -> void:
	for p in get_property_list():
		if not (p["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var prop: StringName = p["name"]
		var value: Variant = get(prop)
		if OPTIONAL.has(prop) and value == null:
			continue
		if prop in mesh:
			mesh.set(prop, value)
