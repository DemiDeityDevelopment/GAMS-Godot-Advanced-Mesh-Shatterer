@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterJoint
extends Marker3D
## Holds two parts of a structure together (planks of a bridge, beams of a
## scaffold, a wall on its frame). Put it where they meet. It tears when
## hits nearby use up its [member strength], when the parts are pulled more
## than [member max_stretch] apart (too much load), or when one of them
## breaks. Rigid parts then fall; restore puts the joint back.

## First part: a GAMSShatterableMesh3D or any PhysicsBody3D.
@export var node_a: NodePath
## Second part (empty = the world).
@export var node_b: NodePath
## Damage the joint takes before it tears (hits within [member radius]).
@export var strength := 3.0
@export var radius := 0.3
## The parts may move this far apart at the joint before it tears (metres).
@export var max_stretch := 0.15
## Tear when one of the parts breaks.
@export var break_with_parts := true
## The parts may turn at the joint (like a hinge or rope); off = welded stiff.
@export var can_bend := true

## Group of all joints at runtime.
const GROUP := &"mesh_shatterer_joints"

signal torn

var _health := 0.0
var _samples := {} # GAMSShatterableMesh3D -> points inside it around the anchor
var _joint: Generic6DOFJoint3D
var _body_a: PhysicsBody3D
var _body_b: PhysicsBody3D
var _mesh_a: GAMSShatterableMesh3D
var _mesh_b: GAMSShatterableMesh3D
var _local_a := Vector3.ZERO
var _local_b := Vector3.ZERO
var _home := Transform3D()
var _gizmo: MeshInstance3D
# Where the two bodies were when the joint was made: a repaired joint waits
# until both are back there (pieces flying home, planks put back after
# falling), otherwise it would join them at the wrong spot.
var _rest_a := Transform3D()
var _rest_b := Transform3D()
var _has_rest := false
var _repair_pending := false
## Back at the rest pose within this distance (m) and angle (degrees).
const REST_DISTANCE := 0.05
const REST_ANGLE := 4.0


func _ready() -> void:
	if Engine.is_editor_hint():
		_make_gizmo()
		return
	add_to_group(GROUP)
	_health = strength
	_home = global_transform
	# Remember the nodes now: rigid meshes move into a new body later, which
	# changes their path.
	_node_a_ref = get_node_or_null(node_a) if not node_a.is_empty() else null
	_node_b_ref = get_node_or_null(node_b) if not node_b.is_empty() else null
	_attach.call_deferred()


## True while the joint holds.
func is_holding() -> bool:
	return _joint != null and is_instance_valid(_joint)


var _node_a_ref: Node
var _node_b_ref: Node


func _resolve(n: Node) -> Array:
	if n == null or not is_instance_valid(n):
		return [null, null]
	if n is GAMSShatterableMesh3D:
		var sm := n as GAMSShatterableMesh3D
		var body: PhysicsBody3D = sm.get_rigid_body()
		if body == null:
			body = sm._static_body
		return [sm, body]
	return [null, n as PhysicsBody3D]


func _attach() -> void:
	# Rigid meshes create their body a frame later.
	for k in 10:
		var a := _resolve(_node_a_ref)
		var b := _resolve(_node_b_ref)
		if a[1] != null and (_node_b_ref == null or b[1] != null):
			break
		await get_tree().physics_frame
	var ra := _resolve(_node_a_ref)
	var rb := _resolve(_node_b_ref)
	_mesh_a = ra[0]
	_body_a = ra[1]
	_mesh_b = rb[0]
	_body_b = rb[1]
	for m in [_mesh_a, _mesh_b]:
		if m != null and not (m as GAMSShatterableMesh3D).broke.is_connected(_on_part_broke):
			(m as GAMSShatterableMesh3D).broke.connect(_on_part_broke.bind(m))
	if _body_a == null:
		push_warning("GAMSShatterJoint: node_a has no physics body.")
		return
	global_transform = _home
	# Parts that have a home (return_to_home) are joined exactly there: right
	# after the start they may already have dropped a little (rigid bodies
	# are made a frame later), after a restore they may be a few cm off.
	for part in [[_mesh_a, _body_a], [_mesh_b, _body_b]]:
		var m := part[0] as GAMSShatterableMesh3D
		var pbody := part[1] as RigidBody3D
		if m != null and pbody != null and m.return_to_home and not m.is_shattered():
			pbody.global_transform = m.get_home_transform()
			pbody.linear_velocity = Vector3.ZERO
			pbody.angular_velocity = Vector3.ZERO
	if not _has_rest:
		_rest_a = _body_a.global_transform
		_rest_b = _body_b.global_transform if _body_b != null else Transform3D()
		_has_rest = true
	_joint = Generic6DOFJoint3D.new()
	_joint.name = "%sJoint" % name
	var host := get_tree().current_scene if get_tree().current_scene != null else get_parent()
	host.add_child(_joint)
	_joint.global_transform = Transform3D(Basis(), global_position)
	if can_bend:
		for axis in ["x", "y", "z"]:
			_joint.set("angular_limit_%s/enabled" % axis, false)
	_joint.node_a = _joint.get_path_to(_body_a)
	if _body_b != null:
		_joint.node_b = _joint.get_path_to(_body_b)
	_local_a = _body_a.global_transform.affine_inverse() * global_position
	_local_b = _body_b.global_transform.affine_inverse() * global_position if _body_b != null else global_position
	_samples.clear()
	_sample_anchor(_mesh_a, _body_a, _local_a)
	_sample_anchor(_mesh_b, _body_b, _local_b)


func _physics_process(_delta: float) -> void:
	if Engine.is_editor_hint():
		return
	if _repair_pending and not is_holding():
		if _parts_at_rest():
			_repair_pending = false
			_attach()
		return
	if not is_holding():
		return
	if break_with_parts and ((_mesh_a != null and (not is_instance_valid(_mesh_a) or _mesh_a.is_shattered()))
			or (_mesh_b != null and (not is_instance_valid(_mesh_b) or _mesh_b.is_shattered()))):
		tear()
		return
	if not is_instance_valid(_body_a) or (_body_b != null and not is_instance_valid(_body_b)):
		tear()
		return
	var pa := _body_a.global_transform * _local_a
	var pb := _body_b.global_transform * _local_b if _body_b != null else _local_b
	if pa.distance_to(pb) > max_stretch:
		tear() # pulled apart: too much load


# A notch or cut took the material away where this joint holds the part
# (an end cut off, a corner cut out, a slot right through it): the joint
# has nothing left to hold. Checked with a few points around the anchor that
# were inside the part when the joint was made.
func _on_part_broke(kind: StringName, _point: Vector3, _strength: float, _bodies: Array, mesh: GAMSShatterableMesh3D) -> void:
	if not is_holding() or not (kind in [&"notch", &"slice", &"partial"]):
		return
	if not is_instance_valid(mesh) or mesh.is_shattered() or mesh.mesh == null:
		return
	var samples: PackedVector3Array = _samples.get(mesh, PackedVector3Array())
	if samples.is_empty():
		return
	var faces := mesh.mesh.get_faces()
	var left := 0
	for p in samples:
		if _inside(p, faces):
			left += 1
	if left * 2 < samples.size():
		tear()


## Points around the anchor (in the mesh's own space) that are inside it.
func _sample_anchor(mesh: GAMSShatterableMesh3D, body: PhysicsBody3D, held_at: Vector3) -> void:
	if mesh == null or mesh.mesh == null or body == null:
		return
	var anchor := mesh.global_transform.affine_inverse() * (body.global_transform * held_at)
	var faces := mesh.mesh.get_faces()
	var out := PackedVector3Array()
	var dirs := [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
	var cands: Array[Vector3] = [anchor]
	for d: Vector3 in dirs:
		for r in [0.012, 0.025, 0.04]:
			cands.append(anchor + d * r)
	for c in cands:
		if _inside(c, faces):
			out.append(c)
	_samples[mesh] = out


static func _inside(p: Vector3, faces: PackedVector3Array) -> bool:
	# Ray parity; an odd direction so the ray doesn't run along edges.
	var dir := Vector3(1.0, 0.317, 0.173).normalized()
	var hits := 0
	for t in range(0, faces.size() - 2, 3):
		if Geometry3D.ray_intersects_triangle(p, dir, faces[t], faces[t + 1], faces[t + 2]) != null:
			hits += 1
	return hits % 2 == 1


## Damage from a hit at [param point] (global). Returns true if it tore.
func take_damage(point: Vector3, amount: float) -> bool:
	if not is_holding() or global_position.distance_to(point) > radius:
		return false
	_health -= amount
	if _health > 0.0:
		return false
	tear()
	return true


## Tears the joint now.
func tear() -> void:
	if not is_holding():
		return
	_joint.queue_free()
	_joint = null
	for b in [_body_a, _body_b]:
		if b is RigidBody3D and is_instance_valid(b):
			(b as RigidBody3D).sleeping = false
	torn.emit()


## Fixes the joint again (after the parts are back in place).
func repair() -> void:
	_health = strength
	if not is_holding():
		if _has_rest:
			_repair_pending = true # joins them once both are back in place
		else:
			_attach()


## True if both parts are whole, still and back where they were joined.
func _parts_at_rest() -> bool:
	var ra := _resolve(_node_a_ref)
	var rb := _resolve(_node_b_ref)
	if ra[1] == null or (_node_b_ref != null and rb[1] == null):
		return false
	for pair in [[ra, _rest_a], [rb, _rest_b]]:
		var mesh := pair[0][0] as GAMSShatterableMesh3D
		var body := pair[0][1] as PhysicsBody3D
		if mesh != null and (mesh.is_shattered() or mesh._restoring):
			return false
		if body is RigidBody3D:
			var rbody := body as RigidBody3D
			if rbody.freeze: # flying home or hidden while broken
				return false
			var rest: Transform3D = pair[1]
			if mesh != null and mesh.return_to_home:
				rest = mesh.get_home_transform() # where restore puts it
			if rbody.global_position.distance_to(rest.origin) > REST_DISTANCE:
				return false
			var turn := (rest.basis.orthonormalized().inverse() * rbody.global_basis.orthonormalized()).get_rotation_quaternion().get_angle()
			if rad_to_deg(turn) > REST_ANGLE:
				return false
	return true


## True if [param mesh] is one of the two parts.
func connects(mesh: GAMSShatterableMesh3D) -> bool:
	return mesh != null and (mesh == _mesh_a or mesh == _mesh_b)


func _make_gizmo() -> void:
	_gizmo = MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 0.06
	sphere.height = 0.12
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.2, 0.7, 1.0)
	mat.no_depth_test = true
	sphere.material = mat
	_gizmo.mesh = sphere
	add_child(_gizmo, false, Node.INTERNAL_MODE_BACK)

