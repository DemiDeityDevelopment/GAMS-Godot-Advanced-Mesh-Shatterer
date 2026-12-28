class_name GAMSShatterOutlineView
extends Node3D
## Runtime debug view: the outlines of all pieces a mesh breaks into (through
## everything). Before the break where each piece sits in the mesh, after it
## on the piece itself.
##
## Green: still in place. Red: has left the mesh. Pieces that are about to
## leave (crack_hold_time) turn from green to red in the time before they go.
## Turned on with [method GAMSShatterableMesh3D.set_outline_view] for meshes
## with [member GAMSShatterableMesh3D.debug_fracture_outlines].

const COLOR_HELD := Color(0.3, 1.0, 0.4)
const COLOR_GONE := Color(1.0, 0.2, 0.15)

## Outline lines per mesh resource (feature edges only, no triangle diagonals).
static var _edge_cache := {}

var _owner_mesh: GAMSShatterableMesh3D
var _state: Array = []
# [MeshInstance3D, StandardMaterial3D, body instance id (0 = not broken yet),
#  the piece's mesh node id (its outline follows it)]
var _pieces: Array = []


func _init(mesh: GAMSShatterableMesh3D = null) -> void:
	name = "GAMSShatterOutlineView"
	_owner_mesh = mesh


func _process(_delta: float) -> void:
	var m := _owner_mesh
	if m == null or not is_instance_valid(m):
		queue_free()
		return
	var state := [m.is_shattered(), m._restore_items.size(), m.mesh]
	if state != _state:
		_state = state
		_rebuild()
	if m.is_shattered():
		global_transform = m._root_frame()
	else:
		global_transform = m.global_transform
	visible = m.is_visible_in_tree() or m.is_shattered()
	var now := Time.get_ticks_msec()
	var fade := _fade_time()
	var inv := global_transform.affine_inverse()
	for p: Array in _pieces:
		var mat := p[1] as StandardMaterial3D
		var id: int = p[2]
		var src := instance_from_id(p[3]) as Node3D if p[3] != 0 else null
		if src != null and src.is_inside_tree():
			(p[0] as Node3D).transform = inv * src.global_transform
		if id == 0:
			mat.albedo_color = COLOR_HELD
			continue
		var at: int = m._release_at.get(id, 0)
		var left := (at - now) / 1000.0
		mat.albedo_color = COLOR_GONE if left <= 0.0 else COLOR_HELD.lerp(COLOR_GONE, clampf(1.0 - left / fade, 0.0, 1.0))


# How long a piece takes to turn red before it leaves: a few release steps.
func _fade_time() -> float:
	var n := maxi(1, _pieces.size())
	return clampf(_owner_mesh.crack_hold_time / n * 4.0, 0.25, 1.5)


func _rebuild() -> void:
	for p: Array in _pieces:
		(p[0] as Node).queue_free()
	_pieces.clear()
	var m := _owner_mesh
	if m.is_shattered():
		# Each loose piece at its home spot in the whole mesh.
		for item: Array in m._restore_items:
			if not is_instance_valid(item[0]):
				continue
			var body := item[0] as Node3D
			var mi := body.get_node_or_null("Mesh") as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			if mi is GAMSShatterableMesh3D and (mi as GAMSShatterableMesh3D).debug_fracture_outlines:
				continue # a part that breaks again (a cut half) shows its own pieces
			_add(mi.mesh, (item[1] as Transform3D) * mi.transform, body.get_instance_id(), mi.get_instance_id())
		return
	var data := m._get_data(Vector3.INF)
	if data == null:
		return
	for i in data.get_fragment_count():
		_add(data.meshes[i], Transform3D(Basis(), data.offsets[i]), 0)


func _add(mesh: Mesh, xf: Transform3D, id: int, source := 0) -> void:
	var lines := outline_lines(mesh)
	if lines.is_empty():
		return
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = lines
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arr)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.no_depth_test = true
	mat.render_priority = 10
	mat.albedo_color = COLOR_HELD
	var mi := MeshInstance3D.new()
	mi.mesh = am
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.transform = xf
	add_child(mi)
	_pieces.append([mi, mat, id, source])


## The edges of [param mesh] where faces meet at an angle (or open edges),
## as line pairs.
static func outline_lines(mesh: Mesh) -> PackedVector3Array:
	if _edge_cache.has(mesh):
		return _edge_cache[mesh]
	var q := 1.0 / maxf(mesh.get_aabb().size.length() * 1e-4, 1e-6)
	var edges := {} # key -> [a, b, normals]
	for s in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays := mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		if idx.is_empty():
			idx.resize(v.size())
			for i in v.size():
				idx[i] = i
		for t in range(0, idx.size() - 2, 3):
			var p := [v[idx[t]], v[idx[t + 1]], v[idx[t + 2]]]
			var n := ((p[1] - p[0]) as Vector3).cross(p[2] - p[0])
			if n.length_squared() < 1e-20:
				continue
			n = n.normalized()
			for e in 3:
				var a: Vector3 = p[e]
				var b: Vector3 = p[(e + 1) % 3]
				var ka := Vector3i((a * q).round())
				var kb := Vector3i((b * q).round())
				var key := [ka, kb] if str(ka) < str(kb) else [kb, ka]
				if not edges.has(key):
					edges[key] = [a, b, []]
				(edges[key][2] as Array).append(n)
	var out := PackedVector3Array()
	for ed: Array in edges.values():
		var ns: Array = ed[2]
		var keep := ns.size() < 2
		for i in range(1, ns.size()):
			if (ns[0] as Vector3).dot(ns[i]) < 0.995:
				keep = true
				break
		if keep:
			out.append(ed[0])
			out.append(ed[1])
	_edge_cache[mesh] = out
	return out
