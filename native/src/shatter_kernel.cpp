// Native port of the Mesh Shatterer geometry kernel.
// Mirrors addons/mesh_shatterer/core/*.gd (ShatterSlicer, VoronoiFracture,
// ShatterSimplify and the partial-break parts of FractureData).

#include "shatter_kernel.h"

#include <godot_cpp/classes/geometry2d.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/plane.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <random>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <vector>

using namespace godot;

namespace {

constexpr double EPSILON = 1e-6;
constexpr double WELD_SCALE = 1e5;
constexpr int CROP_TAG = -2;

// ---------------------------------------------------------------- keys

struct Key {
	int64_t x, y, z;
	bool operator==(const Key &o) const { return x == o.x && y == o.y && z == o.z; }
	bool operator!=(const Key &o) const { return !(*this == o); }
	bool operator<(const Key &o) const {
		if (x != o.x) return x < o.x;
		if (y != o.y) return y < o.y;
		return z < o.z;
	}
};

struct KeyHash {
	size_t operator()(const Key &k) const {
		uint64_t h = (uint64_t)k.x * 73856093ULL;
		h ^= (uint64_t)k.y * 19349663ULL + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		h ^= (uint64_t)k.z * 83492791ULL + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
		return (size_t)h;
	}
};

struct EdgeKey {
	Key a, b;
	bool operator==(const EdgeKey &o) const { return a == o.a && b == o.b; }
};

struct EdgeHash {
	size_t operator()(const EdgeKey &e) const {
		KeyHash h;
		return h(e.a) * 31 + h(e.b);
	}
};

inline Key weld_key(const Vector3 &p) {
	return Key{ (int64_t)std::llround(p.x * WELD_SCALE), (int64_t)std::llround(p.y * WELD_SCALE),
		(int64_t)std::llround(p.z * WELD_SCALE) };
}

inline int pair_tag(int a, int b) {
	return std::min(a, b) * 65536 + std::max(a, b);
}

// ---------------------------------------------------------------- geometry

struct Geom {
	std::vector<Vector3> p;
	std::vector<Vector3> n;
	std::vector<Vector2> uv;
	std::vector<int> surf;
	std::vector<int> tag;
	int interior = 0;
	double winding = -1.0;

	int tri_count() const { return (int)surf.size(); }
	bool empty() const { return surf.empty(); }

	Geom like() const {
		Geom g;
		g.interior = interior;
		g.winding = winding;
		return g;
	}

	void add(const Vector3 &p0, const Vector3 &p1, const Vector3 &p2,
			const Vector3 &n0, const Vector3 &n1, const Vector3 &n2,
			const Vector2 &u0, const Vector2 &u1, const Vector2 &u2, int s, int t) {
		p.push_back(p0);
		p.push_back(p1);
		p.push_back(p2);
		n.push_back(n0);
		n.push_back(n1);
		n.push_back(n2);
		uv.push_back(u0);
		uv.push_back(u1);
		uv.push_back(u2);
		surf.push_back(s);
		tag.push_back(t);
	}

	void copy_tri(const Geom &src, int t) {
		int i = t * 3;
		add(src.p[i], src.p[i + 1], src.p[i + 2], src.n[i], src.n[i + 1], src.n[i + 2],
				src.uv[i], src.uv[i + 1], src.uv[i + 2], src.surf[t], src.tag[t]);
	}

	AABB aabb() const {
		if (p.empty()) return AABB();
		AABB box(p[0], Vector3());
		for (const Vector3 &v : p) box.expand_to(v);
		return box;
	}

	double volume() const {
		double v = 0.0;
		for (size_t i = 0; i < p.size(); i += 3) {
			v += (double)p[i].dot(p[i + 1].cross(p[i + 2]));
		}
		return v / 6.0 * winding;
	}

	double area() const {
		double a = 0.0;
		for (size_t i = 0; i < p.size(); i += 3) {
			a += (p[i + 1] - p[i]).cross(p[i + 2] - p[i]).length() * 0.5;
		}
		return a;
	}
};

Geom from_dict(const Dictionary &d) {
	Geom g;
	PackedVector3Array pos = d.get("positions", PackedVector3Array());
	PackedVector3Array nor = d.get("normals", PackedVector3Array());
	PackedVector2Array uvs = d.get("uvs", PackedVector2Array());
	PackedInt32Array sur = d.get("surfaces", PackedInt32Array());
	PackedInt32Array tags = d.get("tags", PackedInt32Array());
	g.interior = (int)d.get("interior_surface", 0);
	g.winding = (double)d.get("winding_sign", -1.0);
	g.p.assign(pos.ptr(), pos.ptr() + pos.size());
	g.n.assign(nor.ptr(), nor.ptr() + nor.size());
	g.uv.assign(uvs.ptr(), uvs.ptr() + uvs.size());
	g.surf.assign(sur.ptr(), sur.ptr() + sur.size());
	if (tags.size() == sur.size()) {
		g.tag.assign(tags.ptr(), tags.ptr() + tags.size());
	} else {
		g.tag.assign(g.surf.size(), -1);
	}
	// Defensive: keep arrays consistent.
	size_t tris = g.surf.size();
	g.n.resize(tris * 3, Vector3(0, 1, 0));
	g.uv.resize(tris * 3, Vector2());
	g.p.resize(tris * 3);
	return g;
}

Dictionary to_dict(const Geom &g) {
	Dictionary d;
	PackedVector3Array pos;
	PackedVector3Array nor;
	PackedVector2Array uvs;
	PackedInt32Array sur;
	PackedInt32Array tags;
	pos.resize(g.p.size());
	nor.resize(g.n.size());
	uvs.resize(g.uv.size());
	sur.resize(g.surf.size());
	tags.resize(g.tag.size());
	if (!g.p.empty()) std::copy(g.p.begin(), g.p.end(), pos.ptrw());
	if (!g.n.empty()) std::copy(g.n.begin(), g.n.end(), nor.ptrw());
	if (!g.uv.empty()) std::copy(g.uv.begin(), g.uv.end(), uvs.ptrw());
	if (!g.surf.empty()) std::copy(g.surf.begin(), g.surf.end(), sur.ptrw());
	if (!g.tag.empty()) std::copy(g.tag.begin(), g.tag.end(), tags.ptrw());
	d["positions"] = pos;
	d["normals"] = nor;
	d["uvs"] = uvs;
	d["surfaces"] = sur;
	d["tags"] = tags;
	d["interior_surface"] = g.interior;
	d["winding_sign"] = g.winding;
	return d;
}

// ---------------------------------------------------------------- 2D helpers

double signed_area(const std::vector<Vector2> &poly) {
	double a = 0.0;
	size_t n = poly.size();
	for (size_t i = 0; i < n; i++) {
		const Vector2 &p = poly[i];
		const Vector2 &q = poly[(i + 1) % n];
		a += (double)p.x * q.y - (double)p.y * q.x;
	}
	return a * 0.5;
}

bool point_in_polygon(const Vector2 &pt, const std::vector<Vector2> &poly) {
	bool inside = false;
	size_t n = poly.size();
	for (size_t i = 0, j = n - 1; i < n; j = i++) {
		const Vector2 &a = poly[i];
		const Vector2 &b = poly[j];
		if (((a.y > pt.y) != (b.y > pt.y)) &&
				(pt.x < (b.x - a.x) * (pt.y - a.y) / (b.y - a.y) + a.x)) {
			inside = !inside;
		}
	}
	return inside;
}

inline double cross2(const Vector2 &a, const Vector2 &b) {
	return (double)a.x * b.y - (double)a.y * b.x;
}

bool segments_intersect(const Vector2 &a, const Vector2 &b, const Vector2 &c, const Vector2 &d) {
	Vector2 r = b - a;
	Vector2 s = d - c;
	double denom = cross2(r, s);
	if (std::abs(denom) < 1e-14) return false;
	double t = cross2(c - a, s) / denom;
	double u = cross2(c - a, r) / denom;
	return t >= 0.0 && t <= 1.0 && u >= 0.0 && u <= 1.0;
}

bool segment_hits_poly(const Vector2 &a, const Vector2 &b, const std::vector<Vector2> &poly) {
	size_t n = poly.size();
	for (size_t i = 0; i < n; i++) {
		const Vector2 &c = poly[i];
		const Vector2 &d = poly[(i + 1) % n];
		if (c.is_equal_approx(a) || c.is_equal_approx(b) || d.is_equal_approx(a) || d.is_equal_approx(b)) continue;
		if (segments_intersect(a, b, c, d)) return true;
	}
	return false;
}

void plane_basis(const Vector3 &n, Vector3 &u, Vector3 &v) {
	u = n.cross(std::abs(n.y) < 0.9 ? Vector3(0, 1, 0) : Vector3(1, 0, 0)).normalized();
	v = n.cross(u);
}

std::vector<int> triangulate_2d(const std::vector<Vector2> &poly) {
	PackedVector2Array arr;
	arr.resize(poly.size());
	if (!poly.empty()) std::copy(poly.begin(), poly.end(), arr.ptrw());
	PackedInt32Array idx = Geometry2D::get_singleton()->triangulate_polygon(arr);
	return std::vector<int>(idx.ptr(), idx.ptr() + idx.size());
}

// Connects holes to their outer polygon with zero-width bridges.
void merge_holes(std::vector<Vector2> &o2, std::vector<Vector3> &o3, std::vector<int> holes,
		const std::vector<std::vector<Vector2>> &polys, const std::vector<std::vector<Vector3>> &polys3) {
	auto max_x = [&](int h) {
		double m = -INFINITY;
		for (const Vector2 &p : polys[h]) m = std::max(m, (double)p.x);
		return m;
	};
	std::sort(holes.begin(), holes.end(), [&](int a, int b) { return max_x(a) > max_x(b); });
	for (int hi : holes) {
		const std::vector<Vector2> &h2 = polys[hi];
		const std::vector<Vector3> &h3 = polys3[hi];
		size_t hm = 0;
		for (size_t k = 0; k < h2.size(); k++) {
			if (h2[k].x > h2[hm].x) hm = k;
		}
		Vector2 hp = h2[hm];
		int best = -1;
		double best_d = INFINITY;
		for (size_t k = 0; k < o2.size(); k++) {
			double d = hp.distance_squared_to(o2[k]);
			if (d >= best_d) continue;
			bool blocked = segment_hits_poly(hp, o2[k], o2);
			for (size_t q = 0; q < holes.size() && !blocked; q++) {
				blocked = segment_hits_poly(hp, o2[k], polys[holes[q]]);
			}
			if (blocked) continue;
			best = (int)k;
			best_d = d;
		}
		if (best < 0) continue;
		std::vector<Vector2> n2;
		std::vector<Vector3> n3;
		for (int k = 0; k <= best; k++) {
			n2.push_back(o2[k]);
			n3.push_back(o3[k]);
		}
		for (size_t k = 0; k <= h2.size(); k++) {
			size_t j = (hm + k) % h2.size();
			n2.push_back(h2[j]);
			n3.push_back(h3[j]);
		}
		for (size_t k = best; k < o2.size(); k++) {
			n2.push_back(o2[k]);
			n3.push_back(o3[k]);
		}
		o2.swap(n2);
		o3.swap(n3);
	}
}

// Triangulates closed planar loops (outers and holes, any orientation).
std::vector<Vector3> triangulate_loops(const std::vector<std::vector<Vector3>> &loops, const Vector3 &n, bool want_ccw) {
	std::vector<Vector3> result;
	Vector3 u, v;
	plane_basis(n, u, v);
	std::vector<std::vector<Vector2>> polys;
	std::vector<std::vector<Vector3>> polys3;
	for (const std::vector<Vector3> &loop3 : loops) {
		std::vector<Vector2> p2(loop3.size());
		for (size_t i = 0; i < loop3.size(); i++) p2[i] = Vector2(loop3[i].dot(u), loop3[i].dot(v));
		if (std::abs(signed_area(p2)) < 1e-12) continue;
		polys.push_back(std::move(p2));
		polys3.push_back(loop3);
	}
	size_t count = polys.size();
	std::vector<int> depth(count, 0), parent(count, -1);
	std::vector<double> areas(count);
	for (size_t i = 0; i < count; i++) areas[i] = std::abs(signed_area(polys[i]));
	for (size_t i = 0; i < count; i++) {
		double best_area = INFINITY;
		for (size_t j = 0; j < count; j++) {
			if (i == j || areas[j] <= areas[i]) continue;
			if (point_in_polygon(polys[i][0], polys[j])) {
				depth[i]++;
				if (areas[j] < best_area) {
					best_area = areas[j];
					parent[i] = (int)j;
				}
			}
		}
	}
	for (size_t i = 0; i < count; i++) {
		bool ccw = signed_area(polys[i]) > 0.0;
		bool want = depth[i] % 2 == 0;
		if (ccw != want) {
			std::reverse(polys[i].begin(), polys[i].end());
			std::reverse(polys3[i].begin(), polys3[i].end());
		}
	}
	for (size_t i = 0; i < count; i++) {
		if (depth[i] % 2 != 0) continue;
		std::vector<int> holes;
		for (size_t j = 0; j < count; j++) {
			if (parent[j] == (int)i && depth[j] % 2 == 1) holes.push_back((int)j);
		}
		std::vector<Vector2> outer2 = polys[i];
		std::vector<Vector3> outer3 = polys3[i];
		if (!holes.empty()) merge_holes(outer2, outer3, holes, polys, polys3);
		std::vector<int> idx = triangulate_2d(outer2);
		if (idx.empty() && !holes.empty()) {
			outer2 = polys[i];
			outer3 = polys3[i];
			idx = triangulate_2d(outer2);
		}
		for (size_t k = 0; k + 2 < idx.size(); k += 3) {
			int a = idx[k], b = idx[k + 1], c = idx[k + 2];
			double area = cross2(outer2[b] - outer2[a], outer2[c] - outer2[a]);
			if ((area > 0.0) != want_ccw) std::swap(b, c);
			result.push_back(outer3[a]);
			result.push_back(outer3[b]);
			result.push_back(outer3[c]);
		}
	}
	return result;
}

// Cut points closer than this are the same loop corner (float noise and tiny
// T-junction offsets on already fractured meshes would otherwise split loops).
constexpr double LOOP_TOLERANCE = 1e-4;

// Groups points within tol of each other (transitively); returns the
// representative index per point.
std::vector<int> cluster_points(const std::vector<Vector3> &pts, double tol) {
	std::vector<int> parent(pts.size());
	for (size_t i = 0; i < pts.size(); i++) parent[i] = (int)i;
	auto find = [&](int x) {
		while (parent[x] != x) {
			parent[x] = parent[parent[x]];
			x = parent[x];
		}
		return x;
	};
	double inv = 1.0 / tol;
	std::unordered_map<Key, std::vector<int>, KeyHash> grid;
	for (size_t i = 0; i < pts.size(); i++) {
		const Vector3 &p = pts[i];
		Key c{ (int64_t)std::floor(p.x * inv), (int64_t)std::floor(p.y * inv), (int64_t)std::floor(p.z * inv) };
		for (int dx = -1; dx <= 1; dx++) {
			for (int dy = -1; dy <= 1; dy++) {
				for (int dz = -1; dz <= 1; dz++) {
					auto it = grid.find(Key{ c.x + dx, c.y + dy, c.z + dz });
					if (it == grid.end()) continue;
					for (int j : it->second) {
						if (pts[j].distance_to(p) <= tol) {
							int ri = find((int)i), rj = find(j);
							if (ri != rj) parent[ri] = rj;
						}
					}
				}
			}
		}
		grid[c].push_back((int)i);
	}
	for (size_t i = 0; i < pts.size(); i++) parent[i] = find((int)i);
	return parent;
}

// Chains undirected segments into closed loops.
std::vector<std::vector<Vector3>> build_loops(const std::vector<Vector3> &sa, const std::vector<Vector3> &sb) {
	std::unordered_map<Key, std::vector<Key>, KeyHash> adj;
	std::unordered_map<Key, Vector3, KeyHash> pos;
	std::vector<Key> order;
	std::vector<Vector3> ends(sa);
	ends.insert(ends.end(), sb.begin(), sb.end());
	std::vector<int> cluster = cluster_points(ends, LOOP_TOLERANCE);
	size_t n = sa.size();
	for (size_t i = 0; i < n; i++) {
		Key ka{ cluster[i], 0, 0 };
		Key kb{ cluster[n + i], 0, 0 };
		if (ka == kb) continue;
		if (!adj.count(ka)) {
			adj[ka] = {};
			pos[ka] = sa[i];
			order.push_back(ka);
		}
		if (!adj.count(kb)) {
			adj[kb] = {};
			pos[kb] = sb[i];
			order.push_back(kb);
		}
		std::vector<Key> &la = adj[ka];
		if (std::find(la.begin(), la.end(), kb) != la.end()) continue;
		la.push_back(kb);
		adj[kb].push_back(ka);
	}
	// Sliver triangles lying in the cut plane give no cut segment, which leaves
	// small gaps in a cap outline: join loose ends pairwise, nearest first.
	{
		std::vector<Key> loose;
		AABB box;
		bool first = true;
		for (const Key &k : order) {
			const Vector3 &p = pos[k];
			if (first) {
				box = AABB(p, Vector3());
				first = false;
			} else {
				box.expand_to(p);
			}
			if (adj[k].size() % 2 == 1) loose.push_back(k);
		}
		if (loose.size() >= 2) {
			double max_gap = std::min((double)box.size.length() * 0.02, 0.05);
			std::vector<std::tuple<double, int, int>> pairs;
			for (size_t i = 0; i < loose.size(); i++) {
				for (size_t j = i + 1; j < loose.size(); j++) {
					double d = pos[loose[i]].distance_to(pos[loose[j]]);
					if (d <= max_gap) pairs.emplace_back(d, (int)i, (int)j);
				}
			}
			std::sort(pairs.begin(), pairs.end());
			std::vector<bool> used(loose.size(), false);
			for (auto &e : pairs) {
				int i = std::get<1>(e), j = std::get<2>(e);
				if (used[i] || used[j]) continue;
				used[i] = used[j] = true;
				adj[loose[i]].push_back(loose[j]);
				adj[loose[j]].push_back(loose[i]);
			}
		}
	}
	std::vector<std::vector<Vector3>> loops;
	for (const Key &start : order) {
		while (!adj[start].empty()) {
			std::vector<Vector3> loop;
			Key cur = start;
			while (true) {
				loop.push_back(pos[cur]);
				std::vector<Key> &nb = adj[cur];
				if (nb.empty()) break;
				Key nxt = nb.back();
				nb.pop_back();
				std::vector<Key> &back = adj[nxt];
				auto it = std::find(back.begin(), back.end(), cur);
				if (it != back.end()) back.erase(it);
				cur = nxt;
				if (cur == start) break;
			}
			if (cur == start && loop.size() >= 3) loops.push_back(std::move(loop));
		}
	}
	return loops;
}

// ---------------------------------------------------------------- slicer

void add_cap(Geom &g, const Plane &plane, const std::vector<Vector3> &sa, const std::vector<Vector3> &sb,
		double uv_scale, int tag) {
	std::vector<std::vector<Vector3>> loops = build_loops(sa, sb);
	if (loops.empty()) return;
	Vector3 n = plane.normal;
	Vector3 u, v;
	plane_basis(n, u, v);
	std::vector<Vector3> tris = triangulate_loops(loops, n, g.winding > 0.0);
	float s = (float)uv_scale;
	for (size_t k = 0; k + 2 < tris.size(); k += 3) {
		const Vector3 &p0 = tris[k];
		const Vector3 &p1 = tris[k + 1];
		const Vector3 &p2 = tris[k + 2];
		g.add(p0, p1, p2, n, n, n,
				Vector2(p0.dot(u), p0.dot(v)) * s, Vector2(p1.dot(u), p1.dot(v)) * s,
				Vector2(p2.dot(u), p2.dot(v)) * s, g.interior, tag);
	}
}

// Keeps the part behind the plane (distance <= EPSILON); caps the cut.
Geom clip(const Geom &g, const Plane &plane, double uv_scale, int tag, bool cap) {
	Geom out = g.like();
	std::vector<Vector3> sa, sb;
	Vector3 tp[3];
	double td[3];
	bool to[3];
	for (int t = 0; t < g.tri_count(); t++) {
		int base = t * 3;
		int n_out = 0;
		for (int k = 0; k < 3; k++) {
			tp[k] = g.p[base + k];
			td[k] = plane.distance_to(tp[k]);
			to[k] = td[k] > EPSILON;
			if (to[k]) n_out++;
		}
		if (n_out == 0) {
			out.copy_tri(g, t);
			continue;
		}
		if (n_out == 3) continue;
		Vector3 pp[4], pn[4];
		Vector2 pu[4];
		int pc = 0;
		Vector3 cut[2];
		int cc = 0;
		for (int k = 0; k < 3; k++) {
			int a = k, b = (k + 1) % 3;
			if (!to[a]) {
				pp[pc] = tp[a];
				pn[pc] = g.n[base + a];
				pu[pc] = g.uv[base + a];
				pc++;
			}
			if (to[a] != to[b]) {
				int i_in = !to[a] ? a : b;
				int i_out = i_in == a ? b : a;
				float f = (float)(td[i_in] / (td[i_in] - td[i_out]));
				Vector3 p = tp[i_in].lerp(tp[i_out], f);
				pp[pc] = p;
				pn[pc] = g.n[base + i_in].lerp(g.n[base + i_out], f).normalized();
				pu[pc] = g.uv[base + i_in].lerp(g.uv[base + i_out], f);
				pc++;
				if (cc < 2) cut[cc] = p;
				cc++;
			}
		}
		for (int k = 1; k + 1 < pc; k++) {
			out.add(pp[0], pp[k], pp[k + 1], pn[0], pn[k], pn[k + 1], pu[0], pu[k], pu[k + 1], g.surf[t], g.tag[t]);
		}
		if (cc == 2) {
			sa.push_back(cut[0]);
			sb.push_back(cut[1]);
		}
	}
	if (cap && !out.empty() && !sa.empty()) add_cap(out, plane, sa, sb, uv_scale, tag);
	return out;
}

// ---------------------------------------------------------------- voronoi

int aabb_side(const AABB &box, const Plane &plane) {
	Vector3 c = box.get_center();
	Vector3 e = box.size * 0.5f;
	double r = std::abs(plane.normal.x) * e.x + std::abs(plane.normal.y) * e.y + std::abs(plane.normal.z) * e.z;
	double d = plane.distance_to(c);
	if (d + r <= EPSILON) return -1;
	if (d - r > EPSILON) return 1;
	return 0;
}

std::vector<int> others_by_distance(const std::vector<Vector3> &seeds, int index) {
	const Vector3 &s = seeds[index];
	std::vector<int> others;
	for (int j = 0; j < (int)seeds.size(); j++) {
		if (j != index && !seeds[j].is_equal_approx(s)) others.push_back(j);
	}
	std::sort(others.begin(), others.end(), [&](int a, int b) {
		return s.distance_squared_to(seeds[a]) < s.distance_squared_to(seeds[b]);
	});
	return others;
}

// Returns false (and leaves cell empty) if the cell doesn't intersect the mesh.
bool compute_cell(const Geom &g, const std::vector<Vector3> &seeds, int index, double uv_scale, Geom &cell) {
	const Vector3 &s = seeds[index];
	cell = g;
	AABB box = cell.aabb();
	for (int j : others_by_distance(seeds, index)) {
		const Vector3 &o = seeds[j];
		Plane plane((o - s).normalized(), (s + o) * 0.5f);
		int side = aabb_side(box, plane);
		if (side < 0) continue;
		if (side > 0) {
			cell = Geom();
			return false;
		}
		cell = clip(cell, plane, uv_scale, pair_tag(index, j), true);
		if (cell.empty()) return false;
		box = cell.aabb();
	}
	return !cell.empty();
}

Geom crop(const Geom &g, const AABB &box, double uv_scale) {
	Geom out = g;
	Plane planes[6] = {
		Plane(Vector3(1, 0, 0), box.position.x + box.size.x), Plane(Vector3(-1, 0, 0), -box.position.x),
		Plane(Vector3(0, 1, 0), box.position.y + box.size.y), Plane(Vector3(0, -1, 0), -box.position.y),
		Plane(Vector3(0, 0, 1), box.position.z + box.size.z), Plane(Vector3(0, 0, -1), -box.position.z),
	};
	for (const Plane &plane : planes) {
		if (aabb_side(out.aabb(), plane) < 0) continue;
		out = clip(out, plane, uv_scale, CROP_TAG, true);
		if (out.empty()) break;
	}
	return out;
}

// Removes the surface of g inside the Voronoi cell of seed index (hole left open).
Geom cut_out_cell(const Geom &g, const Geom &cell, const std::vector<Vector3> &seeds, int index) {
	const Vector3 &s = seeds[index];
	std::vector<Plane> planes;
	for (int j : others_by_distance(seeds, index)) {
		const Vector3 &o = seeds[j];
		planes.emplace_back((o - s).normalized(), (s + o) * 0.5f);
	}
	AABB box = cell.aabb().grow(1e-4f);
	Geom out = g.like();
	for (int t = 0; t < g.tri_count(); t++) {
		int i = t * 3;
		AABB tb(g.p[i], Vector3());
		tb.expand_to(g.p[i + 1]);
		tb.expand_to(g.p[i + 2]);
		if (!box.intersects(tb.grow(1e-5f))) {
			out.copy_tri(g, t);
			continue;
		}
		Geom piece = g.like();
		piece.copy_tri(g, t);
		bool done = false;
		for (const Plane &plane : planes) {
			double dmin = INFINITY, dmax = -INFINITY;
			for (const Vector3 &p : piece.p) {
				double d = plane.distance_to(p);
				dmin = std::min(dmin, d);
				dmax = std::max(dmax, d);
			}
			if (dmin > EPSILON) {
				for (int k = 0; k < piece.tri_count(); k++) out.copy_tri(piece, k);
				done = true;
				break;
			}
			if (dmax <= EPSILON) continue;
			// Shifted by 2 epsilon so front and back don't both keep the band.
			Plane front_plane(-plane.normal, -plane.d - (real_t)(2.0 * EPSILON));
			Geom front = clip(piece, front_plane, 1.0, -1, false);
			for (int k = 0; k < front.tri_count(); k++) out.copy_tri(front, k);
			piece = clip(piece, plane, 1.0, -1, false);
			if (piece.empty()) {
				done = true;
				break;
			}
		}
		(void)done; // whatever is still behind every plane is inside: dropped
	}
	return out;
}

struct PartialResult {
	std::vector<Geom> cells;
	Geom remaining;
	bool has_remaining = false;
};

PartialResult fracture_partial(const Geom &g, const std::vector<Vector3> &seeds, int detached, double uv_scale, const AABB &crop_box) {
	PartialResult res;
	std::vector<int> frag_index;
	Geom cropped;
	const Geom *work = &g;
	if (crop_box.has_volume() && !crop_box.encloses(g.aabb())) {
		cropped = crop(g, crop_box, uv_scale);
		work = &cropped;
	}
	for (int i = 0; i < detached; i++) {
		Geom cell;
		bool ok = compute_cell(*work, seeds, i, uv_scale, cell);
		if (ok && work != &g && std::find(cell.tag.begin(), cell.tag.end(), CROP_TAG) != cell.tag.end()) {
			ok = compute_cell(g, seeds, i, uv_scale, cell);
		}
		if (ok && !cell.empty()) {
			res.cells.push_back(std::move(cell));
			frag_index.push_back(i);
		}
	}

	AABB near_box;
	for (size_t f = 0; f < res.cells.size(); f++) {
		AABB fb = res.cells[f].aabb();
		near_box = f == 0 ? fb : near_box.merge(fb);
	}
	near_box = near_box.grow(1e-3f);
	Geom near_g = g.like();
	Geom remaining = g.like();
	for (int t = 0; t < g.tri_count(); t++) {
		int i = t * 3;
		AABB tb(g.p[i], Vector3());
		tb.expand_to(g.p[i + 1]);
		tb.expand_to(g.p[i + 2]);
		if (!res.cells.empty() && near_box.intersects(tb.grow(1e-5f))) {
			near_g.copy_tri(g, t);
		} else {
			remaining.copy_tri(g, t);
		}
	}
	for (size_t f = 0; f < res.cells.size(); f++) {
		near_g = cut_out_cell(near_g, res.cells[f], seeds, frag_index[f]);
	}
	for (int t = 0; t < near_g.tri_count(); t++) remaining.copy_tri(near_g, t);

	// Close the hole with the fragments' faces that touch kept cells, flipped.
	for (size_t f = 0; f < res.cells.size(); f++) {
		const Geom &cell = res.cells[f];
		for (int t = 0; t < cell.tri_count(); t++) {
			int tg = cell.tag[t];
			if (tg < 0) continue;
			int a = tg / 65536, b = tg % 65536;
			int other = a == frag_index[f] ? b : a;
			if (other < detached) continue;
			int i = t * 3;
			remaining.add(cell.p[i], cell.p[i + 2], cell.p[i + 1], -cell.n[i], -cell.n[i + 2], -cell.n[i + 1],
					cell.uv[i], cell.uv[i + 2], cell.uv[i + 1], cell.surf[t], -1);
		}
	}
	std::fill(remaining.tag.begin(), remaining.tag.end(), -1);
	res.has_remaining = !remaining.empty();
	res.remaining = std::move(remaining);
	return res;
}

// ---------------------------------------------------------------- weld / components

void weld(Geom &g, double tolerance) {
	double inv = 1.0 / tolerance;
	std::unordered_map<Key, Vector3, KeyHash> grid;
	for (size_t i = 0; i < g.p.size(); i++) {
		Vector3 p = g.p[i];
		Key c{ (int64_t)std::floor(p.x * inv), (int64_t)std::floor(p.y * inv), (int64_t)std::floor(p.z * inv) };
		bool snapped = false;
		for (int dx = -1; dx <= 1 && !snapped; dx++) {
			for (int dy = -1; dy <= 1 && !snapped; dy++) {
				for (int dz = -1; dz <= 1 && !snapped; dz++) {
					auto it = grid.find(Key{ c.x + dx, c.y + dy, c.z + dz });
					if (it != grid.end() && it->second.distance_to(p) <= tolerance) {
						g.p[i] = it->second;
						snapped = true;
					}
				}
			}
		}
		if (!snapped) grid[c] = p;
	}
	Geom out = g.like();
	for (int t = 0; t < g.tri_count(); t++) {
		int i = t * 3;
		if (g.p[i] == g.p[i + 1] || g.p[i + 1] == g.p[i + 2] || g.p[i] == g.p[i + 2]) continue;
		out.copy_tri(g, t);
	}
	g = std::move(out);
}

std::vector<Geom> split_components(const Geom &g, double tolerance) {
	size_t n = g.p.size();
	std::vector<int> parent(n);
	for (size_t i = 0; i < n; i++) parent[i] = (int)i;
	auto find = [&](int x) {
		int r = x;
		while (parent[r] != r) r = parent[r];
		while (parent[x] != r) {
			int nx = parent[x];
			parent[x] = r;
			x = nx;
		}
		return r;
	};
	auto unite = [&](int a, int b) {
		int ra = find(a), rb = find(b);
		if (ra != rb) parent[rb] = ra;
	};
	for (int t = 0; t < g.tri_count(); t++) {
		unite(t * 3, t * 3 + 1);
		unite(t * 3, t * 3 + 2);
	}
	double inv = 1.0 / tolerance;
	std::unordered_map<Key, std::vector<int>, KeyHash> grid;
	for (size_t i = 0; i < n; i++) {
		const Vector3 &p = g.p[i];
		Key c{ (int64_t)std::floor(p.x * inv), (int64_t)std::floor(p.y * inv), (int64_t)std::floor(p.z * inv) };
		for (int dx = -1; dx <= 1; dx++) {
			for (int dy = -1; dy <= 1; dy++) {
				for (int dz = -1; dz <= 1; dz++) {
					auto it = grid.find(Key{ c.x + dx, c.y + dy, c.z + dz });
					if (it == grid.end()) continue;
					for (int j : it->second) {
						if (g.p[j].distance_to(p) <= tolerance) {
							unite((int)i, j);
							break;
						}
					}
				}
			}
		}
		grid[c].push_back((int)i);
	}
	std::unordered_map<int, int> by_root;
	std::vector<Geom> parts;
	for (int t = 0; t < g.tri_count(); t++) {
		int root = find(t * 3);
		auto it = by_root.find(root);
		int idx;
		if (it == by_root.end()) {
			idx = (int)parts.size();
			by_root[root] = idx;
			parts.push_back(g.like());
		} else {
			idx = it->second;
		}
		parts[idx].copy_tri(g, t);
	}
	return parts;
}

bool is_solid(const Geom &g) {
	double area = g.area();
	AABB box = g.aabb();
	double v = g.volume();
	double shortest = std::min(box.size.x, std::min(box.size.y, box.size.z));
	return v > 1e-6 && v > area * shortest * 0.05;
}

// ---------------------------------------------------------------- simplify

constexpr double NORMAL_QUANT = 2000.0;
constexpr double DIST_QUANT = 20000.0;
constexpr double PLANE_TOLERANCE = 1e-4;
constexpr double COLLINEAR_TOLERANCE = 1e-7;

struct RegionKey {
	int surf;
	int64_t nx, ny, nz, d;
	bool operator==(const RegionKey &o) const {
		return surf == o.surf && nx == o.nx && ny == o.ny && nz == o.nz && d == o.d;
	}
};

struct RegionKeyHash {
	size_t operator()(const RegionKey &k) const {
		KeyHash h;
		return h(Key{ k.nx, k.ny, k.nz }) * 131 + (size_t)k.d * 7 + (size_t)k.surf;
	}
};

struct Region {
	std::vector<int> tris;
	Vector3 normal;
	double d = 0.0;
	int surface = 0;
	bool mergeable = true;
	std::unordered_map<Key, Vector3, KeyHash> attr_n;
	std::unordered_map<Key, Vector2, KeyHash> attr_uv;
	std::unordered_map<Key, Vector3, KeyHash> pos;
	std::vector<std::vector<Key>> loops;
};

std::vector<Key> split_edge(const Key &ka, const Key &kb, const std::vector<std::pair<double, Key>> &points,
		const std::unordered_map<Key, Vector3, KeyHash> &pos, int axis) {
	const Vector3 &a = pos.at(ka);
	const Vector3 &b = pos.at(kb);
	Vector3 ab = b - a;
	double len2 = ab.length_squared();
	double lo = std::min(a[axis], b[axis]) - 1e-5;
	double hi = std::max(a[axis], b[axis]) + 1e-5;
	auto first = std::lower_bound(points.begin(), points.end(), lo,
			[](const std::pair<double, Key> &e, double v) { return e.first < v; });
	std::vector<std::pair<double, Key>> inner;
	for (auto it = first; it != points.end() && it->first <= hi; ++it) {
		const Key &pk = it->second;
		if (pk == ka || pk == kb) continue;
		const Vector3 &p = pos.at(pk);
		double t = (p - a).dot(ab) / len2;
		if (t <= 1e-6 || t >= 1.0 - 1e-6) continue;
		if ((a + ab * (real_t)t).distance_squared_to(p) < 1e-10) inner.emplace_back(t, pk);
	}
	std::vector<Key> chain{ ka };
	if (!inner.empty()) {
		std::sort(inner.begin(), inner.end(), [](const auto &x, const auto &y) { return x.first < y.first; });
		for (auto &e : inner) chain.push_back(e.second);
	}
	chain.push_back(kb);
	return chain;
}

bool build_boundary(const Geom &g, Region &r) {
	std::vector<std::array<Key, 3>> tri_keys;
	tri_keys.reserve(r.tris.size());
	for (int t : r.tris) {
		int i = t * 3;
		std::array<Key, 3> keys;
		for (int k = 0; k < 3; k++) {
			Key wk = weld_key(g.p[i + k]);
			keys[k] = wk;
			auto it = r.attr_n.find(wk);
			if (it != r.attr_n.end()) {
				if (!it->second.is_equal_approx(g.n[i + k]) || r.attr_uv[wk].distance_to(g.uv[i + k]) > 1e-4) {
					return false;
				}
			} else {
				r.attr_n[wk] = g.n[i + k];
				r.attr_uv[wk] = g.uv[i + k];
				r.pos[wk] = g.p[i + k];
			}
		}
		tri_keys.push_back(keys);
	}
	AABB box(r.pos.begin()->second, Vector3());
	for (auto &e : r.pos) box.expand_to(e.second);
	int axis = (int)box.get_longest_axis_index();
	std::vector<std::pair<double, Key>> points;
	points.reserve(r.pos.size());
	for (auto &e : r.pos) points.emplace_back(e.second[axis], e.first);
	std::sort(points.begin(), points.end(), [](const auto &x, const auto &y) { return x.first < y.first; });

	std::unordered_map<EdgeKey, int, EdgeHash> net;
	for (auto &keys : tri_keys) {
		for (int k = 0; k < 3; k++) {
			const Key &ka = keys[k];
			const Key &kb = keys[(k + 1) % 3];
			if (ka == kb) continue;
			std::vector<Key> chain = split_edge(ka, kb, points, r.pos, axis);
			for (size_t c = 0; c + 1 < chain.size(); c++) {
				const Key &x = chain[c];
				const Key &y = chain[c + 1];
				if (x < y) {
					net[EdgeKey{ x, y }] += 1;
				} else {
					net[EdgeKey{ y, x }] -= 1;
				}
			}
		}
	}
	std::unordered_map<Key, std::vector<Key>, KeyHash> out_edges;
	std::vector<Key> order;
	int edge_count = 0;
	for (auto &e : net) {
		int v = e.second;
		if (v == 0) continue;
		Key from = v > 0 ? e.first.a : e.first.b;
		Key to = v > 0 ? e.first.b : e.first.a;
		for (int rep = 0; rep < std::abs(v); rep++) {
			if (!out_edges.count(from)) order.push_back(from);
			out_edges[from].push_back(to);
			edge_count++;
		}
	}
	if (edge_count == 0) return false;
	std::sort(order.begin(), order.end());
	for (const Key &start : order) {
		while (!out_edges[start].empty()) {
			std::vector<Key> walk{ start };
			Key cur = start;
			int steps = 0;
			while (true) {
				auto it = out_edges.find(cur);
				if (it == out_edges.end() || it->second.empty()) return false; // open boundary
				Key nxt = it->second.back();
				it->second.pop_back();
				if (++steps > edge_count + 1) return false;
				if (nxt == start) break;
				auto found = std::find(walk.begin(), walk.end(), nxt);
				if (found != walk.end()) {
					// Pinch point: the part since the last visit is its own loop.
					std::vector<Key> sub(found, walk.end());
					if (sub.size() >= 3) r.loops.push_back(sub);
					walk.erase(found, walk.end());
				}
				walk.push_back(nxt);
				cur = nxt;
			}
			if (walk.size() >= 3) r.loops.push_back(walk);
		}
	}
	return !r.loops.empty();
}

bool emit_region(const Geom &g, const Region &r, const std::unordered_set<Key, KeyHash> &essential, Geom &out) {
	double area_before = 0.0;
	for (int t : r.tris) {
		int i = t * 3;
		area_before += (g.p[i + 1] - g.p[i]).cross(g.p[i + 2] - g.p[i]).length() * 0.5;
	}
	std::vector<std::vector<Vector3>> loops3;
	for (const auto &loop : r.loops) {
		std::vector<Vector3> l3;
		for (const Key &k : loop) {
			if (essential.count(k)) l3.push_back(r.pos.at(k));
		}
		if (l3.size() >= 3) loops3.push_back(std::move(l3));
	}
	if (loops3.empty()) return false;
	std::vector<Vector3> res = triangulate_loops(loops3, r.normal, g.winding > 0.0);
	if (res.empty() || res.size() / 3 > r.tris.size()) return false;
	double area_after = 0.0;
	for (size_t k = 0; k + 2 < res.size(); k += 3) {
		area_after += (res[k + 1] - res[k]).cross(res[k + 2] - res[k]).length() * 0.5;
	}
	if (std::abs(area_after - area_before) > 1e-5 + area_before * 1e-3) return false;
	for (size_t k = 0; k + 2 < res.size(); k += 3) {
		Key k0 = weld_key(res[k]), k1 = weld_key(res[k + 1]), k2 = weld_key(res[k + 2]);
		auto i0 = r.attr_n.find(k0), i1 = r.attr_n.find(k1), i2 = r.attr_n.find(k2);
		if (i0 == r.attr_n.end() || i1 == r.attr_n.end() || i2 == r.attr_n.end()) return false;
	}
	for (size_t k = 0; k + 2 < res.size(); k += 3) {
		Key k0 = weld_key(res[k]), k1 = weld_key(res[k + 1]), k2 = weld_key(res[k + 2]);
		out.add(res[k], res[k + 1], res[k + 2], r.attr_n.at(k0), r.attr_n.at(k1), r.attr_n.at(k2),
				r.attr_uv.at(k0), r.attr_uv.at(k1), r.attr_uv.at(k2), r.surface, -1);
	}
	return true;
}

Geom merge_coplanar_impl(const Geom &g, const AABB &dirty) {
	std::unordered_map<RegionKey, int, RegionKeyHash> index;
	std::vector<Region> regions;
	std::vector<int> degenerate;
	for (int t = 0; t < g.tri_count(); t++) {
		int i = t * 3;
		const Vector3 &a = g.p[i];
		Vector3 fn = (g.p[i + 1] - a).cross(g.p[i + 2] - a);
		if (fn.length_squared() < 1e-12) {
			degenerate.push_back(t);
			continue;
		}
		fn = fn.normalized() * (real_t)g.winding;
		double d = fn.dot(a);
		RegionKey key{ g.surf[t], std::llround(fn.x * NORMAL_QUANT), std::llround(fn.y * NORMAL_QUANT),
			std::llround(fn.z * NORMAL_QUANT), std::llround(d * DIST_QUANT) };
		auto it = index.find(key);
		if (it == index.end()) {
			index[key] = (int)regions.size();
			Region r;
			r.normal = fn;
			r.d = d;
			r.surface = g.surf[t];
			regions.push_back(std::move(r));
			regions.back().tris.push_back(t);
		} else {
			regions[it->second].tris.push_back(t);
		}
	}
	Geom out = g.like();
	for (int t : degenerate) {
		bool placed = false;
		for (Region &r : regions) {
			if (r.surface != g.surf[t]) continue;
			bool ok = true;
			for (int k = 0; k < 3 && ok; k++) {
				if (std::abs(r.normal.dot(g.p[t * 3 + k]) - r.d) > PLANE_TOLERANCE) ok = false;
			}
			if (ok) {
				r.tris.push_back(t);
				placed = true;
				break;
			}
		}
		if (!placed) out.copy_tri(g, t);
	}
	std::unordered_set<Key, KeyHash> essential;
	for (const Vector3 &p : out.p) essential.insert(weld_key(p));

	bool use_dirty = dirty.has_volume();
	for (Region &r : regions) {
		bool touched = !use_dirty;
		if (use_dirty) {
			for (int t : r.tris) {
				int i = t * 3;
				AABB tb(g.p[i], Vector3());
				tb.expand_to(g.p[i + 1]);
				tb.expand_to(g.p[i + 2]);
				if (dirty.intersects(tb.grow(1e-4f))) {
					touched = true;
					break;
				}
			}
		}
		if (!touched || r.tris.size() < 3 || !build_boundary(g, r)) {
			r.mergeable = false;
			for (int t : r.tris) {
				for (int k = 0; k < 3; k++) essential.insert(weld_key(g.p[t * 3 + k]));
			}
		}
	}
	for (Region &r : regions) {
		if (!r.mergeable) continue;
		for (const auto &loop : r.loops) {
			size_t n = loop.size();
			for (size_t i = 0; i < n; i++) {
				const Vector3 &prev = r.pos.at(loop[(i + n - 1) % n]);
				const Vector3 &cur = r.pos.at(loop[i]);
				const Vector3 &nxt = r.pos.at(loop[(i + 1) % n]);
				Vector3 e1 = cur - prev;
				Vector3 e2 = nxt - cur;
				Vector3 span = nxt - prev;
				double off = e1.cross(span).length() / std::max(1e-12, (double)span.length());
				if (off > COLLINEAR_TOLERANCE || e1.dot(e2) <= 0.0) {
					essential.insert(loop[i]);
				}
			}
		}
	}
	for (Region &r : regions) {
		if (!r.mergeable || !emit_region(g, r, essential, out)) {
			for (int t : r.tris) out.copy_tri(g, t);
		}
	}
	return out;
}

// ---------------------------------------------------------------- seeds

struct Rng {
	std::mt19937_64 gen;
	std::uniform_real_distribution<double> uni{ 0.0, 1.0 };
	std::normal_distribution<double> norm{ 0.0, 1.0 };
	explicit Rng(int64_t seed) {
		if (seed != 0) {
			gen.seed((uint64_t)seed);
		} else {
			std::random_device rd;
			gen.seed(((uint64_t)rd() << 32) ^ rd());
		}
	}
	double randf() { return uni(gen); }
	double randfn() { return norm(gen); }
	double range(double a, double b) { return a + (b - a) * randf(); }
};

std::vector<Vector3> partial_seeds(const AABB &box, const Vector3 &impact, double radius, int inner_count,
		int outer_count, Rng &rng) {
	std::vector<Vector3> seeds;
	double shrink = std::min(box.size.x, std::min(box.size.y, box.size.z)) * 0.02;
	AABB inner = box.grow((real_t)-shrink);
	Vector3 center = inner.get_center();
	Vector3 thin;
	for (int ax = 0; ax < 3; ax++) thin[ax] = inner.size[ax] < radius * 1.5 ? 1.0f : 0.0f;
	Vector3 flat = Vector3(1, 1, 1) - thin;
	auto clampv = [&](Vector3 q) {
		for (int ax = 0; ax < 3; ax++) {
			q[ax] = std::clamp(q[ax], inner.position[ax], inner.position[ax] + inner.size[ax]);
		}
		return q;
	};
	auto flatten = [&](Vector3 q, bool keep_inside) {
		for (int ax = 0; ax < 3; ax++) {
			// Exactly centred: any offset between two seeds along a thin axis
			// tilts their cut plane towards the big faces.
			if (thin[ax] > 0.0f) q[ax] = center[ax];
		}
		return keep_inside ? clampv(q) : q;
	};
	auto random_dir = [&]() {
		Vector3 d((real_t)rng.randfn(), (real_t)rng.randfn(), (real_t)rng.randfn());
		d *= flat;
		return d.length_squared() > 1e-12 ? d.normalized() : Vector3(1, 0, 0);
	};
	auto dist = [&](const Vector3 &q) { return ((q - impact) * flat).length(); };
	auto inside = [&](const Vector3 &q) {
		for (int ax = 0; ax < 3; ax++) {
			if (q[ax] < inner.position[ax] || q[ax] > inner.position[ax] + inner.size[ax]) return false;
		}
		return true;
	};
	for (int i = 0; i < inner_count; i++) {
		Vector3 p = impact;
		for (int attempt = 0; attempt < 16; attempt++) {
			p = impact + random_dir() * (real_t)(radius * std::pow(rng.randf(), 1.0 / 2.5));
			if (inside(p)) break;
		}
		seeds.push_back(flatten(p, true));
	}
	int shell = std::max(24, outer_count);
	for (int i = 0; i < shell + 12; i++) {
		bool found = false;
		Vector3 p;
		for (int attempt = 0; attempt < 32; attempt++) {
			Vector3 q;
			if (i < shell) {
				q = impact + random_dir() * (real_t)(radius * rng.range(1.1, 1.45));
			} else {
				q = inner.position + Vector3((real_t)rng.randf(), (real_t)rng.randf(), (real_t)rng.randf()) * inner.size;
			}
			// Bounding seeds may lie outside the mesh: pulling them inside next
			// to an edge would leave a paper-thin strip of wall standing there.
			q = flatten(q, false);
			if (dist(q) > radius * 1.05) {
				p = q;
				found = true;
				break;
			}
		}
		if (found) seeds.push_back(p);
	}
	return seeds;
}

} // namespace

// ---------------------------------------------------------------- bindings

namespace {

// Splits triangle t of g along the edges set in flags (bit k: corner k to k+1).
void refine_split(const Geom &g, int t, int flags, Geom &out) {
	int i = t * 3;
	int s = g.surf[t], tg = g.tag[t];
	struct V { Vector3 p, n; Vector2 u; };
	V c[3] = { { g.p[i], g.n[i], g.uv[i] }, { g.p[i + 1], g.n[i + 1], g.uv[i + 1] }, { g.p[i + 2], g.n[i + 2], g.uv[i + 2] } };
	auto mid = [&](int k) {
		int j = (k + 1) % 3;
		return V{ (c[k].p + c[j].p) * 0.5, (c[k].n + c[j].n).normalized(), (c[k].u + c[j].u) * 0.5 };
	};
	auto add = [&](const V &a, const V &b, const V &d) { out.add(a.p, b.p, d.p, a.n, b.n, d.n, a.u, b.u, d.u, s, tg); };
	int count = (flags & 1) + ((flags >> 1) & 1) + ((flags >> 2) & 1);
	if (count == 3) {
		V m0 = mid(0), m1 = mid(1), m2 = mid(2);
		add(c[0], m0, m2);
		add(m0, c[1], m1);
		add(m2, m1, c[2]);
		add(m0, m1, m2);
	} else if (count == 1) {
		int k = (flags & 1) ? 0 : ((flags & 2) ? 1 : 2);
		V m = mid(k);
		add(c[k], m, c[(k + 2) % 3]);
		add(m, c[(k + 1) % 3], c[(k + 2) % 3]);
	} else {
		int un = !(flags & 1) ? 0 : (!(flags & 2) ? 1 : 2);
		int cc = un, a = (un + 1) % 3, b = (un + 2) % 3;
		V m1 = mid(a), m2 = mid(b);
		add(m1, c[b], m2);
		add(c[a], m1, m2);
		add(c[a], m2, c[cc]);
	}
}

} // namespace

Dictionary ShatterKernel::refine(const Dictionary &p_geom, double p_max_edge, int p_max_triangles) {
	Geom work = from_dict(p_geom);
	Geom done = work.like();
	double limit = p_max_edge * p_max_edge;
	for (int iteration = 0; iteration < 12; iteration++) {
		Geom next = work.like();
		bool last = iteration == 11 || done.tri_count() + work.tri_count() >= p_max_triangles;
		for (int t = 0; t < work.tri_count(); t++) {
			int i = t * 3;
			int flags = 0;
			if (!last) {
				if (work.p[i].distance_squared_to(work.p[i + 1]) > limit) flags |= 1;
				if (work.p[i + 1].distance_squared_to(work.p[i + 2]) > limit) flags |= 2;
				if (work.p[i + 2].distance_squared_to(work.p[i]) > limit) flags |= 4;
			}
			if (flags == 0) done.copy_tri(work, t);
			else refine_split(work, t, flags, next);
		}
		if (next.empty()) break;
		work = std::move(next);
	}
	return to_dict(done);
}

Array ShatterKernel::split_parts(const Dictionary &p_geom, double p_tolerance) {
	Array out;
	for (const Geom &part : split_components(from_dict(p_geom), p_tolerance)) out.append(to_dict(part));
	return out;
}

Dictionary ShatterKernel::weld_geometry(const Dictionary &p_geom, double p_tolerance) {
	Geom g = from_dict(p_geom);
	weld(g, p_tolerance);
	return to_dict(g);
}

void ShatterKernel::_bind_methods() {
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("fracture", "geom", "seeds", "uv_scale"), &ShatterKernel::fracture);
	ClassDB::bind_static_method("ShatterKernel",
			D_METHOD("compute_partial", "geom", "impact", "radius", "count", "seed", "uv_scale", "anchor_y", "height_axis", "simplify"),
			&ShatterKernel::compute_partial, DEFVAL(true));
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("merge_coplanar", "geom", "dirty"), &ShatterKernel::merge_coplanar);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("slice", "geom", "plane", "uv_scale"), &ShatterKernel::slice);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("prepare_fragments", "cells"), &ShatterKernel::prepare_fragments);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("refine", "geom", "max_edge", "max_triangles"), &ShatterKernel::refine);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("split_parts", "geom", "tolerance"), &ShatterKernel::split_parts);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("weld_geometry", "geom", "tolerance"), &ShatterKernel::weld_geometry);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("mesh_surfaces", "geom"), &ShatterKernel::mesh_surfaces);
	ClassDB::bind_static_method("ShatterKernel", D_METHOD("get_version"), &ShatterKernel::get_version);
}

String ShatterKernel::get_version() {
	return "1";
}

Array ShatterKernel::fracture(const Dictionary &p_geom, const PackedVector3Array &p_seeds, double p_uv_scale) {
	Geom g = from_dict(p_geom);
	std::vector<Vector3> seeds(p_seeds.ptr(), p_seeds.ptr() + p_seeds.size());
	Array cells;
	for (int i = 0; i < (int)seeds.size(); i++) {
		Geom cell;
		if (compute_cell(g, seeds, i, p_uv_scale, cell) && !cell.empty()) cells.append(to_dict(cell));
	}
	return cells;
}

Dictionary ShatterKernel::compute_partial(const Dictionary &p_geom, const Vector3 &p_impact, double p_radius,
		int p_count, int64_t p_seed, double p_uv_scale, double p_anchor_y, const Vector3 &p_height_axis, bool p_simplify) {
	Dictionary result;
	Geom g = from_dict(p_geom);
	Array cells_out;
	if (g.empty()) {
		result["cells"] = cells_out;
		result["remaining"] = Variant();
		return result;
	}
	Rng rng(p_seed);
	int outer = std::max(4, (int)std::ceil(p_count * 0.6));
	std::vector<Vector3> seeds = partial_seeds(g.aabb(), p_impact, p_radius, std::max(1, p_count), outer, rng);
	AABB crop_box = AABB(p_impact, Vector3()).grow((real_t)(p_radius * 2.5));
	PartialResult pr = fracture_partial(g, seeds, std::max(1, p_count), p_uv_scale, crop_box);
	std::vector<Geom> cells = std::move(pr.cells);

	Variant remaining_out;
	if (pr.has_remaining) {
		Geom remaining = std::move(pr.remaining);
		weld(remaining, 1e-4);
		// Parts no longer connected to the main piece fall off (if solid).
		std::vector<Geom> parts = split_components(remaining, 1e-4);
		// Decide which parts stay: those reaching down to the anchor height,
		// or (without an anchor) the biggest one. Solid others fall off.
		std::vector<bool> stays(parts.size(), false);
		bool any = false;
		if (!std::isnan(p_anchor_y)) {
			for (size_t i = 0; i < parts.size(); i++) {
				AABB box = parts[i].aabb();
				double tol = std::max(1e-4, (double)box.size.length() * 1e-3);
				double low = INFINITY;
				for (const Vector3 &q : parts[i].p) low = std::min(low, (double)p_height_axis.dot(q));
				stays[i] = low <= p_anchor_y + tol;
				any = any || stays[i];
			}
		} else if (!parts.empty()) {
			size_t main = 0;
			double best = -INFINITY;
			for (size_t i = 0; i < parts.size(); i++) {
				double v = parts[i].volume();
				if (v > best) {
					best = v;
					main = i;
				}
			}
			stays[main] = true;
			any = true;
		}
		if (!any) {
			// The base is gone: every solid piece falls.
			for (Geom &part : parts) {
				if (is_solid(part)) cells.push_back(part);
			}
		} else {
			Geom kept;
			bool have = false;
			for (size_t i = 0; i < parts.size(); i++) {
				if (!stays[i]) continue;
				if (!have) {
					kept = parts[i];
					have = true;
				} else {
					for (int t = 0; t < parts[i].tri_count(); t++) kept.copy_tri(parts[i], t);
				}
			}
			for (size_t i = 0; i < parts.size(); i++) {
				if (stays[i]) continue;
				if (is_solid(parts[i])) {
					cells.push_back(parts[i]);
				} else {
					for (int t = 0; t < parts[i].tri_count(); t++) kept.copy_tri(parts[i], t);
				}
			}
			Geom simplified = p_simplify ? merge_coplanar_impl(kept, crop_box) : kept;
			weld(simplified, 1e-4);
			remaining_out = to_dict(simplified);
		}
	}
	for (const Geom &c : cells) cells_out.append(to_dict(c));
	result["cells"] = cells_out;
	result["remaining"] = remaining_out;
	return result;
}

Array ShatterKernel::slice(const Dictionary &p_geom, const Plane &p_plane, double p_uv_scale) {
	Geom g = from_dict(p_geom);
	Array out;
	Geom behind = clip(g, p_plane, p_uv_scale, -1, true);
	Geom front = clip(g, Plane(-p_plane.normal, -p_plane.d), p_uv_scale, -1, true);
	out.append(behind.empty() ? Variant() : Variant(to_dict(behind)));
	out.append(front.empty() ? Variant() : Variant(to_dict(front)));
	return out;
}

namespace {

Vector3 centroid_of(const Geom &g) {
	double vol = 0.0;
	Vector3 acc;
	for (size_t i = 0; i < g.p.size(); i += 3) {
		const Vector3 &a = g.p[i], &b = g.p[i + 1], &c = g.p[i + 2];
		double tv = a.dot(b.cross(c));
		vol += tv;
		acc += (a + b + c) * (real_t)tv;
	}
	if (std::abs(vol) > 1e-12) return acc / (real_t)(4.0 * vol);
	Vector3 avg;
	for (const Vector3 &p : g.p) avg += p;
	return g.p.empty() ? Vector3() : avg / (real_t)g.p.size();
}

struct VertKey {
	Vector3 p, n;
	Vector2 uv;
	bool operator==(const VertKey &o) const { return p == o.p && n == o.n && uv == o.uv; }
};

struct VertHash {
	size_t operator()(const VertKey &k) const {
		std::hash<float> h;
		size_t r = h(k.p.x);
		r = r * 31 + h(k.p.y);
		r = r * 31 + h(k.p.z);
		r = r * 31 + h(k.n.x);
		r = r * 31 + h(k.n.y);
		r = r * 31 + h(k.uv.x);
		r = r * 31 + h(k.uv.y);
		return r;
	}
};

// Indexed surface arrays (vertex, normal, tangent, uv, index) for one surface.
Array surface_arrays(const Geom &g, const std::vector<int> &tris) {
	std::unordered_map<VertKey, int, VertHash> index_of;
	std::vector<Vector3> pos, nor;
	std::vector<Vector2> uvs;
	std::vector<int> idx;
	idx.reserve(tris.size() * 3);
	for (int t : tris) {
		for (int k = 0; k < 3; k++) {
			int i = t * 3 + k;
			VertKey key{ g.p[i], g.n[i], g.uv[i] };
			auto it = index_of.find(key);
			if (it == index_of.end()) {
				int id = (int)pos.size();
				index_of.emplace(key, id);
				pos.push_back(g.p[i]);
				nor.push_back(g.n[i]);
				uvs.push_back(g.uv[i]);
				idx.push_back(id);
			} else {
				idx.push_back(it->second);
			}
		}
	}
	// Tangents from UV gradients, accumulated per vertex.
	std::vector<Vector3> tan(pos.size()), bit(pos.size());
	for (size_t k = 0; k + 2 < idx.size(); k += 3) {
		int a = idx[k], b = idx[k + 1], c = idx[k + 2];
		Vector3 e1 = pos[b] - pos[a], e2 = pos[c] - pos[a];
		Vector2 d1 = uvs[b] - uvs[a], d2 = uvs[c] - uvs[a];
		float r = d1.x * d2.y - d2.x * d1.y;
		if (std::abs(r) < 1e-12f) continue;
		r = 1.0f / r;
		Vector3 sdir = (e1 * d2.y - e2 * d1.y) * r;
		Vector3 tdir = (e2 * d1.x - e1 * d2.x) * r;
		for (int v : { a, b, c }) {
			tan[v] += sdir;
			bit[v] += tdir;
		}
	}
	PackedVector3Array pv, pn;
	PackedVector2Array puv;
	PackedFloat32Array pt;
	PackedInt32Array pi;
	pv.resize(pos.size());
	pn.resize(pos.size());
	puv.resize(pos.size());
	pt.resize(pos.size() * 4);
	pi.resize(idx.size());
	for (size_t v = 0; v < pos.size(); v++) {
		pv.set(v, pos[v]);
		pn.set(v, nor[v]);
		puv.set(v, uvs[v]);
		Vector3 n = nor[v];
		Vector3 t = tan[v] - n * n.dot(tan[v]);
		if (t.length_squared() < 1e-12f) {
			t = n.cross(std::abs(n.y) < 0.9f ? Vector3(0, 1, 0) : Vector3(1, 0, 0));
		}
		t = t.normalized();
		float w = n.cross(t).dot(bit[v]) < 0.0f ? -1.0f : 1.0f;
		pt.set(v * 4, t.x);
		pt.set(v * 4 + 1, t.y);
		pt.set(v * 4 + 2, t.z);
		pt.set(v * 4 + 3, w);
	}
	for (size_t k = 0; k < idx.size(); k++) pi.set(k, idx[k]);
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = pv;
	arrays[Mesh::ARRAY_NORMAL] = pn;
	arrays[Mesh::ARRAY_TANGENT] = pt;
	arrays[Mesh::ARRAY_TEX_UV] = puv;
	arrays[Mesh::ARRAY_INDEX] = pi;
	return arrays;
}

PackedVector3Array hull_points(const Geom &g) {
	std::unordered_set<Key, KeyHash> seen;
	PackedVector3Array pts;
	for (const Vector3 &p : g.p) {
		if (seen.insert(weld_key(p)).second) pts.append(p);
	}
	return pts;
}

} // namespace

Dictionary ShatterKernel::mesh_surfaces(const Dictionary &p_geom) {
	Geom g = from_dict(p_geom);
	std::vector<int> keys;
	std::unordered_map<int, std::vector<int>> buckets;
	for (int t = 0; t < g.tri_count(); t++) {
		int s = g.surf[t];
		if (!buckets.count(s)) keys.push_back(s);
		buckets[s].push_back(t);
	}
	std::sort(keys.begin(), keys.end());
	Array surfaces;
	PackedInt32Array surface_map, interior_ids;
	for (size_t k = 0; k < keys.size(); k++) {
		int s = keys[k];
		surfaces.append(surface_arrays(g, buckets[s]));
		surface_map.append(s == g.interior ? -1 : s);
		if (s == g.interior) interior_ids.append((int)k);
	}
	Dictionary d;
	d["surfaces"] = surfaces;
	d["surface_map"] = surface_map;
	d["interior_ids"] = interior_ids;
	return d;
}

Array ShatterKernel::prepare_fragments(const Array &p_cells) {
	Array out;
	for (int c = 0; c < p_cells.size(); c++) {
		Geom g = from_dict(p_cells[c]);
		double volume = g.volume();
		if (volume <= 1e-9) continue;
		Vector3 center = centroid_of(g);
		for (Vector3 &p : g.p) p -= center;
		// Surfaces in ascending source order, interior (cut) faces last.
		std::vector<int> keys;
		std::unordered_map<int, std::vector<int>> buckets;
		for (int t = 0; t < g.tri_count(); t++) {
			int s = g.surf[t];
			if (!buckets.count(s)) keys.push_back(s);
			buckets[s].push_back(t);
		}
		std::sort(keys.begin(), keys.end());
		Array surfaces;
		PackedInt32Array surface_map, interior_ids;
		for (size_t k = 0; k < keys.size(); k++) {
			int s = keys[k];
			surfaces.append(surface_arrays(g, buckets[s]));
			bool interior = s == g.interior;
			surface_map.append(interior ? -1 : s);
			if (interior) interior_ids.append((int)k);
		}
		Dictionary f;
		f["offset"] = center;
		f["volume"] = volume;
		f["hull"] = hull_points(g);
		f["surfaces"] = surfaces;
		f["surface_map"] = surface_map;
		f["interior_ids"] = interior_ids;
		out.append(f);
	}
	return out;
}

Dictionary ShatterKernel::merge_coplanar(const Dictionary &p_geom, const AABB &p_dirty) {
	return to_dict(merge_coplanar_impl(from_dict(p_geom), p_dirty));
}
