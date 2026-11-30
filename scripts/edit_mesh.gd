class_name EditMesh
extends RefCounted
## Polygon mesh data: vertex positions (world space), n-gon faces and per-corner UVs.
## Faces are stored counter-clockwise when seen from their front side
## (right-hand rule, like Blender). Edges are derived from faces.
## `uvs[fi][k]` is the UV of corner k of face fi (always kept parallel to `faces`).

const DEFAULT_UV := Vector2(0.5, 0.5)

var verts := PackedVector3Array()
var faces: Array[PackedInt32Array] = []
var uvs: Array[PackedVector2Array] = []


func copy() -> EditMesh:
	var m := EditMesh.new()
	m.verts = verts.duplicate()
	for f in faces:
		m.faces.append(f.duplicate())
	for u in uvs:
		m.uvs.append(u.duplicate())
	return m


static func edge_key(a: int, b: int) -> Vector2i:
	return Vector2i(mini(a, b), maxi(a, b))


static func _flat_uvs(n: int, uv: Vector2) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(n)
	out.fill(uv)
	return out


func add_face_raw(f: PackedInt32Array, uv: PackedVector2Array) -> void:
	faces.append(f)
	uvs.append(uv)


# --- Primitives -------------------------------------------------------------

static func make_cube(center: Vector3, half: float, uv := DEFAULT_UV) -> EditMesh:
	var m := EditMesh.new()
	# index bits: bit0 = x, bit1 = y, bit2 = z (0 = negative, 1 = positive)
	for i in 8:
		var s := Vector3(float(i & 1) * 2.0 - 1.0, float((i >> 1) & 1) * 2.0 - 1.0, float((i >> 2) & 1) * 2.0 - 1.0)
		m.verts.append(center + s * half)
	for f in [[1, 3, 7, 5], [0, 4, 6, 2], [2, 6, 7, 3], [0, 1, 5, 4], [4, 5, 7, 6], [0, 2, 3, 1]]:
		m.add_face_raw(PackedInt32Array(f), _flat_uvs(4, uv))
	return m


static func make_plane(center: Vector3, half: float, uv := DEFAULT_UV) -> EditMesh:
	var m := EditMesh.new()
	m.verts.append(center + Vector3(-half, 0, -half))
	m.verts.append(center + Vector3(-half, 0, half))
	m.verts.append(center + Vector3(half, 0, half))
	m.verts.append(center + Vector3(half, 0, -half))
	m.add_face_raw(PackedInt32Array([0, 1, 2, 3]), _flat_uvs(4, uv))
	return m


# --- Queries ----------------------------------------------------------------

func get_edges() -> Array[Vector2i]:
	var seen := {}
	var out: Array[Vector2i] = []
	for f in faces:
		var n := f.size()
		for i in n:
			var k := edge_key(f[i], f[(i + 1) % n])
			if not seen.has(k):
				seen[k] = true
				out.append(k)
	return out


func edge_face_counts() -> Dictionary:
	var counts := {}
	for f in faces:
		var n := f.size()
		for i in n:
			var k := edge_key(f[i], f[(i + 1) % n])
			counts[k] = counts.get(k, 0) + 1
	return counts


func face_normal(fi: int) -> Vector3:
	# Newell's method, robust for n-gons
	var f := faces[fi]
	var n := Vector3.ZERO
	var c := f.size()
	for i in c:
		var a := verts[f[i]]
		var b := verts[f[(i + 1) % c]]
		n.x += (a.y - b.y) * (a.z + b.z)
		n.y += (a.z - b.z) * (a.x + b.x)
		n.z += (a.x - b.x) * (a.y + b.y)
	return n.normalized()


func face_center(fi: int) -> Vector3:
	var f := faces[fi]
	var c := Vector3.ZERO
	for v in f:
		c += verts[v]
	return c / maxf(1.0, f.size())


func center() -> Vector3:
	if verts.is_empty():
		return Vector3.ZERO
	var box := AABB(verts[0], Vector3.ZERO)
	for v in verts:
		box = box.expand(v)
	return box.get_center()


## Faces whose vertices are all contained in the selection set.
func selected_faces(sel: Dictionary) -> Array[int]:
	var out: Array[int] = []
	for fi in faces.size():
		var all_in := true
		for v in faces[fi]:
			if not sel.has(v):
				all_in = false
				break
		if all_in:
			out.append(fi)
	return out


func selected_edges(sel: Dictionary) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for e in get_edges():
		if sel.has(e.x) and sel.has(e.y):
			out.append(e)
	return out


func build_mesh() -> ArrayMesh:
	var am := ArrayMesh.new()
	var pos := PackedVector3Array()
	var nor := PackedVector3Array()
	var tex := PackedVector2Array()
	for fi in faces.size():
		var f := faces[fi]
		if f.size() < 3:
			continue
		var u := uvs[fi]
		var n := face_normal(fi)
		for i in range(1, f.size() - 1):
			# Godot treats clockwise triangles as front-facing -> reverse order
			for k in [0, i + 1, i]:
				pos.append(verts[f[k]])
				nor.append(n)
				tex.append(u[k])
	if pos.is_empty():
		return am
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = pos
	arrays[Mesh.ARRAY_NORMAL] = nor
	arrays[Mesh.ARRAY_TEX_UV] = tex
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return am


# --- UV operations ----------------------------------------------------------

## True if all corners share one UV (a solid palette color, not a texture mapping).
func is_collapsed(fi: int) -> bool:
	var u := uvs[fi]
	for uv in u:
		if uv.distance_squared_to(u[0]) > 1e-12:
			return false
	return true


## Collapses all corners of the faces onto one UV (solid palette color).
func set_face_uv(face_ids: Array[int], uv: Vector2) -> void:
	for fi in face_ids:
		uvs[fi] = _flat_uvs(faces[fi].size(), uv)


## Dominant projection direction of a face: 0..5 = +X, -X, +Y, -Y, +Z, -Z.
func face_axis(fi: int) -> int:
	var n := face_normal(fi)
	var a := n.abs()
	if a.y >= a.x and a.y >= a.z:
		return 2 if n.y >= 0.0 else 3
	if a.x >= a.z:
		return 0 if n.x >= 0.0 else 1
	return 4 if n.z >= 0.0 else 5


## Keeps a user's UV flip / 90° rotation when refitting: of the 8 square
## symmetries (4 rotations x mirror) pick the one whose edge directions match
## the current UVs best.
func _match_orientation(p: PackedVector2Array, ref: PackedVector2Array, tex_size: Vector2) -> PackedVector2Array:
	if p.size() < 3 or ref.size() != p.size():
		return p
	var r1 := (ref[1] - ref[0]) * tex_size
	var r2 := (ref[2] - ref[1]) * tex_size
	if r1.length_squared() < 1e-8 or r2.length_squared() < 1e-8:
		return p  # collapsed / degenerate: nothing to preserve
	var best := Transform2D.IDENTITY
	var best_score := -INF
	for mirror in [false, true]:
		for rot in 4:
			var m := Transform2D(rot * PI * 0.5, Vector2.ZERO)
			if mirror:
				m = m * Transform2D(Vector2(-1, 0), Vector2(0, 1), Vector2.ZERO)
			var q1 := m.basis_xform(p[1] - p[0])
			var q2 := m.basis_xform(p[2] - p[1])
			var score := 0.0
			if q1.length_squared() > 1e-8:
				score += q1.normalized().dot(r1.normalized())
			if q2.length_squared() > 1e-8:
				score += q2.normalized().dot(r2.normalized())
			if score > best_score + 1e-6:
				best_score = score
				best = m
	if best == Transform2D.IDENTITY:
		return p
	var out := PackedVector2Array()
	for t in p:
		out.append(best.basis_xform(t))
	return out


## Box projection of a face in texel units (one texel = `texel_world` world units).
func project_face(fi: int, texel_world: float) -> PackedVector2Array:
	var axis := face_axis(fi)
	var out := PackedVector2Array()
	for v in faces[fi]:
		var p := verts[v]
		var t: Vector2
		match axis:
			2: t = Vector2(p.x, p.z)
			3: t = Vector2(p.x, -p.z)
			0: t = Vector2(-p.z, -p.y)
			1: t = Vector2(p.z, -p.y)
			4: t = Vector2(p.x, -p.y)
			_: t = Vector2(-p.x, -p.y)
		out.append(t / texel_world)
	return out


## Box unwrap + packing in texel coordinates: connected faces with the same
## projection direction form an island; islands are shelf-packed starting at
## `origin` within `width` texels (integer offsets, so texel edges stay on grid
## lines). Returns {face index: PackedVector2Array of texel positions}.
func pack_texels(face_ids: Array[int], texel_world: float, origin: Vector2, width: float, group := true) -> Dictionary:
	var proj := {}
	var axis := {}
	for fi in face_ids:
		proj[fi] = project_face(fi, texel_world)
		axis[fi] = face_axis(fi)
	var edge_faces := {}
	for fi in face_ids:
		var f := faces[fi]
		for i in f.size():
			var k := edge_key(f[i], f[(i + 1) % f.size()])
			if not edge_faces.has(k):
				edge_faces[k] = []
			edge_faces[k].append(fi)
	var island_of := {}
	var islands := []  # [faces, min, size]
	for start in face_ids:
		if island_of.has(start):
			continue
		var members: Array[int] = [start]
		island_of[start] = true
		var stack: Array[int] = [start]
		while not stack.is_empty():
			var fi: int = stack.pop_back()
			var f := faces[fi]
			for i in f.size():
				for nb in edge_faces[edge_key(f[i], f[(i + 1) % f.size()])]:
					if group and not island_of.has(nb) and axis[nb] == axis[fi]:
						island_of[nb] = true
						members.append(nb)
						stack.append(nb)
		var lo := Vector2(INF, INF)
		var hi := Vector2(-INF, -INF)
		for fi in members:
			for t in proj[fi]:
				lo = lo.min(t)
				hi = hi.max(t)
		lo = lo.floor()
		var sz := (hi - lo).ceil().max(Vector2.ONE)
		islands.append([members, lo, sz])
	islands.sort_custom(func(a, b): return a[2].y > b[2].y)
	var x := 0.0
	var y := 0.0
	var shelf := 0.0
	var out := {}
	for isl in islands:
		var sz: Vector2 = isl[2]
		if x > 0.0 and x + sz.x > width:
			x = 0.0
			y += shelf
			shelf = 0.0
		var off: Vector2 = origin + Vector2(x, y) - isl[1]
		for fi in isl[0]:
			var u := PackedVector2Array()
			for t in proj[fi]:
				u.append(t + off)
			out[fi] = u
		x += sz.x
		shelf = maxf(shelf, sz.y)
	return out


## Classic cube cross layout (texel coordinates) for meshes built by make_cube:
## 4 side faces in a row (-X, +Z, +X, -Z) with +Y above and -Y below +Z.
func cube_cross_texels(texel_world: float, origin: Vector2) -> Dictionary:
	# cell per projection direction (+X, -X, +Y, -Y, +Z, -Z)
	var cells := [Vector2(2, 1), Vector2(0, 1), Vector2(1, 0), Vector2(1, 2), Vector2(1, 1), Vector2(3, 1)]
	var out := {}
	for fi in faces.size():
		var p := project_face(fi, texel_world)
		var lo := Vector2(INF, INF)
		var hi := Vector2(-INF, -INF)
		for t in p:
			lo = lo.min(t)
			hi = hi.max(t)
		var cell_size := (hi - lo).ceil()
		var off: Vector2 = origin + cells[face_axis(fi)] * cell_size - lo.floor()
		var u := PackedVector2Array()
		for t in p:
			u.append(t + off)
		out[fi] = u
	return out


## Legacy helper: pack into a fixed-size texture (normalized UVs).
func box_unwrap(face_ids: Array[int], texel_world: float, tex_size: Vector2) -> bool:
	var tx := pack_texels(face_ids, texel_world, Vector2.ZERO, tex_size.x)
	var fits := true
	for fi in tx:
		var u := PackedVector2Array()
		for t in tx[fi]:
			if t.x > tex_size.x or t.y > tex_size.y:
				fits = false
			u.append(t / tex_size)
		uvs[fi] = u
	return fits


## UVs this face would have if fitted to its current geometry, kept at the
## island's current position (shifted by whole texels). Used for the UV shadow.
## `anchor` (optional) = UVs whose position the island keeps; defaults to the
## current UVs. Using a fixed anchor avoids drift when refitting repeatedly.
## `pin` (optional, 1 per corner): only pinned corners position the island, so a
## face whose other corners moved grows / shrinks at the moved edge only.
func fitted_uvs(fi: int, texel_world: float, tex_size: Vector2, anchor := PackedVector2Array(), pin := PackedByteArray()) -> PackedVector2Array:
	var p := project_face(fi, texel_world)
	var ref := anchor if anchor.size() == p.size() else uvs[fi]
	p = _match_orientation(p, ref, tex_size)
	var use_pin := pin.size() == p.size() and pin.has(1) and pin.has(0)
	var cur := Vector2.ZERO
	var tgt := Vector2.ZERO
	var n := 0
	for k in p.size():
		if use_pin and pin[k] == 0:
			continue
		cur += ref[k] * tex_size
		tgt += p[k]
		n += 1
	var shift := ((cur - tgt) / maxf(1, n)).round()
	var out := PackedVector2Array()
	for t in p:
		out.append((t + shift) / tex_size)
	return out


# --- Topology operations ----------------------------------------------------

## Removes vertices not referenced by any face. Returns old->new index map (-1 = removed).
func remove_unused() -> PackedInt32Array:
	var used := PackedByteArray()
	used.resize(verts.size())
	for f in faces:
		for v in f:
			used[v] = 1
	var remap := PackedInt32Array()
	remap.resize(verts.size())
	var nv := PackedVector3Array()
	for i in verts.size():
		if used[i] == 1:
			remap[i] = nv.size()
			nv.append(verts[i])
		else:
			remap[i] = -1
	verts = nv
	for fi in faces.size():
		var f := faces[fi]
		for j in f.size():
			f[j] = remap[f[j]]
		faces[fi] = f
	return remap


func _keep_faces(keep: Callable) -> void:
	var nf: Array[PackedInt32Array] = []
	var nu: Array[PackedVector2Array] = []
	for fi in faces.size():
		if keep.call(fi):
			nf.append(faces[fi])
			nu.append(uvs[fi])
	faces = nf
	uvs = nu
	remove_unused()


func delete_faces(face_ids: Array[int]) -> void:
	var drop := {}
	for fi in face_ids:
		drop[fi] = true
	_keep_faces(func(fi: int) -> bool: return not drop.has(fi))


func delete_verts(sel: Dictionary) -> void:
	_keep_faces(func(fi: int) -> bool:
		for v in faces[fi]:
			if sel.has(v):
				return false
		return true)


func delete_edges(edges: Array[Vector2i]) -> void:
	var drop := {}
	for e in edges:
		drop[e] = true
	_keep_faces(func(fi: int) -> bool:
		var f := faces[fi]
		var n := f.size()
		for i in n:
			if drop.has(edge_key(f[i], f[(i + 1) % n])):
				return false
		return true)


## Extrudes a face region. Returns indices of the (moved) top vertices.
func extrude_faces(face_ids: Array[int]) -> PackedInt32Array:
	var region_count := {}
	var directed := []  # [a, b, uv_a, uv_b]
	for fi in face_ids:
		var f := faces[fi]
		var n := f.size()
		for i in n:
			var k := edge_key(f[i], f[(i + 1) % n])
			region_count[k] = region_count.get(k, 0) + 1
			directed.append([f[i], f[(i + 1) % n], uvs[fi][i], uvs[fi][(i + 1) % n]])
	var mesh_count := edge_face_counts()
	var boundary := []
	for d in directed:
		if region_count[edge_key(d[0], d[1])] == 1:
			boundary.append(d)

	# Connected components of the region (faces sharing an edge).
	var edge_faces := {}
	for fi in face_ids:
		var f := faces[fi]
		for i in f.size():
			var k := edge_key(f[i], f[(i + 1) % f.size()])
			if not edge_faces.has(k):
				edge_faces[k] = []
			edge_faces[k].append(fi)
	var comp := {}
	var comp_count := 0
	for start in face_ids:
		if comp.has(start):
			continue
		var stack: Array[int] = [start]
		comp[start] = comp_count
		while not stack.is_empty():
			var fi: int = stack.pop_back()
			var f := faces[fi]
			for i in f.size():
				for nb in edge_faces[edge_key(f[i], f[(i + 1) % f.size()])]:
					if not comp.has(nb):
						comp[nb] = comp_count
						stack.append(nb)
		comp_count += 1
	# A component is free-standing (e.g. a single plane) if it has a boundary
	# and none of its boundary edges touch faces outside the region.
	var has_boundary := {}
	var attached := {}
	for fi in face_ids:
		var f := faces[fi]
		for i in f.size():
			var k := edge_key(f[i], f[(i + 1) % f.size()])
			if region_count[k] == 1:
				has_boundary[comp[fi]] = true
				if mesh_count[k] > 1:
					attached[comp[fi]] = true

	var remap := {}
	for fi in face_ids:
		for v in faces[fi]:
			if not remap.has(v):
				remap[v] = verts.size()
				verts.append(verts[v])

	# Free-standing components keep a flipped bottom cap -> closed solid.
	var caps := []
	for fi in face_ids:
		var c: int = comp[fi]
		if has_boundary.has(c) and not attached.has(c):
			var cap := faces[fi].duplicate()
			cap.reverse()
			var cu := uvs[fi].duplicate()
			cu.reverse()
			caps.append([cap, cu])

	for fi in face_ids:
		var f := faces[fi]
		for j in f.size():
			f[j] = remap[f[j]]
		faces[fi] = f
	for d in boundary:
		add_face_raw(PackedInt32Array([d[0], d[1], remap[d[1]], remap[d[0]]]),
			PackedVector2Array([d[2], d[3], d[3], d[2]]))
	for c in caps:
		add_face_raw(c[0], c[1])

	var m := remove_unused()
	var out := PackedInt32Array()
	for v in remap:
		out.append(m[remap[v]])
	return out


## Extrudes edges into new quads. Returns indices of the new vertices.
func extrude_edges(edges: Array[Vector2i]) -> PackedInt32Array:
	var dir := {}  # edge key -> [a, b, uv_a, uv_b] as it appears in a face
	for fi in faces.size():
		var f := faces[fi]
		var n := f.size()
		for i in n:
			dir[edge_key(f[i], f[(i + 1) % n])] = [f[i], f[(i + 1) % n], uvs[fi][i], uvs[fi][(i + 1) % n]]
	var remap := {}
	for e in edges:
		var d: Array = dir.get(e, [e.x, e.y, DEFAULT_UV, DEFAULT_UV])
		for v in [d[0], d[1]]:
			if not remap.has(v):
				remap[v] = verts.size()
				verts.append(verts[v])
		add_face_raw(PackedInt32Array([d[1], d[0], remap[d[0]], remap[d[1]]]),
			PackedVector2Array([d[3], d[2], d[2], d[3]]))
	return PackedInt32Array(remap.values())


## Duplicates the given faces as separate geometry. Returns the new vertex indices.
func duplicate_faces(face_ids: Array[int]) -> PackedInt32Array:
	var remap := {}
	for fi in face_ids:
		var f := faces[fi].duplicate()
		for j in f.size():
			var v := f[j]
			if not remap.has(v):
				remap[v] = verts.size()
				verts.append(verts[v])
			f[j] = remap[v]
		add_face_raw(f, uvs[fi].duplicate())
	return PackedInt32Array(remap.values())


## Appends another mesh. Returns the new vertex indices.
func append_mesh(other: EditMesh) -> PackedInt32Array:
	var off := verts.size()
	var out := PackedInt32Array()
	for i in other.verts.size():
		verts.append(other.verts[i])
		out.append(off + i)
	for fi in other.faces.size():
		var g := other.faces[fi].duplicate()
		for j in g.size():
			g[j] += off
		add_face_raw(g, other.uvs[fi].duplicate())
	return out


## Merges the vertices into one at `pos`. Returns the index of the merged vertex (-1 if gone).
func merge_verts(ids: Array, pos: Vector3) -> int:
	var keep: int = ids[0]
	verts[keep] = pos
	var group := {}
	for i in ids:
		group[i] = true
	var nf: Array[PackedInt32Array] = []
	var nu: Array[PackedVector2Array] = []
	for fi in faces.size():
		var f := faces[fi]
		var g := PackedInt32Array()
		var gu := PackedVector2Array()
		for k in f.size():
			var w: int = keep if group.has(f[k]) else f[k]
			if g.is_empty() or g[g.size() - 1] != w:
				g.append(w)
				gu.append(uvs[fi][k])
		while g.size() > 1 and g[0] == g[g.size() - 1]:
			g.remove_at(g.size() - 1)
			gu.remove_at(gu.size() - 1)
		if g.size() >= 3:
			nf.append(g)
			nu.append(gu)
	faces = nf
	uvs = nu
	var m := remove_unused()
	return m[keep]


# --- loop cut -------------------------------------------------------------------

## Ring of quads through `start` (edge key). Returns {"edges": [Vector2i(p, q)...],
## "faces": [face...], "closed": bool}; edges are oriented consistently so that
## all p lie on the same side of the ring. faces[i] lies between edges[i] and
## edges[i + 1] (for a closed ring the last face connects back to edges[0]).
func edge_ring(start: Vector2i) -> Dictionary:
	var edge_faces := {}
	for fi in faces.size():
		var f := faces[fi]
		for k in f.size():
			var key := edge_key(f[k], f[(k + 1) % f.size()])
			if not edge_faces.has(key):
				edge_faces[key] = []
			edge_faces[key].append(fi)
	if not edge_faces.has(start):
		return {}
	var walk := func(e: Vector2i, from_face: int, visited: Dictionary) -> Array:
		# returns [edges after e, faces crossed]
		var es := []
		var fs := []
		var cur := e
		var came := from_face
		while true:
			var nxt := -1
			for fi in edge_faces.get(edge_key(cur.x, cur.y), []):
				if fi != came and not visited.has(fi):
					nxt = fi
					break
			if nxt < 0 or faces[nxt].size() != 4:
				break
			visited[nxt] = true
			var f := faces[nxt]
			var k := 0
			for i in 4:
				if edge_key(f[i], f[(i + 1) % 4]) == edge_key(cur.x, cur.y):
					k = i
			var ne: Vector2i
			if f[k] == cur.x:
				ne = Vector2i(f[(k + 3) % 4], f[(k + 2) % 4])
			else:
				ne = Vector2i(f[(k + 2) % 4], f[(k + 3) % 4])
			fs.append(nxt)
			es.append(ne)
			cur = ne
			came = nxt
		return [es, fs]
	var visited := {}
	var adj: Array = edge_faces[start]
	var fwd: Array = walk.call(start, -1, visited)
	var edges := [start]
	var ring_faces := []
	edges.append_array(fwd[0])
	ring_faces.append_array(fwd[1])
	var closed := false
	if not fwd[0].is_empty() and edge_key(fwd[0][-1].x, fwd[0][-1].y) == edge_key(start.x, start.y):
		closed = true
		edges.pop_back()
		# make the loop's last edge orientation match the start
		return {"edges": edges, "faces": ring_faces, "closed": true}
	# walk the other way from the start edge
	var back: Array = walk.call(Vector2i(start.x, start.y), -1, visited)
	if not back[0].is_empty():
		var be: Array = back[0]
		var bf: Array = back[1]
		be.reverse()
		bf.reverse()
		edges = be + edges
		ring_faces = bf + ring_faces
	return {"edges": edges, "faces": ring_faces, "closed": closed}


## Cuts the ring: every ring face is split into len(ts) + 1 quads. ts are the
## cut positions (0..1) measured from p to q of each ring edge. UVs are
## interpolated. Returns the new vertex indices.
func loop_cut(ring: Dictionary, ts: Array) -> PackedInt32Array:
	var edges: Array = ring.edges
	var cut_verts := []  # per ring edge: new vertex ids ordered from p to q
	var new_ids := PackedInt32Array()
	for e in edges:
		var ids := []
		for t in ts:
			ids.append(verts.size())
			new_ids.append(verts.size())
			verts.append(verts[e.x].lerp(verts[e.y], t))
		cut_verts.append(ids)
	var n_e := edges.size()
	var drop := {}
	for i in ring.faces.size():
		var fi: int = ring.faces[i]
		var e0: Vector2i = edges[i]
		var j1: int = (i + 1) % n_e
		var e1: Vector2i = edges[j1]
		var f := faces[fi]
		var u := uvs[fi]
		var k := 0
		for c in 4:
			if edge_key(f[c], f[(c + 1) % 4]) == edge_key(e0.x, e0.y):
				k = c
		# face order: A = f[k] -> f[k+1] (edge e0), C side = f[k+3] -> f[k+2] (edge e1)
		var a_ids := [f[k]]
		var a_uv := [u[k]]
		var c_ids := [f[(k + 3) % 4]]
		var c_uv := [u[(k + 3) % 4]]
		var e0_fwd := f[k] == e0.x
		var e1_fwd := f[(k + 3) % 4] == e1.x
		var cv0: Array = cut_verts[i]
		var cv1: Array = cut_verts[j1]
		for m in ts.size():
			var idx0: int = m if e0_fwd else ts.size() - 1 - m
			var idx1: int = m if e1_fwd else ts.size() - 1 - m
			a_ids.append(cv0[idx0])
			c_ids.append(cv1[idx1])
			var t0: float = ts[idx0] if e0_fwd else 1.0 - ts[idx0]
			var t1: float = ts[idx1] if e1_fwd else 1.0 - ts[idx1]
			a_uv.append(u[k].lerp(u[(k + 1) % 4], t0))
			c_uv.append(u[(k + 3) % 4].lerp(u[(k + 2) % 4], t1))
		a_ids.append(f[(k + 1) % 4])
		a_uv.append(u[(k + 1) % 4])
		c_ids.append(f[(k + 2) % 4])
		c_uv.append(u[(k + 2) % 4])
		for s in a_ids.size() - 1:
			add_face_raw(PackedInt32Array([a_ids[s], a_ids[s + 1], c_ids[s + 1], c_ids[s]]),
				PackedVector2Array([a_uv[s], a_uv[s + 1], c_uv[s + 1], c_uv[s]]))
		drop[fi] = true
	var nf: Array[PackedInt32Array] = []
	var nu: Array[PackedVector2Array] = []
	for fi in faces.size():
		if not drop.has(fi):
			nf.append(faces[fi])
			nu.append(uvs[fi])
	faces = nf
	uvs = nu
	return new_ids


# --- knife ----------------------------------------------------------------------

## Knife cut. edge_hits: edge key -> Array of [t (from key.x), knife order];
## vert_hits: existing vertex -> knife order. New vertices are inserted on the
## hit edges (shared by both neighbouring faces); every face is then split by
## chords between consecutive knife hits on its boundary. UVs are interpolated.
## Returns the vertex ids lying on the cut.
## only_faces (optional): chords are cut in these faces only (others just get
## the new vertices on their edges). pair_by_floor: only hits with the same
## integer part of their order form a chord (independent cut pairs).
func knife_apply(edge_hits: Dictionary, vert_hits: Dictionary, only_faces := {}, pair_by_floor := false) -> PackedInt32Array:
	var on_edge := {}  # key -> Array of [t, vid, order] sorted by t
	var cut_ids := PackedInt32Array()
	for key in edge_hits:
		var list: Array = edge_hits[key].duplicate()
		list.sort_custom(func(a, b): return a[0] < b[0])
		var entries := []
		for h in list:
			var vid := verts.size()
			verts.append(verts[key.x].lerp(verts[key.y], h[0]))
			entries.append([h[0], vid, h[1]])
			cut_ids.append(vid)
		on_edge[key] = entries
	for v in vert_hits:
		cut_ids.append(v)
	var nf: Array[PackedInt32Array] = []
	var nu: Array[PackedVector2Array] = []
	for fi in faces.size():
		var f := faces[fi]
		var u := uvs[fi]
		var n := f.size()
		var poly := []
		var puv := []
		var cands := []  # [order, vertex id]
		for k in n:
			var a := f[k]
			var b := f[(k + 1) % n]
			poly.append(a)
			puv.append(u[k])
			if vert_hits.has(a):
				cands.append([vert_hits[a], a])
			var key := edge_key(a, b)
			if on_edge.has(key):
				var entries: Array = on_edge[key].duplicate()
				var fwd := a == key.x
				if not fwd:
					entries.reverse()
				for e in entries:
					var t: float = e[0] if fwd else 1.0 - e[0]
					poly.append(e[1])
					puv.append(u[k].lerp(u[(k + 1) % n], t))
					cands.append([e[2], e[1]])
		# split by chords between consecutive knife hits
		cands.sort_custom(func(a, b): return a[0] < b[0])
		var pieces := [[poly, puv]]
		if not only_faces.is_empty() and not only_faces.has(fi):
			cands = []
		var i := 0
		while i < cands.size() - 1:
			var va: int = cands[i][1]
			var vb: int = cands[i + 1][1]
			if pair_by_floor and floori(cands[i][0]) != floori(cands[i + 1][0]):
				i += 1
				continue
			var done := false
			for pi in pieces.size():
				var pp: Array = pieces[pi][0]
				var ia := pp.find(va)
				var ib := pp.find(vb)
				if ia < 0 or ib < 0 or va == vb:
					continue
				var gap := absi(ia - ib)
				if gap == 1 or gap == pp.size() - 1:
					continue  # already an edge
				var lo := mini(ia, ib)
				var hi := maxi(ia, ib)
				var pu: Array = pieces[pi][1]
				var p1 := pp.slice(lo, hi + 1)
				var u1 := pu.slice(lo, hi + 1)
				var p2 := pp.slice(hi) + pp.slice(0, lo + 1)
				var u2 := pu.slice(hi) + pu.slice(0, lo + 1)
				pieces[pi] = [p1, u1]
				pieces.append([p2, u2])
				done = true
				break
			i += 2 if done else 1
		for pc in pieces:
			if pc[0].size() >= 3:
				nf.append(PackedInt32Array(pc[0]))
				nu.append(PackedVector2Array(pc[1]))
	faces = nf
	uvs = nu
	return cut_ids


## Welds several vertex groups at once (each group -> one vertex at its
## average position). Degenerate faces are dropped. Returns how many vertices
## were removed.
func weld(groups: Array) -> int:
	var rep := {}
	for g in groups:
		if g.size() < 2:
			continue
		var c := Vector3.ZERO
		for v in g:
			c += verts[v]
		c /= g.size()
		var keep: int = g[0]
		verts[keep] = c
		for v in g:
			rep[v] = keep
	if rep.is_empty():
		return 0
	var before := verts.size()
	var nf: Array[PackedInt32Array] = []
	var nu: Array[PackedVector2Array] = []
	for fi in faces.size():
		var f := faces[fi]
		var g := PackedInt32Array()
		var gu := PackedVector2Array()
		for k in f.size():
			var w: int = rep.get(f[k], f[k])
			if g.is_empty() or g[g.size() - 1] != w:
				g.append(w)
				gu.append(uvs[fi][k])
		while g.size() > 1 and g[0] == g[g.size() - 1]:
			g.remove_at(g.size() - 1)
			gu.remove_at(gu.size() - 1)
		if g.size() >= 3:
			nf.append(g)
			nu.append(gu)
	faces = nf
	uvs = nu
	remove_unused()
	return before - verts.size()


## Groups of vertices closer than `threshold` to each other (only groups of 2+).
func coincident_groups(threshold: float) -> Array:
	var cell := maxf(threshold, 1e-6)
	var buckets := {}
	for i in verts.size():
		var k := Vector3i((verts[i] / cell).floor())
		if not buckets.has(k):
			buckets[k] = []
		buckets[k].append(i)
	var parent := []  # Array (reference) so the lambda sees updates
	parent.resize(verts.size())
	for i in verts.size():
		parent[i] = i
	var find := func(x: int) -> int:
		while parent[x] != x:
			x = parent[x]
		return x
	for i in verts.size():
		var k := Vector3i((verts[i] / cell).floor())
		for dx in [-1, 0, 1]:
			for dy in [-1, 0, 1]:
				for dz in [-1, 0, 1]:
					for j in buckets.get(k + Vector3i(dx, dy, dz), []):
						if j > i and verts[i].distance_to(verts[j]) <= threshold:
							var a: int = find.call(i)
							var b: int = find.call(j)
							if a != b:
								parent[b] = a
	var groups := {}
	for i in verts.size():
		var r: int = find.call(i)
		if not groups.has(r):
			groups[r] = []
		groups[r].append(i)
	var out := []
	for r in groups:
		if groups[r].size() > 1:
			out.append(groups[r])
	return out


## Creates a face from the given vertices (sorted around their centroid).
## Orientation follows neighbouring faces, otherwise faces the viewer.
## Corner UVs are taken from existing faces using the same vertex.
func add_face(ids: Array, view_point: Vector3, fallback_uv := DEFAULT_UV) -> bool:
	if ids.size() < 3:
		return false
	var c := Vector3.ZERO
	for i in ids:
		c += verts[i]
	c /= ids.size()
	var n := Vector3.ZERO
	for i in ids.size():
		for j in range(i + 1, ids.size()):
			var cr := (verts[ids[i]] - c).cross(verts[ids[j]] - c)
			if cr.length_squared() > n.length_squared():
				n = cr
	if n.length_squared() < 1e-12:
		return false
	n = n.normalized()
	if n.dot(view_point - c) < 0.0:
		n = -n
	var u := verts[ids[0]] - c
	u = (u - n * u.dot(n)).normalized()
	var w := n.cross(u)
	var items := []
	for i in ids:
		var d := verts[i] - c
		items.append([atan2(d.dot(w), d.dot(u)), i])
	items.sort_custom(func(a, b): return a[0] < b[0])
	var face := PackedInt32Array()
	for it in items:
		face.append(it[1])

	# consistency with neighbours: an existing face must use our edges in the opposite direction
	var existing := {}
	var vert_uv := {}
	for fi in faces.size():
		var f := faces[fi]
		var fn := f.size()
		for i in fn:
			existing[Vector2i(f[i], f[(i + 1) % fn])] = true
			vert_uv[f[i]] = uvs[fi][i]
	var same := 0
	var opposite := 0
	for i in face.size():
		var a := face[i]
		var b := face[(i + 1) % face.size()]
		if existing.has(Vector2i(a, b)):
			same += 1
		elif existing.has(Vector2i(b, a)):
			opposite += 1
	if same > opposite:
		face.reverse()
	var fu := PackedVector2Array()
	for v in face:
		fu.append(vert_uv.get(v, fallback_uv))
	add_face_raw(face, fu)
	return true
