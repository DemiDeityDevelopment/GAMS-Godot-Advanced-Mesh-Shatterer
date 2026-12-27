@tool
@icon("res://addons/gams_godot_advanced_mesh_shatterer/icons/shatterable_mesh_3d.svg")
class_name GAMSShatterMorph
extends Node
## Restoring turns the debris into a different object: put this node as a
## child of a restorable [GAMSShatterableMesh3D] and fill [member shapes] (for
## example a cube and a sphere). When the mesh is broken and restored (or
## rewound), every piece flies back while it changes its shape into a piece
## of the next shape, and they join into that object. Break it again and the
## next restore gives the shape after that (the list repeats).
##
## The next shape is broken into as many pieces as there is debris, and each
## piece gets the part of the new shape that lies where it belonged in the old
## one, so nothing flies across. Without debris (only cracks, cuts) the normal
## restore runs.

## The shapes in order. Empty first entry = the mesh's own shape.
@export var shapes: Array[Mesh] = []
## Seconds the morph takes (0 = the mesh's restore_duration).
@export var duration := 0.0
## How high the pieces rise on their way (metres).
@export var arc_height := 0.6
## Restore the normal way when the mesh is restored with duration 0 (G in the
## editor's save/load, tests): the shape doesn't change then.
@export var instant_restore_keeps_shape := true

## Emitted when the new shape is complete.
signal morphed(shape_index: int)

var _mesh: GAMSShatterableMesh3D
var _index := 0
var _running := false
# The next shape is broken in the background right after the mesh breaks.
var _task := -1
var _task_cells: Array[GAMSShatterGeometry] = []
var _task_prepared: Dictionary = {} # the pieces' mesh arrays, also built there
var _task_target: Mesh
static var _geom_cache := {} # Mesh -> GAMSShatterGeometry


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	_mesh = get_parent() as GAMSShatterableMesh3D
	if _mesh == null:
		push_warning("GAMSShatterMorph must be a child of a GAMSShatterableMesh3D.")
		return
	if shapes.is_empty() or shapes[0] == null:
		if shapes.is_empty():
			shapes.append(_mesh.mesh)
		else:
			shapes[0] = _mesh.mesh
	var at := shapes.find(_mesh.mesh)
	_index = at if at >= 0 else 0
	_mesh.restore_override = _on_restore
	_mesh.shattered.connect(func(_f: Array) -> void: _prepare.call_deferred())


func _exit_tree() -> void:
	_wait_task()


func _wait_task() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _get_configuration_warnings() -> PackedStringArray:
	var out := PackedStringArray()
	if not (get_parent() is GAMSShatterableMesh3D):
		out.append("GAMSShatterMorph must be a child of a GAMSShatterableMesh3D (with restorable on).")
	if shapes.size() < 2:
		out.append("Add at least two shapes (the first can stay empty: the mesh's own one).")
	return out


## Index in [member shapes] of the current shape.
func get_shape_index() -> int:
	return _index


## True while pieces are on their way.
func is_morphing() -> bool:
	return _running


func _on_restore(restore_duration: float) -> bool:
	if _running or shapes.size() < 2:
		return _running
	if restore_duration <= 0.0 and instant_restore_keeps_shape:
		return false
	var items := _mesh.get_restorable_fragments()
	if items.is_empty() or not _mesh.is_shattered():
		return false # nothing loose: normal restore
	var next := (_index + 1) % shapes.size()
	var target: Mesh = shapes[next]
	if target == null:
		return false
	_run(items, next, target, duration if duration > 0.0 else maxf(restore_duration, 0.3))
	return true


# --- The morph ----------------------------------------------------------------

func _run(items: Array, next: int, target: Mesh, time: float) -> void:
	_running = true
	_mesh._restoring = true
	var frame := _mesh._root_frame()
	var scl := _mesh.global_transform.basis.get_scale()
	var scale_basis := Basis.from_scale(scl)
	# 1. Where each piece belonged, moved into the new shape (same relative
	# spot); the new shape broken around those points (done in the background
	# right after the break, see _prepare).
	var seeds := _seeds(items, target)
	_wait_task()
	var data: GAMSFractureData
	if _task_target == target and not _task_prepared.is_empty():
		data = GAMSFractureData.from_prepared(target, _task_prepared)
	else:
		var cells := _task_cells if _task_target == target and not _task_cells.is_empty() \
				else GAMSFractureData.cells_from_seeds(_target_geom(target), seeds, _mesh.interior_uv_scale)
		data = GAMSFractureData.from_cells(target, cells)
	_task_cells = []
	_task_prepared = {}
	_task_target = null
	var pair := _pair(seeds, data)

	# 2. Each piece gets a blend shape towards its new part.
	var bodies: Array[RigidBody3D] = []
	var starts: Array[Transform3D] = []
	var ends: Array[Transform3D] = []
	var visuals: Array[MeshInstance3D] = []
	var pending: Array = [] # [MeshInstance3D, target part]: blend shapes still to build
	var fades := {} # original material -> [copy, from, to]
	var to_mat := target.surface_get_material(0) as BaseMaterial3D if target.get_surface_count() > 0 else null
	var rot := Basis(_mesh.global_transform.basis.get_rotation_quaternion())
	var interior: Material = _mesh.interior_material
	for k in items.size():
		var body := items[k][0] as RigidBody3D
		body.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		body.freeze = true
		body.collision_layer = 0
		body.collision_mask = 0
		for c in body.get_children():
			if c is Joint3D or c.name == "NavObstacle":
				c.queue_free()
		var mi := body.get_node_or_null("Mesh") as MeshInstance3D
		var j: int = pair[k]
		var end: Transform3D
		if j >= 0:
			end = Transform3D(rot, _mesh.global_transform * data.offsets[j])
			if mi != null and mi.mesh != null:
				pending.append([mi, data.meshes[j]])
		else:
			# No part left for this piece: it shrinks away at the centre.
			end = Transform3D(rot, frame.origin)
		if mi != null and mi.mesh != null:
			# Outer faces fade to the colour of the new shape.
			for sidx in mi.mesh.get_surface_count():
				var mat := mi.get_active_material(sidx) as BaseMaterial3D
				if mat == null or mat == interior or to_mat == null:
					continue
				if not fades.has(mat):
					var dup := mat.duplicate() as BaseMaterial3D
					fades[mat] = [dup, mat, to_mat]
				mi.set_surface_override_material(sidx, fades[mat][0])
		bodies.append(body)
		starts.append(body.global_transform)
		ends.append(end)
		visuals.append(mi)

	# Parts of the new shape without a piece (debris that was removed) grow in.
	var extra: Array = [] # [MeshInstance3D, end transform]
	var used := {}
	for j in pair:
		used[j] = true
	for j in data.get_fragment_count():
		if used.has(j):
			continue
		var mi := MeshInstance3D.new()
		mi.mesh = data.meshes[j]
		var smap: PackedInt32Array = data.surface_maps[j]
		for s in smap.size():
			mi.set_surface_override_material(s, interior if smap[s] < 0 else target.surface_get_material(smap[s]))
		_mesh.get_tree().current_scene.add_child(mi)
		var end := Transform3D(rot * scale_basis, _mesh.global_transform * data.offsets[j])
		mi.global_transform = Transform3D(end.basis.scaled(Vector3.ONE * 0.001), end.origin)
		extra.append([mi, end])

	# 3. Fly, turn and change shape at the same time.
	var lift := Vector3.UP * arc_height
	var step := func(t: float) -> void:
		# A few blend shapes per frame (the shape change starts at 10 %).
		for n in 2:
			if pending.is_empty():
				break
			var pm: Array = pending.pop_back()
			_give_blend_shape(pm[0], pm[1])
		var e := ease(t, -2.2)
		var w := smoothstep(0.1, 0.9, t)
		for fd: Array in fades.values():
			var dup := fd[0] as BaseMaterial3D
			var a := fd[1] as BaseMaterial3D
			var b := fd[2] as BaseMaterial3D
			dup.albedo_color = a.albedo_color.lerp(b.albedo_color, w)
			dup.metallic = lerpf(a.metallic, b.metallic, w)
			dup.roughness = lerpf(a.roughness, b.roughness, w)
		for k in bodies.size():
			var b := bodies[k]
			if not is_instance_valid(b):
				continue
			var xf := starts[k].interpolate_with(ends[k], e)
			xf.origin += lift * sin(e * PI)
			if pair[k] < 0:
				xf.basis = xf.basis.scaled(Vector3.ONE * maxf(0.001, 1.0 - w))
			b.global_transform = xf
			var mi := visuals[k]
			if mi != null and is_instance_valid(mi) and mi.mesh is ArrayMesh and (mi.mesh as ArrayMesh).get_blend_shape_count() > 0:
				mi.set_blend_shape_value(0, w)
		for ex: Array in extra:
			var m := ex[0] as MeshInstance3D
			if is_instance_valid(m):
				var xf: Transform3D = ex[1]
				m.global_transform = Transform3D(xf.basis.scaled(Vector3.ONE * maxf(0.001, w)), xf.origin)
	var tween := _mesh.create_tween()
	tween.tween_method(step, 0.0, 1.0, time)
	tween.finished.connect(func() -> void:
		for b in bodies:
			if is_instance_valid(b):
				b.queue_free()
		for ex: Array in extra:
			if is_instance_valid(ex[0]):
				(ex[0] as Node).queue_free()
		_index = next
		_mesh.replace_mesh(target)
		_running = false
		morphed.emit(_index))


## Breaks the next shape in the background while the debris lies around.
func _prepare() -> void:
	if _running or shapes.size() < 2 or not _mesh.is_shattered():
		return
	_wait_task()
	var target: Mesh = shapes[(_index + 1) % shapes.size()]
	var items := _mesh.get_restorable_fragments()
	if target == null or items.is_empty():
		return
	var geom := _target_geom(target)
	var seeds := _seeds(items, target)
	var uv := _mesh.interior_uv_scale
	_task_target = target
	_task_cells = []
	_task_prepared = {}
	# The new shape broken and its pieces' mesh arrays built (repaired,
	# tangents) in the background: restoring then only makes the meshes.
	_task = WorkerThreadPool.add_task(func() -> void:
		var cells := GAMSFractureData.cells_from_seeds(geom, seeds, uv)
		_task_cells = cells
		_task_prepared = GAMSFractureData.prepare_cells(cells))


func _target_geom(target: Mesh) -> GAMSShatterGeometry:
	if not _geom_cache.has(target):
		_geom_cache[target] = GAMSShatterGeometry.from_mesh(target)
	return _geom_cache[target]


## Where each piece belonged in the old shape, at the same relative spot in
## [param target] (a little inwards, so corners land inside round shapes).
func _seeds(items: Array, target: Mesh) -> PackedVector3Array:
	var inv_scale := Basis.from_scale(Vector3.ONE / _mesh.global_transform.basis.get_scale())
	var src_box := _mesh._source_mesh().get_aabb()
	var tgt_box := _target_geom(target).get_aabb()
	var seeds := PackedVector3Array()
	for it: Array in items:
		var local: Vector3 = inv_scale * (it[1] as Transform3D).origin
		var rel := (local - src_box.get_center()) / src_box.size.max(Vector3.ONE * 1e-4)
		seeds.append(tgt_box.get_center() + rel * tgt_box.size * 0.85)
	return seeds


func _give_blend_shape(mi: MeshInstance3D, part: Mesh) -> void:
	if not is_instance_valid(mi) or mi.mesh == null:
		return
	var morph_mesh := _blend_mesh(mi.mesh, part)
	if morph_mesh == null:
		return
	var mats: Array = []
	for s in mi.mesh.get_surface_count():
		mats.append(mi.get_active_material(s))
	mi.mesh = morph_mesh
	for s in mats.size():
		mi.set_surface_override_material(s, mats[s])


## For every seed the index of the part it gets (-1 = none), nearest first.
func _pair(seeds: PackedVector3Array, data: GAMSFractureData) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(seeds.size())
	out.fill(-1)
	var pairs: Array = []
	for i in seeds.size():
		for j in data.get_fragment_count():
			pairs.append([seeds[i].distance_squared_to(data.offsets[j]), i, j])
	pairs.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var taken := {}
	for p: Array in pairs:
		if out[p[1]] >= 0 or taken.has(p[2]):
			continue
		out[p[1]] = p[2]
		taken[p[2]] = true
	return out


## A copy of [param from] with one blend shape that moves every vertex onto
## the surface of [param to] (both centred on their piece).
func _blend_mesh(from: Mesh, to: Mesh) -> ArrayMesh:
	# Points on the new part's surface (corners, edge middles, face middles).
	var pts := PackedVector3Array()
	var nrm := PackedVector3Array()
	for s in to.get_surface_count():
		var arr := to.surface_get_arrays(s)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var vn: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var count := idx.size() if not idx.is_empty() else v.size()
		for t in range(0, count - 2, 3):
			var ia := idx[t] if not idx.is_empty() else t
			var ib := idx[t + 1] if not idx.is_empty() else t + 1
			var ic := idx[t + 2] if not idx.is_empty() else t + 2
			var a := v[ia]
			var b := v[ib]
			var c := v[ic]
			var n := Vector3.UP
			if vn.size() == v.size():
				n = (vn[ia] + vn[ib] + vn[ic]).normalized()
			# Corners and the face middle, each with the surface normal.
			for p in [a, b, c, (a + b + c) / 3.0]:
				pts.append(p)
				nrm.append(n)
	if pts.is_empty():
		return null
	var from_box := from.get_aabb()
	var to_box := to.get_aabb()
	# Grid over the points, so each lookup checks only nearby ones.
	var cell := maxf(to_box.get_longest_axis_size() / 8.0, 1e-4)
	var grid := {}
	for p in pts.size():
		var key := Vector3i(((pts[p] - to_box.position) / cell).floor())
		var bucket: Array = grid.get(key, [])
		if bucket.is_empty():
			grid[key] = bucket
		bucket.append(p)
	var k := to_box.size / from_box.size.max(Vector3.ONE * 1e-4) # size match
	var out := ArrayMesh.new()
	out.add_blend_shape(&"morph")
	out.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_NORMALIZED
	for s in from.get_surface_count():
		var arr := from.surface_get_arrays(s)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var bv := PackedVector3Array()
		var bn := PackedVector3Array()
		bv.resize(v.size())
		bn.resize(v.size())
		for i in v.size():
			var q := (v[i] - from_box.get_center()) * k + to_box.get_center()
			var best := _nearest(q, pts, grid, to_box, cell)
			bv[i] = pts[best]
			bn[i] = nrm[best]
		var shape := []
		shape.resize(Mesh.ARRAY_MAX)
		shape[Mesh.ARRAY_VERTEX] = bv
		shape[Mesh.ARRAY_NORMAL] = bn
		if arr[Mesh.ARRAY_TANGENT] != null:
			shape[Mesh.ARRAY_TANGENT] = arr[Mesh.ARRAY_TANGENT]
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [shape])
	return out


## Index of the point in [param pts] nearest to [param q] (grid search).
static func _nearest(q: Vector3, pts: PackedVector3Array, grid: Dictionary, box: AABB, cell: float) -> int:
	var c := Vector3i(((q - box.position) / cell).floor())
	var best := -1
	var best_d := INF
	# Rings of cells around q; one more ring after the first hit is enough.
	for ring in 12:
		for dx in range(-ring, ring + 1):
			for dy in range(-ring, ring + 1):
				for dz in range(-ring, ring + 1):
					if maxi(absi(dx), maxi(absi(dy), absi(dz))) != ring:
						continue
					var bucket: Variant = grid.get(c + Vector3i(dx, dy, dz))
					if bucket == null:
						continue
					for p: int in bucket:
						var d := pts[p].distance_squared_to(q)
						if d < best_d:
							best_d = d
							best = p
		if best >= 0 and sqrt(best_d) <= ring * cell:
			return best
	if best >= 0:
		return best
	# Far outside the grid: plain search.
	for p in pts.size():
		var d := pts[p].distance_squared_to(q)
		if d < best_d:
			best_d = d
			best = p
	return best
