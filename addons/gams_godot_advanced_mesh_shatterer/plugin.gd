@tool
extends EditorPlugin
## Editor entry point. The node types register themselves via class_name.
## With a GAMSShatterableMesh3D selected, a toolbar in the 3D view lets you paint
## weak points and rebar regions onto the mesh (click on its surface), erase
## them again, and show or hide them.

enum Tool { NONE, WEAK_POINT, REBAR, ANCHOR, STRENGTH, ERASE }

var _toolbar: HBoxContainer
var _buttons := {}
var _show_button: CheckBox
var _tool := Tool.NONE
var _target: GAMSShatterableMesh3D
var _inspector: EditorInspectorPlugin


func _enter_tree() -> void:
	_inspector = preload("res://addons/gams_godot_advanced_mesh_shatterer/editor/profile_inspector.gd").new()
	_inspector.undo = get_undo_redo()
	add_inspector_plugin(_inspector)
	_toolbar = HBoxContainer.new()
	var title := Label.new()
	title.text = "Mesh Shatterer:"
	_toolbar.add_child(title)
	for spec in [[Tool.WEAK_POINT, "Paint Weak Points", "Click on the mesh to add a weak point"],
			[Tool.REBAR, "Paint Rebar", "Click on the mesh to add a region with steel rods"],
			[Tool.STRENGTH, "Paint Strength", "Click on the mesh to make pieces and links there weaker or stronger (factor: strength_paint_factor; orange = weaker, blue = stronger)"],
			[Tool.ANCHOR, "Paint Anchor", "Click on the mesh where it is fixed (wall, ceiling, ground): parts that still touch an anchor stay when it is cut or broken"],
			[Tool.ERASE, "Erase", "Click on a weak point, rebar or anchor region to remove it"]]:
		var b := Button.new()
		b.text = spec[1]
		b.tooltip_text = spec[2]
		b.toggle_mode = true
		b.flat = true
		b.toggled.connect(_on_tool_toggled.bind(spec[0]))
		_toolbar.add_child(b)
		_buttons[spec[0]] = b
	_show_button = CheckBox.new()
	_show_button.text = "Show weak points / rebar / anchors"
	_show_button.button_pressed = true
	_show_button.toggled.connect(_on_show_toggled)
	_toolbar.add_child(_show_button)
	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, _toolbar)
	_toolbar.hide()


func _exit_tree() -> void:
	if _inspector != null:
		remove_inspector_plugin(_inspector)
		_inspector = null
	if _toolbar != null:
		remove_control_from_container(CONTAINER_SPATIAL_EDITOR_MENU, _toolbar)
		_toolbar.queue_free()
		_toolbar = null


func _handles(object: Object) -> bool:
	return object is GAMSShatterableMesh3D


func _edit(object: Object) -> void:
	_target = object as GAMSShatterableMesh3D


func _make_visible(visible: bool) -> void:
	if _toolbar != null:
		_toolbar.visible = visible
	if not visible:
		_set_tool(Tool.NONE)


func _on_tool_toggled(pressed: bool, tool: Tool) -> void:
	_set_tool(tool if pressed else (Tool.NONE if _tool == tool else _tool))


func _set_tool(tool: Tool) -> void:
	_tool = tool
	for t in _buttons:
		(_buttons[t] as Button).set_pressed_no_signal(t == tool)


func _on_show_toggled(on: bool) -> void:
	GAMSShatterWeakPoint.show_in_editor = on
	GAMSShatterableMesh3D.show_rebar_in_editor = on
	var root := get_editor_interface().get_edited_scene_root()
	if root == null:
		return
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is GAMSShatterWeakPoint:
			(n as GAMSShatterWeakPoint).refresh_gizmo()
		elif n is GAMSShatterableMesh3D:
			(n as GAMSShatterableMesh3D).update_editor_rebar_preview()
		stack.append_array(n.get_children())


func _forward_3d_gui_input(camera: Camera3D, event: InputEvent) -> int:
	if _tool == Tool.NONE or _target == null or not is_instance_valid(_target):
		return AFTER_GUI_INPUT_PASS
	var mb := event as InputEventMouseButton
	if mb == null or mb.button_index != MOUSE_BUTTON_LEFT or not mb.pressed:
		return AFTER_GUI_INPUT_PASS
	var hit := _pick(camera, mb.position)
	if hit == Vector3.INF:
		return AFTER_GUI_INPUT_PASS
	match _tool:
		Tool.WEAK_POINT:
			_add_weak_point(hit)
		Tool.REBAR:
			_add_rebar_region(hit)
		Tool.ANCHOR:
			_add_anchor_region(hit)
		Tool.STRENGTH:
			_add_strength_region(hit)
		Tool.ERASE:
			_erase_at(hit)
	return AFTER_GUI_INPUT_STOP


## Point on the target mesh under the mouse, in the mesh's local space.
func _pick(camera: Camera3D, pos: Vector2) -> Vector3:
	if _target.mesh == null:
		return Vector3.INF
	var inv := _target.global_transform.affine_inverse()
	var o := inv * camera.project_ray_origin(pos)
	var d := (inv.basis * camera.project_ray_normal(pos)).normalized()
	var faces := _target.mesh.get_faces()
	var best := INF
	var found := Vector3.INF
	for i in range(0, faces.size(), 3):
		var r: Variant = Geometry3D.ray_intersects_triangle(o, d, faces[i], faces[i + 1], faces[i + 2])
		if r != null:
			var dist := o.distance_to(r)
			if dist < best:
				best = dist
				found = r
	return found


func _add_weak_point(local: Vector3) -> void:
	var wp := GAMSShatterWeakPoint.new()
	wp.name = "WeakPoint"
	wp.position = local
	var ur := get_undo_redo()
	ur.create_action("Paint Weak Point")
	ur.add_do_method(self, &"_attach_node", _target, wp)
	ur.add_do_reference(wp)
	ur.add_undo_method(_target, &"remove_child", wp)
	ur.commit_action()


func _attach_node(parent: Node, node: Node) -> void:
	parent.add_child(node, true)
	node.owner = get_editor_interface().get_edited_scene_root()


func _add_rebar_region(local: Vector3) -> void:
	var size := Vector3.ONE * _target.rebar_paint_size
	var regions: Array[AABB] = _target.rebar_regions.duplicate()
	regions.append(AABB(local - size * 0.5, size))
	var ur := get_undo_redo()
	ur.create_action("Paint Rebar Region")
	ur.add_do_property(_target, &"rebar", true)
	ur.add_undo_property(_target, &"rebar", _target.rebar)
	ur.add_do_property(_target, &"rebar_regions", regions)
	ur.add_undo_property(_target, &"rebar_regions", _target.rebar_regions)
	ur.commit_action()


func _add_anchor_region(local: Vector3) -> void:
	var size := Vector3.ONE * _target.anchor_paint_size
	var regions: Array[AABB] = _target.anchor_regions.duplicate()
	regions.append(AABB(local - size * 0.5, size))
	var ur := get_undo_redo()
	ur.create_action("Paint Anchor Region")
	if _target.anchor_mode == GAMSShatterableMesh3D.AnchorMode.ANCHOR_GROUND:
		ur.add_do_property(_target, &"anchor_mode", GAMSShatterableMesh3D.AnchorMode.ANCHOR_REGIONS)
		ur.add_undo_property(_target, &"anchor_mode", _target.anchor_mode)
	ur.add_do_property(_target, &"anchor_regions", regions)
	ur.add_undo_property(_target, &"anchor_regions", _target.anchor_regions)
	ur.commit_action()


func _add_strength_region(local: Vector3) -> void:
	var size := Vector3.ONE * _target.strength_paint_size
	var regions: Array[AABB] = _target.strength_regions.duplicate()
	regions.append(AABB(local - size * 0.5, size))
	var factors := _target.strength_factors.duplicate()
	factors.resize(regions.size() - 1)
	factors.append(_target.strength_paint_factor)
	var ur := get_undo_redo()
	ur.create_action("Paint Strength Region")
	ur.add_do_property(_target, &"strength_regions", regions)
	ur.add_undo_property(_target, &"strength_regions", _target.strength_regions)
	ur.add_do_property(_target, &"strength_factors", factors)
	ur.add_undo_property(_target, &"strength_factors", _target.strength_factors)
	ur.commit_action()


func _erase_at(local: Vector3) -> void:
	var ur := get_undo_redo()
	# A weak point under the click?
	for c in _target.get_children():
		if c is GAMSShatterWeakPoint and (c as GAMSShatterWeakPoint).position.distance_to(local) <= (c as GAMSShatterWeakPoint).radius:
			ur.create_action("Erase Weak Point")
			ur.add_do_method(_target, &"remove_child", c)
			ur.add_undo_method(self, &"_attach_node", _target, c)
			ur.add_undo_reference(c)
			ur.commit_action()
			return
	# A strength region containing the point?
	var sregions: Array[AABB] = _target.strength_regions.duplicate()
	for i in sregions.size():
		if sregions[i].has_point(local):
			var sfac := _target.strength_factors.duplicate()
			sregions.remove_at(i)
			if i < sfac.size():
				sfac.remove_at(i)
			ur.create_action("Erase Strength Region")
			ur.add_do_property(_target, &"strength_regions", sregions)
			ur.add_undo_property(_target, &"strength_regions", _target.strength_regions)
			ur.add_do_property(_target, &"strength_factors", sfac)
			ur.add_undo_property(_target, &"strength_factors", _target.strength_factors)
			ur.commit_action()
			return
	# An anchor region containing the point?
	var anchors: Array[AABB] = _target.anchor_regions.duplicate()
	for i in anchors.size():
		if anchors[i].has_point(local):
			anchors.remove_at(i)
			ur.create_action("Erase Anchor Region")
			ur.add_do_property(_target, &"anchor_regions", anchors)
			ur.add_undo_property(_target, &"anchor_regions", _target.anchor_regions)
			ur.commit_action()
			return
	# Otherwise a rebar region containing the point.
	var regions: Array[AABB] = _target.rebar_regions.duplicate()
	for i in regions.size():
		if regions[i].has_point(local):
			regions.remove_at(i)
			ur.create_action("Erase Rebar Region")
			ur.add_do_property(_target, &"rebar_regions", regions)
			ur.add_undo_property(_target, &"rebar_regions", _target.rebar_regions)
			ur.commit_action()
			return
