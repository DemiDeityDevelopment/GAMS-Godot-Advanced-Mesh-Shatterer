@tool
class_name GAMSShatterRebar
extends RefCounted
## Steel reinforcement inside a wall (see GAMSShatterableMesh3D "Reinforcement").
##
## The rods lie in the wall's plane (the two longest axes of its bounding box),
## one or two layers deep, in a configurable pattern. They are split into
## segments between crossings; each segment has its own strength and can be
## cut. Broken-off pieces that a living segment runs through hang from it.

enum Pattern {
	## Horizontal and vertical rods (classic reinforcement mesh).
	PATTERN_GRID,
	## Only rods along the wall's length.
	PATTERN_HORIZONTAL,
	## Only rods along the wall's height.
	PATTERN_VERTICAL,
	## Two diagonal directions crossing each other.
	PATTERN_DIAGONAL,
	## Grid plus diagonals (very stiff).
	PATTERN_GRID_DIAGONAL,
}

## Segment start and end points in the wall's local space.
var seg_a := PackedVector3Array()
var seg_b := PackedVector3Array()
## Remaining strength per segment (<= 0: cut).
var health := PackedFloat32Array()
var strength := 4.0
var thickness := 0.03
var multimesh: MultiMesh
## Segments touching each other (same rod or crossing rods).
var neighbors: Array[PackedInt32Array] = []
## Segments that reach into the ground (bottom of the wall).
var grounded := PackedByteArray()


## Lays out the rods inside [param box] (local AABB of the wall).
func build(box: AABB, pattern: Pattern, spacing: Vector2, offset: Vector2, layers: int,
		rod_thickness: float, rod_strength: float, regions: Array[AABB] = []) -> void:
	seg_a.clear()
	seg_b.clear()
	strength = rod_strength
	thickness = rod_thickness
	# Wall axes: u and v span the wall, w is its thickness.
	var size := box.size
	var axes := [0, 1, 2]
	axes.sort_custom(func(a: int, b: int) -> bool: return size[a] > size[b])
	var u: int = axes[0]
	var v: int = axes[1]
	var w: int = axes[2]
	# Prefer the local Y axis as "height" when it is one of the wall axes.
	if w != 1 and u == 1:
		var t := u
		u = v
		v = t
	var margin := rod_thickness * 2.0
	var u0 := box.position[u] + margin
	var u1 := box.end[u] - margin
	var v0 := box.position[v] + margin
	var v1 := box.end[v] - margin
	var su := maxf(0.02, spacing.x)
	var sv := maxf(0.02, spacing.y)
	var depths: Array[float] = []
	var count := clampi(layers, 1, 3)
	for k in count:
		depths.append(box.position[w] + size[w] * (k + 1) / (count + 1))
	var point := func(pu: float, pv: float, pw: float) -> Vector3:
		var p := Vector3()
		p[u] = pu
		p[v] = pv
		p[w] = pw
		return p
	var horizontal := pattern in [Pattern.PATTERN_GRID, Pattern.PATTERN_HORIZONTAL, Pattern.PATTERN_GRID_DIAGONAL]
	var vertical := pattern in [Pattern.PATTERN_GRID, Pattern.PATTERN_VERTICAL, Pattern.PATTERN_GRID_DIAGONAL]
	var diagonal := pattern in [Pattern.PATTERN_DIAGONAL, Pattern.PATTERN_GRID_DIAGONAL]
	for d in depths:
		if horizontal:
			var pv := v0 + fposmod(offset.y, sv)
			while pv <= v1:
				_add_line(point.call(u0, pv, d), point.call(u1, pv, d), su)
				pv += sv
		if vertical:
			var pu := u0 + fposmod(offset.x, su)
			while pu <= u1:
				_add_line(point.call(pu, v0, d), point.call(pu, v1, d), sv)
				pu += su
		if diagonal:
			# Lines u - v = c and u + v = c, clipped to the rectangle.
			var step := maxf(su, sv) * 1.41421356
			var c := -(v1 - v0) + fposmod(offset.x, step)
			while c <= u1 - u0:
				_add_clipped(c, 1.0, u0, u1, v0, v1, d, point, su)
				c += step
			c = fposmod(offset.x, step)
			while c <= (u1 - u0) + (v1 - v0):
				_add_clipped(c, -1.0, u0, u1, v0, v1, d, point, su)
				c += step
	if not regions.is_empty():
		# Only rods inside the painted regions.
		var ka := PackedVector3Array()
		var kb := PackedVector3Array()
		for i in seg_a.size():
			var mid := (seg_a[i] + seg_b[i]) * 0.5
			for r in regions:
				if r.grow(rod_thickness).has_point(mid):
					ka.append(seg_a[i])
					kb.append(seg_b[i])
					break
		seg_a = ka
		seg_b = kb
	health.resize(seg_a.size())
	health.fill(strength)
	_build_neighbors(box, v)


func _build_neighbors(box: AABB, up_axis: int) -> void:
	var n := seg_a.size()
	neighbors.clear()
	neighbors.resize(n)
	grounded.resize(n)
	var touch := thickness * 1.5
	var bottom := box.position[up_axis] + thickness * 3.0 + 0.02
	for i in n:
		grounded[i] = 1 if minf(seg_a[i][up_axis], seg_b[i][up_axis]) <= bottom else 0
	for i in n:
		for j in range(i + 1, n):
			var pts := Geometry3D.get_closest_points_between_segments(seg_a[i], seg_b[i], seg_a[j], seg_b[j])
			if pts[0].distance_to(pts[1]) <= touch:
				neighbors[i].append(j)
				neighbors[j].append(i)


## Living segments that are held: embedded in standing concrete (where
## [param anchored] returns true) or at most [param max_span] segments away
## from one along living rods. Bare rods can't carry concrete far.
func connected_to_anchor(anchored: Callable, max_span := 2) -> PackedByteArray:
	var n := seg_a.size()
	var ok := PackedByteArray()
	ok.resize(n)
	var depth := PackedInt32Array()
	depth.resize(n)
	var queue := PackedInt32Array()
	for i in n:
		if health[i] > 0.0 and anchored.call(i):
			ok[i] = 1
			queue.append(i)
	var head := 0
	while head < queue.size():
		var i := queue[head]
		head += 1
		if depth[i] >= max_span:
			continue
		for j in neighbors[i]:
			if ok[j] == 0 and health[j] > 0.0:
				ok[j] = 1
				depth[j] = depth[i] + 1
				queue.append(j)
	return ok


## Diagonal line through the rectangle: points (u0 + t, v0 + c0 + dir * t).
func _add_clipped(c: float, dir: float, u0: float, u1: float, v0: float, v1: float, d: float,
		point: Callable, seg_len: float) -> void:
	# Parametrise by du in [0, u1 - u0]; v = v0 + (dir > 0 ? du - c : (c - du)).
	var w := u1 - u0
	var h := v1 - v0
	var t0 := 0.0
	var t1 := w
	if dir > 0.0:
		t0 = maxf(t0, c)
		t1 = minf(t1, c + h)
	else:
		t0 = maxf(t0, c - h)
		t1 = minf(t1, c)
	if t1 - t0 < 0.01:
		return
	var va := (t0 - c) if dir > 0.0 else (c - t0)
	var vb := (t1 - c) if dir > 0.0 else (c - t1)
	_add_line(point.call(u0 + t0, v0 + va, d), point.call(u0 + t1, v0 + vb, d), seg_len)


## Splits the line a-b into segments about [param seg_len] long.
func _add_line(a: Vector3, b: Vector3, seg_len: float) -> void:
	var n := maxi(1, roundi(a.distance_to(b) / maxf(0.02, seg_len)))
	for i in n:
		seg_a.append(a.lerp(b, float(i) / n))
		seg_b.append(a.lerp(b, float(i + 1) / n))


func segment_count() -> int:
	return seg_a.size()


func is_alive(i: int) -> bool:
	return health[i] > 0.0


## Nearest living segment to [param p] within [param max_dist]: [index, point] or [].
func nearest(p: Vector3, max_dist: float) -> Array:
	var best := max_dist
	var found: Array = []
	for i in seg_a.size():
		if health[i] <= 0.0:
			continue
		var q := Geometry3D.get_closest_point_to_segment(p, seg_a[i], seg_b[i])
		var d := q.distance_to(p)
		if d < best:
			best = d
			found = [i, q]
	return found


## Damages segments within [param radius] of [param p]. Returns the cut ones.
func damage(p: Vector3, radius: float, amount: float) -> PackedInt32Array:
	var cut := PackedInt32Array()
	for i in seg_a.size():
		if health[i] <= 0.0:
			continue
		var q := Geometry3D.get_closest_point_to_segment(p, seg_a[i], seg_b[i])
		var d := q.distance_to(p)
		if d > radius:
			continue
		health[i] -= amount * (1.0 - 0.5 * d / maxf(radius, 1e-6))
		if health[i] <= 0.0:
			cut.append(i)
	return cut


## Cuts every segment that crosses [param plane].
## Cuts every segment that passes through the convex region of [param planes]
## (normals pointing outwards, e.g. a notch).
func cut_by_box(planes: Array[Plane]) -> PackedInt32Array:
	var cut := PackedInt32Array()
	for i in seg_a.size():
		if health[i] <= 0.0:
			continue
		# Clip the segment against every plane (Cyrus-Beck).
		var t0 := 0.0
		var t1 := 1.0
		var d := seg_b[i] - seg_a[i]
		var inside := true
		for p in planes:
			var da := p.distance_to(seg_a[i])
			var dd := p.normal.dot(d)
			if absf(dd) < 1e-9:
				if da > 0.0:
					inside = false
					break
				continue
			var t := -da / dd
			if dd > 0.0:
				t1 = minf(t1, t)
			else:
				t0 = maxf(t0, t)
			if t0 > t1:
				inside = false
				break
		if inside:
			health[i] = 0.0
			cut.append(i)
	return cut


func cut_by_plane(plane: Plane) -> PackedInt32Array:
	var cut := PackedInt32Array()
	for i in seg_a.size():
		if health[i] > 0.0 and plane.distance_to(seg_a[i]) * plane.distance_to(seg_b[i]) < 0.0:
			health[i] = 0.0
			cut.append(i)
	return cut


func reset() -> void:
	health.fill(strength)
	for i in seg_a.size():
		_update_instance(i)


## A MultiMesh with one thin box per segment (cut ones are hidden).
func make_multimesh(material: Material) -> MultiMesh:
	var box := BoxMesh.new()
	box.size = Vector3(thickness, thickness, 1.0)
	box.material = material
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.mesh = box
	multimesh.instance_count = seg_a.size()
	for i in seg_a.size():
		_update_instance(i)
	return multimesh


func hide_segment(i: int) -> void:
	_update_instance(i)


func _update_instance(i: int) -> void:
	if multimesh == null:
		return
	var a := seg_a[i]
	var b := seg_b[i]
	if health[i] <= 0.0:
		multimesh.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * 1e-4), a))
		return
	var dir := b - a
	var z := dir.normalized()
	var x := z.cross(Vector3.UP if absf(z.y) < 0.95 else Vector3.RIGHT).normalized()
	var y := z.cross(x)
	multimesh.set_instance_transform(i, Transform3D(Basis(x, y, z * dir.length()), (a + b) * 0.5))
