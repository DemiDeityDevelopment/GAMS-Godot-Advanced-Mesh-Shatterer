extends RigidBody3D
## Thrown with E: explodes on impact (or after its fuse) and damages every
## GAMSShatterableMesh3D nearby with GAMSShatterableMesh3D.explode_at().

@export var fuse := 2.0
@export var radius := 2.5
@export var damage := 3.0
@export var force := 9.0

var _armed_at := 0.0
var _done := false


func _ready() -> void:
	contact_monitor = true
	max_contacts_reported = 2
	_armed_at = Time.get_ticks_msec() / 1000.0 + 0.12
	body_entered.connect(func(_b: Node) -> void:
		if Time.get_ticks_msec() / 1000.0 > _armed_at:
			_explode())
	get_tree().create_timer(fuse).timeout.connect(_explode)


func _explode() -> void:
	if _done or not is_inside_tree():
		return
	_done = true
	var p := global_position
	var host := get_tree().current_scene
	var fx := GAMSShatterEffects.create(GAMSShatterEffects.EffectMaterial.STONE, &"shatter", 20.0)
	if fx != null:
		host.add_child(fx)
		fx.global_position = p
	queue_free()
	GAMSShatterableMesh3D.explode_at(host, p, radius, damage, force)
