extends RigidBody3D
## Projectile that damages (cracks, then shatters) any GAMSShatterableMesh3D it hits and passes its
## velocity on, so the target's impact_push setting can use it.

@export var lifetime := 5.0
## Hit points taken from the target per hit.
@export var damage := 1.0
## Bullets: steel shrugs them off, glass doesn't (see the damage multipliers).
@export var damage_type := GAMSShatterableMesh3D.DamageType.DAMAGE_PIERCING
## Penetration power, compared with the target's piercing_resistance.
@export var strength := 1.0
## Break style the hit asks for (one of the target's break_styles; empty =
## the target's own settings).
@export var style: StringName = &""
## Explosive shell: explodes on impact (GAMSShatterImpactSource with
## explode_on_impact) and breaks everything within 1.8 m, not one spot.
@export var explosive := false

var _velocity_before_hit := Vector3.ZERO


func _ready() -> void:
	contact_monitor = true
	max_contacts_reported = 4
	body_entered.connect(_on_body_entered)
	if explosive:
		var src := GAMSShatterImpactSource.new()
		src.explode_on_impact = true
		src.explosion_radius = 1.8
		src.explosion_damage = 3.0
		src.explosion_force = 7.0
		add_child(src)
	get_tree().create_timer(lifetime).timeout.connect(queue_free)


func _physics_process(_delta: float) -> void:
	# The contact already changed linear_velocity, so remember last frame's.
	_velocity_before_hit = linear_velocity


func _on_body_entered(body: Node) -> void:
	if explosive:
		return # the impact source explodes it
	var target := GAMSShatterableMesh3D.find_from_collider(body)
	if target != null:
		target.hit(global_position, _velocity_before_hit, damage, damage_type, strength, style)
