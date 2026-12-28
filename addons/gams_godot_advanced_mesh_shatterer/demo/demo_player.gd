extends CharacterBody3D
## Minimal first-person controller for the demo scene.
## WASD move, Space jump, mouse look, left click shoot (F: heavy ammo), T pick up / drop, right click sword
## slash, mouse wheel tilts the slash, E throws a grenade, G restores broken
## meshes, H shows the support graph, N the navigation mesh, K / L save and
## load the destruction state, Esc releases the mouse.
## Uses raw keys so the demo needs no Input Map entries.

const PROJECTILE := preload("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_projectile.tscn")
const GRENADE := preload("res://addons/gams_godot_advanced_mesh_shatterer/demo/demo_grenade.tscn")
const SAVE_PATH := "user://mesh_shatterer_demo_state.res"

@export var move_speed := 6.0
@export var jump_velocity := 5.0
@export var mouse_sensitivity := 0.0025
@export var projectile_speed := 40.0
@export var fire_cooldown := 0.15
## How far the sword reaches, in units.
@export var sword_reach := 3.0
## Width of the swing in front of the player.
@export var sword_width := 3.0
@export var slash_duration := 0.18
## Speed given to cut-off parts in the swing direction (negative: against
## it, towards the player).
@export var slash_push := 3.0
## Parts cut off stay in place (until something disturbs them) instead of
## falling; meshes can overrule it (cut_parts_rest).
@export var cut_parts_rest := false
## How sharp the blade is. It cuts meshes whose cut_resistance is at most
## this value; harder ones are only hit like with a club. Q / R change it.
@export_range(0.0, 10.0, 0.5) var blade_sharpness := 5.0
## Hit points a blunt blow costs (when the blade is too dull to cut).
@export var blunt_damage := 1.0
## Penetration strength of normal and heavy bullets (F switches), compared
## with a mesh's piercing_resistance.
@export var bullet_strength := 1.0
@export var heavy_bullet_strength := 4.0

var _heavy_ammo := false
var _explosive_ammo := false
## Break style the bullets ask for (B switches): see GAMSShatterBreakStyle.
const AMMO_STYLES: Array[StringName] = [&"", &"crumble", &"splinter", &"cubes", &"bricks", &"random"]
var _ammo_style := 0
## How deep the sword goes in carve mode (C); Z / X change it.
@export_range(0.05, 3.0, 0.05) var carve_depth := 0.35
## Width of a carved notch.
@export var carve_width := 0.03
var _carve := false
## Heaviest body the player can pick up (T), in kg. 0 = any body (the demo
## tests meshes, not weight limits).
@export var max_lift_mass := 0.0
## Own weight, counted when standing on meshes with a load limit.
@export var body_mass := 80.0
var _held: RigidBody3D

@onready var _head: Node3D = $Head
@onready var _muzzle: Marker3D = $Head/Camera3D/Muzzle

var _cooldown := 0.0
## Meshes still to restore (G), and how much may start per frame: time and
## pieces (every piece is frozen when it starts and freed when it lands).
var _restore_queue: Array[Node] = []
const RESTORE_BUDGET_USEC := 3000
const RESTORE_PIECES_PER_FRAME := 40
var _slash_angle := 0.0
var _slashing := false
var _cut_pending := false
var _support_view := false
var _sword_roll: Node3D
var _sword_swing: Node3D


func _ready() -> void:
	set_meta(&"ms_mass", body_mass)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	_build_sword()
	_update_sword_info.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		rotate_y(-event.relative.x * mouse_sensitivity)
		_head.rotate_x(-event.relative.y * mouse_sensitivity)
		_head.rotation.x = clampf(_head.rotation.x, -1.4, 1.4)
	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return
		match event.button_index:
			MOUSE_BUTTON_RIGHT:
				_slash()
			MOUSE_BUTTON_WHEEL_UP:
				_set_slash_angle(_slash_angle + deg_to_rad(15.0))
			MOUSE_BUTTON_WHEEL_DOWN:
				_set_slash_angle(_slash_angle - deg_to_rad(15.0))
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ESCAPE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			KEY_G:
				# Every restorable mesh flies its pieces back: a few per frame,
				# so many broken meshes at once don't stall one frame (and
				# don't all land, and get their collision back, in one).
				_restore_queue = get_tree().get_nodes_in_group(GAMSShatterableMesh3D.RESTORE_GROUP)
			KEY_E:
				_throw_grenade()
			KEY_F1:
				var help := get_tree().current_scene.get_node_or_null("HUD/HelpPanel") as Control
				if help != null:
					help.visible = not help.visible
			KEY_T:
				_grab_or_drop()
			KEY_C:
				# Carve mode: the sword only goes in so deep (notches).
				_carve = not _carve
				_update_sword_info()
			KEY_Z:
				carve_depth = maxf(0.05, snappedf(carve_depth - 0.05, 0.05))
				_update_sword_info()
			KEY_X:
				carve_depth = minf(3.0, snappedf(carve_depth + 0.05, 0.05))
				_update_sword_info()
			KEY_V:
				# Weak points are hidden by default.
				GAMSShatterWeakPoint.set_all_visible(get_tree(), not GAMSShatterWeakPoint.show_all)
			KEY_F:
				# normal -> heavy -> explosive -> normal
				if _explosive_ammo:
					_explosive_ammo = false
				elif _heavy_ammo:
					_heavy_ammo = false
					_explosive_ammo = true
				else:
					_heavy_ammo = true
				_update_sword_info()
			KEY_B:
				_ammo_style = (_ammo_style + 1) % AMMO_STYLES.size()
				_update_sword_info()
			KEY_Q:
				blade_sharpness = maxf(0.0, blade_sharpness - 1.0)
				_update_sword_info()
			KEY_R:
				blade_sharpness = minf(10.0, blade_sharpness + 1.0)
				_update_sword_info()
			KEY_1:
				slash_push = maxf(-10.0, slash_push - 1.0)
				_update_sword_info()
			KEY_2:
				slash_push = minf(10.0, slash_push + 1.0)
				_update_sword_info()
			KEY_3:
				cut_parts_rest = not cut_parts_rest
				_update_sword_info()
			KEY_K:
				# (Not F5/F9: the Godot editor uses those keys while the game runs.)
				var state := GAMSShatterSaveState.new()
				state.capture(get_tree().current_scene)
				state.save_to(SAVE_PATH)
				print("Demo: destruction state saved to ", ProjectSettings.globalize_path(SAVE_PATH))
			KEY_L:
				var state := GAMSShatterSaveState.load_from(SAVE_PATH)
				if state != null:
					state.apply(get_tree().current_scene)
			KEY_P:
				# Stress test (not F8: the Godot editor stops the game with it).
				get_tree().current_scene.call("toggle_stress_test", self)
			KEY_N:
				# Show the navigation mesh (it is rebaked when walls break).
				get_tree().current_scene.call("toggle_navmesh_view")
			KEY_U:
				# Crumbling meshes: does what is left feel gravity?
				for n in get_tree().get_nodes_in_group(GAMSShatterableMesh3D.ALL_GROUP):
					var m := n as GAMSShatterableMesh3D
					if m != null and m.crack_hold_time > 0.0:
						m.crumble_gravity = not m.crumble_gravity
			KEY_O:
				# Outlines of the pieces (meshes with debug_fracture_outlines).
				GAMSShatterableMesh3D.set_outline_view(not GAMSShatterableMesh3D.outline_view_on)
			KEY_H:
				# Show which pieces hold which (walls that break in chunks).
				_support_view = not _support_view
				get_tree().call_group(GAMSShatterableMesh3D.ALL_GROUP, "set_debug_view", _support_view)


func _process(_delta: float) -> void:
	if _restore_queue.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var pieces := 0
	while not _restore_queue.is_empty() and Time.get_ticks_usec() - t0 < RESTORE_BUDGET_USEC \
			and pieces < RESTORE_PIECES_PER_FRAME:
		var m: Variant = _restore_queue.pop_front()
		if is_instance_valid(m) and (m as Node).is_inside_tree():
			pieces += (m as GAMSShatterableMesh3D).get_restorable_fragments().size() + 1
			(m as GAMSShatterableMesh3D).restore()


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity += get_gravity() * delta
	elif Input.is_key_pressed(KEY_SPACE):
		velocity.y = jump_velocity

	var input := Vector2(
			float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A)),
			float(Input.is_key_pressed(KEY_S)) - float(Input.is_key_pressed(KEY_W)))
	var dir := (transform.basis * Vector3(input.x, 0.0, input.y)).normalized()
	velocity.x = dir.x * move_speed
	velocity.z = dir.z * move_speed
	move_and_slide()

	if _cut_pending:
		_cut_pending = false
		_cut()

	_carry(delta)
	_cooldown -= delta
	if _cooldown <= 0.0 and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
			and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_cooldown = fire_cooldown
		if _held != null:
			_throw_held()
		else:
			_shoot()


func _throw_grenade() -> void:
	var g: RigidBody3D = GRENADE.instantiate()
	get_tree().current_scene.add_child(g)
	g.global_transform = _muzzle.global_transform
	g.add_collision_exception_with(self)
	g.linear_velocity = -_muzzle.global_basis.z * 14.0 + Vector3.UP * 3.0


func _shoot() -> void:
	var p: RigidBody3D = PROJECTILE.instantiate()
	p.explosive = _explosive_ammo # (before _ready: it adds the impact source)
	get_tree().current_scene.add_child(p)
	p.global_transform = _muzzle.global_transform
	p.add_collision_exception_with(self)
	p.strength = heavy_bullet_strength if _heavy_ammo else bullet_strength
	p.style = AMMO_STYLES[_ammo_style]
	if _heavy_ammo:
		p.scale = Vector3.ONE * 1.6
	p.linear_velocity = -_muzzle.global_basis.z * projectile_speed


#region Carrying

## T: picks up the loose body in front or drops it.
func _grab_or_drop() -> void:
	if _held != null:
		_release_held()
		return
	var cam: Camera3D = $Head/Camera3D
	var q := PhysicsRayQueryParameters3D.create(cam.global_position, cam.global_position - cam.global_basis.z * 3.0)
	q.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	var rb := hit.get("collider") as RigidBody3D
	if rb == null:
		return
	if max_lift_mass > 0.0 and rb.mass > max_lift_mass:
		_show_carry_info("Too heavy to lift: %.0f kg (you can lift %.0f kg)" % [rb.mass, max_lift_mass])
		return
	if rb.freeze:
		if rb.freeze_mode == RigidBody3D.FREEZE_MODE_KINEMATIC and rb.collision_layer == 0:
			return # flying home (restore)
		rb.freeze = false
	_held = rb
	_held.add_collision_exception_with(self)
	# Carried: its weight is on the player, not on what it hovers over.
	_held.set_meta(&"ms_carried", true)
	set_meta(&"ms_mass", body_mass + rb.mass)
	_show_carry_info("Carrying %.0f kg (T drops, left click throws)" % rb.mass)


func _carry(_delta: float) -> void:
	if _held == null:
		return
	if not is_instance_valid(_held) or not _held.is_inside_tree():
		_held = null
		set_meta(&"ms_mass", body_mass)
		return
	var cam: Camera3D = $Head/Camera3D
	var target := cam.global_position - cam.global_basis.z * 1.8
	# Heavy things follow slowly.
	var heavy := max_lift_mass if max_lift_mass > 0.0 else 400.0
	var pull := lerpf(14.0, 3.0, clampf(_held.mass / heavy, 0.0, 1.0))
	_held.linear_velocity = (target - _held.global_position) * pull
	_held.angular_velocity *= 0.8


func _throw_held() -> void:
	var rb := _held
	_release_held()
	# Same push for everything: heavy bodies fly less far.
	var speed := clampf(450.0 / maxf(rb.mass, 1.0), 2.0, 12.0)
	rb.linear_velocity = -($Head/Camera3D as Camera3D).global_basis.z * speed


func _show_carry_info(text: String) -> void:
	var label := get_tree().current_scene.get_node_or_null("HUD/CarryInfo") as Label
	if label != null:
		label.text = text
		label.modulate.a = 1.0
		var tw := label.create_tween()
		tw.tween_interval(2.5)
		tw.tween_property(label, "modulate:a", 0.0, 0.5)


func _release_held() -> void:
	if is_instance_valid(_held):
		_held.remove_collision_exception_with(self)
		_held.remove_meta(&"ms_carried")
	_held = null
	set_meta(&"ms_mass", body_mass)
	_show_carry_info("")

#endregion


#region Sword

func _build_sword() -> void:
	var cam: Camera3D = $Head/Camera3D
	_sword_roll = Node3D.new()
	_sword_roll.name = "SwordRoll"
	cam.add_child(_sword_roll)
	_sword_swing = Node3D.new()
	_sword_swing.name = "SwordSwing"
	_sword_swing.rotation.y = 0.55
	_sword_roll.add_child(_sword_swing)

	var steel := StandardMaterial3D.new()
	steel.albedo_color = Color(0.82, 0.85, 0.9)
	steel.metallic = 0.9
	steel.roughness = 0.2
	var leather := StandardMaterial3D.new()
	leather.albedo_color = Color(0.25, 0.15, 0.08)
	var parts := [
		# [size, position, material]
		[Vector3(0.05, 0.012, 0.95), Vector3(0.28, -0.22, -0.95), steel],  # blade
		[Vector3(0.22, 0.03, 0.04), Vector3(0.28, -0.22, -0.46), steel],   # guard
		[Vector3(0.035, 0.035, 0.2), Vector3(0.28, -0.22, -0.34), leather], # grip
	]
	for part in parts:
		var mi := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = part[0]
		box.material = part[2]
		mi.mesh = box
		mi.position = part[1]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_sword_swing.add_child(mi)


func _update_sword_info() -> void:
	var label := get_tree().current_scene.get_node_or_null("HUD/StatusPanel/Lines/SwordInfo") as Label
	if label != null:
		label.text = "Sword sharpness %.0f (cuts cut resistance up to %.0f), %s, push %.0f m/s%s    Ammo: %s, strength %.0f, style %s" % [
				blade_sharpness, blade_sharpness, "carves %.2f m deep" % carve_depth if _carve else "cuts through", slash_push, ", parts stay" if cut_parts_rest else "",
				"explosive" if _explosive_ammo else ("heavy" if _heavy_ammo else "normal"), heavy_bullet_strength if _heavy_ammo else bullet_strength,
				String(AMMO_STYLES[_ammo_style]) if AMMO_STYLES[_ammo_style] != &"" else "mesh default"]


func _set_slash_angle(a: float) -> void:
	_slash_angle = wrapf(a, -PI, PI)
	_sword_roll.rotation.z = _slash_angle


## Swings the sword and cuts everything shatterable in its sweep.
func _slash() -> void:
	if _slashing:
		return
	_slashing = true
	var tween := create_tween()
	tween.tween_property(_sword_swing, "rotation:y", -0.9, slash_duration).set_trans(Tween.TRANS_QUAD)
	tween.tween_property(_sword_swing, "rotation:y", 0.55, 0.2)
	tween.finished.connect(func() -> void: _slashing = false)
	# Physics queries are only reliable inside the physics step.
	_cut_pending = true


func _cut() -> void:
	var cam: Camera3D = $Head/Camera3D
	var cb := cam.global_basis
	var forward := -cb.z
	# The blade sweeps in the plane spanned by the view direction and the
	# (tilted) swing direction; that plane is the cut.
	var tilt := Basis(Vector3.BACK, _slash_angle)
	var normal := (cb * (tilt * Vector3.UP)).normalized()
	var sweep := (cb * (tilt * Vector3.RIGHT)).normalized()
	var plane := Plane(normal, cam.global_position)

	var shape := BoxShape3D.new()
	shape.size = Vector3(sword_width, 0.05, sword_reach)
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(Basis(sweep, normal, -forward), cam.global_position + forward * sword_reach * 0.5)
	query.exclude = [get_rid()]
	var hits := get_world_3d().direct_space_state.intersect_shape(query, 64)
	var done := {}
	for hit in hits:
		var target := GAMSShatterableMesh3D.find_from_collider(hit["collider"])
		if target == null or done.has(target):
			continue
		done[target] = true
		# The blade swings from right to left: push loose parts that way.
		# Too dull for this material? Then it's a blow, not a cut.
		var point := plane.project(target.global_position)
		if _carve:
			# Where the blade enters: along the view, on this target.
			var ray := PhysicsRayQueryParameters3D.create(cam.global_position, cam.global_position + forward * sword_reach)
			ray.exclude = [get_rid()]
			var rh := get_world_3d().direct_space_state.intersect_ray(ray)
			if rh.is_empty() or GAMSShatterableMesh3D.find_from_collider(rh["collider"]) != target:
				continue
			target.strike(plane, rh["position"], blade_sharpness, -sweep * slash_push, blunt_damage,
					forward, carve_depth, minf(sword_width, 0.8), carve_width)
			continue
		target.strike(plane, point, blade_sharpness, -sweep * slash_push, blunt_damage,
				Vector3.ZERO, INF, 1.0, 0.03, cut_parts_rest)

#endregion
