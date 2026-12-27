@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterHinge
extends Marker3D
## A hinge of a rigid [GAMSShatterableMesh3D] (a door, a hatch, a shutter): put it
## as a child of the mesh where the hinge is. The mesh swings around
## [member axis]; hits within [member radius] wear the hinge down, and when
## its [member strength] is used up it tears off. With all hinges gone the
## mesh falls. [method GAMSShatterableMesh3D.restore] puts it back.

## Rotation axis in this node's space (Y = a normal door).
@export var axis := Vector3.UP
## What the hinge is fixed to (a door frame). Empty = the world.
@export var attach_to: NodePath
## Damage the hinge takes before it tears off.
@export var strength := 3.0
## Hits closer than this to the hinge damage it.
@export var radius := 0.25
## Opening angle limits in degrees (0 and 0 = free).
@export var angle_limits := Vector2(-110.0, 110.0)

var _health := 0.0
var _joint: HingeJoint3D
var _body: RigidBody3D
var _home := Transform3D()
var _gizmo: MeshInstance3D


func _ready() -> void:
	if Engine.is_editor_hint():
		_make_gizmo()
		return
	_health = strength
	_attach.call_deferred()


## True while the hinge holds.
func is_attached() -> bool:
	return _joint != null and is_instance_valid(_joint)


func _attach() -> void:
	var sm := get_parent() as GAMSShatterableMesh3D
	if sm == null:
		push_warning("GAMSShatterHinge must be a child of a GAMSShatterableMesh3D.")
		return
	# Rigid meshes create their body a frame later.
	for k in 10:
		if sm.get_rigid_body() != null:
			break
		await get_tree().physics_frame
	_body = sm.get_rigid_body()
	if _body == null:
		push_warning("GAMSShatterHinge: the mesh needs body_mode = Rigid.")
		return
	if _home == Transform3D():
		_home = _body.global_transform
	_joint = HingeJoint3D.new()
	_joint.name = "%sJoint" % name
	var host := get_tree().current_scene if get_tree().current_scene != null else _body.get_parent()
	host.add_child(_joint)
	# The hinge turns around the joint's Z axis.
	var z := (global_basis * axis).normalized()
	var x := z.cross(Vector3.UP if absf(z.y) < 0.95 else Vector3.RIGHT).normalized()
	_joint.global_transform = Transform3D(Basis(x, z.cross(x), z), global_position)
	_joint.node_a = _joint.get_path_to(_body)
	if not attach_to.is_empty():
		var other := get_node_or_null(attach_to)
		if other != null:
			_joint.node_b = _joint.get_path_to(other)
	if angle_limits != Vector2.ZERO:
		_joint.set_flag(HingeJoint3D.FLAG_USE_LIMIT, true)
		_joint.set_param(HingeJoint3D.PARAM_LIMIT_LOWER, deg_to_rad(angle_limits.x))
		_joint.set_param(HingeJoint3D.PARAM_LIMIT_UPPER, deg_to_rad(angle_limits.y))
	if not sm.tree_exiting.is_connected(_free_joint):
		sm.tree_exiting.connect(_free_joint)


## Damage from a hit at [param point] (global). Returns true if it tore off.
func take_damage(point: Vector3, amount: float) -> bool:
	if not is_attached() or global_position.distance_to(point) > radius * global_basis.get_scale().x:
		return false
	_health -= amount
	if _health > 0.0:
		return false
	tear_off()
	return true


## Breaks the hinge now.
func tear_off() -> void:
	_free_joint()
	if _body != null and is_instance_valid(_body):
		_body.sleeping = false
		# A nudge at the top, so a door standing on its edge tips over.
		var top := _body.global_basis.y.normalized() * 0.8
		_body.apply_impulse(_body.global_basis.z.normalized() * _body.mass * 1.5, top)


## Puts the mesh back where it hung and fixes the hinge (used by restore).
func repair() -> void:
	_health = strength
	if is_attached():
		return
	if _body != null and is_instance_valid(_body) and _home != Transform3D():
		_body.global_transform = _home
		_body.linear_velocity = Vector3.ZERO
		_body.angular_velocity = Vector3.ZERO
	_attach()


func _free_joint() -> void:
	if _joint != null and is_instance_valid(_joint):
		_joint.queue_free()
	_joint = null


func _make_gizmo() -> void:
	_gizmo = MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.03
	cyl.bottom_radius = 0.03
	cyl.height = 0.25
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1, 0.8, 0.1)
	mat.no_depth_test = true
	cyl.material = mat
	_gizmo.mesh = cyl
	_gizmo.basis = Basis(Quaternion(Vector3.UP, axis.normalized())) if axis.normalized() != Vector3.DOWN else Basis.FLIP_Y
	add_child(_gizmo, false, Node.INTERNAL_MODE_BACK)
