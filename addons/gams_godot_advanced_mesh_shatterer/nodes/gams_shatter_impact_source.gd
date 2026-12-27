@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterImpactSource
extends Node
## Put this under any RigidBody3D (a car, a falling beam, a thrown barrel)
## to let it damage GAMSShatterableMesh3D nodes it crashes into, based on its mass
## and speed (see [member GAMSShatterableMesh3D.impact_energy_per_hit_point]).
## Fragments get one automatically, so falling pieces can break other things.

## Seconds after creation during which impacts are ignored (fragments
## touching their neighbours right after a break shouldn't do damage).
@export var grace_time := 0.0
## Sounds for hitting anything (debris clatter). Empty = silent.
@export var impact_sounds: Array[AudioStream] = []
## Slower hits make no sound.
@export var sound_min_speed := 2.5
@export_range(-40.0, 12.0) var sound_volume_db := -6.0
@export_group("Explosion")
## Explodes when it hits something (a rocket, an explosive shell): every
## GAMSShatterableMesh3D within [member explosion_radius] breaks over its
## whole reach (see [method GAMSShatterableMesh3D.blast]), loose bodies are
## pushed away, and this body is removed.
@export var explode_on_impact := false
@export var explosion_radius := 2.0
## Hit points at the centre (less further out).
@export var explosion_damage := 3.0
## Speed (m/s) it gives what comes loose.
@export var explosion_force := 8.0
## Slower hits don't set it off. 0 = any touch.
@export var explosion_min_speed := 0.0
## Dust and debris at the explosion (stone effect). Off = none.
@export var explosion_effect := true
@export_group("")

## Debris sounds playing right now (all sources), to avoid a wall of noise.
static var _playing := 0
const MAX_PLAYING := 8
var _last_sound := -1.0

var _body: RigidBody3D
var _prev_velocity := Vector3.ZERO
var _born := 0.0


func _ready() -> void:
	_body = get_parent() as RigidBody3D
	if _body == null:
		push_warning("GAMSShatterImpactSource must be a child of a RigidBody3D.")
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
	if explode_on_impact:
		var rel := _prev_velocity - ((other as RigidBody3D).linear_velocity if other is RigidBody3D else Vector3.ZERO)
		if rel.length() >= explosion_min_speed:
			explode()
		return
	_play_impact(other)
	var target := GAMSShatterableMesh3D.find_from_collider(other)
	if target == null or target.get_rigid_body() == _body:
		return
	var other_velocity := Vector3.ZERO
	if other is RigidBody3D:
		other_velocity = (other as RigidBody3D).linear_velocity
	target.receive_impact(_body.global_position, _prev_velocity - other_velocity, _body.mass)


## Sets off the explosion now (see [member explode_on_impact]): damages and
## pushes everything around, then removes the body. Returns the new bodies.
func explode() -> Array[RigidBody3D]:
	var made: Array[RigidBody3D] = []
	if _exploded or _body == null or not _body.is_inside_tree():
		return made
	_exploded = true
	var at := _body.global_position
	var host := _body.get_tree().current_scene if _body.get_tree().current_scene != null else _body.get_parent()
	if explosion_effect:
		var fx := GAMSShatterEffects.create(GAMSShatterEffects.EffectMaterial.STONE, &"shatter", explosion_force * 2.0)
		if fx != null:
			host.add_child(fx)
			fx.global_position = at
	# Gone before the blast, so it doesn't push or hit its own body.
	_body.collision_layer = 0
	_body.collision_mask = 0
	_body.visible = false
	made = GAMSShatterableMesh3D.explode_at(host, at, explosion_radius, explosion_damage, explosion_force)
	if not GAMSShatterPool.release(_body):
		_body.queue_free()
	return made


var _exploded := false


func _play_impact(other: Node) -> void:
	if impact_sounds.is_empty() or _playing >= MAX_PLAYING:
		return
	var other_velocity := Vector3.ZERO
	if other is RigidBody3D:
		other_velocity = (other as RigidBody3D).linear_velocity
	var speed := (_prev_velocity - other_velocity).length()
	var now := Time.get_ticks_msec() / 1000.0
	if speed < sound_min_speed or now - _last_sound < 0.15:
		return
	_last_sound = now
	var player := AudioStreamPlayer3D.new()
	player.stream = impact_sounds.pick_random()
	# Louder for harder hits and heavier pieces.
	player.volume_db = sound_volume_db + clampf(linear_to_db(speed / 8.0 * clampf(_body.mass / 20.0, 0.2, 2.0)), -18.0, 6.0)
	player.pitch_scale = randf_range(0.85, 1.15) * clampf(2.0 - _body.mass / 50.0, 0.7, 1.4)
	var host := _body.get_tree().current_scene if _body.get_tree().current_scene != null else _body.get_parent()
	host.add_child(player)
	player.global_position = _body.global_position
	_playing += 1
	player.finished.connect(func() -> void:
		_playing -= 1
		player.queue_free())
	player.play()
