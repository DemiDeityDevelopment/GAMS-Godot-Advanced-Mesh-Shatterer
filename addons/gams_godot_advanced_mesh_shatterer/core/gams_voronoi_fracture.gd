@tool
class_name GAMSVoronoiFracture
extends RefCounted
## Splits a closed mesh into Voronoi cells by repeated plane clipping.


## Random seed points inside [param box]. With [param impact_bias] > 0 that
## fraction of points is clustered around [param impact_point] (local space),
## giving small shards near the impact and large ones further away.
## [param uniformity] 0 = purely random placement (very uneven piece sizes),
## 1 = evenly spread points (similar piece sizes), via best-candidate sampling.
static func generate_seeds(box: AABB, count: int, rng: RandomNumberGenerator,
		impact_point := Vector3.INF, impact_bias := 0.0, impact_radius := 0.0,
		uniformity := 0.0) -> PackedVector3Array:
	var seeds := PackedVector3Array()
	var inner := box.grow(-box.get_shortest_axis_size() * 0.02)
	if impact_radius <= 0.0:
		impact_radius = box.size.length() * 0.25
	var candidates := 1 + roundi(clampf(uniformity, 0.0, 1.0) * 15.0)
	for i in count:
		var p: Vector3
		if impact_point != Vector3.INF and rng.randf() < impact_bias:
			var dir := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
			# Squared radius concentrates points close to the impact.
			p = impact_point + dir * impact_radius * pow(rng.randf(), 2.0)
			p = p.clamp(inner.position, inner.end)
		else:
			var best_score := -1.0
			for c in candidates:
				var q := inner.position + Vector3(rng.randf(), rng.randf(), rng.randf()) * inner.size
				var score := INF
				for e in seeds:
					score = minf(score, q.distance_squared_to(e))
				if score > best_score:
					best_score = score
					p = q
		seeds.append(p)
	return seeds


## Seeds on a regular layout, so the pieces get straight edges:
## [param kind] 0 = grid (box-shaped pieces; cubes when the cells are cubes),
## 1 = layers (slabs stacked along Y), 2 = shifted rows (cells come out as
## hexagons; real bricks: [method GAMSFractureData.cells_from_bricks]). [param cells] = pieces per axis
## (layers use only Y, bricks X, Y and Z); [param cell_size] > 0 makes every
## cell that size instead (equal cells, so pieces are cubes or square slabs
## whatever the mesh's shape). [param jitter] 0..1 moves the seeds randomly
## by up to that share of a cell (0 = perfectly straight), [param rotation]
## (degrees) turns the whole layout.
static func generate_pattern_seeds(box: AABB, kind: int, cells: Vector3i, cell_size: float, jitter: float,
		rotation: Vector3, rng: RandomNumberGenerator) -> PackedVector3Array:
	var size := box.size
	var n := Vector3i(maxi(1, cells.x), maxi(1, cells.y), maxi(1, cells.z))
	if kind == 1:
		n = Vector3i(1, n.y, 1)
	var cell := Vector3(size.x / n.x, size.y / n.y, size.z / n.z)
	var rot := Basis.from_euler(rotation * (PI / 180.0))
	if cell_size > 0.0:
		# Equal cells: enough of them to cover the box even when it is turned.
		var reach := size if rotation == Vector3.ZERO else Vector3.ONE * size.length()
		cell = Vector3.ONE * cell_size
		n = Vector3i(maxi(1, ceili(reach.x / cell_size)), maxi(1, ceili(reach.y / cell_size)), maxi(1, ceili(reach.z / cell_size)))
		if kind == 1:
			n.x = 1
			n.z = 1
			cell.x = size.length()
			cell.z = size.length()
	elif rotation != Vector3.ZERO:
		# A turned layout must still cover the corners of the box.
		var grow := size.length() / maxf(1e-6, size[size.min_axis_index()])
		n = Vector3i(ceili(n.x * minf(grow, 2.0)), ceili(n.y * minf(grow, 2.0)), ceili(n.z * minf(grow, 2.0)))
		if kind == 1:
			n.x = 1
			n.z = 1
	var center := box.get_center()
	var seeds := PackedVector3Array()
	for iy in n.y:
		var row_shift := 0.5 if kind == 2 and iy % 2 == 1 else 0.0
		var nx := n.x + (1 if row_shift > 0.0 else 0)
		for ix in nx:
			for iz in n.z:
				var local := Vector3(
						(ix - (n.x - 1) * 0.5 - row_shift) * cell.x,
						(iy - (n.y - 1) * 0.5) * cell.y,
						(iz - (n.z - 1) * 0.5) * cell.z)
				if jitter > 0.0:
					local += Vector3(rng.randf_range(-0.5, 0.5), rng.randf_range(-0.5, 0.5),
							rng.randf_range(-0.5, 0.5)) * cell * jitter
				seeds.append(center + rot * local)
	return seeds


## Seeds for a spider-web pattern around [param impact_point]: [param rings]
## rings of [param rays] seeds each, denser near the impact. Thin objects
## (one axis much shorter) get a flat web in their plane, others a 3D one.
## With [param inverse] the rings crowd towards the outside instead: a big
## piece at the impact and ever smaller shards towards the edges.
static func generate_radial_seeds(box: AABB, impact_point: Vector3, rings: int, rays: int,
		rng: RandomNumberGenerator, inverse := false) -> PackedVector3Array:
	var seeds := PackedVector3Array()
	var size := box.size
	var reach := size.length() * 0.75
	var thin_axis := -1
	var smallest := minf(size.x, minf(size.y, size.z))
	if smallest < maxf(size.x, maxf(size.y, size.z)) * 0.25:
		thin_axis = 0 if size.x == smallest else (1 if size.y == smallest else 2)
	var centre := impact_point.clamp(box.position, box.end)
	seeds.append(centre)
	var dirs: Array[Vector3] = []
	if thin_axis >= 0:
		var a := Vector3.ZERO
		var b := Vector3.ZERO
		a[(thin_axis + 1) % 3] = 1.0
		b[(thin_axis + 2) % 3] = 1.0
		var offset := rng.randf() * TAU
		for k in rays:
			var ang := offset + TAU * k / rays + rng.randf_range(-0.25, 0.25) * TAU / rays
			dirs.append(a * cos(ang) + b * sin(ang))
	else:
		# Evenly spread directions (Fibonacci sphere).
		var golden := PI * (3.0 - sqrt(5.0))
		for k in rays:
			var y := 1.0 - 2.0 * (k + 0.5) / rays
			var r := sqrt(maxf(0.0, 1.0 - y * y))
			dirs.append(Vector3(cos(golden * k) * r, y, sin(golden * k) * r))
	for ring in rings:
		var f := float(ring + 1) / rings
		var radius := reach * (1.0 - pow(1.0 - f, 1.7) if inverse else pow(f, 1.7))
		if inverse:
			radius = maxf(radius, reach * 0.3) # the big piece in the middle
		for d in dirs:
			var jitter := 1.0 + rng.randf_range(-0.15, 0.15)
			var p := centre + d * radius * jitter
			if thin_axis >= 0:
				p[thin_axis] = centre[thin_axis]
			if box.grow(reach * 0.2).has_point(p):
				seeds.append(p)
	return seeds


## Returns one closed [GAMSShatterGeometry] per non-empty Voronoi cell.
static func fracture(geom: GAMSShatterGeometry, seeds: PackedVector3Array, uv_scale := 1.0) -> Array[GAMSShatterGeometry]:
	var cells: Array[GAMSShatterGeometry] = []
	for i in seeds.size():
		var cell := compute_cell(geom, seeds, i, uv_scale)
		if cell != null and not cell.is_empty():
			cells.append(cell)
	return cells


## Clips [param geom] down to the Voronoi cell of seed [param index].
## Returns null if the cell does not intersect the mesh.
static func compute_cell(geom: GAMSShatterGeometry, seeds: PackedVector3Array, index: int, uv_scale := 1.0) -> GAMSShatterGeometry:
	var s := seeds[index]
	# Nearest neighbours first: they cut away the most, keeping later clips cheap.
	var others: Array[int] = []
	for j in seeds.size():
		if j != index and not seeds[j].is_equal_approx(s):
			others.append(j)
	others.sort_custom(func(a: int, b: int) -> bool:
		return s.distance_squared_to(seeds[a]) < s.distance_squared_to(seeds[b]))

	var cell := geom
	var box := cell.get_aabb()
	for j in others:
		var o := seeds[j]
		var plane := Plane((o - s).normalized(), (s + o) * 0.5)
		var side := _aabb_side(box, plane)
		if side < 0:
			continue
		if side > 0:
			return null
		cell = GAMSShatterSlicer.clip(cell, plane, uv_scale, pair_tag(index, j), not geom.open_surface)
		if cell.is_empty():
			return null
		box = cell.get_aabb()
	return cell


const CROP_TAG := -2
## Debug: cells recomputed on the full mesh in the last partial fracture.
static var recomputed := 0


## Closed part of [param geom] inside [param box] (cut faces tagged CROP_TAG).
static func _crop(geom: GAMSShatterGeometry, box: AABB, uv_scale: float) -> GAMSShatterGeometry:
	var g := geom
	var planes: Array[Plane] = [
		Plane(Vector3.RIGHT, box.end.x), Plane(Vector3.LEFT, -box.position.x),
		Plane(Vector3.UP, box.end.y), Plane(Vector3.DOWN, -box.position.y),
		Plane(Vector3.BACK, box.end.z), Plane(Vector3.FORWARD, -box.position.z),
	]
	for plane in planes:
		if _aabb_side(g.get_aabb(), plane) < 0:
			continue
		g = GAMSShatterSlicer.clip(g, plane, uv_scale, CROP_TAG)
		if g.is_empty():
			break
	return g


## Tag for faces on the bisector plane between seeds [param a] and [param b].
static func pair_tag(a: int, b: int) -> int:
	return mini(a, b) * 65536 + maxi(a, b)


## Seeds for breaking only the region around [param impact_point]:
## [param inner_count] points inside [param radius] (these become fragments)
## and [param outer_count] points elsewhere that bound them.
## Returns [seeds, detached_count]; the first detached_count seeds are the inner ones.
static func generate_partial_seeds(box: AABB, impact_point: Vector3, radius: float,
		inner_count: int, outer_count: int, rng: RandomNumberGenerator) -> Array:
	var seeds := PackedVector3Array()
	var inner := box.grow(-box.get_shortest_axis_size() * 0.02)
	var center := inner.get_center()
	# Axes along which the mesh is thin compared to the radius (e.g. wall
	# thickness). Seeds stay near the middle there: seeds spread through a thin
	# axis create cut planes almost parallel to the big faces, which gives
	# sliver pieces and fragile caps.
	var thin := Vector3.ZERO
	for ax in 3:
		if inner.size[ax] < radius * 1.5:
			thin[ax] = 1.0
	var flat := Vector3.ONE - thin
	var flatten := func(q: Vector3, keep_inside: bool) -> Vector3:
		for ax in 3:
			if thin[ax] > 0.0:
				# Exactly centred: any offset between two seeds along a thin
				# axis tilts their cut plane towards the big faces.
				q[ax] = center[ax]
		return q.clamp(inner.position, inner.end) if keep_inside else q
	var random_dir := func() -> Vector3:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * flat
		return d.normalized() if d.length_squared() > 1e-12 else Vector3.RIGHT
	var dist := func(q: Vector3) -> float:
		return ((q - impact_point) * flat).length()

	for i in inner_count:
		var p := impact_point
		for attempt in 16:
			p = impact_point + random_dir.call() * radius * pow(rng.randf(), 1.0 / 2.5)
			if inner.has_point(p):
				break
		seeds.append(flatten.call(p, true))
	# A shell of seeds just outside the radius keeps the broken-off cells
	# tight around the hit; a few far seeds keep the rest from being one cell.
	# Only the broken-off cells are computed, so extra bounding seeds are cheap.
	var shell := maxi(24, outer_count)
	for i in shell + 12:
		var p := Vector3.INF
		for attempt in 32:
			var q: Vector3
			if i < shell:
				q = impact_point + random_dir.call() * radius * rng.randf_range(1.1, 1.45)
			else:
				q = inner.position + Vector3(rng.randf(), rng.randf(), rng.randf()) * inner.size
			# Bounding seeds may lie outside the mesh: pulling them inside next
			# to an edge would leave a paper-thin strip of wall standing there.
			q = flatten.call(q, false)
			if dist.call(q) > radius * 1.05:
				p = q
				break
		if p != Vector3.INF:
			seeds.append(p)
	return [seeds, inner_count]


## Breaks off the cells of the first [param detached_count] seeds.
## Returns [Array[GAMSShatterGeometry] fragments, GAMSShatterGeometry remaining].
## The remaining mesh is the original surface with the broken-off regions cut
## out, closed with the (flipped) inner faces of the fragments that border it.
## It is null if nothing remains.
## [param crop] (optional) is a box that surely contains the broken-off
## cells; cells are computed on a cut-out of it, which is much faster on big
## meshes. Cells that turn out to touch the crop are recomputed on the full mesh.
static func fracture_partial(geom: GAMSShatterGeometry, seeds: PackedVector3Array,
		detached_count: int, uv_scale := 1.0, crop := AABB()) -> Array:
	var fragments: Array[GAMSShatterGeometry] = []
	var frag_index: Array[int] = []
	recomputed = 0
	var work := geom
	if crop.has_volume() and not crop.encloses(geom.get_aabb()):
		work = _crop(geom, crop, uv_scale)
	for i in detached_count:
		var cell := compute_cell(work, seeds, i, uv_scale)
		if cell != null and work != geom and cell.tags.has(CROP_TAG):
			recomputed += 1
			cell = compute_cell(geom, seeds, i, uv_scale)
		if cell != null and not cell.is_empty():
			fragments.append(cell)
			frag_index.append(i)

	# Only triangles near the broken-off cells need cutting; the rest is
	# copied over untouched.
	var near_box := AABB()
	for f in fragments.size():
		var fb := fragments[f].get_aabb()
		near_box = fb if f == 0 else near_box.merge(fb)
	near_box = near_box.grow(1e-3)
	var near := geom.make_empty_like()
	var remaining := geom.make_empty_like()
	for t in geom.triangle_count():
		var i := t * 3
		var tb := AABB(geom.positions[i], Vector3.ZERO).expand(geom.positions[i + 1]).expand(geom.positions[i + 2])
		if near_box.intersects(tb.grow(1e-5)):
			near.copy_triangle(geom, t)
		else:
			remaining.copy_triangle(geom, t)
	for f in fragments.size():
		near = _cut_out_cell(near, fragments[f], seeds, frag_index[f])
	for t in near.triangle_count():
		remaining.copy_triangle(near, t)

	# Close the hole with the fragments' faces that touch kept cells, flipped.
	for f in fragments.size():
		var cell := fragments[f]
		for t in cell.triangle_count():
			var tag := cell.tags[t]
			if tag < 0:
				continue
			var a := tag / 65536
			var b := tag % 65536
			var other := b if a == frag_index[f] else a
			if other < detached_count:
				continue
			var i := t * 3
			remaining.add_triangle(cell.positions[i], cell.positions[i + 2], cell.positions[i + 1],
					-cell.normals[i], -cell.normals[i + 2], -cell.normals[i + 1],
					cell.uvs[i], cell.uvs[i + 2], cell.uvs[i + 1], cell.surfaces[t], -1)
	for t in remaining.triangle_count():
		remaining.tags[t] = -1
	if remaining.is_empty():
		return [fragments, null]
	return [fragments, remaining]


## Removes the surface parts of [param geom] that lie inside the fragment
## [param cell] (Voronoi cell of seed [param index]). Leaves the hole open.
static func _cut_out_cell(geom: GAMSShatterGeometry, cell: GAMSShatterGeometry,
		seeds: PackedVector3Array, index: int) -> GAMSShatterGeometry:
	# All bisector planes of the cell, nearest first. Using only the planes
	# that produced faces on the fragment is wrong for concave meshes (e.g. a
	# wall that already has holes).
	var s := seeds[index]
	var others: Array[int] = []
	for j in seeds.size():
		if j != index and not seeds[j].is_equal_approx(s):
			others.append(j)
	others.sort_custom(func(a: int, b: int) -> bool:
		return s.distance_squared_to(seeds[a]) < s.distance_squared_to(seeds[b]))
	var planes: Array[Plane] = []
	for j in others:
		var o := seeds[j]
		planes.append(Plane((o - s).normalized(), (s + o) * 0.5))

	var eps := GAMSShatterSlicer.EPSILON
	var box := cell.get_aabb().grow(1e-4)
	var out := geom.make_empty_like()
	for t in geom.triangle_count():
		var i := t * 3
		var tri_box := AABB(geom.positions[i], Vector3.ZERO).expand(geom.positions[i + 1]).expand(geom.positions[i + 2])
		if not box.intersects(tri_box.grow(1e-5)):
			out.copy_triangle(geom, t)
			continue
		var piece := geom.make_empty_like()
		piece.copy_triangle(geom, t)
		for plane in planes:
			# Cheap side test before clipping.
			var dmin := INF
			var dmax := -INF
			for p in piece.positions:
				var d := plane.distance_to(p)
				dmin = minf(dmin, d)
				dmax = maxf(dmax, d)
			if dmin > eps:
				for k in piece.triangle_count():
					out.copy_triangle(piece, k)
				piece = null
				break
			if dmax <= eps:
				continue
			# Shifted by 2 epsilon so front and back don't both keep the thin
			# band around the plane (that would duplicate sliver triangles).
			var front := GAMSShatterSlicer.clip(piece, Plane(-plane.normal, -plane.d - 2.0 * eps), 1.0, -1, false)
			for k in front.triangle_count():
				out.copy_triangle(front, k)
			piece = GAMSShatterSlicer.clip(piece, plane, 1.0, -1, false)
			if piece.is_empty():
				piece = null
				break
		# Whatever is behind every plane is inside the cell: dropped.
	return out


## -1: box fully behind plane, +1: fully in front, 0: straddles.
static func _aabb_side(box: AABB, plane: Plane) -> int:
	var c := box.get_center()
	var e := box.size * 0.5
	var r := absf(plane.normal.x) * e.x + absf(plane.normal.y) * e.y + absf(plane.normal.z) * e.z
	var d := plane.distance_to(c)
	if d + r <= GAMSShatterSlicer.EPSILON:
		return -1
	if d - r > GAMSShatterSlicer.EPSILON:
		return 1
	return 0
