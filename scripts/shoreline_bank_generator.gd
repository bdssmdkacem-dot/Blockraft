extends RefCounted
## Deterministic connected-shoreline bank tessellator.
## Input edges are global XZ Bezier polylines with a landward direction.
## Geometry is built in global space first, then clipped to each chunk rectangle.

const JOIN_EPSILON := 0.0001
const VERTEX_QUANTIZATION := 100000.0
const AREA_EPSILON_SQUARED := 0.00000000000001

static func _point_key(point: Vector2) -> Vector2i:
	return Vector2i(roundi(point.x * VERTEX_QUANTIZATION), roundi(point.y * VERTEX_QUANTIZATION))

static func _append_unique(target: PackedVector2Array, point: Vector2) -> void:
	if target.is_empty() or target[target.size() - 1].distance_to(point) > JOIN_EPSILON:
		target.append(point)

static func _build_connected_paths(edges: Array) -> Array:
	var unused: Array = []
	for edge_variant in edges:
		if not edge_variant is Dictionary:
			continue
		var edge: Dictionary = edge_variant
		var points: PackedVector2Array = edge.get("points", PackedVector2Array())
		var landward: Vector2 = edge.get("landward", Vector2.ZERO)
		if points.size() < 2 or landward.length_squared() < 0.0001:
			continue
		var clean := PackedVector2Array()
		for point in points:
			_append_unique(clean, point)
		if clean.size() >= 2:
			unused.append({"points": clean, "landward": landward.normalized()})
	var paths: Array = []
	while not unused.is_empty():
		var seed: Dictionary = unused.pop_front()
		var path_points: PackedVector2Array = seed.points.duplicate()
		var path_hints: Array[Vector2] = []
		for _point in path_points:
			path_hints.append(seed.landward)
		var extended := true
		while extended and not unused.is_empty():
			extended = false
			for edge_index in range(unused.size()):
				var candidate: Dictionary = unused[edge_index]
				var candidate_points: PackedVector2Array = candidate.points
				var first := candidate_points[0]
				var last := candidate_points[candidate_points.size() - 1]
				var hint: Vector2 = candidate.landward
				if path_points[path_points.size() - 1].distance_to(first) <= JOIN_EPSILON:
					path_hints[path_hints.size() - 1] = (path_hints[path_hints.size() - 1] + hint).normalized()
					for point_index in range(1, candidate_points.size()):
						path_points.append(candidate_points[point_index])
						path_hints.append(hint)
				elif path_points[path_points.size() - 1].distance_to(last) <= JOIN_EPSILON:
					path_hints[path_hints.size() - 1] = (path_hints[path_hints.size() - 1] + hint).normalized()
					for point_index in range(candidate_points.size() - 2, -1, -1):
						path_points.append(candidate_points[point_index])
						path_hints.append(hint)
				elif path_points[0].distance_to(last) <= JOIN_EPSILON:
					path_hints[0] = (path_hints[0] + hint).normalized()
					for point_index in range(candidate_points.size() - 2, -1, -1):
						path_points.insert(0, candidate_points[point_index])
						path_hints.insert(0, hint)
				elif path_points[0].distance_to(first) <= JOIN_EPSILON:
					path_hints[0] = (path_hints[0] + hint).normalized()
					for point_index in range(1, candidate_points.size()):
						path_points.insert(0, candidate_points[point_index])
						path_hints.insert(0, hint)
				else:
					continue
				unused.remove_at(edge_index)
				extended = true
				break
		paths.append({"points": path_points, "hints": path_hints})
	return paths

static func _joined_landward(hints: Array[Vector2], index: int, closed: bool) -> Vector2:
	var count := hints.size()
	var current: Vector2 = hints[index]
	var previous: Vector2 = hints[(index - 1 + count) % count] if closed or index > 0 else current
	var next: Vector2 = hints[(index + 1) % count] if closed or index < count - 1 else current
	var average := previous + current + next
	if average.length_squared() < 0.0001:
		average = current
	return average.normalized()

static func _clip_plane(polygon: Array[Vector4], axis: int, boundary: float, keep_greater: bool) -> Array[Vector4]:
	var output: Array[Vector4] = []
	if polygon.is_empty():
		return output
	var previous: Vector4 = polygon[polygon.size() - 1]
	var previous_value := previous.x if axis == 0 else previous.z
	var previous_inside := previous_value >= boundary if keep_greater else previous_value <= boundary
	for current in polygon:
		var current_value := current.x if axis == 0 else current.z
		var current_inside := current_value >= boundary if keep_greater else current_value <= boundary
		if current_inside != previous_inside:
			var denominator := current_value - previous_value
			if absf(denominator) > 0.0000001:
				var amount := clampf((boundary - previous_value) / denominator, 0.0, 1.0)
				output.append(previous.lerp(current, amount))
		if current_inside:
			output.append(current)
		previous = current
		previous_value = current_value
		previous_inside = current_inside
	var cleaned: Array[Vector4] = []
	for point in output:
		if cleaned.is_empty() or Vector2(point.x, point.z).distance_to(Vector2(cleaned[cleaned.size() - 1].x, cleaned[cleaned.size() - 1].z)) > 0.000001:
			cleaned.append(point)
	if cleaned.size() > 2 and Vector2(cleaned[0].x, cleaned[0].z).distance_to(Vector2(cleaned[cleaned.size() - 1].x, cleaned[cleaned.size() - 1].z)) <= 0.000001:
		cleaned.pop_back()
	# Clipping a triangle against successive chunk planes can leave collinear
	# vertices on a boundary. Remove them before fan triangulation so the mesh
	# never emits zero-area faces to either rendering or collision.
	var removed_collinear := true
	while removed_collinear and cleaned.size() >= 3:
		removed_collinear = false
		for point_index in range(cleaned.size()):
			var previous_sample: Vector4 = cleaned[(point_index - 1 + cleaned.size()) % cleaned.size()]
			var current: Vector4 = cleaned[point_index]
			var next: Vector4 = cleaned[(point_index + 1) % cleaned.size()]
			var edge_a := Vector2(current.x - previous_sample.x, current.z - previous_sample.z)
			var edge_b := Vector2(next.x - current.x, next.z - current.z)
			# Keep genuine near-collinear shoreline vertices. A broad 1e-5 cross-product
			# cutoff removed different seam points on opposite clip directions.
			if absf(edge_a.cross(edge_b)) <= 0.0000000001 and edge_a.dot(edge_b) >= -0.0000000001:
				cleaned.remove_at(point_index)
				removed_collinear = true
				break
	return cleaned

static func _clip_triangle_to_chunk(a: Vector4, b: Vector4, c: Vector4, min_x: float, max_x: float, min_z: float, max_z: float) -> Array[Vector4]:
	var polygon: Array[Vector4] = [a, b, c]
	polygon = _clip_plane(polygon, 0, min_x, true)
	polygon = _clip_plane(polygon, 0, max_x, false)
	polygon = _clip_plane(polygon, 1, min_z, true)
	polygon = _clip_plane(polygon, 1, max_z, false)
	return polygon

static func _resample_path(points: PackedVector2Array, hints: Array[Vector2]) -> Dictionary:
	# Keep every second globally shared water-edge sample. The Bezier source
	# remains unchanged; this only reduces bank tessellation while bounding
	# the maximum deviation from the rendered water contour.
	var sampled_points := PackedVector2Array()
	var sampled_hints: Array[Vector2] = []
	for point_index in range(0, points.size(), 2):
		sampled_points.append(points[point_index])
		sampled_hints.append(hints[point_index])
	if sampled_points.is_empty() or sampled_points[sampled_points.size() - 1].distance_to(points[points.size() - 1]) > JOIN_EPSILON:
		sampled_points.append(points[points.size() - 1])
		sampled_hints.append(hints[hints.size() - 1])
	var maximum_error := 0.0
	for point_index in range(1, points.size() - 1, 2):
		var a: Vector2 = points[point_index - 1]
		var b: Vector2 = points[mini(point_index + 1, points.size() - 1)]
		var segment := b - a
		var amount := clampf((points[point_index] - a).dot(segment) / maxf(segment.length_squared(), 0.0000000001), 0.0, 1.0)
		var closest := a + segment * amount
		maximum_error = maxf(maximum_error, points[point_index].distance_to(closest))
	return {
		"points": sampled_points,
		"hints": sampled_hints,
		"maximum_error": maximum_error
	}

static func build_paths(edges: Array) -> Array:
	return _build_connected_paths(edges)

static func build_chunk(edges: Array, chunk_origin: Vector2i, chunk_size: int, bank_width: float, cross_segments: int, terrain_height: Callable, color_at: Callable) -> Dictionary:
	return build_chunk_from_paths(_build_connected_paths(edges), edges.size(), chunk_origin, chunk_size, bank_width, cross_segments, terrain_height, color_at)

static func build_chunk_from_paths(paths: Array, source_edge_count: int, chunk_origin: Vector2i, chunk_size: int, bank_width: float, cross_segments: int, terrain_height: Callable, color_at: Callable) -> Dictionary:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var vertex_distances := PackedFloat32Array()
	var indices := PackedInt32Array()
	var vertex_lookup: Dictionary = {}
	var footprint_area := 0.0
	var discarded_slivers := 0
	var rejected_samples: Array[String] = []
	var generated_quads := 0
	var joined_paths := 0
	var maximum_shoreline_simplification_error := 0.0
	var min_x := float(chunk_origin.x)
	var max_x := float(chunk_origin.x + chunk_size)
	var min_z := float(chunk_origin.y)
	var max_z := float(chunk_origin.y + chunk_size)
	for path_variant in paths:
		var path: Dictionary = path_variant
		var source_points: PackedVector2Array = path.points
		var source_hints: Array[Vector2] = path.hints
		if source_points.size() < 2:
			continue
		var resampled: Dictionary = _resample_path(source_points, source_hints)
		var points: PackedVector2Array = resampled.points
		var hints: Array[Vector2] = resampled.hints
		maximum_shoreline_simplification_error = maxf(maximum_shoreline_simplification_error, float(resampled.maximum_error))
		if points.size() < 2:
			continue
		joined_paths += 1
		var closed := points[0].distance_to(points[points.size() - 1]) <= JOIN_EPSILON
		var sections: Array = []
		for point_index in range(points.size()):
			var shoreline: Vector2 = points[point_index]
			var landward := _joined_landward(hints, point_index, closed)
			var previous_point: Vector2 = points[(point_index - 1 + points.size()) % points.size()] if closed or point_index > 0 else points[point_index]
			var next_point: Vector2 = points[(point_index + 1) % points.size()] if closed or point_index < points.size() - 1 else points[point_index]
			var tangent := (next_point - previous_point).normalized()
			if tangent.length_squared() < 0.0001:
				tangent = (next_point - shoreline).normalized()
			if tangent.length_squared() < 0.0001:
				continue
			# Derive the offset from the actual connected curve tangent, not the
			# source cell's cardinal edge. The averaged landward hint chooses the
			# correct side; the miter denominator preserves constant bank width.
			var side := Vector2(-tangent.y, tangent.x)
			if side.dot(landward) < 0.0:
				side = -side
			var denominator := maxf(absf(side.dot(landward)), 0.35)
			var miter := side / denominator
			if miter.length() > 2.5:
				miter = miter.normalized() * 2.5
			sections.append({"shore": shoreline, "offset": miter})
		for section_index in range(sections.size() - 1):
			var first: Dictionary = sections[section_index]
			var second: Dictionary = sections[section_index + 1]
			var first_shore: Vector2 = first.shore
			var second_shore: Vector2 = second.shore
			var first_offset: Vector2 = first.offset
			var second_offset: Vector2 = second.offset
			var segment_min := Vector2(minf(first_shore.x, second_shore.x), minf(first_shore.y, second_shore.y))
			var segment_max := Vector2(maxf(first_shore.x, second_shore.x), maxf(first_shore.y, second_shore.y))
			segment_min.x = minf(segment_min.x, minf((first_shore + first_offset * bank_width).x, (second_shore + second_offset * bank_width).x))
			segment_min.y = minf(segment_min.y, minf((first_shore + first_offset * bank_width).y, (second_shore + second_offset * bank_width).y))
			segment_max.x = maxf(segment_max.x, maxf((first_shore + first_offset * bank_width).x, (second_shore + second_offset * bank_width).x))
			segment_max.y = maxf(segment_max.y, maxf((first_shore + first_offset * bank_width).y, (second_shore + second_offset * bank_width).y))
			if segment_max.x < min_x or segment_min.x > max_x or segment_max.y < min_z or segment_min.y > max_z:
				continue
			var row_a: Array[Vector4] = []
			var row_b: Array[Vector4] = []
			for cross_index in range(cross_segments + 1):
				var fraction := float(cross_index) / float(cross_segments)
				# Concentrate the first cross-section sample inside the wet
				# transition band; spread the remaining samples across sand/grass.
				if cross_segments >= 3 and cross_index == 1:
					fraction = 0.125
				elif cross_segments >= 3 and cross_index >= 2:
					fraction = lerpf(0.30, 1.0, float(cross_index - 2) / float(cross_segments - 2))
				var distance := bank_width * fraction
				var point_a := first_shore + first_offset * distance
				var point_b := second_shore + second_offset * distance
				var wet_edge_width := 0.08
				var blend_limit := maxf(minf(0.40, bank_width), wet_edge_width + 0.0001)
				var blend_t := clampf((distance - wet_edge_width) / (blend_limit - wet_edge_width), 0.0, 1.0)
				# Keep the wet strip level with the water plane; raise the surface
				# only across the sand/grass transition, reaching terrain at the rim.
				var blend := blend_t * blend_t * blend_t * (blend_t * (blend_t * 6.0 - 15.0) + 10.0)
				var height_a := lerpf(3.0, float(terrain_height.call(point_a.x, point_a.y)) + 0.012, blend)
				var height_b := lerpf(3.0, float(terrain_height.call(point_b.x, point_b.y)) + 0.012, blend)
				row_a.append(Vector4(point_a.x, height_a, point_a.y, distance))
				row_b.append(Vector4(point_b.x, height_b, point_b.y, distance))
			for cross_index in range(cross_segments):
				var a: Vector4 = row_a[cross_index]
				var b: Vector4 = row_b[cross_index]
				var c: Vector4 = row_b[cross_index + 1]
				var d: Vector4 = row_a[cross_index + 1]
				var triangles: Array = [[a, b, c], [a, c, d]]
				for triangle in triangles:
					var clipped := _clip_triangle_to_chunk(triangle[0], triangle[1], triangle[2], min_x, max_x, min_z, max_z)
					if clipped.size() < 3:
						continue
					# Clipping the same global triangle from opposite chunk sides can
					# rotate the polygon's first vertex. Canonicalize the fan root so
					# both chunks emit identical subdivisions along their shared edge.
					var canonical_start := 0
					for candidate_index in range(1, clipped.size()):
						var candidate: Vector4 = clipped[candidate_index]
						var current: Vector4 = clipped[canonical_start]
						var candidate_key := Vector3i(roundi(candidate.x * VERTEX_QUANTIZATION), roundi(candidate.z * VERTEX_QUANTIZATION), roundi(candidate.y * VERTEX_QUANTIZATION))
						var current_key := Vector3i(roundi(current.x * VERTEX_QUANTIZATION), roundi(current.z * VERTEX_QUANTIZATION), roundi(current.y * VERTEX_QUANTIZATION))
						if candidate_key.x < current_key.x or (candidate_key.x == current_key.x and candidate_key.y < current_key.y) or (candidate_key.x == current_key.x and candidate_key.y == current_key.y and candidate_key.z < current_key.z):
							canonical_start = candidate_index
					var ordered_clipped: Array[Vector4] = []
					for order_index in range(clipped.size()):
						ordered_clipped.append(clipped[(canonical_start + order_index) % clipped.size()])
					var polygon_indices := PackedInt32Array()
					for sample in ordered_clipped:
						var position := Vector3(sample.x, sample.y, sample.z)
						var key := Vector3i(roundi(position.x * VERTEX_QUANTIZATION), roundi(position.y * VERTEX_QUANTIZATION), roundi(position.z * VERTEX_QUANTIZATION))
						if not vertex_lookup.has(key):
							vertex_lookup[key] = vertices.size()
							vertices.append(position)
							normals.append(Vector3.UP)
							colors.append(color_at.call(sample.w, bank_width))
							vertex_distances.append(sample.w)
						var resolved_index: int = int(vertex_lookup[key])
						if polygon_indices.is_empty() or polygon_indices[polygon_indices.size() - 1] != resolved_index:
							polygon_indices.append(resolved_index)
					if polygon_indices.size() > 2 and polygon_indices[0] == polygon_indices[polygon_indices.size() - 1]:
						polygon_indices.remove_at(polygon_indices.size() - 1)
					if polygon_indices.size() < 3:
						continue
					# Ear-clip the convex clipped polygon. A fixed fan can create
					# extra diagonals lying on the chunk boundary when its root happens
					# to be on that boundary; the opposite chunk then gets a different
					# seam subdivision. Ear clipping preserves polygon boundary edges.
					var remaining := polygon_indices.duplicate()
					while remaining.size() > 3:
						var best_ear := -1
						var best_area := 0.0
						var best_normal := Vector3.ZERO
						for ear_index in range(remaining.size()):
							var prev_index: int = remaining[(ear_index - 1 + remaining.size()) % remaining.size()]
							var current_index: int = remaining[ear_index]
							var next_index: int = remaining[(ear_index + 1) % remaining.size()]
							var ear_normal := (vertices[current_index] - vertices[prev_index]).cross(vertices[next_index] - vertices[prev_index])
							var ear_area := absf(ear_normal.y)
							if ear_area > best_area:
								best_area = ear_area
								best_ear = ear_index
								best_normal = ear_normal
						if best_ear < 0 or best_area * best_area < AREA_EPSILON_SQUARED:
							discarded_slivers += 1
							if rejected_samples.size() < 8:
								rejected_samples.append("unable to find nondegenerate ear polygon=%s" % str(remaining))
							break
						var prev_index: int = remaining[(best_ear - 1 + remaining.size()) % remaining.size()]
						var current_index: int = remaining[best_ear]
						var next_index: int = remaining[(best_ear + 1) % remaining.size()]
						var ia := prev_index
						var ib := current_index
						var ic := next_index
						var normal := best_normal
						if normal.y > 0.0:
							var swap_index := ib
							ib = ic
							ic = swap_index
						indices.append_array(PackedInt32Array([ia, ib, ic]))
						footprint_area += absf(normal.y) * 0.5
						remaining.remove_at(best_ear)
					if remaining.size() == 3:
						var ia: int = remaining[0]
						var ib: int = remaining[1]
						var ic: int = remaining[2]
						var normal := (vertices[ib] - vertices[ia]).cross(vertices[ic] - vertices[ia])
						if normal.length_squared() < AREA_EPSILON_SQUARED:
							discarded_slivers += 1
							if rejected_samples.size() < 8:
								rejected_samples.append("a=%s b=%s c=%s normal=%s" % [str(vertices[ia]), str(vertices[ib]), str(vertices[ic]), str(normal)])
						else:
							if normal.y > 0.0:
								var swap_index := ib
								ib = ic
								ic = swap_index
							indices.append_array(PackedInt32Array([ia, ib, ic]))
							footprint_area += absf(normal.y) * 0.5
					generated_quads += 1
	return {
		"vertices": vertices,
		"normals": normals,
		"colors": colors,
		"vertex_distances": vertex_distances,
		"indices": indices,
		"footprint_area": footprint_area,
		"surface_area_xz": footprint_area,
		"rejected_triangle_count": discarded_slivers,
		"discarded_sliver_count": discarded_slivers,
		"rejected_triangle_samples": rejected_samples,
		"generated_quads": generated_quads,
		"shoreline_simplification_error": maximum_shoreline_simplification_error,
		"connected_path_count": joined_paths,
		"source_edge_count": source_edge_count,
		"valid": indices.size() % 3 == 0 and discarded_slivers == 0
	}
