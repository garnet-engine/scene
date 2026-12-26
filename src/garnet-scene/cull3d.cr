class Garnet::Scene
  # Candidate count at or above which 3D view culling runs on the World's
  # job pool (`World#jobs`). Each bounds test is about 100 flops, so below
  # this the dispatch overhead outweighs the parallel speedup. See
  # `scene/bench/cull_bench.cr` for the measurements.
  DEFAULT_PARALLEL_CULL_THRESHOLD = 8192

  # Candidates per parallel culling chunk.
  DEFAULT_CULL_CHUNK_SIZE = 2048

  # Candidate count at or above which `#extract_3d` culls in parallel on
  # `World#jobs`. Set it to `Int32::MAX` to always cull on the calling thread.
  # The output is identical either way.
  property parallel_cull_threshold : Int32 = DEFAULT_PARALLEL_CULL_THRESHOLD

  # Candidates handed to one job when culling in parallel.
  property cull_chunk_size : Int32 = DEFAULT_CULL_CHUNK_SIZE

  @cullers = [] of Culler3D

  # :nodoc:
  # Reusable buffers for one 3D view pass: the draws extractors produced in
  # traversal order, their owning entities and a visibility state per draw.
  #
  # Traversal (hierarchy, transforms, extractor callbacks) stays sequential.
  # Only the pure bounds tests run on jobs, each writing its own state slot,
  # and the visible draws are then compacted in candidate order, so the
  # result never depends on scheduling. Nothing here is referenced by an
  # extracted frame, so the buffers are reused for the next pass.
  class Culler3D
    PENDING = 0_u8
    VISIBLE = 1_u8
    CULLED  = 2_u8

    getter draws = [] of Graphics::Draw3D
    getter owners = [] of Entity
    @states = [] of UInt8
    # Depth sort keys of visible blended draws: {view z, candidate index}.
    @blended = [] of Tuple(Float32, Int32)
    @projection = Garnet::Math::Mat4.identity
    setter cascade_views : Array(Garnet::Math::Mat4)?

    # A distant slice can exclude nearby casters on narrow lenses.
    # Keep the union in a single traversal, in original submission order.
    def in_view?(& : Garnet::Math::Mat4 -> Bool) : Bool
      if views = @cascade_views
        views.any? { |view| yield view }
      else
        yield @projection
      end
    end

    # Built once, so a parallel pass allocates only the job batch.
    @job : Proc(Range(Int32, Int32), Int32, Nil)

    def initialize
      @job = ->(range : Range(Int32, Int32), _chunk : Int32) { test(range); nil }
    end

    def size : Int32
      @draws.size
    end

    def reset(@projection : Garnet::Math::Mat4) : Nil
      clear
    end

    # Drops references to the previous pass and keeps the capacity.
    def clear : Nil
      @cascade_views = nil
      @draws.clear
      @owners.clear
      @states.clear
      @blended.clear
    end

    # Adds *draw* from *owner*. *visible* marks a draw its extractor already
    # tested (or one that must be kept); others are tested by `#cull`.
    def add(draw : Graphics::Draw3D, owner : Entity, visible : Bool) : Nil
      @draws << draw
      @owners << owner
      # A vertex shader may move the entire mesh outside its static BVH node.
      @states << ((visible || draw.material.vertex) ? VISIBLE : PENDING)
    end

    # Tests every pending draw against the projection, on *jobs* when
    # given, in chunks of *chunk_size*.
    def cull(jobs : Jobs?, chunk_size : Int32) : Nil
      count = @draws.size
      if jobs && jobs.parallel? && count > chunk_size
        jobs.parallel_for(count, chunk_size: chunk_size, &@job)
      else
        test(0...count)
      end
    end

    # Builds a world-space `Bvh3D(Int32)` indexing every pending draw's
    # world AABB so repeated frustum tests (e.g. multi-camera or shadow
    # cascades) can reject branches hierarchically.
    def build_bvh : Bvh3D(Int32)
      entries = Array(Bvh3D::Entry(Int32)).new(@draws.size)
      @draws.each_with_index do |draw, index|
        next unless @states.unsafe_fetch(index) == PENDING
        bmin, bmax = world_aabb(draw)
        entries << Bvh3D::Entry(Int32).new(index, bmin, bmax)
      end
      Bvh3D(Int32).new(entries)
    end

    # Culls every pending draw hierarchically against *bvh* using the active
    # projection, preserving exact candidate-order visibility parity with `#cull`.
    def cull_bvh(bvh : Bvh3D(Int32)) : Nil
      states = @states.to_unsafe
      @draws.size.times do |index|
        states[index] = CULLED if states[index] == PENDING
      end
      bvh.query_frustum(@projection) do |index|
        next unless 0 <= index < @draws.size && states[index] == CULLED
        states[index] = VISIBLE if @draws.unsafe_fetch(index).intersects_clip?(@projection)
      end
    end

    private def world_aabb(draw : Graphics::Draw3D) : {Garnet::Math::Vec3, Garnet::Math::Vec3}
      b = draw.mesh.bounds
      xs = {b.minimum.x, b.maximum.x}
      ys = {b.minimum.y, b.maximum.y}
      zs = {b.minimum.z, b.maximum.z}
      min_x = min_y = min_z = Float32::INFINITY
      max_x = max_y = max_z = -Float32::INFINITY
      xs.each do |corner_x|
        ys.each do |corner_y|
          zs.each do |corner_z|
            wx, wy, wz = draw.transform.transform(corner_x, corner_y, corner_z)
            min_x = wx if wx < min_x
            min_y = wy if wy < min_y
            min_z = wz if wz < min_z
            max_x = wx if wx > max_x
            max_y = wy if wy > max_y
            max_z = wz if wz > max_z
          end
        end
      end
      {Garnet::Math::Vec3.new(min_x, min_y, min_z), Garnet::Math::Vec3.new(max_x, max_y, max_z)}
    end

    # Returns the visible draws in one exactly sized array: opaque draws in
    # candidate order, then blended draws back to front under *view* (ties
    # in candidate order). Yields each visible draw and its owner in
    # candidate order first.
    def ordered(view : Garnet::Math::Mat4, & : Graphics::Draw3D, Entity ->) : Array(Graphics::Draw3D)
      states = @states.to_unsafe
      visible = 0
      @draws.each_with_index do |draw, index|
        next unless states[index] == VISIBLE
        visible += 1
        yield draw, @owners.unsafe_fetch(index)
        if draw.material.alpha.translucent?
          center = draw.mesh.bounds.center
          @blended << {(view * draw.transform).transform(center.x, center.y, center.z)[2], index}
        end
      end
      result = Array(Graphics::Draw3D).new(visible)
      @draws.each_with_index do |draw, index|
        result << draw if states[index] == VISIBLE && !draw.material.alpha.translucent?
      end
      # Keys are unique (the index breaks ties), so an unstable in-place sort
      # gives the same order as a stable one without a merge buffer.
      @blended.unstable_sort!
      @blended.each { |(_, index)| result << @draws.unsafe_fetch(index) }
      result
    end

    # Returns the visible draws in candidate order in an exactly sized array.
    def visible : Array(Graphics::Draw3D)
      states = @states.to_unsafe
      result = Array(Graphics::Draw3D).new(@states.count(VISIBLE))
      @draws.each_with_index { |draw, index| result << draw if states[index] == VISIBLE }
      result
    end

    # Writes the state of each draw in *range*. Reads only the candidate
    # arrays, which don't change while jobs run, and writes only its own
    # slots, so chunks may run on any thread.
    private def test(range : Range(Int32, Int32)) : Nil
      states = @states.to_unsafe
      range.each do |index|
        next unless states[index] == PENDING
        draw = @draws.unsafe_fetch(index)
        states[index] = in_view? { |view| draw.intersects_clip?(view) } ? VISIBLE : CULLED
      end
    end
  end

  private def acquire_culler(projection : Garnet::Math::Mat4) : Culler3D
    culler = @cullers.pop? || Culler3D.new
    culler.reset(projection)
    culler
  end

  private def release_culler(culler : Culler3D) : Nil
    culler.clear
    @cullers << culler
  end

  # Culls *culler*'s candidates, on *world*'s job pool above
  # `#parallel_cull_threshold`.
  private def cull_3d(culler : Culler3D, world : World?) : Nil
    jobs = world.try(&.jobs) if culler.size >= parallel_cull_threshold && culler.size > 0
    culler.cull(jobs, cull_chunk_size)
  end
end
