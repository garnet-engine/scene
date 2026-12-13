class Garnet::Scene
  # Mesh resolution is independent of the heightfield used by gameplay.
  # Every tile keeps every sample along its four edges, so adjacent meshes
  # can finish building on different frames, even at unrelated resolutions.
  private class TerrainMesh
    alias G = Garnet::Graphics

    @step : Int32
    @right : Int32
    @bottom : Int32
    @positions = [] of Float32
    @normals = [] of Float32
    @uvs = [] of Float32
    @indices = [] of UInt32

    def initialize(@terrain : Components::Terrain3D)
      @right = @terrain.columns - 1
      @bottom = @terrain.rows - 1
      @step = @terrain.mesh_step.clamp(1, {@right, @bottom}.max)
    end

    def build : G::Mesh3D
      # Interior rows and columns can be sparse. End on the last sample
      # even when the tile dimensions are not multiples of the step.
      cols = (@right - 1) // @step + 2
      rows = (@bottom - 1) // @step + 2
      rows.times do |row|
        z = {row * @step, @bottom}.min
        cols.times { |col| vertex({col * @step, @right}.min.to_f32, z.to_f32) }
      end
      (rows - 1).times do |row|
        (cols - 1).times do |col|
          a = (row * cols + col).to_u32
          b = a + cols.to_u32
          if @step > 1 && (row == 0 || row == rows - 2 || col == 0 || col == cols - 2)
            stitch(col * @step, row * @step, a, b)
          else
            @indices << a << b << a + 1
            @indices << a + 1 << b << b + 1
          end
        end
      end
      G::Mesh3D.new(
        G::Stream(Float32).new(@positions),
        G::Stream(UInt32).new(@indices),
        uvs: G::Stream(Float32).new(@uvs),
        normals: G::Stream(Float32).new(@normals),
      )
    end

    # Walk a boundary quad in winding order. Fan from an interior vertex
    # so even corner quads with two subdivided sides have no T-junctions.
    private def stitch(x : Int32, z : Int32, a : UInt32, b : UInt32) : Nil
      right = {x + @step, @right}.min
      bottom = {z + @step, @bottom}.min
      center = vertex((x + right) * 0.5_f32, (z + bottom) * 0.5_f32)
      side(center, a, b, x, z, 0, 1, x == 0 ? bottom - z : 1)
      side(center, b, b + 1, x, bottom, 1, 0, bottom == @bottom ? right - x : 1)
      side(center, b + 1, a + 1, right, bottom, 0, -1, right == @right ? bottom - z : 1)
      side(center, a + 1, a, right, z, -1, 0, z == 0 ? right - x : 1)
    end

    private def side(center, first, last, x, z, dx, dz, count) : Nil
      previous = first
      (1...count).each do |i|
        current = vertex((x + dx * i).to_f32, (z + dz * i).to_f32)
        @indices << center << previous << current
        previous = current
      end
      @indices << center << previous << last
    end

    private def vertex(x : Float32, z : Float32) : UInt32
      index = (@positions.size // 3).to_u32
      u = x / @right
      v = z / @bottom
      lx = -@terrain.width * 0.5_f32 + u * @terrain.width
      lz = -@terrain.depth * 0.5_f32 + v * @terrain.depth
      n = @terrain.sample_local_normal(lx, lz)
      @positions << lx << @terrain.sample_local_height(lx, lz) << lz
      @normals << n.x << n.y << n.z
      @uvs << u << v
      index
    end
  end
end
