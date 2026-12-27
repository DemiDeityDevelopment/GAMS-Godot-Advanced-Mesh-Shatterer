// Native port of the Mesh Shatterer geometry kernel.
// Mirrors addons/gams_godot_advanced_mesh_shatterer/core/*.gd (GAMSShatterSlicer, GAMSVoronoiFracture,
// GAMSShatterSimplify and the partial-break parts of GAMSFractureData).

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
#include <cstring>
#include <random>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <map>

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

// Unambiguous names (godot::Key is a different type).
using WeldKey = Key;
using WeldKeyHash = KeyHash;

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
		// One turn for the whole polygon, by its total: turning single flat
		// triangles by their own (noise) sign folds them over their
		// neighbours, and the edge is then covered twice.
		double total = 0.0;
		for (size_t k = 0; k + 2 < idx.size(); k += 3) {
			total += cross2(outer2[idx[k + 1]] - outer2[idx[k]], outer2[idx[k + 2]] - outer2[idx[k]]);
		}
		bool flip = (total > 0.0) != want_ccw;
		for (size_t k = 0; k + 2 < idx.size(); k += 3) {
			int a = idx[k], b = idx[k + 1], c = idx[k + 2];
			if (flip) std::swap(b, c);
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
		// A segment found twice (two sheets of surface lying on each other,
		// e.g. a thin wall left by two cuts) cancels out: skipping only the
		// second copy left both its ends with an odd number of segments, the
		// outline walk then stopped there and the whole cap was dropped.
		std::vector<Key> &la = adj[ka];
		auto found = std::find(la.begin(), la.end(), kb);
		if (found != la.end()) {
			la.erase(found);
			std::vector<Key> &lb = adj[kb];
			auto back = std::find(lb.begin(), lb.end(), ka);
			if (back != lb.end()) lb.erase(back);
			continue;
		}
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
	const double on_eps = EPSILON;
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
			to[k] = td[k] > on_eps;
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
				if (td[i_in] >= -on_eps) {
					// The inner corner lies on the plane: it is the cut point
					// (a second point a hair away would only make slivers).
					if (cc < 2) cut[cc] = tp[i_in];
					cc++;
					continue;
				}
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
		if (cc == 2 && cut[0] != cut[1]) {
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

Dictionary GAMSShatterKernel::refine(const Dictionary &p_geom, double p_max_edge, int p_max_triangles) {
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

Variant GAMSShatterKernel::carve(const Dictionary &p_geom, const Array &p_planes, const PackedVector3Array &p_corners,
		double p_uv_scale, int p_tag, bool p_generous_crop, bool p_open_surface) {
	Geom g = from_dict(p_geom);
	std::vector<Plane> planes;
	for (int i = 0; i < p_planes.size(); i++) planes.push_back(p_planes[i]);
	if (p_corners.is_empty() || planes.empty()) return Variant();
	AABB nb(p_corners[0], Vector3());
	for (int i = 0; i < p_corners.size(); i++) nb.expand_to(p_corners[i]);
	nb = nb.grow((real_t)(nb.size.length() * 1e-3));
	AABB gb = g.aabb();
	if (!gb.intersects(nb)) return Variant();
	// Triangles near the box, and the rest (kept as they are).
	Geom near = g.like();
	Geom out = g.like();
	for (int t = 0; t < g.tri_count(); t++) {
		int i = t * 3;
		AABB tb(g.p[i], Vector3());
		tb.expand_to(g.p[i + 1]);
		tb.expand_to(g.p[i + 2]);
		if (tb.intersects(nb)) near.copy_tri(g, t);
		else out.copy_tri(g, t);
	}
	if (near.empty()) return Variant();
	// A box face lying exactly on a face of the mesh: move it out a hair.
	bool any_flat = false;
	for (Plane &p : planes) {
		bool flat = false;
		for (int t = 0; t < near.tri_count() && !flat; t++) {
			int i = t * 3;
			if (std::abs(p.distance_to(near.p[i])) < 2e-4 && std::abs(p.distance_to(near.p[i + 1])) < 2e-4 &&
					std::abs(p.distance_to(near.p[i + 2])) < 2e-4) flat = true;
		}
		if (flat) {
			p.d += 1e-3;
			any_flat = true;
		}
	}
	// 1. The surface outside the box.
	Geom rest = near;
	for (const Plane &p : planes) {
		Geom outside = clip(rest, Plane(-p.normal, -p.d), p_uv_scale, -1, false);
		for (int t = 0; t < outside.tri_count(); t++) out.copy_tri(outside, t);
		rest = clip(rest, p, p_uv_scale, -1, false);
		if (rest.empty()) break;
	}
	if (rest.empty()) return Variant();
	// 2. The walls: the cross-section on each box face, limited to the face.
	if (!p_open_surface) {
		double margin = nb.size.length() * 0.05;
		if (any_flat || p_generous_crop) margin = std::max(margin, 0.05);
		Geom local = crop(g, nb.grow((real_t)margin), p_uv_scale);
		// Walls of earlier notches carry the same tag: they are not new walls.
		for (auto &t : local.tag) {
			if (t == p_tag) t = -1;
		}
		for (size_t i = 0; i < planes.size(); i++) {
			const Plane &p = planes[i];
			Geom outer = clip(local, Plane(-p.normal, -p.d), p_uv_scale, p_tag, true);
			Geom wall = outer.like();
			for (int t = 0; t < outer.tri_count(); t++) {
				if (outer.tag[t] == p_tag && outer.surf[t] == outer.interior) wall.copy_tri(outer, t);
			}
			for (size_t j = 0; j < planes.size() && !wall.empty(); j++) {
				if (j != i) wall = clip(wall, planes[j], p_uv_scale, -1, false);
			}
			for (int t = 0; t < wall.tri_count(); t++) out.copy_tri(wall, t);
		}
	}
	// Corners where a box edge leaves the surface come out of several clips
	// a hair apart: weld them (relative to the size, else they leave
	// slivers that later repairs fold).
	weld(out, std::clamp((double)gb.size.length() * 2.5e-4, 1e-4, 1e-3));
	return to_dict(out);
}

Dictionary GAMSShatterKernel::dent_mesh(const Dictionary &p_geom, double p_max_edge, int p_max_triangles) {
	Dictionary refined = refine(p_geom, p_max_edge, p_max_triangles);
	Geom g = from_dict(refined);
	PackedVector3Array pos, nrm;
	PackedVector2Array uvs;
	PackedInt32Array tris, tri_surf, vsurf;
	// Share vertices with the same position, normal, uv and surface.
	struct VKey {
		WeldKey p;
		int64_t nx, ny, nz, u, v;
		int s;
		bool operator==(const VKey &o) const {
			return p == o.p && nx == o.nx && ny == o.ny && nz == o.nz && u == o.u && v == o.v && s == o.s;
		}
	};
	struct VKeyHash {
		size_t operator()(const VKey &k) const {
			WeldKeyHash h;
			size_t r = h(k.p);
			r ^= (size_t)(k.nx * 73856093LL ^ k.ny * 19349663LL ^ k.nz * 83492791LL) + 0x9e3779b9 + (r << 6) + (r >> 2);
			r ^= (size_t)(k.u * 2654435761LL ^ k.v * 40503LL ^ k.s) + 0x9e3779b9 + (r << 6) + (r >> 2);
			return r;
		}
	};
	std::unordered_map<VKey, int, VKeyHash> index;
	for (int t = 0; t < g.tri_count(); t++) {
		int s = g.surf[t];
		for (int k = 0; k < 3; k++) {
			int i = t * 3 + k;
			VKey key{ weld_key(g.p[i]), (int64_t)std::llround(g.n[i].x * 1000), (int64_t)std::llround(g.n[i].y * 1000),
				(int64_t)std::llround(g.n[i].z * 1000), (int64_t)std::llround(g.uv[i].x * 1e5), (int64_t)std::llround(g.uv[i].y * 1e5), s };
			auto it = index.find(key);
			int v;
			if (it == index.end()) {
				v = pos.size();
				index.emplace(key, v);
				pos.push_back(g.p[i]);
				nrm.push_back(g.n[i]);
				uvs.push_back(g.uv[i]);
				vsurf.push_back(s);
			} else {
				v = it->second;
			}
			tris.push_back(v);
		}
		tri_surf.push_back(s);
	}
	// Triangles per vertex (offsets + flat list).
	int nv = pos.size();
	PackedInt32Array vt_count, vt_offset, vt_list;
	vt_count.resize(nv);
	vt_count.fill(0);
	for (int i = 0; i < tris.size(); i++) vt_count.set(tris[i], vt_count[tris[i]] + 1);
	vt_offset.resize(nv + 1);
	int acc = 0;
	for (int v = 0; v < nv; v++) {
		vt_offset.set(v, acc);
		acc += vt_count[v];
	}
	vt_offset.set(nv, acc);
	vt_list.resize(acc);
	PackedInt32Array fill = vt_offset.duplicate();
	for (int t = 0; t < tri_surf.size(); t++) {
		for (int k = 0; k < 3; k++) {
			int v = tris[t * 3 + k];
			vt_list.set(fill[v], t);
			fill.set(v, fill[v] + 1);
		}
	}
	// Per surface: used vertices and local indices.
	std::vector<int> keys;
	for (int t = 0; t < tri_surf.size(); t++) {
		if (std::find(keys.begin(), keys.end(), tri_surf[t]) == keys.end()) keys.push_back(tri_surf[t]);
	}
	std::sort(keys.begin(), keys.end());
	Array surfaces;
	for (int s : keys) {
		std::unordered_map<int, int> remap;
		PackedInt32Array verts, idx;
		for (int t = 0; t < tri_surf.size(); t++) {
			if (tri_surf[t] != s) continue;
			for (int k = 0; k < 3; k++) {
				int v = tris[t * 3 + k];
				auto it = remap.find(v);
				int r;
				if (it == remap.end()) {
					r = verts.size();
					remap.emplace(v, r);
					verts.push_back(v);
				} else {
					r = it->second;
				}
				idx.push_back(r);
			}
		}
		Array entry;
		entry.push_back(s);
		entry.push_back(verts);
		entry.push_back(idx);
		surfaces.push_back(entry);
	}
	Dictionary out;
	out["positions"] = pos;
	out["normals"] = nrm;
	out["uvs"] = uvs;
	out["triangles"] = tris;
	out["triangle_surfaces"] = tri_surf;
	out["vt_offset"] = vt_offset;
	out["vt_list"] = vt_list;
	out["surfaces"] = surfaces;
	out["interior_surface"] = g.interior;
	out["winding_sign"] = g.winding;
	return out;
}

Array GAMSShatterKernel::split_parts(const Dictionary &p_geom, double p_tolerance) {
	Array out;
	for (const Geom &part : split_components(from_dict(p_geom), p_tolerance)) out.append(to_dict(part));
	return out;
}

Dictionary GAMSShatterKernel::weld_geometry(const Dictionary &p_geom, double p_tolerance) {
	Geom g = from_dict(p_geom);
	weld(g, p_tolerance);
	return to_dict(g);
}

// ---------------------------------------------------------------- repair (watertight pieces)

namespace {

Vector3 bary(const Vector3 &a, const Vector3 &b, const Vector3 &c, const Vector3 &p) {
	Vector3 v0 = b - a, v1 = c - a, v2 = p - a;
	double d00 = v0.dot(v0), d01 = v0.dot(v1), d11 = v1.dot(v1), d20 = v2.dot(v0), d21 = v2.dot(v1);
	double den = d00 * d11 - d01 * d01;
	if (std::abs(den) < 1e-20) return Vector3(1, 0, 0);
	double v = (d11 * d20 - d01 * d21) / den;
	double w = (d00 * d21 - d01 * d20) / den;
	return Vector3((real_t)(1.0 - v - w), (real_t)v, (real_t)w);
}

// Removes slivers: triangles thinner than the tolerance (all three corners
// on one line). They cover nothing (the gap they leave is as thin), but every
// corner along their line would split them again and again (triangle count
// explodes with every repair).
void drop_slivers(Geom &g, double tol) {
	Geom out = g.like();
	bool dropped = false;
	for (int t = 0; t < g.tri_count(); t++) {
		const Vector3 &a = g.p[t * 3], &b = g.p[t * 3 + 1], &c = g.p[t * 3 + 2];
		double longest = std::max((double)a.distance_to(b), std::max((double)b.distance_to(c), (double)c.distance_to(a)));
		double twice_area = (b - a).cross(c - a).length();
		if (longest <= tol || twice_area <= longest * tol) {
			dropped = true;
			continue;
		}
		out.copy_tri(g, t);
	}
	if (dropped) g = std::move(out);
}

// Triangles on exactly the same three (welded) corners: a pair facing
// opposite ways is a wall of no thickness and cancels out (every edge keeps
// its balance), so only what is left over after cancelling stays. Left over
// from earlier cuts, such stacks showed up as doubled slivers.
void drop_stacked_impl(Geom &g) {
	struct Entry {
		int keep_sign = 0; // +1 / -1 facing; 0 cancelled
		int plus = 0, minus = 0;
	};
	auto less = [](const Vector3 &a, const Vector3 &b) {
		if (a.x != b.x) return a.x < b.x;
		if (a.y != b.y) return a.y < b.y;
		return a.z < b.z;
	};
	struct Key {
		Vector3 v[3];
	};
	auto key_less = [&](const Key &a, const Key &b) {
		for (int i = 0; i < 3; i++) {
			if (less(a.v[i], b.v[i])) return true;
			if (less(b.v[i], a.v[i])) return false;
		}
		return false;
	};
	int count = g.tri_count();
	{
		// Quick check first (almost always nothing is stacked): a hash of
		// the corner set per triangle, sorted.
		auto bits = [](const Vector3 &v) {
			uint64_t h = 1469598103934665603ull;
			for (int i = 0; i < 3; i++) {
				float f = (float)v[i];
				uint32_t u;
				std::memcpy(&u, &f, 4);
				h = (h ^ u) * 1099511628211ull;
			}
			return h;
		};
		std::vector<uint64_t> hs(count);
		for (int t = 0; t < count; t++) {
			uint64_t a = bits(g.p[t * 3]), b = bits(g.p[t * 3 + 1]), c = bits(g.p[t * 3 + 2]);
			// Order-free combination of the three corners.
			hs[t] = (a + b + c) ^ ((a * b) + (b * c) + (c * a)) * 0x9E3779B97F4A7C15ull;
		}
		std::sort(hs.begin(), hs.end());
		if (std::adjacent_find(hs.begin(), hs.end()) == hs.end()) return;
	}
	std::map<Key, Entry, decltype(key_less)> groups(key_less);
	std::vector<Key> keys(count);
	std::vector<int> sign(count);
	for (int t = 0; t < count; t++) {
		Vector3 v[3] = { g.p[t * 3], g.p[t * 3 + 1], g.p[t * 3 + 2] };
		// Rotate the smallest corner first; the order of the other two is the facing.
		int m = 0;
		if (less(v[1], v[m])) m = 1;
		if (less(v[2], v[m])) m = 2;
		Vector3 a = v[m], b = v[(m + 1) % 3], c = v[(m + 2) % 3];
		int sg = 1;
		if (less(c, b)) {
			std::swap(b, c);
			sg = -1;
		}
		keys[t] = Key{ { a, b, c } };
		sign[t] = sg;
		Entry &e = groups[keys[t]];
		if (sg > 0) e.plus++;
		else e.minus++;
	}
	bool any = false, multi = false;
	for (auto &kv : groups) {
		if (kv.second.plus + kv.second.minus > 1) any = true;
		if (std::abs(kv.second.plus - kv.second.minus) > 1) multi = true;
	}
	if (!any) return;
	// The same face twice in the same direction (emitted twice by a cut):
	// its edges then each have one surplus copy in that direction. As many
	// copies as all three edges have surplus for go; a stack that other
	// faces account for (shells really lying on each other) stays.
	std::map<Key, int, decltype(key_less)> limit(key_less);
	if (multi) {
		struct EKey {
			Vector3 a, b;
		};
		auto ekey_less = [&](const EKey &x, const EKey &y) {
			if (less(x.a, y.a)) return true;
			if (less(y.a, x.a)) return false;
			return less(x.b, y.b);
		};
		std::map<EKey, int, decltype(ekey_less)> bal(ekey_less);
		auto add_edge = [&](const Vector3 &p, const Vector3 &q) {
			// Stored with the smaller corner first; +1 for p->q in that order.
			if (less(p, q)) bal[EKey{ p, q }]++;
			else bal[EKey{ q, p }]--;
		};
		for (int t = 0; t < count; t++) {
			for (int k = 0; k < 3; k++) add_edge(g.p[t * 3 + k], g.p[t * 3 + (k + 1) % 3]);
		}
		auto surplus = [&](const Vector3 &p, const Vector3 &q) {
			int v = less(p, q) ? bal[EKey{ p, q }] : -bal[EKey{ q, p }];
			return v;
		};
		for (auto &kv : groups) {
			int net = kv.second.plus - kv.second.minus;
			if (std::abs(net) <= 1) continue;
			// Corners in the winning facing's order.
			Vector3 a = kv.first.v[0], b = kv.first.v[1], c = kv.first.v[2];
			if (net < 0) std::swap(b, c);
			int extra = std::min(surplus(a, b), std::min(surplus(b, c), surplus(c, a)));
			extra = std::max(0, std::min(extra, std::abs(net) - 1));
			limit[kv.first] = std::abs(net) - extra;
		}
	}
	Geom out = g.like();
	for (int t = 0; t < count; t++) {
		Entry &e = groups[keys[t]];
		if (e.plus + e.minus <= 1) {
			out.copy_tri(g, t);
			continue;
		}
		// Keep the first |plus - minus| triangles of the facing that wins.
		int net = e.plus - e.minus;
		int want = net > 0 ? 1 : -1;
		int keep = std::abs(net);
		if (keep > 1) {
			auto it = limit.find(keys[t]);
			if (it != limit.end()) keep = it->second;
		}
		if (net != 0 && sign[t] == want && e.keep_sign < keep) {
			e.keep_sign++;
			out.copy_tri(g, t);
		}
	}
	g = std::move(out);
}

// Ear clipping of a triangle's outline with extra points on (or within the
// tolerance next to) its edges, in the triangle's plane and winding. No new
// points; ears that would be flipped or empty are never cut. False if the
// outline can't be split cleanly (the caller keeps the triangle as it is).
static bool ear_clip_outline(const std::vector<Vector3> &loop, const Vector3 &normal, double eps, double min_height,
		std::vector<std::array<int, 3>> &out) {
	int n = (int)loop.size();
	if (n < 3) return false;
	int axis = 0;
	if (std::abs(normal.y) > std::abs(normal[axis])) axis = 1;
	if (std::abs(normal.z) > std::abs(normal[axis])) axis = 2;
	int ua = (axis + 1) % 3, va = (axis + 2) % 3;
	double sign = normal[axis] > 0 ? 1.0 : -1.0;
	std::vector<double> x(n), y(n);
	for (int k = 0; k < n; k++) {
		x[k] = loop[k][ua];
		y[k] = loop[k][va];
	}
	auto area2 = [&](int a, int b, int c) {
		return sign * ((x[b] - x[a]) * (y[c] - y[a]) - (y[b] - y[a]) * (x[c] - x[a]));
	};
	double total = 0.0;
	for (int k = 0; k < n; k++) {
		int k1 = (k + 1) % n;
		total += x[k] * y[k1] - x[k1] * y[k];
	}
	total *= sign;
	if (total <= eps) return false;
	std::vector<int> idx(n);
	for (int k = 0; k < n; k++) idx[k] = k;
	double sum = 0.0;
	while (idx.size() > 3) {
		int m = (int)idx.size();
		bool clipped = false;
		for (int k = 0; k < m && !clipped; k++) {
			int ia = idx[(k + m - 1) % m], ib = idx[k], ic = idx[(k + 1) % m];
			double a2 = area2(ia, ib, ic);
			if (a2 <= eps) continue;
			// No ears lower than the tolerance (they would only be slivers
			// along a straight run of points).
			double longest = std::max(loop[ia].distance_to(loop[ib]), std::max(loop[ib].distance_to(loop[ic]), loop[ic].distance_to(loop[ia])));
			if (a2 * std::sqrt(normal.length_squared()) / std::max(1e-30, (double)std::abs(normal[axis])) < longest * min_height) continue;
			// No other point inside the ear or on its edges: a point on the
			// new diagonal (a straight run of the outline) would be lost.
			bool inside = false;
			auto len2d = [&](int a, int b) { return std::sqrt((x[b] - x[a]) * (x[b] - x[a]) + (y[b] - y[a]) * (y[b] - y[a])); };
			double on = min_height * 0.5 * std::abs((double)normal[axis]) / std::max(1e-30, (double)std::sqrt(normal.length_squared()));
			double lab = len2d(ia, ib) * on, lbc = len2d(ib, ic) * on, lca = len2d(ic, ia) * on;
			for (int j : idx) {
				if (j == ia || j == ib || j == ic) continue;
				if (loop[j].distance_squared_to(loop[ia]) <= min_height * min_height || loop[j].distance_squared_to(loop[ib]) <= min_height * min_height ||
						loop[j].distance_squared_to(loop[ic]) <= min_height * min_height) continue;
				if (area2(ia, ib, j) > -lab && area2(ib, ic, j) > -lbc && area2(ic, ia, j) > -lca) {
					inside = true;
					break;
				}
			}
			if (inside) continue;
			out.push_back({ ia, ib, ic });
			sum += a2;
			idx.erase(idx.begin() + k);
			clipped = true;
		}
		if (!clipped) break; // only straight runs left (or a fold)
	}
	// Points left over (a straight run nothing was clipped from) would leave
	// their edges uncovered: the caller does it another way.
	if (idx.size() != 3) return false;
	{
		double a2 = area2(idx[0], idx[1], idx[2]);
		double longest = std::max(loop[idx[0]].distance_to(loop[idx[1]]), std::max(loop[idx[1]].distance_to(loop[idx[2]]), loop[idx[2]].distance_to(loop[idx[0]])));
		if (!(a2 > eps && a2 * std::sqrt(normal.length_squared()) / std::max(1e-30, (double)std::abs(normal[axis])) >= longest * min_height)) return false;
		out.push_back({ idx[0], idx[1], idx[2] });
		sum += a2;
	}
	// All of the triangle covered, nothing twice.
	return std::abs(sum - total) <= std::max(eps * n, total * 1e-3);
}

void fix_t_junctions_impl(Geom &g, double tol, const AABB &region) {
	bool limited = region.has_volume();
	AABB reg = limited ? region.grow((real_t)(tol * 10.0)) : AABB();
	{
		// Flat slivers (lower than the tolerance) only stitch T-junctions
		// shut; the split below does that properly, and with both the result
		// would cover those edges twice.
		Geom kept = g.like();
		bool dropped = false;
		for (int t = 0; t < g.tri_count(); t++) {
			int i = t * 3;
			const Vector3 &a = g.p[i], &b = g.p[i + 1], &c = g.p[i + 2];
			double longest = std::max(a.distance_to(b), std::max(b.distance_to(c), c.distance_to(a)));
			bool inside = !limited || reg.has_point(a) || reg.has_point(b) || reg.has_point(c);
			if (inside && longest > 0.0 && (double)(b - a).cross(c - a).length() < longest * tol) {
				dropped = true;
				continue;
			}
			kept.copy_tri(g, t);
		}
		if (dropped) g = std::move(kept);
	}
	int count = g.tri_count();
	if (count == 0) return;
	// Cell size from the mean spacing of the corners (area per corner):
	// after cuts a mesh has big faces next to dense patches of small ones,
	// and cells sized by the edges held hundreds of corners there. Edges
	// walk through the cells they cross, so long ones stay cheap.
	double area = 0.0;
	for (int t = 0; t < count; t++) area += (double)(g.p[t * 3 + 1] - g.p[t * 3]).cross(g.p[t * 3 + 2] - g.p[t * 3]).length() * 0.5;
	double spacing = std::sqrt(area / std::max(1, count / 2));
	double cell = std::max(std::max(spacing * 0.75, (double)g.aabb().size.length() / 1024.0), tol * 100.0);
	double inv = 1.0 / cell;
	auto cell_of = [&](const Vector3 &p) {
		return Key{ (int64_t)std::floor(p.x * inv), (int64_t)std::floor(p.y * inv), (int64_t)std::floor(p.z * inv) };
	};
	// Unique corners per cell.
	std::unordered_map<Key, std::vector<Vector3>, KeyHash> grid;
	real_t reach_pt = (real_t)(tol * 2.0);
	{
		double qinv = 1.0 / tol;
		std::unordered_set<Key, KeyHash> seen;
		for (const Vector3 &p : g.p) {
			if (limited && !reg.has_point(p)) continue;
			Key q{ (int64_t)std::llround(p.x * qinv), (int64_t)std::llround(p.y * qinv), (int64_t)std::llround(p.z * qinv) };
			if (!seen.insert(q).second) continue;
			// In every cell its tolerance box reaches: an edge then only has
			// to look in the cells it runs through.
			Key lo = cell_of(p - Vector3(reach_pt, reach_pt, reach_pt));
			Key hi = cell_of(p + Vector3(reach_pt, reach_pt, reach_pt));
			for (int64_t x = lo.x; x <= hi.x; x++)
				for (int64_t y = lo.y; y <= hi.y; y++)
					for (int64_t z = lo.z; z <= hi.z; z++)
						grid[Key{ x, y, z }].push_back(p);
		}
	}
	Geom out = g.like();
	std::vector<std::pair<double, Vector3>> on_edge[3];
	for (int t = 0; t < count; t++) {
		int i = t * 3;
		const Vector3 corners[3] = { g.p[i], g.p[i + 1], g.p[i + 2] };
		if (limited) {
			AABB tb(corners[0], Vector3());
			tb.expand_to(corners[1]);
			tb.expand_to(corners[2]);
			if (!tb.intersects(reg)) {
				out.copy_tri(g, t);
				continue;
			}
		}
		bool any = false;
		for (int e = 0; e < 3; e++) {
			on_edge[e].clear();
			const Vector3 &a = corners[e];
			const Vector3 &b = corners[(e + 1) % 3];
			Vector3 ab = b - a;
			double len2 = ab.length_squared();
			if (len2 < tol * tol) continue;
			auto scan = [&](const Key &c) {
				auto it = grid.find(c);
				if (it == grid.end()) return;
				for (const Vector3 &p : it->second) {
					double s = (double)(p - a).dot(ab) / len2;
					if (s <= 1e-4 || s >= 1.0 - 1e-4) continue;
					if ((a + ab * (real_t)s).distance_squared_to(p) <= tol * tol) { // (not more: slivers above the tolerance stay, and their tips are no T-junctions)
						on_edge[e].push_back({ s, p });
						any = true;
					}
				}
			};
			// The cells the edge runs through (3D DDA).
			{
				Key c = cell_of(a), last = cell_of(b);
				int64_t ci[3] = { c.x, c.y, c.z };
				int64_t li[3] = { last.x, last.y, last.z };
				int step[3];
				double tmax[3], tdelta[3];
				for (int ax = 0; ax < 3; ax++) {
					double d = ab[ax];
					if (d > 0.0) {
						step[ax] = 1;
						tmax[ax] = ((double)(ci[ax] + 1) * cell - a[ax]) / d;
						tdelta[ax] = cell / d;
					} else if (d < 0.0) {
						step[ax] = -1;
						tmax[ax] = ((double)ci[ax] * cell - a[ax]) / d;
						tdelta[ax] = -cell / d;
					} else {
						step[ax] = 0;
						tmax[ax] = INFINITY;
						tdelta[ax] = INFINITY;
					}
				}
				scan(Key{ ci[0], ci[1], ci[2] });
				int64_t guard = std::llabs(li[0] - ci[0]) + std::llabs(li[1] - ci[1]) + std::llabs(li[2] - ci[2]) + 3;
				while ((ci[0] != li[0] || ci[1] != li[1] || ci[2] != li[2]) && guard-- > 0) {
					int ax = tmax[0] < tmax[1] ? (tmax[0] < tmax[2] ? 0 : 2) : (tmax[1] < tmax[2] ? 1 : 2);
					if (tmax[ax] > 1.0) break;
					ci[ax] += step[ax];
					tmax[ax] += tdelta[ax];
					scan(Key{ ci[0], ci[1], ci[2] });
				}
			}
		}
		if (!any) {
			out.copy_tri(g, t);
			continue;
		}
		// The triangle's outline with the extra points, split by ear clipping
		// (a fan from the centre or a corner flips small parts of slivers
		// whose extra points lie a hair outside, which leaves folds).
		std::vector<Vector3> loop;
		for (int e = 0; e < 3; e++) {
			loop.push_back(corners[e]);
			std::sort(on_edge[e].begin(), on_edge[e].end(),
					[](const std::pair<double, Vector3> &x, const std::pair<double, Vector3> &y) { return x.first < y.first; });
			for (auto &q : on_edge[e]) {
				if (loop.back().distance_squared_to(q.second) > tol * tol) loop.push_back(q.second);
			}
		}
		while (loop.size() > 3 && loop.back().distance_squared_to(loop.front()) <= tol * tol) loop.pop_back();
		Vector3 normal = (corners[1] - corners[0]).cross(corners[2] - corners[0]);
		std::vector<std::array<int, 3>> parts;
		if (loop.size() <= 3 || !ear_clip_outline(loop, normal, tol * tol * 1e-3, tol, parts)) {
			out.copy_tri(g, t);
			continue;
		}
		auto attr = [&](const Vector3 &p, Vector3 &n, Vector2 &uv) {
			Vector3 w = bary(corners[0], corners[1], corners[2], p);
			n = g.n[i] * w.x + g.n[i + 1] * w.y + g.n[i + 2] * w.z;
			n = n.length_squared() > 1e-12 ? n.normalized() : g.n[i];
			uv = g.uv[i] * w.x + g.uv[i + 1] * w.y + g.uv[i + 2] * w.z;
		};
		for (const auto &tri : parts) {
			Vector3 n0, n1, n2;
			Vector2 u0, u1, u2;
			attr(loop[tri[0]], n0, u0);
			attr(loop[tri[1]], n1, u1);
			attr(loop[tri[2]], n2, u2);
			out.add(loop[tri[0]], loop[tri[1]], loop[tri[2]], n0, n1, n2, u0, u1, u2, g.surf[t], g.tag[t]);
		}
	}
	g = std::move(out);
}

// Fills loops of edges that only one face uses (holes) with interior faces.
int close_holes_impl(Geom &g, double tol) {
	double inv = 1.0 / tol;
	auto key = [&](const Vector3 &p) {
		return Key{ (int64_t)std::llround(p.x * inv), (int64_t)std::llround(p.y * inv), (int64_t)std::llround(p.z * inv) };
	};
	// Directed edges; an edge is open when its reverse is missing.
	std::unordered_map<EdgeKey, int, EdgeHash> count;
	std::unordered_map<Key, Vector3, KeyHash> where;
	for (int t = 0; t < g.tri_count(); t++) {
		for (int e = 0; e < 3; e++) {
			const Vector3 &a = g.p[t * 3 + e];
			const Vector3 &b = g.p[t * 3 + (e + 1) % 3];
			Key ka = key(a), kb = key(b);
			if (ka == kb) continue;
			where[ka] = a;
			where[kb] = b;
			count[EdgeKey{ ka, kb }]++;
		}
	}
	// Open edges a->b: the hole runs b->a.
	std::unordered_map<Key, std::vector<Key>, KeyHash> next;
	int open = 0;
	for (auto &it : count) {
		EdgeKey rev{ it.first.b, it.first.a };
		auto r = count.find(rev);
		int extra = it.second - (r == count.end() ? 0 : r->second);
		for (int k = 0; k < extra; k++) {
			next[it.first.b].push_back(it.first.a);
			open++;
		}
	}
	if (open == 0) return 0;
	int filled = 0;
	for (auto &start : next) {
		while (!start.second.empty()) {
			std::vector<Key> loop;
			Key cur = start.first;
			bool closed = false;
			for (int guard = 0; guard < open + 1; guard++) {
				auto it = next.find(cur);
				if (it == next.end() || it->second.empty()) break;
				Key nxt = it->second.back();
				it->second.pop_back();
				loop.push_back(cur);
				cur = nxt;
				if (cur == start.first) {
					closed = true;
					break;
				}
			}
			if (!closed || loop.size() < 3) continue;
			// A loop through the same corner twice (two holes touching at a
			// point) is filled as its simple parts: one fan over both would
			// cover the edges to its centre twice.
			std::vector<std::vector<Key>> simple;
			{
				std::vector<Key> stack;
				std::unordered_map<Key, int, KeyHash> at;
				for (const Key &k : loop) {
					auto f = at.find(k);
					if (f != at.end()) {
						int from = f->second;
						std::vector<Key> sub(stack.begin() + from, stack.end());
						if (sub.size() >= 3) simple.push_back(std::move(sub));
						for (size_t r = from + 1; r < stack.size(); r++) at.erase(stack[r]);
						stack.resize(from + 1);
						continue;
					}
					at[k] = (int)stack.size();
					stack.push_back(k);
				}
				if (stack.size() >= 3) simple.push_back(std::move(stack));
			}
			for (const std::vector<Key> &part : simple) {
				std::vector<Vector3> pts;
				for (const Key &k : part) pts.push_back(where[k]);
				Vector3 centre;
				for (const Vector3 &p : pts) centre += p;
				centre /= (real_t)pts.size();
				Vector3 face;
				for (size_t k = 0; k < pts.size(); k++) face += (pts[k] - centre).cross(pts[(k + 1) % pts.size()] - centre);
				// (The patch faces the loop's way; outward is that times the
				// winding. A flat loop still gets its patch: the edges close.)
				Vector3 normal = face.length_squared() > 1e-30 ? face.normalized() * (real_t)g.winding : Vector3(0, 1, 0);
				// Planar UVs like other cut faces.
				Vector3 ax_u = std::abs(normal.y) < 0.9 ? normal.cross(Vector3(0, 1, 0)).normalized() : normal.cross(Vector3(1, 0, 0)).normalized();
				Vector3 ax_v = normal.cross(ax_u);
				auto uv = [&](const Vector3 &p) { return Vector2(p.dot(ax_u), p.dot(ax_v)); };
				// Ear clipping keeps thin or bent holes inside their outline; a
				// fan from the centre folds over where the centre lies outside.
				std::vector<std::array<int, 3>> ears;
				if (pts.size() > 3 && ear_clip_outline(pts, face, 0.0, 0.0, ears)) {
					for (const auto &e : ears) {
						g.add(pts[e[0]], pts[e[1]], pts[e[2]], normal, normal, normal, uv(pts[e[0]]), uv(pts[e[1]]), uv(pts[e[2]]), g.interior, -1);
					}
				} else if (pts.size() == 3) {
					g.add(pts[0], pts[1], pts[2], normal, normal, normal, uv(pts[0]), uv(pts[1]), uv(pts[2]), g.interior, -1);
				} else {
					for (size_t k = 0; k < pts.size(); k++) {
						const Vector3 &p0 = pts[k];
						const Vector3 &p1 = pts[(k + 1) % pts.size()];
						g.add(p0, p1, centre, normal, normal, normal, uv(p0), uv(p1), uv(centre), g.interior, -1);
					}
				}
			}
			filled++;
		}
	}
	return filled;
}

} // namespace

Dictionary GAMSShatterKernel::repair_geometry(const Dictionary &p_geom, double p_tolerance, const AABB &p_region,
		bool p_close_holes) {
	Geom g = from_dict(p_geom);
	double tol = std::max(p_tolerance, 1e-9);
	weld(g, tol);
	drop_slivers(g, tol);
	fix_t_junctions_impl(g, tol, p_region);
	drop_stacked_impl(g);
	int holes = 0;
	if (p_close_holes) holes = close_holes_impl(g, tol);
	Dictionary d = to_dict(g);
	d["holes_filled"] = holes;
	return d;
}

void GAMSShatterKernel::_bind_methods() {
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("fracture", "geom", "seeds", "uv_scale"), &GAMSShatterKernel::fracture);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("reduce_hull", "points"), &GAMSShatterKernel::reduce_hull);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("compound_hulls", "points", "seeds"), &GAMSShatterKernel::compound_hulls);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("is_roughly_convex", "positions", "winding", "tolerance"), &GAMSShatterKernel::is_roughly_convex);
	ClassDB::bind_static_method("GAMSShatterKernel",
			D_METHOD("compute_partial", "geom", "impact", "radius", "count", "seed", "uv_scale", "anchor_y", "height_axis", "simplify"),
			&GAMSShatterKernel::compute_partial, DEFVAL(true));
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("merge_coplanar", "geom", "dirty"), &GAMSShatterKernel::merge_coplanar);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("slice", "geom", "plane", "uv_scale"), &GAMSShatterKernel::slice);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("clip_convex", "geom", "planes", "uv_scale"), &GAMSShatterKernel::clip_convex);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("prepare_fragments", "cells"), &GAMSShatterKernel::prepare_fragments);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("refine", "geom", "max_edge", "max_triangles"), &GAMSShatterKernel::refine);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("dent_mesh", "geom", "max_edge", "max_triangles"), &GAMSShatterKernel::dent_mesh);
	ClassDB::bind_static_method("GAMSShatterKernel",
			D_METHOD("carve", "geom", "planes", "corners", "uv_scale", "tag", "generous_crop", "open_surface"),
			&GAMSShatterKernel::carve);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("split_parts", "geom", "tolerance"), &GAMSShatterKernel::split_parts);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("weld_geometry", "geom", "tolerance"), &GAMSShatterKernel::weld_geometry);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("repair_geometry", "geom", "tolerance", "region", "close_holes"),
			&GAMSShatterKernel::repair_geometry);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("mesh_surfaces", "geom"), &GAMSShatterKernel::mesh_surfaces);
	ClassDB::bind_static_method("GAMSShatterKernel", D_METHOD("get_version"), &GAMSShatterKernel::get_version);
}

String GAMSShatterKernel::get_version() {
	return "1";
}

Array GAMSShatterKernel::fracture(const Dictionary &p_geom, const PackedVector3Array &p_seeds, double p_uv_scale) {
	Geom g = from_dict(p_geom);
	std::vector<Vector3> seeds(p_seeds.ptr(), p_seeds.ptr() + p_seeds.size());
	Array cells;
	for (int i = 0; i < (int)seeds.size(); i++) {
		Geom cell;
		if (compute_cell(g, seeds, i, p_uv_scale, cell) && !cell.empty()) cells.append(to_dict(cell));
	}
	return cells;
}

Dictionary GAMSShatterKernel::compute_partial(const Dictionary &p_geom, const Vector3 &p_impact, double p_radius,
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

Variant GAMSShatterKernel::clip_convex(const Dictionary &p_geom, const Array &p_planes, double p_uv_scale) {
	// What lies behind all planes, capped at each (one call instead of a
	// slice per plane that also builds the unused front halves).
	Geom g = from_dict(p_geom);
	for (int i = 0; i < p_planes.size() && !g.empty(); i++) {
		g = clip(g, (Plane)p_planes[i], p_uv_scale, -1, true);
	}
	if (g.empty()) return Variant();
	return to_dict(g);
}

Array GAMSShatterKernel::slice(const Dictionary &p_geom, const Plane &p_plane, double p_uv_scale) {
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

// Directions spread evenly over the sphere (Fibonacci), for hull reduction.
const std::vector<Vector3> &hull_directions() {
	static std::vector<Vector3> dirs = [] {
		std::vector<Vector3> d;
		const int n = 162;
		const double golden = 3.14159265358979 * (3.0 - std::sqrt(5.0));
		for (int i = 0; i < n; i++) {
			double y = 1.0 - (i + 0.5) * 2.0 / n;
			double r = std::sqrt(std::max(0.0, 1.0 - y * y));
			double a = golden * i;
			d.push_back(Vector3((real_t)(std::cos(a) * r), (real_t)y, (real_t)(std::sin(a) * r)));
		}
		return d;
	}();
	return dirs;
}

// Keeps only the corners that stick out furthest in some direction: a
// collision hull with at most ~160 corners instead of every vertex (faces
// split for watertight pieces add many points inside the faces, and the
// physics engine builds its hull from all of them).
PackedVector3Array reduce_hull_vec(const std::vector<Vector3> &pts) {
	const size_t keep_all = 64;
	PackedVector3Array out;
	if (pts.size() <= keep_all) {
		for (const Vector3 &p : pts) out.append(p);
		return out;
	}
	Vector3 c;
	for (const Vector3 &p : pts) c += p;
	c /= (real_t)pts.size();
	std::vector<char> pick(pts.size(), 0);
	for (const Vector3 &d : hull_directions()) {
		size_t best = 0;
		real_t best_d = -1e30f;
		for (size_t i = 0; i < pts.size(); i++) {
			real_t v = (pts[i] - c).dot(d);
			if (v > best_d) {
				best_d = v;
				best = i;
			}
		}
		pick[best] = 1;
	}
	for (size_t i = 0; i < pts.size(); i++) {
		if (pick[i]) out.append(pts[i]);
	}
	return out;
}

PackedVector3Array reduce_hull_impl(const PackedVector3Array &pts) {
	// (A plain copy first: indexing the packed array in the inner loop is slow.)
	std::vector<Vector3> v(pts.size());
	for (int i = 0; i < pts.size(); i++) v[i] = pts[i];
	return reduce_hull_vec(v);
}

PackedVector3Array hull_points(const Geom &g) {
	std::unordered_set<Key, KeyHash> seen;
	std::vector<Vector3> pts;
	for (const Vector3 &p : g.p) {
		if (seen.insert(weld_key(p)).second) pts.push_back(p);
	}
	return reduce_hull_vec(pts);
}

Array compound_hulls_impl(const PackedVector3Array &p_points, const PackedVector3Array &p_seeds) {
	// Collision hulls of a concave piece: its corners grouped by the nearest
	// seed, one reduced hull per group. Each hull lies inside the piece's part
	// of that Voronoi cell (no caps, so a hair smaller): much cheaper than
	// cutting the cells, and it never bridges a gap of the piece.
	Array out;
	int ns = p_seeds.size();
	if (ns < 2) return out;
	std::vector<Vector3> seeds(ns);
	for (int k = 0; k < ns; k++) seeds[k] = p_seeds[k];
	std::vector<std::vector<Vector3>> groups(ns);
	std::unordered_set<Key, KeyHash> seen;
	for (int i = 0; i < p_points.size(); i++) {
		Vector3 p = p_points[i];
		if (!seen.insert(weld_key(p)).second) continue;
		int best = 0;
		real_t best_d = p.distance_squared_to(seeds[0]);
		for (int k = 1; k < ns; k++) {
			real_t d = p.distance_squared_to(seeds[k]);
			if (d < best_d) {
				best_d = d;
				best = k;
			}
		}
		groups[best].push_back(p);
	}
	int used = 0;
	for (const std::vector<Vector3> &grp : groups) {
		if (grp.size() < 4) continue;
		out.append(reduce_hull_vec(grp));
		used++;
	}
	if (used < 2) out.clear();
	return out;
}

} // namespace

PackedVector3Array GAMSShatterKernel::reduce_hull(const PackedVector3Array &p_points) {
	return reduce_hull_impl(p_points);
}

bool GAMSShatterKernel::is_roughly_convex(const PackedVector3Array &p_positions, double p_winding, double p_tolerance) {
	// Same test as the script: no corner more than the tolerance in front of
	// any of ~96 sampled faces.
	int n = p_positions.size();
	if (n < 3) return true;
	std::vector<Vector3> pts(n);
	AABB box(p_positions[0], Vector3());
	for (int i = 0; i < n; i++) {
		pts[i] = p_positions[i];
		box.expand_to(pts[i]);
	}
	double tol = p_tolerance * std::max(1e-3, (double)box.size.length());
	int count = n / 3;
	int stride = std::max(1, count / 96);
	for (int t = 0; t < count; t += stride) {
		const Vector3 &a = pts[t * 3], &b = pts[t * 3 + 1], &c = pts[t * 3 + 2];
		Vector3 nn = (b - a).cross(c - a);
		if (nn.length_squared() < 1e-14) continue;
		nn = (nn * (real_t)p_winding).normalized();
		double d = nn.dot(a);
		for (const Vector3 &p : pts) {
			if ((double)nn.dot(p) - d > tol) return false;
		}
	}
	return true;
}

Array GAMSShatterKernel::compound_hulls(const PackedVector3Array &p_points, const PackedVector3Array &p_seeds) {
	return compound_hulls_impl(p_points, p_seeds);
}

Dictionary GAMSShatterKernel::mesh_surfaces(const Dictionary &p_geom) {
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

Array GAMSShatterKernel::prepare_fragments(const Array &p_cells) {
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

Dictionary GAMSShatterKernel::merge_coplanar(const Dictionary &p_geom, const AABB &p_dirty) {
	return to_dict(merge_coplanar_impl(from_dict(p_geom), p_dirty));
}
