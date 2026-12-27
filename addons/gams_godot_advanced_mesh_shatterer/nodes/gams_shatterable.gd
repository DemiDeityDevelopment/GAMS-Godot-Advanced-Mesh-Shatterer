@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterable
extends GAMSShatterableMesh3D
## Makes an existing [MeshInstance3D] breakable without changing it: add this
## node as a child of your mesh. Your mesh keeps its own script, name and
## place in the scene tree; this node takes its shape and materials, stands
## in for it while it is whole and breaks in its place. Every setting of
## [GAMSShatterableMesh3D] works the same here (or link a [GAMSShatterProfile]).
##
## [b]Collision:[/b] with [constant GAMSShatterableMesh3D.BODY_STATIC] this
## node makes its own collision (remove any collision you gave the mesh
## yourself). For a mesh that moves, put your mesh under your own
## [RigidBody3D] and use [constant GAMSShatterableMesh3D.BODY_RIGID]: your
## body keeps its shapes and script; when the mesh breaks, the body stops
## colliding and is frozen, [method restore] gives it back.
##
## Your mesh is only hidden while this node stands in for it (its
## [member Node3D.visible] isn't touched): hiding your mesh hides this too.

var _user_mesh: MeshInstance3D
var _user_body_state := {}


func _enter_tree() -> void:
	_user_mesh = get_parent() as MeshInstance3D
	if _user_mesh == null or _user_mesh is GAMSShatterableMesh3D:
		_user_mesh = null
		return
	# Right on the user's mesh; its shape and look.
	transform = Transform3D.IDENTITY
	mesh = _user_mesh.mesh
	if _user_mesh.mesh != null:
		for s in _user_mesh.mesh.get_surface_count():
			var mat := _user_mesh.get_surface_override_material(s)
			if mat != null:
				set_surface_override_material(s, mat)
	if _user_mesh.material_override != null:
		material_override = _user_mesh.material_override
	layers = _user_mesh.layers
	cast_shadow = _user_mesh.cast_shadow
	if Engine.is_editor_hint():
		# In the editor the user's mesh is shown (no double drawing).
		RenderingServer.instance_set_visible.call_deferred(get_instance(), false)
	else:
		_hide_user_mesh.call_deferred()


func _hide_user_mesh() -> void:
	if is_instance_valid(_user_mesh) and _user_mesh.get_instance().is_valid():
		RenderingServer.instance_set_visible(_user_mesh.get_instance(), false)


## The mesh this node stands in for (null if its parent isn't a MeshInstance3D).
func get_user_mesh() -> MeshInstance3D:
	return _user_mesh


func _user_rigid_body() -> RigidBody3D:
	if _user_mesh == null:
		return super()
	var n := get_parent()
	while n != null:
		if n is RigidBody3D:
			return n as RigidBody3D
		if n == get_tree().current_scene or n == get_tree().root:
			break
		n = n.get_parent()
	return null


func _setup_rigid_body() -> void:
	if _user_mesh == null:
		super()
		return
	# This node must not move the user's mesh into a body of its own: without
	# the user's RigidBody3D it stays where it is.
	push_warning("GAMSShatterable on '%s': Body Mode Rigid needs a RigidBody3D above the mesh; it stays static." % [get_parent().name])
	body_mode = BodyMode.BODY_STATIC
	_setup_static_body()


func _set_intact_enabled(enabled: bool) -> void:
	super(enabled)
	if Engine.is_editor_hint() or _user_mesh == null:
		return
	# The user's body stands in for the whole mesh: no collision, frozen,
	# while it is broken.
	var body := _rigid_body if _rigid_body != null and is_instance_valid(_rigid_body) and not _owns_rigid_body else null
	if body == null:
		return
	if not enabled:
		if _user_body_state.is_empty():
			_user_body_state = {"layer": body.collision_layer, "mask": body.collision_mask, "freeze": body.freeze}
		body.collision_layer = 0
		body.collision_mask = 0
		body.set_deferred(&"freeze", true)
	elif not _user_body_state.is_empty():
		body.collision_layer = _user_body_state["layer"]
		body.collision_mask = _user_body_state["mask"]
		body.set_deferred(&"freeze", _user_body_state["freeze"])
		_user_body_state = {}


func _validate_property(property: Dictionary) -> void:
	super(property)
	# The shape comes from the parent mesh: not stored, not edited here.
	if property["name"] == "mesh":
		property["usage"] = int(property["usage"]) & ~PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_READ_ONLY


func _get_configuration_warnings() -> PackedStringArray:
	if not (get_parent() is MeshInstance3D) or get_parent() is GAMSShatterableMesh3D:
		return PackedStringArray(["Add GAMSShatterable as a child of the MeshInstance3D that should break."])
	var w := super()
	if body_mode == BodyMode.BODY_RIGID and is_inside_tree() and _user_rigid_body() == null:
		w.append("Body Mode Rigid: put the mesh under a RigidBody3D (yours keeps its shapes and script).")
	return w
