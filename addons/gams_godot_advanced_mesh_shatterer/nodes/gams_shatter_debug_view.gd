@tool
class_name GAMSShatterDebugView
extends Node3D
## Draws fracture pieces pulled apart (editor preview) and the support graph:
## which pieces rest on which, down to the ground.
##
## Colours: blue = touches the ground, red = critical (others fall if it
## breaks), green = supported. Lines connect pieces that hold each other.

const COLOR_ANCHOR := Color(0.25, 0.55, 1.0)
const COLOR_CRITICAL := Color(1.0, 0.25, 0.2)
const COLOR_NORMAL := Color(0.3, 0.95, 0.4)
const COLOR_LINK := Color(1.0, 1.0, 1.0, 0.7)

var _pieces: Node3D
var _lines: MeshInstance3D


func _init() -> void:
	name = "GAMSShatterDebugView"


## Shows the pieces of [param data], each pushed away from the centre by
## [param spread] (0 = in place). [param materials] maps a source surface
## index to a material; [param interior] is used for cut faces.
func show_pieces(data: GAMSFractureData, materials: Array, interior: Material, spread: float) -> void:
	_clear_pieces()
	_pieces = Node3D.new()
	_pieces.name = "Pieces"
	add_child(_pieces)
	var center := Vector3.ZERO
	for o in data.offsets:
		center += o
	center /= maxf(1.0, data.offsets.size())
	for i in data.get_fragment_count():
		var mi := MeshInstance3D.new()
		mi.mesh = data.meshes[i]
		mi.position = data.offsets[i] + (data.offsets[i] - center) * spread
		var smap: PackedInt32Array = data.surface_maps[i]
		for s in smap.size():
			var src := smap[s]
			mi.set_surface_override_material(s, interior if src < 0 else (materials[src] if src < materials.size() else null))
		_pieces.add_child(mi)


func _clear_pieces() -> void:
	if _pieces != null:
		_pieces.queue_free()
		_pieces = null


## Draws the support graph. [param points] are piece centres (local space),
## [param alive] marks pieces still in place (empty = all).
## [param link_tint] (a, b) -> Color and [param point_tint] (i) -> Color
## colour links and pieces (e.g. by remaining strength); empty = defaults.
func show_graph(points: PackedVector3Array, neighbors: Array[PackedInt32Array], anchored: PackedByteArray,
		alive: PackedByteArray = PackedByteArray(), marker_size := 0.06, link_tint := Callable(),
		point_tint := Callable()) -> void:
	if _lines == null:
		_lines = MeshInstance3D.new()
		_lines.name = "SupportGraph"
		_lines.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.vertex_color_use_as_albedo = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.no_depth_test = true
		mat.render_priority = 10
		_lines.material_override = mat
		add_child(_lines)
	var n := points.size()
	var is_alive := func(i: int) -> bool: return alive.is_empty() or alive[i] == 1
	var critical := critical_pieces(neighbors, anchored, alive)
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for i in n:
		if not is_alive.call(i):
			continue
		for j in neighbors[i]:
			if j > i and j < n and is_alive.call(j):
				var lc: Color = link_tint.call(i, j) if link_tint.is_valid() else COLOR_LINK
				im.surface_set_color(lc)
				im.surface_add_vertex(points[i])
				im.surface_set_color(lc)
				im.surface_add_vertex(points[j])
	for i in n:
		if not is_alive.call(i):
			continue
		var c := COLOR_NORMAL
		if critical[i] == 1:
			c = COLOR_CRITICAL
		if point_tint.is_valid():
			c = point_tint.call(i)
		if anchored[i] == 1:
			c = COLOR_ANCHOR
		for axis: Vector3 in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
			im.surface_set_color(c)
			im.surface_add_vertex(points[i] - axis * marker_size)
			im.surface_set_color(c)
			im.surface_add_vertex(points[i] + axis * marker_size)
	im.surface_end()
	_lines.mesh = im


func hide_graph() -> void:
	if _lines != null:
		_lines.queue_free()
		_lines = null


## Pieces whose loss would leave other pieces without support (articulation
## points of the graph rooted at the ground). Returns 1 per critical piece.
static func critical_pieces(neighbors: Array[PackedInt32Array], anchored: PackedByteArray,
		alive: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	var n := neighbors.size()
	var result := PackedByteArray()
	result.resize(n)
	var ground := n
	var adj: Array[PackedInt32Array] = []
	for i in n + 1:
		adj.append(PackedInt32Array())
	for i in n:
		if not alive.is_empty() and alive[i] == 0:
			continue
		for j in neighbors[i]:
			if alive.is_empty() or alive[j] == 1:
				adj[i].append(j)
		if anchored[i] == 1:
			adj[i].append(ground)
			adj[ground].append(i)
	# Iterative Tarjan from the ground node.
	var disc := PackedInt32Array()
	disc.resize(n + 1)
	disc.fill(-1)
	var low := PackedInt32Array()
	low.resize(n + 1)
	var parent := PackedInt32Array()
	parent.resize(n + 1)
	parent.fill(-1)
	var next_edge := PackedInt32Array()
	next_edge.resize(n + 1)
	var time := 0
	var stack: Array[int] = [ground]
	disc[ground] = 0
	low[ground] = 0
	while not stack.is_empty():
		var v: int = stack.back()
		if next_edge[v] < adj[v].size():
			var w := adj[v][next_edge[v]]
			next_edge[v] += 1
			if disc[w] == -1:
				time += 1
				disc[w] = time
				low[w] = time
				parent[w] = v
				stack.append(w)
			elif w != parent[v]:
				low[v] = mini(low[v], disc[w])
		else:
			stack.pop_back()
			var p := parent[v]
			if p >= 0:
				low[p] = mini(low[p], low[v])
				if p != ground and low[v] >= disc[p]:
					result[p] = 1
	return result
