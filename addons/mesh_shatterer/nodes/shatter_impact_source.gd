@icon("res://addons/mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name ShatterImpactSource
extends Node
## Put this under any RigidBody3D (a car, a falling beam, a thrown barrel)
## to let it damage ShatterableMesh3D nodes it crashes into, based on its mass
## and speed (see [member ShatterableMesh3D.impact_energy_per_hit_point]).
## Fragments get one automatically, so falling pieces can break other things.

## Seconds after creation during which impacts are ignored (fragments
## touching their neighbours right after a break shouldn't do damage).
@export var grace_time := 0.0

var _body: RigidBody3D
var _prev_velocity := Vector3.ZERO
var _born := 0.0


func _ready() -> void:
	_body = get_parent() as RigidBody3D
	if _body == null:
		push_warning("ShatterImpactSource must be a child of a RigidBody3D.")
		set_physics_process(false)
		return
	_born = Time.get_ticks_msec() / 1000.0
	_body.contact_monitor = true
	_body.max_contacts_reported = maxi(_body.max_contacts_reported, 2)
	_body.body_entered.connect(_on_body_entered)


func _physics_process(_delta: float) -> void:
	# The contact already changed the velocity, so remember last frame's.
	_prev_velocity = _body.linear_velocity


func _on_body_entered(other: Node) -> void:
	if Time.get_ticks_msec() / 1000.0 - _born < grace_time:
		return
	var target := ShatterableMesh3D.find_from_collider(other)
	if target == null or target.get_rigid_body() == _body:
		return
	var other_velocity := Vector3.ZERO
	if other is RigidBody3D:
		other_velocity = (other as RigidBody3D).linear_velocity
	target.receive_impact(_body.global_position, _prev_velocity - other_velocity, _body.mass)
