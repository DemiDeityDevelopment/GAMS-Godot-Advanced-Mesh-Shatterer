#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/plane.hpp>

namespace godot {

// Native implementation of the hot paths of the Mesh Shatterer addon.
// Geometry is exchanged as a Dictionary with the keys
//   positions (PackedVector3Array, 3 per triangle), normals, uvs (PackedVector2Array),
//   surfaces (PackedInt32Array, 1 per triangle), tags (PackedInt32Array, 1 per triangle),
//   interior_surface (int), winding_sign (float)
// which mirrors GAMSShatterGeometry in GDScript. All methods are pure functions and
// safe to call from worker threads.
class GAMSShatterKernel : public RefCounted {
	GDCLASS(GAMSShatterKernel, RefCounted)

protected:
	static void _bind_methods();

public:
	// Voronoi cells of every seed (empty cells are skipped).
	static Array fracture(const Dictionary &p_geom, const PackedVector3Array &p_seeds, double p_uv_scale);

	// Breaks off the area around p_impact. Returns {"cells": Array[Dictionary],
	// "remaining": Dictionary or null}, like GAMSFractureData.compute_partial.
	// Parts whose lowest point (height = p_height_axis.dot(p)) is above
	// p_anchor_y fall off (NAN: keep the biggest). p_simplify merges flat
	// regions of what stays (off for meshes that keep their subdivision).
	static Dictionary compute_partial(const Dictionary &p_geom, const Vector3 &p_impact, double p_radius,
			int p_count, int64_t p_seed, double p_uv_scale, double p_anchor_y, const Vector3 &p_height_axis,
			bool p_simplify = true);

	// Re-triangulates flat regions (see GAMSShatterSimplify).
	static Dictionary merge_coplanar(const Dictionary &p_geom, const AABB &p_dirty);

	// Cuts a closed mesh in two along p_plane: [behind, in front] (null if empty).
	static Array slice(const Dictionary &p_geom, const Plane &p_plane, double p_uv_scale);
	static Variant clip_convex(const Dictionary &p_geom, const Array &p_planes, double p_uv_scale);

	// Turns cells into ready-to-upload mesh data (worker-thread safe):
	// [{offset, volume, hull, surfaces: Array[mesh arrays], surface_map, interior_ids}].
	static Array prepare_fragments(const Array &p_cells);
	// Mesh arrays of one geometry in place: {surfaces, surface_map, interior_ids}.
	static Dictionary mesh_surfaces(const Dictionary &p_geom);

	// Splits triangles until no edge is longer than p_max_edge (conforming,
	// see GAMSShatterDent.refine).
	static Dictionary refine(const Dictionary &p_geom, double p_max_edge, int p_max_triangles);
	// Notch: the mesh minus a convex box (see GAMSShatterNotch.carve). Null if the
	// box doesn't touch the mesh.
	static Variant carve(const Dictionary &p_geom, const Array &p_planes, const PackedVector3Array &p_corners,
			double p_uv_scale, int p_tag, bool p_generous_crop, bool p_open_surface);
	// Subdivides and indexes a geometry for denting (see GAMSShatterDent.build).
	static Dictionary dent_mesh(const Dictionary &p_geom, double p_max_edge, int p_max_triangles);
	// Connected parts (see GAMSFractureData.split_components).
	static Array split_parts(const Dictionary &p_geom, double p_tolerance);
	// Snaps nearby points together, drops collapsed triangles.
	static Dictionary weld_geometry(const Dictionary &p_geom, double p_tolerance);
	static PackedVector3Array reduce_hull(const PackedVector3Array &p_points);
	static bool is_roughly_convex(const PackedVector3Array &p_positions, double p_winding, double p_tolerance);
	static Array compound_hulls(const PackedVector3Array &p_points, const PackedVector3Array &p_seeds);
	// Makes a soup watertight: welds corners closer than p_tolerance, splits
	// triangles at corners lying on their edges (T-junctions; only inside
	// p_region if it has a volume) and, with p_close_holes, fills edge loops
	// that belong to one face only with interior faces.
	static Dictionary repair_geometry(const Dictionary &p_geom, double p_tolerance, const AABB &p_region,
			bool p_close_holes);

	static String get_version();
};

} // namespace godot
