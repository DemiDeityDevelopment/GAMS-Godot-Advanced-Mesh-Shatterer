extends CharacterBody3D
## Walks back and forth over a crumbling bridge. When pieces start falling
## out while it is on the bridge, it sees from which side and runs off the
## other end. It waits there until the bridge is whole again.

@export var bridge: GAMSShatterableMesh3D
## Where it turns, on the ground beyond each ramp (global x along the bridge).
@export var end_a := Vector3.ZERO
@export var end_b := Vector3.ZERO
@export var walk_speed := 1.8
@export var run_speed := 5.5

var _to_b := true
var _fleeing := false
var _label: Label3D


func _ready() -> void:
	_label = Label3D.new()
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.position = Vector3(0, 1.3, 0)
	_label.font_size = 40
	_label.outline_size = 8
	add_child(_label)


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity += get_gravity() * delta
	var target := end_b if _to_b else end_a
	var speed := walk_speed
	var danger := _danger()
	if danger != Vector3.INF and _on_bridge():
		# Run away from where it falls: to the end on the other side.
		var away_b := (global_position - danger).dot(end_b - end_a) > 0.0
		_to_b = away_b
		target = end_b if _to_b else end_a
		_fleeing = true
	if _fleeing:
		speed = run_speed
	var flat := target - global_position
	flat.y = 0.0
	if flat.length() < 0.4:
		velocity.x = 0.0
		velocity.z = 0.0
		_fleeing = false
		# Wait at the end until the bridge is whole again.
		if bridge == null or not is_instance_valid(bridge) or not bridge.is_shattered():
			_to_b = not _to_b
		_label.text = "waiting" if bridge != null and bridge.is_shattered() else ""
	else:
		var dir := flat.normalized()
		velocity.x = dir.x * speed
		velocity.z = dir.z * speed
		_label.text = "RUN!" if _fleeing else ""
	move_and_slide()


func _on_bridge() -> bool:
	if bridge == null or not is_instance_valid(bridge):
		return false
	var half := (end_b - end_a).length() * 0.5
	var mid := (end_a + end_b) * 0.5
	return global_position.y > 0.8 and Vector3(global_position.x - mid.x, 0, global_position.z - mid.z).length() < half


## Where pieces of the bridge are falling right now (their middle), or INF.
func _danger() -> Vector3:
	if bridge == null or not is_instance_valid(bridge) or not bridge.is_shattered():
		return Vector3.INF
	var sum := Vector3.ZERO
	var n := 0
	for item: Array in bridge.get_restorable_fragments():
		var b := item[0] as RigidBody3D
		if b == null or b.freeze or b.linear_velocity.y > -0.3:
			continue
		sum += b.global_position
		n += 1
	return sum / n if n > 0 else Vector3.INF
