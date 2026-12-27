@tool
extends EditorInspectorPlugin
## With a profile linked, a GAMSShatterableMesh3D only shows the settings it
## overrides; everything else comes from the profile and is hidden. This panel
## (in place of the raw profile_overrides list) lists the overrides, adds new
## ones ("Override a setting...") and gives them back to the profile.

var undo: EditorUndoRedoManager


func _can_handle(object: Object) -> bool:
	return object is GAMSShatterableMesh3D


func _parse_property(object: Object, _type: Variant.Type, name: String, _hint: PropertyHint,
		_hint_string: String, _usage: int, _wide: bool) -> bool:
	if name != "profile_overrides":
		return false
	var mesh := object as GAMSShatterableMesh3D
	if mesh.profile != null:
		add_custom_control(_panel(mesh))
	return true


func _panel(mesh: GAMSShatterableMesh3D) -> Control:
	var box := VBoxContainer.new()
	var covered := _covered(mesh)
	var info := Label.new()
	info.text = "%d settings come from the profile (hidden). Overridden here: %d" % [
			covered.size() - mesh.profile_overrides.size(), mesh.profile_overrides.size()]
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(info)
	var row := HBoxContainer.new()
	var add := Button.new()
	add.text = "Override a setting..."
	add.tooltip_text = "Pick a setting this mesh keeps its own value for (the profile no longer changes it)"
	add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add.pressed.connect(_pick.bind(mesh, add))
	row.add_child(add)
	var show := CheckBox.new()
	show.text = "Show all"
	show.tooltip_text = "Also show the settings that come from the profile (read-only)"
	show.button_pressed = GAMSShatterableMesh3D.inspector_shows_profile_values
	show.toggled.connect(func(on: bool) -> void:
		GAMSShatterableMesh3D.inspector_shows_profile_values = on
		mesh.notify_property_list_changed())
	row.add_child(show)
	box.add_child(row)
	var labels := _labels(mesh)
	for name in mesh.profile_overrides:
		var line := HBoxContainer.new()
		var l := Label.new()
		l.text = labels.get(name, name)
		l.tooltip_text = name
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		l.clip_text = true
		line.add_child(l)
		var back := Button.new()
		back.text = "Use profile"
		back.tooltip_text = "Drop this override: the value comes from the profile again"
		back.pressed.connect(_set_overrides.bind(mesh, _without(mesh.profile_overrides, name), name))
		line.add_child(back)
		box.add_child(line)
	return box


## Names the profile sets (script settings and, with mesh, the node's own).
func _covered(mesh: GAMSShatterableMesh3D) -> Array[String]:
	var out: Array[String] = []
	for prop in mesh.get_property_list():
		var usage: int = prop["usage"]
		if usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_CATEGORY):
			continue
		var name := String(prop["name"])
		if mesh.profile.covers(StringName(name)) and not out.has(name):
			out.append(name)
	return out


## Setting name -> "Group > Setting" as the inspector shows it.
func _labels(mesh: GAMSShatterableMesh3D) -> Dictionary:
	var out := {}
	var group := ""
	var prefix := ""
	for prop in mesh.get_property_list():
		var usage: int = prop["usage"]
		if usage & PROPERTY_USAGE_CATEGORY:
			group = ""
			prefix = ""
			continue
		if usage & PROPERTY_USAGE_GROUP:
			group = String(prop["name"])
			prefix = String(prop["hint_string"])
			continue
		var name := String(prop["name"])
		var short := name.trim_prefix(prefix) if prefix != "" else name
		out[name] = (group + " > " if group != "" else "") + short.capitalize()
	return out


func _pick(mesh: GAMSShatterableMesh3D, anchor: Control) -> void:
	var dialog := AcceptDialog.new()
	dialog.title = "Override a setting"
	dialog.ok_button_text = "Override"
	var box := VBoxContainer.new()
	var filter := LineEdit.new()
	filter.placeholder_text = "Filter..."
	filter.clear_button_enabled = true
	box.add_child(filter)
	var list := ItemList.new()
	list.custom_minimum_size = Vector2(420, 360)
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(list)
	dialog.add_child(box)
	var labels := _labels(mesh)
	var names := _covered(mesh).filter(func(n: String) -> bool: return not mesh.profile_overrides.has(n))
	var fill := func(text: String) -> void:
		list.clear()
		for n: String in names:
			var label: String = labels.get(n, n)
			if text == "" or label.to_lower().contains(text.to_lower()) or n.contains(text.to_lower()):
				list.add_item(label)
				list.set_item_metadata(list.item_count - 1, n)
				list.set_item_tooltip(list.item_count - 1, n)
	fill.call("")
	filter.text_changed.connect(fill)
	var choose := func() -> void:
		var sel := list.get_selected_items()
		if not sel.is_empty():
			var n: String = list.get_item_metadata(sel[0])
			var next := mesh.profile_overrides.duplicate()
			next.append(n)
			_set_overrides(mesh, next, n)
		dialog.queue_free()
	dialog.confirmed.connect(choose)
	list.item_activated.connect(func(_i: int) -> void:
		choose.call()
		dialog.hide())
	dialog.canceled.connect(dialog.queue_free)
	anchor.add_child(dialog)
	dialog.popup_centered()
	filter.grab_focus()


func _without(list: PackedStringArray, name: String) -> PackedStringArray:
	var out := list.duplicate()
	out.remove_at(out.find(name))
	return out


## Changes the overrides with undo. Dropping one takes the profile's value back.
func _set_overrides(mesh: GAMSShatterableMesh3D, next: PackedStringArray, name: String) -> void:
	var before := mesh.profile_overrides.duplicate()
	var old_value: Variant = mesh.get(name)
	var dropping := next.size() < before.size()
	if undo == null:
		mesh.profile_overrides = next
		if dropping:
			mesh.profile.apply_to(mesh, mesh.profile_overrides)
		return
	undo.create_action("Override %s" % name if not dropping else "Use profile for %s" % name, UndoRedo.MERGE_DISABLE, mesh)
	undo.add_do_property(mesh, &"profile_overrides", next)
	if dropping:
		undo.add_do_method(mesh.profile, &"apply_to", mesh, next)
		undo.add_undo_property(mesh, &"profile_overrides", before)
		undo.add_undo_property(mesh, StringName(name), old_value)
	else:
		undo.add_undo_property(mesh, &"profile_overrides", before)
		undo.add_undo_method(mesh.profile, &"apply_to", mesh, before)
	undo.commit_action()
