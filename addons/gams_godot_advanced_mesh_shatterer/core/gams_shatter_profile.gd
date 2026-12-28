@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterProfile
extends Resource
## All settings of a [GAMSShatterableMesh3D] in one file, to build the same thing
## again elsewhere: save a mesh you like with "Save as Profile", then drag the
## file into another mesh's [member GAMSShatterableMesh3D.profile]. While linked,
## the mesh follows the profile (edit the file and all of them change).
## Settings listed in the mesh's [member GAMSShatterableMesh3D.profile_overrides]
## keep the mesh's own value. Things that belong to one place only (home
## position, navigation region, saved state, bake, painted rebar regions,
## the preset picker) are never part of a profile.
##
## In the inspector a profile shows the same settings and groups as the mesh.
## Only values that differ from the defaults are written to the file.

## Also contains the mesh and its materials (an exact copy of the object).
@export var includes_mesh := true:
	set(value):
		includes_mesh = value
		notify_property_list_changed()

## Settings that never go into a profile.
const EXCLUDED := [&"profile", &"profile_overrides", &"preset", &"fracture_data", &"state_resource",
		&"load_state_on_ready", &"navigation_region", &"home_position", &"home_rotation", &"rebar_regions",
		&"anchor_regions", &"strength_regions", &"strength_factors", &"show_all_settings",
		&"script"]
## Node settings (not from the script) that a profile with mesh carries.
const NODE_PROPERTIES := [&"mesh", &"material_override", &"cast_shadow"]
const MESH_SCRIPT := "res://addons/gams_godot_advanced_mesh_shatterer/nodes/gams_shatterable_mesh_3d.gd"

## Setting name -> value (only the ones that differ from the default).
var _values := {}

static var _script_props: Array[Dictionary] = []
static var _defaults := {}


## A profile with every current setting of [param node].
static func capture(node: Node, with_mesh := true) -> GAMSShatterProfile:
	var p := GAMSShatterProfile.new()
	p.includes_mesh = with_mesh
	for name in property_names(node):
		p.set(name, node.get(name))
	if with_mesh:
		for name in NODE_PROPERTIES:
			p.set(name, node.get(name))
		var overrides: Array[Material] = []
		if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
			for s in (node as MeshInstance3D).mesh.get_surface_count():
				overrides.append((node as MeshInstance3D).get_surface_override_material(s))
		p.set(&"surface_overrides", overrides)
	return p


## The script settings of [param node] a profile can hold.
static func property_names(node: Object) -> Array[StringName]:
	var out: Array[StringName] = []
	for prop in node.get_property_list():
		var usage: int = prop["usage"]
		if not (usage & PROPERTY_USAGE_SCRIPT_VARIABLE) or not (usage & PROPERTY_USAGE_STORAGE):
			continue
		var name: StringName = prop["name"]
		if EXCLUDED.has(name) or String(name).begins_with("_"):
			continue
		out.append(name)
	return out


## True if the profile sets [param name] (and so a linked mesh doesn't store it).
func covers(name: StringName) -> bool:
	if not includes_mesh and (NODE_PROPERTIES.has(name) or name == &"surface_overrides"):
		return false
	return _defaults_ready() and (_defaults.has(name) or NODE_PROPERTIES.has(name) or name == &"surface_overrides")


## The value the profile gives [param name].
func get_value(name: StringName) -> Variant:
	if _values.has(name):
		return _values[name]
	_defaults_ready()
	return _default_of(name)


## Copies the values onto [param node], except the names in [param skip].
func apply_to(node: Object, skip: PackedStringArray = PackedStringArray()) -> void:
	if not _defaults_ready():
		return
	for name: StringName in _defaults:
		if skip.has(String(name)) or not (name in node):
			continue
		node.set(name, _copy(get_value(name)))
	if not includes_mesh:
		return
	for name in NODE_PROPERTIES:
		if not skip.has(String(name)):
			node.set(name, get_value(name))
	if not skip.has("surface_overrides") and node is MeshInstance3D:
		var mi := node as MeshInstance3D
		var list: Array = _values.get(&"surface_overrides", [])
		if mi.mesh != null:
			for s in mi.mesh.get_surface_count():
				mi.set_surface_override_material(s, list[s] if s < list.size() else null)


# --- Inspector: the same settings and groups as the mesh --------------------

func _get_property_list() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _defaults_ready():
		return out
	_refresh_if_changed()
	for p in _script_props:
		var d := p.duplicate()
		if int(d["usage"]) & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			out.append(d)
			continue
		d["usage"] = _usage(d["name"])
		out.append(d)
	# Values of settings the mesh script doesn't have (any more): keep them.
	for k: StringName in _values:
		if not _defaults.has(k) and not NODE_PROPERTIES.has(k) and k != &"surface_overrides":
			out.append({name = String(k), type = typeof(_values[k]), usage = PROPERTY_USAGE_STORAGE})
	if includes_mesh:
		out.append({name = "Mesh", type = TYPE_NIL, usage = PROPERTY_USAGE_GROUP, hint_string = ""})
		out.append({name = "mesh", type = TYPE_OBJECT, hint = PROPERTY_HINT_RESOURCE_TYPE,
				hint_string = "Mesh", usage = _usage(&"mesh")})
		out.append({name = "material_override", type = TYPE_OBJECT, hint = PROPERTY_HINT_RESOURCE_TYPE,
				hint_string = "BaseMaterial3D,ShaderMaterial", usage = _usage(&"material_override")})
		out.append({name = "cast_shadow", type = TYPE_INT, hint = PROPERTY_HINT_ENUM,
				hint_string = "Off,On,Double-Sided,Shadows Only", usage = _usage(&"cast_shadow")})
		out.append({name = "surface_overrides", type = TYPE_ARRAY, hint = PROPERTY_HINT_ARRAY_TYPE,
				hint_string = "Material", usage = _usage(&"surface_overrides")})
	return out


# Only values that differ from the default are stored in the file.
func _usage(name: StringName) -> int:
	return PROPERTY_USAGE_DEFAULT if _values.has(name) else PROPERTY_USAGE_EDITOR


func _get(name: StringName) -> Variant:
	if not _defaults_ready():
		return null
	if _values.has(name) and not _defaults.has(name) and not NODE_PROPERTIES.has(name):
		return _values[name]
	if _defaults.has(name) or NODE_PROPERTIES.has(name) or name == &"surface_overrides":
		if name == &"cast_shadow" and not _values.has(name):
			return GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if name == &"surface_overrides" and not _values.has(name):
			return []
		return get_value(name)
	return null


func _set(name: StringName, value: Variant) -> bool:
	if not _defaults_ready():
		return false
	if name == &"includes_mesh" or name == &"script" or String(name).begins_with("resource_") or name == &"metadata":
		return false
	if not (_defaults.has(name) or NODE_PROPERTIES.has(name) or name == &"surface_overrides"):
		# A setting the cached list doesn't know yet (the mesh script got new
		# settings while the editor was open): read the script again. Never
		# drop the value, or saving the file would lose it.
		_refresh_defaults()
		if not _defaults.has(name):
			_values[name] = _copy(value)
			return true
	var def: Variant = _default_of(name)
	if name == &"surface_overrides" and value is Array and (value as Array).all(func(m: Variant) -> bool: return m == null):
		value = def
	if _equal(value, def):
		_values.erase(name)
	else:
		_values[name] = _copy(value)
	notify_property_list_changed()
	emit_changed()
	return true


func _property_can_revert(name: StringName) -> bool:
	return _values.has(name)


func _property_get_revert(name: StringName) -> Variant:
	return _default_of(name)


func _default_of(name: StringName) -> Variant:
	if name == &"cast_shadow":
		return GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if name == &"surface_overrides":
		return []
	return _defaults.get(name)


static var _source_count := -1


static func _refresh_defaults() -> void:
	_script_props = []
	_defaults = {}
	_defaults_ready()


## Reads the mesh script's settings again when it changed (edited while the
## editor runs).
static func _refresh_if_changed() -> void:
	var script: Script = load(MESH_SCRIPT)
	if script != null and script.get_script_property_list().size() != _source_count:
		_refresh_defaults()


static func _defaults_ready() -> bool:
	if not _script_props.is_empty():
		return true
	var script: Script = load(MESH_SCRIPT)
	if script == null:
		return false
	var props: Array[Dictionary] = []
	var all := script.get_script_property_list()
	_source_count = all.size()
	for p in all:
		var usage: int = p["usage"]
		var name: StringName = p["name"]
		if usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			props.append(p)
			continue
		if usage & PROPERTY_USAGE_CATEGORY or not (usage & PROPERTY_USAGE_STORAGE):
			continue
		if EXCLUDED.has(name) or String(name).begins_with("_"):
			continue
		props.append(p)
		_defaults[name] = script.get_property_default_value(name)
	# Drop groups that are left empty.
	for i in range(props.size() - 1, -1, -1):
		var usage: int = props[i]["usage"]
		if usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			# A group ends at the next group; a subgroup also at the next subgroup.
			var ends := PROPERTY_USAGE_GROUP if usage & PROPERTY_USAGE_GROUP \
					else PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
			if i + 1 >= props.size() or int(props[i + 1]["usage"]) & ends:
				props.remove_at(i)
	_script_props = props
	return true


static func _equal(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return (a == null and b == null) or (a is Array and b is Array and a.is_empty() and b.is_empty())
	if a is Array or a is Dictionary or a is Object:
		return a == b if not (a is Array or a is Dictionary) else var_to_str(a) == var_to_str(b) and _same_refs(a, b)
	return a == b


static func _same_refs(a: Variant, b: Variant) -> bool:
	# var_to_str shows objects only by id; compare resource elements directly.
	if a is Array:
		for i in a.size():
			if a[i] is Object and a[i] != b[i]:
				return false
	return true


static func _copy(v: Variant) -> Variant:
	if v is Array or v is Dictionary:
		return v.duplicate()
	return v
