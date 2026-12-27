@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterPunch
extends Node3D
## A sharp face (a punch, a cookie cutter, the sharp face of a cube): what it
## is pushed into gets a hole in its shape. Put it under the moving body (or
## anywhere) and place it on the face: the face lies in this node's local XY
## plane and cuts towards local -Z. A [GAMSShatterableMesh3D] that the face
## touches while face and mesh move against each other faster than
## [member min_speed] gets a hole in the face's shape
## ([method GAMSShatterableMesh3D.punch]): right through (or
## [member cut_depth] deep), and what was in the way comes out as a plug.
## Too blunt for the mesh ([member sharpness] below its cut_resistance):
## nothing is cut, [signal blocked] is emitted.
##
## Example: a cube with a GAMSShatterPunch on one face, pushed through a wall,
## leaves a square hole (with [member clearance] it fits through).

enum FaceShape {
	## [member face_size] wide and high.
	FACE_RECTANGLE,
	## A circle (ellipse) in [member face_size], with [member sides] corners.
	FACE_CIRCLE,
	## The points of [member polygon] (local X/Y; a convex outline).
	FACE_POLYGON,
}

@export var shape := FaceShape.FACE_RECTANGLE:
	set(value):
		shape = value
		_update_gizmo()
		notify_property_list_changed()
## Size of the face (local X, Y).
@export var face_size := Vector2(0.5, 0.5):
	set(value):
		face_size = value.max(Vector2(0.01, 0.01))
		_update_gizmo()
## Corners of a [constant FACE_CIRCLE].
@export_range(3, 64) var sides := 16:
	set(value):
		sides = value
		_update_gizmo()
## Outline of a [constant FACE_POLYGON] (local X/Y). It must be convex: for a
## star or an L, use several punches side by side.
@export var polygon := PackedVector2Array():
	set(value):
		polygon = value
		_update_gizmo()
## Sharpness compared with the target's
## [member GAMSShatterableMesh3D.cut_resistance].
@export var sharpness := 5.0
## Slower motion against the target (along -Z) does nothing.
@export var min_speed := 0.5
## How deep the hole goes: INF = right through the target.
@export var cut_depth := INF
## The hole is this much wider than the face all round, so the body that
## carries the face fits through it.
@export var clearance := 0.01
## How far in front of the face a target counts as touching it.
@export var reach := 0.05
## The plug flies off with the face's speed times this.
@export var push := 1.0
## Each target is punched once per pass; again after the face has left it,
## and at the earliest after this many seconds.
@export var rearm_time := 0.3
## Bodies the face never cuts (e.g. the body it belongs to).
@export var ignore: Array[Node] = []
## Shows the face outline (in the editor always).
@export var show_face := false:
	set(value):
		show_face = value
		_update_gizmo()

## Emitted after a hole was punched ([param parts]: the plug and parts that fell).
signal punched(target: GAMSShatterableMesh3D, parts: Array[RigidBody3D])
## Emitted when the face is too blunt for [param target].
signal blocked(target: GAMSShatterableMesh3D)

var _prev_pos := Vector3.ZERO
var _has_prev := false
var _engaged := {} # target -> {frame, until}
var _frame := 0
var _line: MeshInstance3D


func _validate_property(property: Dictionary) -> void:
	match String(property["name"]):
		"sides":
			if shape != FaceShape.FACE_CIRCLE:
				property["usage"] = PROPERTY_USAGE_NO_EDITOR
		"polygon":
			if shape != FaceShape.FACE_POLYGON:
				property["usage"] = PROPERTY_USAGE_NO_EDITOR
		"face_size":
			if shape == FaceShape.FACE_POLYGON:
				property["usage"] = PROPERTY_USAGE_NO_EDITOR


func _ready() -> void:
	_update_gizmo()
	if Engine.is_editor_hint():
		set_physics_process(false)


## The face outline in local X/Y.
func get_outline() -> PackedVector2Array:
	var h := face_size * 0.5
	match shape:
		FaceShape.FACE_CIRCLE:
			var out := PackedVector2Array()
			for k in sides:
				var a := TAU * k / sides
				out.append(Vector2(cos(a) * h.x, sin(a) * h.y))
			return out
		FaceShape.FACE_POLYGON:
			if polygon.size() >= 3:
				return polygon
	return PackedVector2Array([Vector2(-h.x, -h.y), Vector2(h.x, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y)])


## The face outline in world space.
func get_face_points() -> PackedVector3Array:
	var out := PackedVector3Array()
	for q in get_outline():
		out.append(global_transform * Vector3(q.x, q.y, 0))
	return out


func _now() -> int:
	return int(Engine.get_physics_frames() * 1000 / maxi(1, Engine.physics_ticks_per_second))


func _physics_process(delta: float) -> void:
	_frame += 1
	var pos := global_position
	var velocity := (pos - _prev_pos) / delta if _has_prev and delta > 0.0 else Vector3.ZERO
	_prev_pos = pos
	_has_prev = true
	if not is_inside_tree():
		return
	var now := _now()
	var forward := -global_basis.z.normalized()
	for target in _touching():
		var e: Variant = _engaged.get(target)
		if e != null:
			(e as Dictionary)["frame"] = _frame
			continue
		if target.is_shattered():
			continue
		var rb := target.get_rigid_body()
		var relative := velocity - (rb.linear_velocity if rb != null and is_instance_valid(rb) else Vector3.ZERO)
		var along := relative.dot(forward)
		if along < min_speed:
			continue
		_engaged[target] = {"frame": _frame, "until": now + int(rearm_time * 1000.0)}
		if sharpness < target.cut_resistance or not target.sliceable:
			blocked.emit(target)
			continue
		var face := get_face_points()
		var parts: Array[RigidBody3D] = []
		parts.assign(GAMSShatterableMesh3D.cut_right_away(func() -> Array[RigidBody3D]:
			return target.punch(face, forward, cut_depth, forward * along * push, clearance)))
		for p in parts:
			var m := GAMSShatterableMesh3D.find_from_collider(p)
			if m != null:
				_engaged[m] = {"frame": _frame, "until": now + int(rearm_time * 1000.0)}
		punched.emit(target, parts)
	for k in _engaged.keys():
		var d: Dictionary = _engaged[k]
		if not is_instance_valid(k) or (_frame - int(d["frame"]) > 3 and now >= int(d["until"])):
			_engaged.erase(k)


## Meshes whose collision is within [member reach] in front of the face.
func _touching() -> Array[GAMSShatterableMesh3D]:
	var pts := PackedVector3Array()
	var s := global_basis.get_scale().abs()
	for q in get_outline():
		var p := Vector3(q.x * s.x, q.y * s.y, 0)
		pts.append(p + Vector3(0, 0, 0.005))
		pts.append(p - Vector3(0, 0, reach * s.z))
	var shape3d := ConvexPolygonShape3D.new()
	shape3d.points = pts
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape3d
	query.margin = 0.0
	query.transform = Transform3D(global_basis.orthonormalized(), global_position)
	var exclude: Array[RID] = []
	for n in ignore + [get_parent()]:
		if n is CollisionObject3D:
			exclude.append((n as CollisionObject3D).get_rid())
	query.exclude = exclude
	var out: Array[GAMSShatterableMesh3D] = []
	for hit in get_world_3d().direct_space_state.intersect_shape(query, 32):
		var t := GAMSShatterableMesh3D.find_from_collider(hit["collider"])
		if t != null and not out.has(t) and not ignore.has(t):
			out.append(t)
	return out


func _update_gizmo() -> void:
	if not is_inside_tree():
		return
	var want := Engine.is_editor_hint() or show_face
	if not want:
		if _line != null:
			_line.queue_free()
			_line = null
		return
	if _line == null:
		_line = MeshInstance3D.new()
		_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(1, 0.2, 0.2)
		mat.no_depth_test = true
		_line.material_override = mat
		add_child(_line, false, Node.INTERNAL_MODE_BACK)
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	var outline := get_outline()
	for k in outline.size():
		var a := outline[k]
		var b := outline[(k + 1) % outline.size()]
		im.surface_add_vertex(Vector3(a.x, a.y, 0))
		im.surface_add_vertex(Vector3(b.x, b.y, 0))
	# The cutting direction.
	im.surface_add_vertex(Vector3.ZERO)
	im.surface_add_vertex(Vector3(0, 0, -0.2))
	im.surface_end()
	_line.mesh = im
