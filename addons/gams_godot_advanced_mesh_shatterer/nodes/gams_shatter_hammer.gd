@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterHammer
extends Node3D
## A striking face in the world (a hammer, a press, a piston, a wrecking
## ball). Put it under the moving body and place it on the face that hits:
## a [GAMSShatterableMesh3D] within [member head_radius] of this node that
## hammer and target move towards each other faster than [member min_speed]
## gets a blunt blow ([method GAMSShatterableMesh3D.hit] with
## [constant GAMSShatterableMesh3D.DAMAGE_BLUNT]): damage, dents or cracks,
## depending on the target's settings, and the blow's momentum
## ([member hammer_mass]): a rigid target that doesn't break (it needs more
## blows, or the hammer can't break it at all) flies off, the pieces of one
## that breaks fly off too. The hammer strikes along its local -Z axis.

## Size of the striking face (sphere around this node).
@export var head_radius := 0.25:
	set(value):
		head_radius = maxf(0.01, value)
		_update_gizmo()
## Damage of one blow at [member reference_speed]; faster blows do more.
@export var damage := 3.0
## Speed at which a blow does exactly [member damage].
@export var reference_speed := 4.0
## Slower blows do nothing.
@export var min_speed := 1.5
## Mass of the hammer (kg). A blow hands its momentum to what it hits like a
## real collision: light things fly far, heavy ones barely move. Pieces of a
## broken target fly off the same way.
@export var hammer_mass := 30.0
## 0 = the target only moves with the hammer, 1 = fully elastic (it flies
## off faster than the hammer came).
@export_range(0.0, 1.0) var bounce := 0.4
## Extra factor on the push (0 = blows only do damage).
@export var push := 1.0
## Also knock away rigid bodies that aren't shatterable (or a mesh the
## hammer can't break: it still gets the push).
@export var push_other_bodies := true
## Only blows along the hammer's -Z count (off: any direction).
@export var directional := true
## Seconds before the same target can be hit again.
@export var hit_interval := 0.4
## Break style for the blows (see [member GAMSShatterableMesh3D.break_styles]).
@export var style: StringName = &""
## Bodies the hammer never hits (e.g. the body it belongs to).
@export var ignore: Array[Node] = []
## Shows the striking face (in the editor always).
@export var show_head := false:
	set(value):
		show_head = value
		_update_gizmo()

## Emitted after a blow ([param target] is null for a plain rigid body).
signal struck(target: GAMSShatterableMesh3D, speed: float, parts: Array[RigidBody3D])

var _prev := Vector3.ZERO
var _has_prev := false
var _cooldown := {}
var _ball: MeshInstance3D


func _ready() -> void:
	_update_gizmo()
	if Engine.is_editor_hint():
		set_physics_process(false)


func _physics_process(delta: float) -> void:
	var now := Time.get_ticks_msec()
	for k in _cooldown.keys():
		if not is_instance_valid(k) or now > int(_cooldown[k]):
			_cooldown.erase(k)
	var velocity := (global_position - _prev) / delta if _has_prev and delta > 0.0 else Vector3.ZERO
	_prev = global_position
	_has_prev = true
	var shape := SphereShape3D.new()
	shape.radius = head_radius
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(Basis(), global_position)
	var exclude: Array[RID] = []
	for n in ignore + [get_parent()]:
		if n is CollisionObject3D:
			exclude.append((n as CollisionObject3D).get_rid())
	query.exclude = exclude
	var seen := {}
	var forward := -global_basis.z.normalized()
	for hit in get_world_3d().direct_space_state.intersect_shape(query, 32):
		var collider: Object = hit["collider"]
		var target := GAMSShatterableMesh3D.find_from_collider(collider)
		var key: Object = target if target != null else collider
		if seen.has(key) or _cooldown.has(key) or ignore.has(key):
			continue
		var body: RigidBody3D = target.get_rigid_body() if target != null else collider as RigidBody3D
		if target == null and (body == null or not push_other_bodies):
			continue
		seen[key] = true
		var rel := velocity - (body.linear_velocity if body != null else Vector3.ZERO)
		var speed := rel.dot(forward) if directional else rel.length()
		if speed < min_speed:
			continue
		var dir := forward if directional else rel.normalized()
		# Where the face meets the target.
		var point := global_position + dir * head_radius
		# Speed the blow gives the target (momentum of a collision).
		var mass := body.mass if body != null else INF
		var dv := 0.0 if is_inf(mass) else (1.0 + bounce) * hammer_mass / (hammer_mass + mass) * speed * push
		var parts: Array[RigidBody3D] = []
		if target != null:
			parts = target.hit(point, dir * dv, damage * speed / maxf(reference_speed, 0.01),
					GAMSShatterableMesh3D.DamageType.DAMAGE_BLUNT, -1.0, style)
		if body != null and is_instance_valid(body) and not body.is_queued_for_deletion() \
				and body.is_inside_tree() and not body.freeze:
			# Not broken (needs more blows, or can't break): it flies.
			body.apply_impulse(dir * dv * body.mass, point - body.global_position)
		for b in parts:
			# The pieces of a broken target fly off with the blow.
			if is_instance_valid(b) and not b.freeze:
				var piece_dv := (1.0 + bounce) * hammer_mass / (hammer_mass + b.mass) * speed * push
				b.linear_velocity += (dir + Vector3(randf_range(-0.4, 0.4), randf_range(-0.2, 0.4), randf_range(-0.4, 0.4))).normalized() * piece_dv * randf_range(0.4, 0.8)
		_cooldown[key] = now + int(hit_interval * 1000.0)
		struck.emit(target, speed, parts)


func _update_gizmo() -> void:
	if not is_inside_tree():
		return
	var want := Engine.is_editor_hint() or show_head
	if not want:
		if _ball != null:
			_ball.queue_free()
			_ball = null
		return
	if _ball == null:
		_ball = MeshInstance3D.new()
		_ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(1.0, 0.6, 0.1, 0.35)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ball.material_override = mat
		add_child(_ball, false, Node.INTERNAL_MODE_BACK)
	var sm := SphereMesh.new()
	sm.radius = head_radius
	sm.height = head_radius * 2.0
	sm.radial_segments = 16
	sm.rings = 8
	_ball.mesh = sm
