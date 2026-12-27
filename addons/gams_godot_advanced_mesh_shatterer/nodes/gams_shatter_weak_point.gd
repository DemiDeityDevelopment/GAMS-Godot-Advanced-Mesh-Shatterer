@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterWeakPoint
extends Marker3D
## A weak spot of the [GAMSShatterableMesh3D] it is a child of: hits within
## [member radius] do [member multiplier] times the damage (hinges, locks,
## welds, a rotten board). Several weak points may overlap; the strongest
## counts. Place it in the editor like any node; it shows as a red sphere.

## Reach of the weak spot (in this node's scale).
@export var radius := 0.2:
	set(value):
		radius = maxf(0.001, value)
		_update_gizmo()
## Damage factor for hits inside the radius (2 = twice the damage).
@export_range(0.0, 20.0, 0.1, "or_greater") var multiplier := 3.0
## Only these damage types are affected (empty = all).
@export var damage_types: Array[GAMSShatterableMesh3D.DamageType] = []
## Draw the sphere while the game runs, too (see also [method set_all_visible]).
@export var visible_in_game := false:
	set(value):
		visible_in_game = value
		_update_gizmo()

## Group of all weak points at runtime.
const GROUP := &"mesh_shatterer_weak_points"
## Shows or hides every weak point in the game at once (default: hidden).
static var show_all := false
## Editor: show weak points (the Mesh Shatterer toolbar toggles it).
static var show_in_editor := true

var _gizmo: MeshInstance3D


## Shows or hides all weak points in [param tree] (e.g. a debug key).
static func set_all_visible(tree: SceneTree, on: bool) -> void:
	show_all = on
	for n in tree.get_nodes_in_group(GROUP):
		(n as GAMSShatterWeakPoint)._update_gizmo()


func _ready() -> void:
	if not Engine.is_editor_hint():
		add_to_group(GROUP)
	_update_gizmo()


## Damage factor for a hit at [param global_point] of [param type] (1 = not here).
func factor_for(global_point: Vector3, type: GAMSShatterableMesh3D.DamageType) -> float:
	if not damage_types.is_empty() and not damage_types.has(type):
		return 1.0
	var r := radius * global_basis.get_scale().x
	return multiplier if global_position.distance_to(global_point) <= r else 1.0


## Re-checks whether the sphere is shown (after changing a show flag).
func refresh_gizmo() -> void:
	_update_gizmo()


func _update_gizmo() -> void:
	if not is_inside_tree():
		return
	var show := (show_in_editor if Engine.is_editor_hint() else (visible_in_game or show_all))
	if not show:
		if _gizmo != null:
			_gizmo.queue_free()
			_gizmo = null
		return
	if _gizmo == null:
		_gizmo = MeshInstance3D.new()
		_gizmo.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(1, 0.15, 0.1, 0.35)
		mat.no_depth_test = true
		_gizmo.material_override = mat
		add_child(_gizmo, false, Node.INTERNAL_MODE_BACK) # never saved with the scene
	var sphere := SphereMesh.new()
	sphere.radius = radius
	sphere.height = radius * 2.0
	sphere.radial_segments = 16
	sphere.rings = 8
	_gizmo.mesh = sphere
