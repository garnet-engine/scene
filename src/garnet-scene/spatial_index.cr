class Garnet::Scene
  # Uniform 2D spatial hash grid for fast broadphase, radius, AABB, and
  # nearest-neighbor queries.
  #
  # Once populated or updated for a frame, all query methods (`#query_aabb`,
  # `#query_radius`, `#nearest`) are strictly read-only and allocate no shared
  # mutable state, so any number of fibers or worker threads can query the grid
  # concurrently with zero locks.
  class SpatialHash2D(T)
    record Entry(U), item : U, min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32 do
      def center_x : Float32
        (min_x + max_x) * 0.5_f32
      end

      def center_y : Float32
        (min_y + max_y) * 0.5_f32
      end

      def overlaps?(qmin_x : Float32, qmin_y : Float32, qmax_x : Float32, qmax_y : Float32) : Bool
        max_x >= qmin_x && min_x <= qmax_x && max_y >= qmin_y && min_y <= qmax_y
      end

      def distance_squared_to(px : Float32, py : Float32) : Float32
        dx = if px < min_x
               min_x - px
             elsif px > max_x
               px - max_x
             else
               0_f32
             end
        dy = if py < min_y
               min_y - py
             elsif py > max_y
               py - max_y
             else
               0_f32
             end
        dx * dx + dy * dy
      end
    end

    getter cell_size : Float32
    @inv_cell : Float32
    @entries = Hash(T, Entry(T)).new
    @cells = Hash(Int64, Array(Entry(T))).new

    def initialize(@cell_size : Float32 = 64_f32)
      raise ArgumentError.new("SpatialHash2D cell_size must be positive, got #{@cell_size}") unless @cell_size > 0_f32
      @inv_cell = 1_f32 / @cell_size
    end

    def size : Int32
      @entries.size
    end

    def empty? : Bool
      @entries.empty?
    end

    # Inserts or replaces *item* with the given 2D bounding box.
    def insert(item : T, min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32) : Nil
      remove(item) if @entries.has_key?(item)
      lo_x, hi_x = min_x <= max_x ? {min_x, max_x} : {max_x, min_x}
      lo_y, hi_y = min_y <= max_y ? {min_y, max_y} : {max_y, min_y}
      entry = Entry(T).new(item, lo_x, lo_y, hi_x, hi_y)
      @entries[item] = entry
      each_cell_key(lo_x, lo_y, hi_x, hi_y) do |key|
        bucket = (@cells[key] ||= [] of Entry(T))
        bucket << entry
      end
    end

    # Inserts or replaces *item* centered at `(x, y)` with optional *radius*.
    def insert_point(item : T, x : Float32, y : Float32, radius : Float32 = 0_f32) : Nil
      r = radius < 0_f32 ? 0_f32 : radius
      insert(item, x - r, y - r, x + r, y + r)
    end

    # Removes *item* from the spatial hash. Returns `true` if present.
    def remove(item : T) : Bool
      entry = @entries.delete(item) || return false
      each_cell_key(entry.min_x, entry.min_y, entry.max_x, entry.max_y) do |key|
        if bucket = @cells[key]?
          bucket.reject! { |existing| existing.item == item }
          @cells.delete(key) if bucket.empty?
        end
      end
      true
    end

    # Removes all items and cells.
    def clear : Nil
      @entries.clear
      @cells.clear
    end

    # Yields every unique item whose AABB overlaps `[min_x..max_x] x [min_y..max_y]`.
    # Thread-safe for concurrent readers.
    def query_aabb(min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32, & : T ->) : Nil
      lo_x, hi_x = min_x <= max_x ? {min_x, max_x} : {max_x, min_x}
      lo_y, hi_y = min_y <= max_y ? {min_y, max_y} : {max_y, min_y}
      seen = Set(T).new
      each_cell_key(lo_x, lo_y, hi_x, hi_y) do |key|
        next unless bucket = @cells[key]?
        bucket.each do |entry|
          next unless entry.overlaps?(lo_x, lo_y, hi_x, hi_y)
          yield entry.item if seen.add?(entry.item)
        end
      end
    end

    # Returns all unique items overlapping `[min_x..max_x] x [min_y..max_y]`.
    def query_aabb(min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32) : Array(T)
      result = [] of T
      query_aabb(min_x, min_y, max_x, max_y) { |item| result << item }
      result
    end

    # Yields every unique item whose AABB is within *radius* of `(cx, cy)`.
    # Thread-safe for concurrent readers.
    def query_radius(cx : Float32, cy : Float32, radius : Float32, & : T ->) : Nil
      return if radius < 0_f32
      r2 = radius * radius
      seen = Set(T).new
      each_cell_key(cx - radius, cy - radius, cx + radius, cy + radius) do |key|
        next unless bucket = @cells[key]?
        bucket.each do |entry|
          next unless entry.distance_squared_to(cx, cy) <= r2
          yield entry.item if seen.add?(entry.item)
        end
      end
    end

    # Returns all unique items within *radius* of `(cx, cy)`.
    def query_radius(cx : Float32, cy : Float32, radius : Float32) : Array(T)
      result = [] of T
      query_radius(cx, cy, radius) { |item| result << item }
      result
    end

    # Returns `{item, distance}` for the closest item within *max_radius* of
    # `(x, y)`, or `nil` if none is found. Thread-safe for concurrent readers.
    def nearest(x : Float32, y : Float32, max_radius : Float32) : {T, Float32}?
      return if max_radius < 0_f32
      best_dist2 = max_radius * max_radius
      best_item = nil.as(T?)
      found = false
      each_cell_key(x - max_radius, y - max_radius, x + max_radius, y + max_radius) do |key|
        next unless bucket = @cells[key]?
        bucket.each do |entry|
          d2 = entry.distance_squared_to(x, y)
          if d2 <= best_dist2
            best_dist2 = d2
            best_item = entry.item
            found = true
          end
        end
      end
      return unless found
      {best_item.as(T), ::Math.sqrt(best_dist2).to_f32}
    end

    private def cell_coord(value : Float32) : Int32
      (value * @inv_cell).floor.to_i32
    end

    private def cell_key(cx : Int32, cy : Int32) : Int64
      (cx.to_i64 << 32) | (cy.to_u32!.to_i64)
    end

    private def each_cell_key(min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32, &) : Nil
      cx0 = cell_coord(min_x)
      cx1 = cell_coord(max_x)
      cy0 = cell_coord(min_y)
      cy1 = cell_coord(max_y)
      cx = cx0
      while cx <= cx1
        cy = cy0
        while cy <= cy1
          yield cell_key(cx, cy)
          cy += 1
        end
        cx += 1
      end
    end
  end

  # Immutable, flat array-backed 3D Bounding Volume Hierarchy (BVH) for fast
  # AABB, sphere, and raycast spatial queries.
  #
  # Because a built `Bvh3D(T)` is completely immutable, any number of threads
  # or fibers can run `#query_bounds`, `#query_sphere`, and `#raycast`
  # concurrently with **zero locks** — and new builds can be published wait-free
  # through `Garnet::SnapshotCell(Bvh3D(T))`.
  class Bvh3D(T)
    record Entry(U), item : U, min : Garnet::Math::Vec3, max : Garnet::Math::Vec3 do
      def centroid : Garnet::Math::Vec3
        Garnet::Math::Vec3.new(
          (min.x + max.x) * 0.5_f32,
          (min.y + max.y) * 0.5_f32,
          (min.z + max.z) * 0.5_f32
        )
      end
    end

    record RayHit(U), item : U, distance : Float32, point : Garnet::Math::Vec3

    private struct Node
      getter min : Garnet::Math::Vec3
      getter max : Garnet::Math::Vec3
      # For internal nodes: `left` = left child node index, `right` = right child node index, `count` = 0.
      # For leaf nodes: `left` = first entry index in `@entries`, `count` > 0.
      getter left : Int32
      getter right : Int32
      getter count : Int32

      def initialize(@min, @max, @left, @right, @count)
      end

      def leaf? : Bool
        @count > 0
      end
    end

    LEAF_SIZE = 4

    @nodes : Array(Node)
    @entries : Array(Entry(T))

    # Builds an immutable 3D BVH over *entries*.
    def self.build(entries : Enumerable(Entry(T))) : self
      new(entries.to_a)
    end

    def initialize(entries : Array(Entry(T)) = [] of Entry(T))
      @entries = entries.dup
      @nodes = [] of Node
      build_node(0, @entries.size) unless @entries.empty?
    end

    def size : Int32
      @entries.size
    end

    def empty? : Bool
      @entries.empty?
    end

    # Yields every item whose AABB overlaps `[min..max]`. Lock-free for readers.
    def query_bounds(min : Garnet::Math::Vec3, max : Garnet::Math::Vec3, & : T ->) : Nil
      return if @nodes.empty?
      stack = [0]
      while idx = stack.pop?
        node = @nodes.unsafe_fetch(idx)
        next unless aabb_overlaps?(node.min, node.max, min, max)
        if node.leaf?
          visit_leaf_bounds(node, min, max) { |item| yield item }
        else
          stack << node.right
          stack << node.left
        end
      end
    end

    # Returns all items whose AABB overlaps `[min..max]`.
    def query_bounds(min : Garnet::Math::Vec3, max : Garnet::Math::Vec3) : Array(T)
      result = [] of T
      query_bounds(min, max) { |item| result << item }
      result
    end

    # Yields every item whose AABB intersects the sphere `(center, radius)`.
    # Lock-free for readers.
    def query_sphere(center : Garnet::Math::Vec3, radius : Float32, & : T ->) : Nil
      return if @nodes.empty? || radius < 0_f32
      r2 = radius * radius
      stack = [0]
      while idx = stack.pop?
        node = @nodes.unsafe_fetch(idx)
        next unless aabb_dist_sq(node.min, node.max, center) <= r2
        if node.leaf?
          visit_leaf_sphere(node, center, r2) { |item| yield item }
        else
          stack << node.right
          stack << node.left
        end
      end
    end

    # Returns all items intersecting the sphere `(center, radius)`.
    def query_sphere(center : Garnet::Math::Vec3, radius : Float32) : Array(T)
      result = [] of T
      query_sphere(center, radius) { |item| result << item }
      result
    end

    # Yields every item whose bounding box intersects the view-projection
    # frustum *projection*. Lock-free and zero-allocation for concurrent readers.
    def query_frustum(projection : Garnet::Math::Mat4, &) : Nil
      return if @nodes.empty?
      stack = StaticArray(Int32, 64).new(0)
      sp = 1
      while sp > 0
        sp -= 1
        node = @nodes.unsafe_fetch(stack[sp])
        next unless Garnet::Math::Bounds3D.new(node.min, node.max).intersects_clip?(projection)
        if node.leaf?
          visit_leaf_frustum(node, projection) { |item| yield item }
        elsif sp + 2 <= 64
          stack[sp] = node.right
          stack[sp + 1] = node.left
          sp += 2
        end
      end
    end

    # Returns all items whose bounding box intersects *projection*.
    def query_frustum(projection : Garnet::Math::Mat4) : Array(T)
      result = [] of T
      query_frustum(projection) { |item| result << item }
      result
    end

    # Casts a ray from *origin* along *direction* (normalized internally) up to
    # *max_distance* and returns the closest `RayHit(T)`, or `nil`.
    # Lock-free for concurrent readers.
    def raycast(origin : Garnet::Math::Vec3, direction : Garnet::Math::Vec3, max_distance : Float32 = Float32::INFINITY) : RayHit(T)?
      return if @nodes.empty? || max_distance < 0_f32
      dir = normalize_dir(direction) || return
      inv_dir = Garnet::Math::Vec3.new(safe_inv(dir.x), safe_inv(dir.y), safe_inv(dir.z))

      best_t = max_distance
      best_item = nil.as(T?)
      found = false

      stack = [0]
      while idx = stack.pop?
        node = @nodes.unsafe_fetch(idx)
        node_t = ray_aabb_t(origin, inv_dir, node.min, node.max, best_t)
        next unless node_t
        if node.leaf?
          best_t, best_item, found = test_leaf_ray(node, origin, inv_dir, best_t, best_item, found)
        else
          push_ordered_children(stack, node, origin, inv_dir, best_t)
        end
      end

      return unless found
      hit_point = Garnet::Math::Vec3.new(
        origin.x + dir.x * best_t,
        origin.y + dir.y * best_t,
        origin.z + dir.z * best_t
      )
      RayHit(T).new(best_item.as(T), best_t, hit_point)
    end

    # Casts a ray and returns all hit items sorted by hit distance ascending.
    def raycast_all(origin : Garnet::Math::Vec3, direction : Garnet::Math::Vec3, max_distance : Float32 = Float32::INFINITY) : Array(RayHit(T))
      hits = [] of RayHit(T)
      return hits if @nodes.empty? || max_distance < 0_f32
      dir = normalize_dir(direction) || return hits
      inv_dir = Garnet::Math::Vec3.new(safe_inv(dir.x), safe_inv(dir.y), safe_inv(dir.z))

      stack = [0]
      while idx = stack.pop?
        node = @nodes.unsafe_fetch(idx)
        next unless ray_aabb_t(origin, inv_dir, node.min, node.max, max_distance)
        if node.leaf?
          collect_leaf_hits(node, origin, dir, inv_dir, max_distance, hits)
        else
          stack << node.right
          stack << node.left
        end
      end
      hits.sort_by!(&.distance)
      hits
    end

    private def build_node(start : Int32, finish : Int32) : Int32
      bmin, bmax = compute_bounds(start, finish)
      count = finish - start
      node_index = @nodes.size
      if count <= LEAF_SIZE
        @nodes << Node.new(bmin, bmax, start, 0, count)
        return node_index
      end

      axis = longest_axis(bmin, bmax)
      mid = partition_entries(start, finish, axis)
      @nodes << Node.new(bmin, bmax, 0, 0, 0) # placeholder
      left_idx = build_node(start, mid)
      right_idx = build_node(mid, finish)
      @nodes[node_index] = Node.new(bmin, bmax, left_idx, right_idx, 0)
      node_index
    end

    private def compute_bounds(start : Int32, finish : Int32) : {Garnet::Math::Vec3, Garnet::Math::Vec3}
      first = @entries[start]
      min_x, min_y, min_z = first.min.x, first.min.y, first.min.z
      max_x, max_y, max_z = first.max.x, first.max.y, first.max.z
      i = start + 1
      while i < finish
        entry = @entries[i]
        min_x = entry.min.x if entry.min.x < min_x
        min_y = entry.min.y if entry.min.y < min_y
        min_z = entry.min.z if entry.min.z < min_z
        max_x = entry.max.x if entry.max.x > max_x
        max_y = entry.max.y if entry.max.y > max_y
        max_z = entry.max.z if entry.max.z > max_z
        i += 1
      end
      {Garnet::Math::Vec3.new(min_x, min_y, min_z), Garnet::Math::Vec3.new(max_x, max_y, max_z)}
    end

    private def longest_axis(bmin : Garnet::Math::Vec3, bmax : Garnet::Math::Vec3) : Int32
      ex = bmax.x - bmin.x
      ey = bmax.y - bmin.y
      ez = bmax.z - bmin.z
      if ex >= ey && ex >= ez
        0
      elsif ey >= ez
        1
      else
        2
      end
    end

    private def partition_entries(start : Int32, finish : Int32, axis : Int32) : Int32
      mid = start + (finish - start) // 2
      # Average centroid midpoint partition in place (zero per-node array copies),
      # falling back to an equal split when centroids coincide.
      sum = 0_f64
      idx = start
      while idx < finish
        sum += axis_centroid(@entries.unsafe_fetch(idx), axis)
        idx += 1
      end
      pivot = (sum / (finish - start)).to_f32
      left = start
      right = finish - 1
      while left <= right
        while left <= right && axis_centroid(@entries.unsafe_fetch(left), axis) < pivot
          left += 1
        end
        while left <= right && axis_centroid(@entries.unsafe_fetch(right), axis) >= pivot
          right -= 1
        end
        if left < right
          @entries.swap(left, right)
          left += 1
          right -= 1
        end
      end
      (left > start && left < finish) ? left : mid
    end

    private def visit_leaf_frustum(node : Node, projection : Garnet::Math::Mat4, &) : Nil
      idx = node.left
      finish = node.left + node.count
      while idx < finish
        entry = @entries.unsafe_fetch(idx)
        yield entry.item if Garnet::Math::Bounds3D.new(entry.min, entry.max).intersects_clip?(projection)
        idx += 1
      end
    end

    private def axis_centroid(entry : Entry(T), axis : Int32) : Float32
      case axis
      when 0 then entry.min.x + entry.max.x
      when 1 then entry.min.y + entry.max.y
      else        entry.min.z + entry.max.z
      end
    end

    private def visit_leaf_bounds(node : Node, min : Garnet::Math::Vec3, max : Garnet::Math::Vec3, &) : Nil
      i = node.left
      finish = node.left + node.count
      while i < finish
        entry = @entries.unsafe_fetch(i)
        yield entry.item if aabb_overlaps?(entry.min, entry.max, min, max)
        i += 1
      end
    end

    private def visit_leaf_sphere(node : Node, center : Garnet::Math::Vec3, r2 : Float32, &) : Nil
      i = node.left
      finish = node.left + node.count
      while i < finish
        entry = @entries.unsafe_fetch(i)
        yield entry.item if aabb_dist_sq(entry.min, entry.max, center) <= r2
        i += 1
      end
    end

    private def test_leaf_ray(
      node : Node,
      origin : Garnet::Math::Vec3,
      inv_dir : Garnet::Math::Vec3,
      best_t : Float32,
      best_item : T?,
      found : Bool,
    ) : {Float32, T?, Bool}
      i = node.left
      finish = node.left + node.count
      while i < finish
        entry = @entries.unsafe_fetch(i)
        if hit_t = ray_aabb_t(origin, inv_dir, entry.min, entry.max, best_t)
          best_t = hit_t
          best_item = entry.item
          found = true
        end
        i += 1
      end
      {best_t, best_item, found}
    end

    private def collect_leaf_hits(
      node : Node,
      origin : Garnet::Math::Vec3,
      dir : Garnet::Math::Vec3,
      inv_dir : Garnet::Math::Vec3,
      max_distance : Float32,
      hits : Array(RayHit(T)),
    ) : Nil
      i = node.left
      finish = node.left + node.count
      while i < finish
        entry = @entries.unsafe_fetch(i)
        if hit_t = ray_aabb_t(origin, inv_dir, entry.min, entry.max, max_distance)
          point = Garnet::Math::Vec3.new(
            origin.x + dir.x * hit_t,
            origin.y + dir.y * hit_t,
            origin.z + dir.z * hit_t
          )
          hits << RayHit(T).new(entry.item, hit_t, point)
        end
        i += 1
      end
    end

    private def push_ordered_children(
      stack : Array(Int32),
      node : Node,
      origin : Garnet::Math::Vec3,
      inv_dir : Garnet::Math::Vec3,
      best_t : Float32,
    ) : Nil
      left_node = @nodes.unsafe_fetch(node.left)
      right_node = @nodes.unsafe_fetch(node.right)
      lt = ray_aabb_t(origin, inv_dir, left_node.min, left_node.max, best_t)
      rt = ray_aabb_t(origin, inv_dir, right_node.min, right_node.max, best_t)
      if lt && rt
        if lt < rt
          stack << node.right
          stack << node.left
        else
          stack << node.left
          stack << node.right
        end
      elsif lt
        stack << node.left
      elsif rt
        stack << node.right
      end
    end

    private def normalize_dir(dir : Garnet::Math::Vec3) : Garnet::Math::Vec3?
      len2 = dir.x * dir.x + dir.y * dir.y + dir.z * dir.z
      return if len2 <= 0_f32
      inv = 1_f32 / ::Math.sqrt(len2).to_f32
      Garnet::Math::Vec3.new(dir.x * inv, dir.y * inv, dir.z * inv)
    end

    private def safe_inv(component : Float32) : Float32
      component == 0_f32 ? Float32::INFINITY : 1_f32 / component
    end

    private def aabb_overlaps?(a_min : Garnet::Math::Vec3, a_max : Garnet::Math::Vec3, b_min : Garnet::Math::Vec3, b_max : Garnet::Math::Vec3) : Bool
      a_max.x >= b_min.x && a_min.x <= b_max.x &&
        a_max.y >= b_min.y && a_min.y <= b_max.y &&
        a_max.z >= b_min.z && a_min.z <= b_max.z
    end

    private def aabb_dist_sq(bmin : Garnet::Math::Vec3, bmax : Garnet::Math::Vec3, point : Garnet::Math::Vec3) : Float32
      dx = axis_dist(point.x, bmin.x, bmax.x)
      dy = axis_dist(point.y, bmin.y, bmax.y)
      dz = axis_dist(point.z, bmin.z, bmax.z)
      dx * dx + dy * dy + dz * dz
    end

    private def axis_dist(val : Float32, lo : Float32, hi : Float32) : Float32
      if val < lo
        lo - val
      elsif val > hi
        val - hi
      else
        0_f32
      end
    end

    private def ray_aabb_t(
      origin : Garnet::Math::Vec3,
      inv_dir : Garnet::Math::Vec3,
      bmin : Garnet::Math::Vec3,
      bmax : Garnet::Math::Vec3,
      max_t : Float32,
    ) : Float32?
      tx1 = (bmin.x - origin.x) * inv_dir.x
      tx2 = (bmax.x - origin.x) * inv_dir.x
      ty1 = (bmin.y - origin.y) * inv_dir.y
      ty2 = (bmax.y - origin.y) * inv_dir.y
      tz1 = (bmin.z - origin.z) * inv_dir.z
      tz2 = (bmax.z - origin.z) * inv_dir.z

      tmin = ::Math.max(::Math.max(::Math.min(tx1, tx2), ::Math.min(ty1, ty2)), ::Math.min(tz1, tz2))
      tmax = ::Math.min(::Math.min(::Math.max(tx1, tx2), ::Math.max(ty1, ty2)), ::Math.max(tz1, tz2))

      return if tmax < 0_f32 || tmin > tmax || tmin > max_t
      ::Math.max(tmin, 0_f32)
    end
  end
end
