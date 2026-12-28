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
##
## Convex pieces (the pieces of a convex mesh, like a box or a sphere) change
## exactly into their part: smooth all the way and exactly that part at the
## end. The blends are worked out in the background when the restore starts
## (a short moment before the pieces move). Other pieces get a close blend and
## take their exact part when the change is done.

## The shapes in order. Empty first entry = the mesh's own shape.
@export var shapes: Array[Mesh] = []
## Seconds the morph takes (0 = the mesh's restore_duration).
@export var duration := 0.0
## How high the pieces rise on their way (metres).
@export var arc_height := 0.6
## When the pieces change into their part of the new shape (turned as the
## piece is turned, as if it had carried that part along all the time).
enum MorphWhen {
	## On the way home: changing shape and flying at the same time.
	MORPH_WHILE_FLYING,
	## When the restore starts: first the change where the pieces lie, then
	## the flight home ([member morph_time] + flight).
	MORPH_BEFORE_FLYING,
	## After the flight: the pieces fly home in their old shape and change
	## there, the old shape turning into the new one (flight + [member morph_time]).
	MORPH_AFTER_FLYING,
	## Right after the break: the debris changes while it flies and lies
	## around (its collision too); the restore then only flies it home.
	MORPH_ON_BREAK,
}

## When the shape change happens, see [enum MorphWhen].
@export var morph_when := MorphWhen.MORPH_WHILE_FLYING
## Seconds the shape change takes (not with
## [constant MORPH_WHILE_FLYING]: there it lasts the flight).
@export_range(0.05, 10.0, 0.05, "or_greater") var morph_time := 0.8
## [constant MORPH_ON_BREAK]: seconds after the break before the change starts.
@export_range(0.0, 10.0, 0.05, "or_greater") var break_morph_delay := 0.3
## Restore the normal way when the mesh is restored with duration 0 (G in the
## editor's save/load, tests): the shape doesn't change then.
@export var instant_restore_keeps_shape := true

## Emitted when the new shape is complete.
signal morphed(shape_index: int)

var _mesh: GAMSShatterableMesh3D
var _index := 0
var _running := false
var _tween: Tween
# The next shape is broken in the background right after the mesh breaks.
var _task := -1
var _task_cells: Array[GAMSShatterGeometry] = []
var _task_prepared: Dictionary = {} # the pieces' mesh arrays, also built there
var _task_target: Mesh
# MorphWhen.MORPH_ON_BREAK: the new shape's pieces, which debris body got which, and
# whether the change is done.
var _break_data: GAMSFractureData
var _break_target: Mesh
var _break_parts := {} # RigidBody3D -> part index
var _break_tween: Tween
var _break_finish := Callable() # completes the change at once
static var _geom_cache := {} # Mesh -> GAMSShatterGeometry
const SAMPLES := 4 # surface points per triangle edge for the blend shapes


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


## Calls off a morph under way (a saved state was loaded): the pieces stay
## where they are and the next restore starts again from there.
func cancel() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_tween = null
	_running = false
	_drop_break_morph()


func _on_restore(restore_duration: float) -> bool:
	if _running or shapes.size() < 2:
		return _running
	if restore_duration <= 0.0 and instant_restore_keeps_shape:
		_drop_break_morph()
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
	var on_break := _break_data != null and _break_target == target
	if on_break and _break_finish.is_valid():
		_break_finish.call() # restored before the change was done: done now
	if _break_tween != null and _break_tween.is_valid():
		_break_tween.kill()
	_wait_task()
	var data: GAMSFractureData
	if on_break:
		data = _break_data
	elif _task_target == target and not _task_prepared.is_empty():
		data = GAMSFractureData.from_prepared(target, _task_prepared)
	else:
		var cells := _task_cells if _task_target == target and not _task_cells.is_empty() \
				else GAMSFractureData.cells_from_seeds(_target_geom(target), seeds, _mesh.interior_uv_scale)
		data = GAMSFractureData.from_cells(target, cells)
	_task_cells = []
	_task_prepared = {}
	_task_target = null
	var pair := _pair(seeds, data)
	if on_break:
		# The pieces already are their parts.
		for k in items.size():
			pair[k] = _break_parts.get(items[k][0], -1)
		_break_data = null
		_break_parts = {}

	# 2. Each piece gets a blend shape towards its new part.
	var bodies: Array[RigidBody3D] = []
	var starts: Array[Transform3D] = []
	var ends: Array[Transform3D] = []
	var visuals: Array[MeshInstance3D] = []
	var swapped := {} # piece index -> true once it shows its exact new part
	var exact := {} # piece index -> true if its blend ends exactly in its part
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
			if mi != null and mi.mesh != null and not on_break:
				var part_mats := []
				var smap: PackedInt32Array = data.surface_maps[j]
				for sidx in smap.size():
					part_mats.append(interior if smap[sidx] < 0 else target.surface_get_material(smap[sidx]))
				pending.append([mi, data.meshes[j], part_mats, k])
		else:
			# No part left for this piece: it shrinks away at the centre.
			end = Transform3D(rot, frame.origin)
		if mi != null and mi.mesh != null and not on_break:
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
		var host: Node = _mesh.get_tree().current_scene if _mesh.get_tree().current_scene != null else _mesh.get_tree().root
		host.add_child(mi)
		var end := Transform3D(rot * scale_basis, _mesh.global_transform * data.offsets[j])
		mi.global_transform = Transform3D(end.basis.scaled(Vector3.ONE * 0.001), end.origin)
		extra.append([mi, end])

	# 3. Fly, turn and change shape at the same time.
	var lift := Vector3.UP * arc_height
	var mode: MorphWhen = MorphWhen.MORPH_WHILE_FLYING if on_break else morph_when
	var flight := time
	var change := 0.0 if on_break or mode == MorphWhen.MORPH_WHILE_FLYING else morph_time
	var total := flight + change
	var fresh := {} # meshes given this frame (their blend weight works from the next)
	var step := func(sec: float) -> void:
		fresh.clear()
		# Pieces whose exact blend failed (not convex): an approximate one,
		# a few per frame.
		for n in 2:
			if pending.is_empty():
				break
			var pm: Array = pending.pop_back()
			fresh[pm[0]] = true
			_give_blend_shape(pm[0], pm[1], pm[2])
		var t := sec / flight
		var e := ease(clampf(t, 0.0, 1.0), -2.2)
		var w := 1.0 if on_break else smoothstep(0.1, 0.9, t)
		var hover := 0.0
		if mode == MorphWhen.MORPH_BEFORE_FLYING:
			# First the shape (where the piece lies, lifted a little off the
			# ground), then the flight.
			w = smoothstep(0.0, change, sec)
			e = ease(clampf((sec - change) / flight, 0.0, 1.0), -2.2)
			hover = 0.15 * w * (1.0 - e)
		elif mode == MorphWhen.MORPH_AFTER_FLYING:
			# First home, then the shape.
			w = smoothstep(flight, total, sec)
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
			xf.origin += lift * sin(e * PI) + Vector3.UP * hover
			if pair[k] < 0:
				xf.basis = xf.basis.scaled(Vector3.ONE * maxf(0.001, 1.0 - w))
			b.global_transform = xf
			var mi := visuals[k]
			if mi == null or not is_instance_valid(mi) or swapped.has(k):
				continue
			if w >= 0.999 and pair[k] >= 0 and not exact.has(k):
				# The change is done: show the exact part of the new shape (the
				# blend only comes close), so the pieces join into exactly
				# that shape.
				swapped[k] = true
				var j: int = pair[k]
				mi.mesh = data.meshes[j]
				var smap: PackedInt32Array = data.surface_maps[j]
				for sidx in smap.size():
					mi.set_surface_override_material(sidx, interior if smap[sidx] < 0 else target.surface_get_material(smap[sidx]))
			elif not fresh.has(mi) and mi.mesh is ArrayMesh and (mi.mesh as ArrayMesh).get_blend_shape_count() > 0:
				mi.set_blend_shape_value(0, w)
		for ex: Array in extra:
			var m := ex[0] as MeshInstance3D
			if is_instance_valid(m):
				var xf: Transform3D = ex[1]
				m.global_transform = Transform3D(xf.basis.scaled(Vector3.ONE * maxf(0.001, w)), xf.origin)
	# Exact blends (every piece ends exactly in its part) are worked out in
	# the background, all pieces at once; the morph starts when they are done.
	var jobs: Array = []
	for pm: Array in pending:
		var mi := pm[0] as MeshInstance3D
		jobs.append([_surface_arrays(mi.mesh), _surface_arrays(pm[1])])
	var results: Array = []
	results.resize(jobs.size())
	# (A group task without elements never reports completion.)
	var task := -1 if jobs.is_empty() else WorkerThreadPool.add_group_task(func(i: int) -> void:
		results[i] = GAMSShatterMorph._exact_blend_arrays(jobs[i][0], jobs[i][1]), jobs.size())
	var tween := _mesh.create_tween()
	_tween = tween
	tween.pause()
	tween.tween_method(step, 0.0, total, total)
	_start_when_ready(task, results, pending, exact, tween)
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


## Waits for the exact blends (background), gives them to the pieces and
## starts the morph.
func _start_when_ready(task: int, results: Array, pending: Array, exact: Dictionary, tween: Tween) -> void:
	if task >= 0:
		while not WorkerThreadPool.is_group_task_completed(task):
			await get_tree().process_frame
		WorkerThreadPool.wait_for_group_task_completion(task)
	if not tween.is_valid():
		return # called off meanwhile (cancel)
	var left: Array = []
	for i in pending.size():
		var pm: Array = pending[i]
		if _apply_exact(pm[0], results[i], pm[2]):
			exact[pm[3]] = true
		else:
			left.append(pm)
	pending.assign(left)
	await get_tree().process_frame # the new meshes take blend weights from the next frame
	if tween.is_valid():
		tween.play()


## Breaks the next shape in the background while the debris lies around.
func _prepare() -> void:
	_drop_break_morph()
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
	if morph_when == MorphWhen.MORPH_ON_BREAK:
		_morph_debris(target, items, seeds)


func _drop_break_morph() -> void:
	if _break_tween != null and _break_tween.is_valid():
		_break_tween.kill()
	_break_tween = null
	_break_data = null
	_break_parts = {}
	_break_finish = Callable()


## MorphWhen.MORPH_ON_BREAK: once the new shape is broken, every piece of debris
## changes into its part where it is (still a physics body; its collision
## changes too). The restore then only flies them home.
func _morph_debris(target: Mesh, items: Array, seeds: PackedVector3Array) -> void:
	for it: Array in items:
		var mi := (it[0] as Node).get_node_or_null("Mesh")
		if not (mi is MeshInstance3D) or (mi is GAMSShatterableMesh3D and (mi as GAMSShatterableMesh3D).shatterable):
			return # pieces that break again keep their shape until the restore
	var task := _task
	while task == _task and _task >= 0 and not WorkerThreadPool.is_task_completed(_task):
		await get_tree().process_frame
	if task != _task or _running or not _mesh.is_shattered():
		return
	_wait_task()
	if _task_prepared.is_empty():
		return
	var data := GAMSFractureData.from_prepared(target, _task_prepared)
	_task_cells = []
	_task_prepared = {}
	_task_target = null
	var pair := _pair(seeds, data)
	var interior: Material = _mesh.interior_material
	var to_mat := target.surface_get_material(0) as BaseMaterial3D if target.get_surface_count() > 0 else null
	var jobs: Array = []
	var pieces: Array = [] # [body, MeshInstance3D, part, part materials]
	_break_data = data
	_break_target = target
	_break_parts = {}
	for k in items.size():
		var body := items[k][0] as RigidBody3D
		var j: int = pair[k]
		if j < 0 or not is_instance_valid(body):
			continue
		_break_parts[body] = j
		var mi := body.get_node("Mesh") as MeshInstance3D
		var mats := []
		var smap: PackedInt32Array = data.surface_maps[j]
		for sidx in smap.size():
			mats.append(interior if smap[sidx] < 0 else target.surface_get_material(smap[sidx]))
		pieces.append([body, mi, j, mats])
		jobs.append([_surface_arrays(mi.mesh), _surface_arrays(data.meshes[j])])
	var results: Array = []
	results.resize(jobs.size())
	var group := WorkerThreadPool.add_group_task(func(i: int) -> void:
		results[i] = GAMSShatterMorph._exact_blend_arrays(jobs[i][0], jobs[i][1]), jobs.size())
	while not WorkerThreadPool.is_group_task_completed(group):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_group_task_completion(group)
	if _break_data != data:
		return # restored (or broken again) meanwhile
	if break_morph_delay > 0.0:
		await get_tree().create_timer(break_morph_delay).timeout
		if _break_data != data:
			return
	var fades := {}
	var blended: Array = [] # MeshInstance3D with a blend shape
	for i in pieces.size():
		var pc: Array = pieces[i]
		var mi := pc[1] as MeshInstance3D
		if not is_instance_valid(mi):
			continue
		for sidx in mi.mesh.get_surface_count():
			var mat := mi.get_active_material(sidx) as BaseMaterial3D
			if mat == null or mat == interior or to_mat == null:
				continue
			if not fades.has(mat):
				fades[mat] = [mat.duplicate() as BaseMaterial3D, mat, to_mat]
			mi.set_surface_override_material(sidx, fades[mat][0])
		if _apply_exact(mi, results[i], pc[3]):
			blended.append(mi)
		else:
			_give_blend_shape(mi, data.meshes[pc[2]], pc[3])
			blended.append(mi)
	await get_tree().process_frame
	# At the end every piece shows exactly its part and collides as it.
	var finish := func() -> void:
		_break_finish = Callable()
		for pc: Array in pieces:
			var body := pc[0] as RigidBody3D
			var mi := pc[1] as MeshInstance3D
			if not is_instance_valid(body) or not is_instance_valid(mi):
				continue
			var part: Mesh = data.meshes[pc[2]]
			mi.mesh = part
			for sidx in (pc[3] as Array).size():
				mi.set_surface_override_material(sidx, pc[3][sidx])
			for c in body.get_children():
				if c is CollisionShape3D:
					(c as CollisionShape3D).shape = part.create_convex_shape()
					break
	_break_finish = finish
	var tween := _mesh.create_tween()
	_break_tween = tween
	tween.tween_method(func(w: float) -> void:
		for fd: Array in fades.values():
			var dup := fd[0] as BaseMaterial3D
			dup.albedo_color = (fd[1] as BaseMaterial3D).albedo_color.lerp((fd[2] as BaseMaterial3D).albedo_color, w)
			dup.metallic = lerpf((fd[1] as BaseMaterial3D).metallic, (fd[2] as BaseMaterial3D).metallic, w)
			dup.roughness = lerpf((fd[1] as BaseMaterial3D).roughness, (fd[2] as BaseMaterial3D).roughness, w)
		for mi: MeshInstance3D in blended:
			if is_instance_valid(mi) and mi.mesh is ArrayMesh and (mi.mesh as ArrayMesh).get_blend_shape_count() > 0:
				mi.set_blend_shape_value(0, smoothstep(0.0, 1.0, w)), 0.0, 1.0, morph_time)
	tween.finished.connect(func() -> void:
		if _break_finish == finish:
			finish.call())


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


## Gives the piece a blend shape into [param part]. Returns true if the
## blend is exact (it ends in exactly that part, nothing to swap).
func _give_blend_shape(mi: MeshInstance3D, part: Mesh, part_materials: Array = []) -> bool:
	if not is_instance_valid(mi) or mi.mesh == null:
		return false
	var morph_mesh := _blend_mesh(mi.mesh, part)
	if morph_mesh == null:
		return false
	var mats: Array = []
	for s in mi.mesh.get_surface_count():
		mats.append(mi.get_active_material(s))
	mi.mesh = morph_mesh
	for s in mats.size():
		mi.set_surface_override_material(s, mats[s])
	return false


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
			# Points spread over the whole triangle (corners, edges, inside),
			# each with the surface normal, so the piece lands on the real
			# surface of its new part and not only on a few spots of it.
			for i in SAMPLES + 1:
				for j in SAMPLES + 1 - i:
					pts.append(a + (b - a) * (float(i) / SAMPLES) + (c - a) * (float(j) / SAMPLES))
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


# --- Exact morph between two convex pieces --------------------------------------
# The in-between shape is (1 - t) * A + t * B (a Minkowski blend): convex at
# every moment, exactly piece A at t = 0 and exactly part B at t = 1. Its
# faces stay the same for all t in between and every corner is a pair of a
# corner of A and one of B, moving on a straight line: one blend shape
# describes the whole change. Pieces of a convex mesh are always convex.

static func _surface_arrays(mesh: Mesh) -> Array:
	var out: Array = []
	for s in mesh.get_surface_count():
		out.append(mesh.surface_get_arrays(s))
	return out


## Builds the piece's new mesh from a result of [method _exact_blend_arrays].
func _apply_exact(mi: MeshInstance3D, res: Variant, part_materials: Array) -> bool:
	if not is_instance_valid(mi) or not (res is Dictionary) or (res as Dictionary).is_empty():
		return false
	var out := ArrayMesh.new()
	out.add_blend_shape(&"morph")
	out.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_NORMALIZED
	var mats: Array = []
	for surf: Array in res["surfaces"]:
		if (surf[1][Mesh.ARRAY_VERTEX] as PackedVector3Array).is_empty():
			continue
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surf[1], [surf[2]])
		var src: Vector2i = surf[0]
		if src.x == 0:
			mats.append(mi.get_active_material(src.y))
		else:
			mats.append(part_materials[src.y] if src.y < part_materials.size() else null)
	mi.mesh = out
	for sidx in mats.size():
		mi.set_surface_override_material(sidx, mats[sidx])
	return true


## The blend from piece [param from] to part [param to] (their surface
## arrays): {"surfaces": [[Vector2i(0 = from / 1 = to, surface), arrays,
## blend shape arrays], ...]}, or {} if one isn't convex. Touches no node or
## resource: runs on worker threads.
static func _exact_blend_arrays(from: Array, to: Array) -> Dictionary:
	var a := _convex_info(from)
	var b := _convex_info(to)
	if a.is_empty() or b.is_empty():
		return {}
	var eps := maxf(float(a["size"]), float(b["size"])) * 1e-4
	var va: PackedVector3Array = a["verts"]
	var vb: PackedVector3Array = b["verts"]
	# Directions of the blend's faces: the faces of both, and one for every
	# edge of A and edge of B whose directions meet (a face between them).
	var dirs := {} # quantized direction -> index
	var normals: Array[Vector3] = []
	var origin: Array[Vector2i] = [] # x: 0 face of A, 1 face of B, 2 edge pair (y: an A face)
	var add := func(n: Vector3, src: Vector2i) -> void:
		var key := Vector3i((n * 4000.0).round())
		if dirs.has(key):
			return
		dirs[key] = normals.size()
		normals.append(n)
		origin.append(src)
	for f in (a["faces"] as Array).size():
		add.call(a["faces"][f]["n"], Vector2i(0, f))
	for f in (b["faces"] as Array).size():
		add.call(b["faces"][f]["n"], Vector2i(1, f))
	for ea: Array in a["edges"]:
		for eb: Array in b["edges"]:
			var n: Vector3 = (ea[0] as Vector3).cross(eb[0])
			if n.length_squared() < 1e-12:
				continue
			n = n.normalized()
			if not _in_cone(n, ea):
				n = -n
				if not _in_cone(n, ea):
					continue
			if _in_cone(n, eb):
				add.call(n, Vector2i(2, ea[3]))
	var surfaces := {} # source -> [verts, normals, uvs, blend verts, blend normals]
	for k in normals.size():
		var n := normals[k]
		var src := origin[k]
		# The corners of A and of B furthest out in this direction.
		var sa := _support_set(va, n, eps) if src.x != 0 else (a["faces"][src.y]["ids"] as PackedInt32Array)
		var sb := _support_set(vb, n, eps) if src.x != 1 else (b["faces"][src.y]["ids"] as PackedInt32Array)
		# The face: the outline of all pair sums (half way), in order.
		var u := n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()
		var v := n.cross(u)
		var pts := PackedVector2Array()
		var pairs: Array[Vector2i] = []
		for i in sa:
			for j in sb:
				var p := (va[i] + vb[j]) * 0.5
				pts.append(Vector2(p.dot(u), p.dot(v)))
				pairs.append(Vector2i(i, j))
		var ring := _hull_2d(pts, eps * eps)
		if ring.size() < 3:
			continue
		var key: Vector2i
		match src.x:
			1: key = Vector2i(1, b["faces"][src.y]["surface"])
			_: key = Vector2i(0, a["faces"][src.y]["surface"])
		if not surfaces.has(key):
			surfaces[key] = [PackedVector3Array(), PackedVector3Array(), PackedVector2Array(), PackedVector3Array(), PackedVector3Array()]
		var arr: Array = surfaces[key]
		var corner_data: Array = []
		for r in ring:
			var pr := pairs[r]
			var nb := n
			var nt := n
			var uv := Vector2.ZERO
			# Normal and UV from the side the face belongs to (where the face
			# is that side's face: A at the start, B at the end).
			if src.x == 0:
				var hit: Array = _vertex_at(a["faces"][src.y]["verts"], va[pr.x], eps * 5.0)
				if not hit.is_empty():
					nb = hit[0]
					uv = hit[1]
			elif src.x == 1:
				var hit: Array = _vertex_at(b["faces"][src.y]["verts"], vb[pr.y], eps * 5.0)
				if not hit.is_empty():
					nt = hit[0]
					uv = hit[1]
			corner_data.append([va[pr.x], nb, uv, vb[pr.y], nt])
		# (Packed arrays are copied when taken out of an Array: fill local
		# ones and put them back.)
		var pv: PackedVector3Array = arr[0]
		var pn: PackedVector3Array = arr[1]
		var pu: PackedVector2Array = arr[2]
		var tv: PackedVector3Array = arr[3]
		var tn: PackedVector3Array = arr[4]
		for t in range(1, ring.size() - 1):
			# Ring counter-clockwise seen from outside; Godot's front faces
			# wind clockwise.
			for c in [0, t + 1, t]:
				var cd: Array = corner_data[c]
				pv.append(cd[0])
				pn.append(cd[1])
				pu.append(cd[2])
				tv.append(cd[3])
				tn.append(cd[4])
		arr[0] = pv
		arr[1] = pn
		arr[2] = pu
		arr[3] = tv
		arr[4] = tn
	var out: Array = []
	for key: Vector2i in surfaces:
		var arr: Array = surfaces[key]
		var base := []
		base.resize(Mesh.ARRAY_MAX)
		base[Mesh.ARRAY_VERTEX] = arr[0]
		base[Mesh.ARRAY_NORMAL] = arr[1]
		base[Mesh.ARRAY_TEX_UV] = arr[2]
		var shape := []
		shape.resize(Mesh.ARRAY_MAX)
		shape[Mesh.ARRAY_VERTEX] = arr[3]
		shape[Mesh.ARRAY_NORMAL] = arr[4]
		out.append([key, base, shape])
	return {"surfaces": out}


static func _support_set(verts: PackedVector3Array, n: Vector3, eps: float) -> PackedInt32Array:
	var h := -INF
	for p in verts:
		h = maxf(h, p.dot(n))
	var out := PackedInt32Array()
	for i in verts.size():
		if verts[i].dot(n) >= h - eps:
			out.append(i)
	return out


## Indices of the convex outline of [param pts], counter-clockwise.
static func _hull_2d(pts: PackedVector2Array, eps2: float) -> PackedInt32Array:
	var idx := range(pts.size())
	idx.sort_custom(func(x: int, y: int) -> bool:
		return pts[x].x < pts[y].x or (pts[x].x == pts[y].x and pts[x].y < pts[y].y))
	var cross := func(o: Vector2, p: Vector2, q: Vector2) -> float:
		return (p - o).cross(q - o)
	var lower: Array[int] = []
	for i: int in idx:
		while lower.size() >= 2 and cross.call(pts[lower[-2]], pts[lower[-1]], pts[i]) <= eps2:
			lower.pop_back()
		lower.append(i)
	var upper: Array[int] = []
	for k in range(idx.size() - 1, -1, -1):
		var i: int = idx[k]
		while upper.size() >= 2 and cross.call(pts[upper[-2]], pts[upper[-1]], pts[i]) <= eps2:
			upper.pop_back()
		upper.append(i)
	lower.pop_back()
	upper.pop_back()
	var out := PackedInt32Array(lower)
	out.append_array(PackedInt32Array(upper))
	return out


## Is [param m] between the two face directions next to [param edge]
## ([dir, face normal 0, face normal 1, face 0])?
static func _in_cone(m: Vector3, edge: Array) -> bool:
	var dir: Vector3 = edge[0]
	var f0: Vector3 = edge[1]
	var f1: Vector3 = edge[2]
	var s := f0.cross(f1).dot(dir)
	return f0.cross(m).dot(dir) * s >= -1e-9 and m.cross(f1).dot(dir) * s >= -1e-9 and m.dot(f0 + f1) > 0.0


## [normal, uv] of the vertex in [param verts] ([pos, normal, uv] each) at [param p].
static func _vertex_at(verts: Array, p: Vector3, eps: float) -> Array:
	var best: Array = []
	var best_d := eps * eps
	for vt: Array in verts:
		var d := (vt[0] as Vector3).distance_squared_to(p)
		if d <= best_d:
			best_d = d
			best = [vt[1], vt[2]]
	return best


## The piece (its surface arrays) as a convex body: unique corners, flat
## faces (coplanar triangles merged; their corner ids, their vertices'
## normals and UVs, their surface) and sharp edges ([dir, face normal 0, face
## normal 1, face 0]). Empty if it isn't convex or not closed.
static func _convex_info(surfaces: Array) -> Dictionary:
	var tris: Array = [] # [a, b, c, na, nb, nc, uva, uvb, uvc, surface]
	var box := AABB()
	var first := true
	for s in surfaces.size():
		var arr: Array = surfaces[s]
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var vn: PackedVector3Array = arr[Mesh.ARRAY_NORMAL] if arr[Mesh.ARRAY_NORMAL] != null else PackedVector3Array()
		var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV] if arr[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		var count := idx.size() if not idx.is_empty() else v.size()
		for t in range(0, count - 2, 3):
			var tri := []
			var ii := [idx[t] if not idx.is_empty() else t, idx[t + 1] if not idx.is_empty() else t + 1, idx[t + 2] if not idx.is_empty() else t + 2]
			for i: int in ii:
				tri.append(v[i])
				if first:
					box = AABB(v[i], Vector3.ZERO)
					first = false
				else:
					box = box.expand(v[i])
			for i: int in ii:
				tri.append(vn[i] if vn.size() == v.size() else Vector3.ZERO)
			for i: int in ii:
				tri.append(uv[i] if uv.size() == v.size() else Vector2.ZERO)
			tri.append(s)
			tris.append(tri)
	if tris.size() < 4:
		return {}
	var size := maxf(box.get_longest_axis_size(), 0.01)
	var eps := size * 1e-4
	var centre := box.get_center()
	var ids := {}
	var verts := PackedVector3Array()
	var faces: Array = []
	var face_keys := {}
	var edge_faces := {}
	for tri: Array in tris:
		var vi: Array[int] = []
		for i in 3:
			var key := Vector3i(((tri[i] as Vector3) / eps).round())
			if not ids.has(key):
				ids[key] = verts.size()
				verts.append(tri[i])
			vi.append(ids[key])
		var pa: Vector3 = tri[0]
		var n := ((tri[1] as Vector3) - pa).cross((tri[2] as Vector3) - pa)
		if n.length_squared() < 1e-14 * size * size * size * size:
			continue
		n = n.normalized()
		if n.dot(pa - centre) < 0.0:
			n = -n
		var d := n.dot(pa)
		# The face this triangle lies in (same plane; neighbouring direction
		# cells too, so a rounding edge doesn't split a face).
		var fkey := Vector3i((n * 2000.0).round())
		var face := -1
		for dx in [0, -1, 1]:
			for dy in [0, -1, 1]:
				for dz in [0, -1, 1]:
					for f: int in face_keys.get(fkey + Vector3i(dx, dy, dz), []):
						if (faces[f]["n"] as Vector3).dot(n) > 1.0 - 1e-6 and absf(float(faces[f]["d"]) - d) < eps * 10.0:
							face = f
							break
					if face >= 0:
						break
				if face >= 0:
					break
			if face >= 0:
				break
		if face < 0:
			face = faces.size()
			if not face_keys.has(fkey):
				face_keys[fkey] = []
			(face_keys[fkey] as Array).append(face)
			faces.append({"n": n, "d": d, "surface": tri[9], "verts": [], "set": {}})
		for i in 3:
			(faces[face]["verts"] as Array).append([tri[i], tri[3 + i], tri[6 + i]])
			(faces[face]["set"] as Dictionary)[vi[i]] = true
		for i in 3:
			var e := Vector2i(mini(vi[i], vi[(i + 1) % 3]), maxi(vi[i], vi[(i + 1) % 3]))
			if e.x == e.y:
				continue
			if not edge_faces.has(e):
				edge_faces[e] = {}
			(edge_faces[e] as Dictionary)[face] = true
	# Convex: every corner behind every face.
	for f: Dictionary in faces:
		var fn: Vector3 = f["n"]
		var fd: float = f["d"]
		for p in verts:
			# (A few mm of dent from the cut's clean-up are fine; a piece
			# made of several cells is not convex at all.)
			if fn.dot(p) - fd > size * 0.006:
				return {}
		f["ids"] = PackedInt32Array((f["set"] as Dictionary).keys())
	var edges: Array = []
	for e: Vector2i in edge_faces:
		var fs: Array = (edge_faces[e] as Dictionary).keys()
		if fs.size() == 1:
			continue # inside a flat face
		if fs.size() > 2:
			# A sliver triangle along the edge: the two faces that differ
			# most are the edge's sides.
			var best := Vector2i(fs[0], fs[1])
			var low := INF
			for x in fs.size():
				for y in range(x + 1, fs.size()):
					var dd := (faces[fs[x]]["n"] as Vector3).dot(faces[fs[y]]["n"])
					if dd < low:
						low = dd
						best = Vector2i(fs[x], fs[y])
			fs = [best.x, best.y]
		var dir := (verts[e.y] - verts[e.x]).normalized()
		edges.append([dir, faces[fs[0]]["n"], faces[fs[1]]["n"], fs[0]])
	return {"verts": verts, "faces": faces, "edges": edges, "size": size}
