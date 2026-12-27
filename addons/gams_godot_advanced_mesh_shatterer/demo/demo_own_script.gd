@tool
extends MeshInstance3D
## Demo: a mesh with a script of its own (as in your game) that is made
## breakable by a GAMSShatterable child, without changing this script or the
## node. The script keeps working: it counts how often its mesh broke and
## shows it, and takes a new colour every time the mesh is whole again.

var broken := 0
var _label: Label3D


func _enter_tree() -> void:
	if mesh == null:
		var box := BoxMesh.new()
		box.size = Vector3(0.9, 0.9, 0.9)
		mesh = box
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.2, 0.55, 0.9)
		set_surface_override_material(0, mat)


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	_label = Label3D.new()
	_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label.font_size = 32
	_label.position = Vector3(0, 0.9, 0)
	add_child(_label)
	_show()
	var gams := get_node_or_null("GAMSShatterable") as GAMSShatterable
	if gams != null:
		gams.shattered.connect(func(_pieces: Array[RigidBody3D]) -> void:
			broken += 1
			_show())
		gams.restored.connect(func() -> void:
			# The game's own script changes the look; the breakable part follows
			# the next time it breaks (it takes the look when it breaks).
			var mat := get_surface_override_material(0) as StandardMaterial3D
			if mat != null:
				mat.albedo_color = Color.from_hsv(randf(), 0.6, 0.9)
				gams.set_surface_override_material(0, mat))


func _show() -> void:
	_label.text = "own script: broken %d times" % broken
