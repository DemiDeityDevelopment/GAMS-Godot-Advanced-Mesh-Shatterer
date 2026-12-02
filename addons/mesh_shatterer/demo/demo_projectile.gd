extends RigidBody3D
## Projectile that damages (cracks, then shatters) any ShatterableMesh3D it hits and passes its
## velocity on, so the target's impact_push setting can use it.

@export var lifetime := 5.0
## Hit points taken from the target per hit.
@export var damage := 1.0
## Bullets: steel shrugs them off, glass doesn't (see the damage multipliers).
@export var damage_type := ShatterableMesh3D.DamageType.DAMAGE_PIERCING
## Penetration power, compared with the target's piercing_resistance.
@export var strength := 1.0

var _velocity_before_hit := Vector3.ZERO


func _ready() -> void:
	contact_monitor = true
	max_contacts_reported = 4
	body_entered.connect(_on_body_entered)
	get_tree().create_timer(lifetime).timeout.connect(queue_free)


func _physics_process(_delta: float) -> void:
	# The contact already changed linear_velocity, so remember last frame's.
	_velocity_before_hit = linear_velocity


func _on_body_entered(body: Node) -> void:
	var target := ShatterableMesh3D.find_from_collider(body)
	if target != null:
		target.hit(global_position, _velocity_before_hit, damage, damage_type, strength)
