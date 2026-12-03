require "../scene"

class Garnet::Scene
  module Components
    # Pure data component describing a 3D heightfield terrain mesh and splat material.
    struct Terrain3D < Garnet::Component
      alias G = Garnet::Graphics
      alias V = Garnet::Math::Vec3

      getter width : Float32
      getter depth : Float32
      getter height_scale : Float32
      getter height_offset : Float32
      getter columns : Int32
      getter rows : Int32
      getter heights : Array(Float32)
      getter heightmap_asset : String?
      getter atlas_texture : G::Texture?
      getter splat_texture : G::Texture?
      getter normal_atlas_texture : G::Texture?
      getter atlas_asset : String?
      getter splat_asset : String?
      getter normal_atlas_asset : String?
      getter normal_scale : Float32
      getter tile_scale : Float32
      getter cliff_slope : Float32
      getter water_y : Float32?
      getter tint : Garnet::Color

      def initialize(@width = 64.0_f32, @depth = 64.0_f32, @height_scale = 1.0_f32, @height_offset = 0.0_f32,
                     @columns = 32, @rows = 32, @heights = [] of Float32,
                     @heightmap_asset = nil, @atlas_texture = nil, @splat_texture = nil,
                     @atlas_asset = nil, @splat_asset = nil,
                     @tile_scale = 0.22_f32, @cliff_slope = 0.28_f32, @water_y = nil,
                     @tint = Garnet::Color::WHITE,
                     @normal_atlas_texture = nil, @normal_atlas_asset = nil, @normal_scale = 0.85_f32)
        raise ArgumentError.new("Terrain3D requires positive width and depth") unless @width > 0 && @depth > 0
        raise ArgumentError.new("Terrain3D requires at least 2x2 samples") unless @columns >= 2 && @rows >= 2
      end

      # Returns true when local `(lx, lz)` lies within the terrain footprint.
      def contains_local?(lx : Float32, lz : Float32) : Bool
        lx.abs <= width * 0.5_f32 && lz.abs <= depth * 0.5_f32
      end

      # Bilinearly samples terrain height in local coordinates `(lx, lz)`.
      def sample_local_height(lx : Float32, lz : Float32) : Float32
        return height_offset if heights.empty?
        u = ((lx / width) + 0.5_f32).clamp(0_f32, 1_f32)
        v = ((lz / depth) + 0.5_f32).clamp(0_f32, 1_f32)
        fx = u * (columns - 1)
        fz = v * (rows - 1)
        x0 = fx.floor.to_i.clamp(0, columns - 1)
        z0 = fz.floor.to_i.clamp(0, rows - 1)
        x1 = {x0 + 1, columns - 1}.min
        z1 = {z0 + 1, rows - 1}.min
        tx = fx - x0
        tz = fz - z0
        h00 = sample_grid(x0, z0)
        h10 = sample_grid(x1, z0)
        h01 = sample_grid(x0, z1)
        h11 = sample_grid(x1, z1)
        h0 = h00 + (h10 - h00) * tx
        h1 = h01 + (h11 - h01) * tx
        height_offset + (h0 + (h1 - h0) * tz) * height_scale
      end

      # Estimates the terrain surface normal in local space using central differences.
      def sample_local_normal(lx : Float32, lz : Float32) : V
        step_x = width / (columns - 1).to_f32
        step_z = depth / (rows - 1).to_f32
        hl = sample_local_height(lx - step_x, lz)
        hr = sample_local_height(lx + step_x, lz)
        hd = sample_local_height(lx, lz - step_z)
        hu = sample_local_height(lx, lz + step_z)
        n = V.new((hl - hr) / (2_f32 * step_x), 1_f32, (hd - hu) / (2_f32 * step_z))
        n.normalized? || V.new(0_f32, 1_f32, 0_f32)
      end

      # Builds an indexed triangle mesh for this heightfield.
      def build_mesh : G::Mesh3D
        vertex_count = columns * rows
        positions = Array(Float32).new(vertex_count * 3)
        normals = Array(Float32).new(vertex_count * 3)
        uvs = Array(Float32).new(vertex_count * 2)
        indices = Array(UInt32).new((columns - 1) * (rows - 1) * 6)

        half_w = width * 0.5_f32
        half_d = depth * 0.5_f32
        rows.times do |z|
          v = z.to_f32 / (rows - 1).to_f32
          lz = -half_d + v * depth
          columns.times do |x|
            u = x.to_f32 / (columns - 1).to_f32
            lx = -half_w + u * width
            ly = sample_local_height(lx, lz)
            n = sample_local_normal(lx, lz)
            positions << lx << ly << lz
            normals << n.x << n.y << n.z
            uvs << u << v
          end
        end

        (rows - 1).times do |z|
          (columns - 1).times do |x|
            i0 = (z * columns + x).to_u32
            i1 = i0 + 1_u32
            i2 = i0 + columns.to_u32
            i3 = i2 + 1_u32
            indices << i0 << i2 << i1
            indices << i1 << i2 << i3
          end
        end

        G::Mesh3D.new(
          G::Stream(Float32).new(positions),
          G::Stream(UInt32).new(indices),
          uvs: G::Stream(Float32).new(uvs),
          normals: G::Stream(Float32).new(normals),
        )
      end

      private def sample_grid(x : Int32, z : Int32) : Float32
        idx = z * columns + x
        idx < heights.size ? heights[idx] : 0_f32
      end
    end

    # Pure data component describing a stylized 3D water plane with waves,
    # Beer-Lambert depth absorption, foam, and optional planar reflections.
    struct WaterPlane3D < Garnet::Component
      getter width : Float32
      getter depth : Float32
      getter subdivisions : Int32
      getter shallow_color : Garnet::Color
      getter deep_color : Garnet::Color
      getter wave_scale : Float32
      getter foam_distance : Float32
      getter reflection_strength : Float32
      getter clarity : Float32

      def initialize(@width = 120.0_f32, @depth = 120.0_f32, @subdivisions = 32,
                     @shallow_color = Garnet::Color.srgb(0.18_f32, 0.68_f32, 0.64_f32),
                     @deep_color = Garnet::Color.srgb(0.04_f32, 0.20_f32, 0.34_f32),
                     @wave_scale = 1.0_f32, @foam_distance = 0.85_f32,
                     @reflection_strength = 0.65_f32, @clarity = 3.2_f32)
        raise ArgumentError.new("WaterPlane3D requires positive dimensions") unless @width > 0 && @depth > 0
        @subdivisions = @subdivisions.clamp(1, 256)
      end

      def build_mesh : Garnet::Graphics::Mesh3D
        cols = subdivisions + 1
        rows = subdivisions + 1
        positions = Array(Float32).new(cols * rows * 3)
        normals = Array(Float32).new(cols * rows * 3)
        uvs = Array(Float32).new(cols * rows * 2)
        indices = Array(UInt32).new(subdivisions * subdivisions * 6)
        half_w = width * 0.5_f32
        half_d = depth * 0.5_f32

        rows.times do |z|
          v = z.to_f32 / subdivisions.to_f32
          lz = -half_d + v * depth
          cols.times do |x|
            u = x.to_f32 / subdivisions.to_f32
            lx = -half_w + u * width
            positions << lx << 0_f32 << lz
            normals << 0_f32 << 1_f32 << 0_f32
            uvs << u << v
          end
        end

        subdivisions.times do |z|
          subdivisions.times do |x|
            i0 = (z * cols + x).to_u32
            i1 = i0 + 1_u32
            i2 = i0 + cols.to_u32
            i3 = i2 + 1_u32
            indices << i0 << i2 << i1
            indices << i1 << i2 << i3
          end
        end

        Garnet::Graphics::Mesh3D.new(
          Garnet::Graphics::Stream(Float32).new(positions),
          Garnet::Graphics::Stream(UInt32).new(indices),
          uvs: Garnet::Graphics::Stream(Float32).new(uvs),
          normals: Garnet::Graphics::Stream(Float32).new(normals),
        )
      end
    end

    # Pure data component describing a wind-animated foliage field (grass blades,
    # canopy tufts, or underwater seaweed) scattered over terrain while respecting
    # `Collider3D` exclusions.
    struct FoliageField3D < Garnet::Component
      alias Mode = Garnet::Graphics::Materials3D::FoliageMode

      getter mode : Mode
      getter width : Float32
      getter depth : Float32
      getter count : Int32
      getter seed : UInt32
      getter blade_width : Float32
      getter blade_height : Float32
      getter min_y : Float32
      getter max_y : Float32
      getter max_slope : Float32
      getter? exclude_colliders : Bool
      getter collider_padding : Float32
      getter sway_amplitude : Float32
      getter translucency : Float32
      getter tint : Garnet::Color
      getter texture : Garnet::Graphics::Texture?
      getter texture_asset : String?
      getter min_grass_weight : Float32

      def initialize(@mode = Mode::Grass, @width = 40.0_f32, @depth = 40.0_f32,
                     @count = 300, @seed = 1337_u32,
                     @blade_width = 0.55_f32, @blade_height = 0.65_f32,
                     @min_y = -1000.0_f32, @max_y = 1000.0_f32, @max_slope = 0.65_f32,
                     @exclude_colliders = true, @collider_padding = 0.35_f32,
                     @sway_amplitude = 1.0_f32, @translucency = 0.35_f32,
                     @tint = Garnet::Color.srgb(0.42_f32, 0.72_f32, 0.34_f32),
                     @texture = nil, @texture_asset = nil,
                     @min_grass_weight = 0.0_f32)
      end
    end
  end

  # A decoded terrain splatmap: RGBA rows, layer 1 (green) is grass weight.
  record SplatGrid, width : Int32, height : Int32, row_stride : Int32, bytes : Bytes do
    # The green weight at normalized *u*, *v*, or `nil` past the data.
    def green(u : Float32, v : Float32) : Float32?
      px = (u * (width - 1)).round.to_i.clamp(0, width - 1)
      py = (v * (height - 1)).round.to_i.clamp(0, height - 1)
      offset = py * row_stride + px * 4 + 1
      offset < bytes.size ? bytes[offset].to_f32 / 255.0_f32 : nil
    end
  end

  # Terrain heights, normals and splat weights captured from a `World` (see
  # `TerrainSampler#snapshot`). It never touches the World, so `Jobs`
  # workers can sample it while the World runs.
  class TerrainSnapshot
    alias V = Garnet::Math::Vec3

    # One terrain: its world origin, data and splatmap.
    record Patch, origin : V, terrain : Components::Terrain3D, splat : SplatGrid?

    getter patches : Array(Patch)

    def initialize(@patches : Array(Patch))
    end

    # The highest terrain surface at world `(x, z)`, or `nil` off every terrain.
    def sample_height(x : Float32, z : Float32) : Float32?
      top(x, z).try { |(_, y, _, _)| y }
    end

    # The surface normal of the highest terrain at world `(x, z)`, or up.
    def sample_normal(x : Float32, z : Float32) : V
      top(x, z).try { |(patch, _, lx, lz)| patch.terrain.sample_local_normal(lx, lz) } || V.new(0_f32, 1_f32, 0_f32)
    end

    # The grass weight of the highest splatmapped terrain at world `(x, z)`.
    def sample_splat_green(x : Float32, z : Float32) : Float32?
      top(x, z, splatted: true).try do |(patch, _, lx, lz)|
        terrain = patch.terrain
        u = ((lx / terrain.width) + 0.5_f32).clamp(0_f32, 1_f32)
        v = ((lz / terrain.depth) + 0.5_f32).clamp(0_f32, 1_f32)
        patch.splat.try(&.green(u, v))
      end
    end

    private def top(x : Float32, z : Float32, *, splatted = false) : Tuple(Patch, Float32, Float32, Float32)?
      best : Tuple(Patch, Float32, Float32, Float32)? = nil
      @patches.each do |patch|
        next if splatted && patch.splat.nil?
        lx = x - patch.origin.x
        lz = z - patch.origin.z
        next unless patch.terrain.contains_local?(lx, lz)
        y = patch.origin.y + patch.terrain.sample_local_height(lx, lz)
        best = {patch, y, lx, lz} if best.nil? || y > best[1]
      end
      best
    end
  end

  # World resource providing fast terrain height, surface normal, and splatmap
  # queries across all live `Components::Terrain3D` entities in a `World`.
  class TerrainSampler
    alias V = Garnet::Math::Vec3

    @scene = Garnet::Scene.new
    @splats = {} of UInt64 => SplatGrid

    # Terrains whose mesh and splatmap are still being prepared on `Jobs`
    # workers. Foliage waits for them, so it scatters against final splats.
    property settling = 0

    # Whether terrains are still being prepared (see `#settling`).
    def settling? : Bool
      @settling > 0
    end

    def register_splat(entity : Garnet::Entity, texture : Garnet::Graphics::Texture?) : Nil
      register_splat_grid(entity.object_id, texture.try { |value| TerrainSampler.splat_grid(value) })
    end

    # Records the decoded splatmap of terrain entity *entity_id* (or forgets it for `nil`).
    def register_splat_grid(entity_id : UInt64, grid : SplatGrid?) : Nil
      if grid
        @splats[entity_id] = grid
      else
        @splats.delete(entity_id)
      end
    end

    # Decodes *texture*'s pixels for sampling, or `nil` when it has no
    # decodable source. Touches no shared state, so it runs on any thread.
    def self.splat_grid(texture : Garnet::Graphics::Texture) : SplatGrid?
      res = texture.resource
      dec = res.decoder
      src = res.source
      return unless dec && src.is_a?(Garnet::Content::Source)
      img = src.open { |io| dec.decode(io) }
      SplatGrid.new(img.width, img.height, img.row_stride, img.bytes)
    rescue
      nil
    end

    def unregister_splat(entity_id : UInt64) : Nil
      @splats.delete(entity_id)
    end

    # The world's live terrains as a `TerrainSnapshot`, which samples the
    # same values as this sampler without touching *world*.
    def snapshot(world : Garnet::World) : TerrainSnapshot
      patches = [] of TerrainSnapshot::Patch
      world.query(Components::Terrain3D) do |entity, terrain|
        next if entity.dead?
        patches << TerrainSnapshot::Patch.new(@scene.world_position_3d(entity), terrain, @splats[entity.object_id]?)
      end
      TerrainSnapshot.new(patches)
    end

    # Samples the terrain splatmap green channel (layer 1: grass weight in 0..1)
    # at world `(world_x, world_z)`, or returns `nil` if no splatmap is loaded.
    def sample_splat_green(world : Garnet::World, world_x : Float32, world_z : Float32) : Float32?
      best_y = -Float32::INFINITY
      best_g : Float32? = nil
      world.query(Components::Terrain3D) do |entity, terrain|
        next if entity.dead?
        grid = @splats[entity.object_id]?
        next unless grid
        origin = @scene.world_position_3d(entity)
        lx = world_x - origin.x
        lz = world_z - origin.z
        next unless terrain.contains_local?(lx, lz)
        y = origin.y + terrain.sample_local_height(lx, lz)
        if y > best_y
          best_y = y
          u = ((lx / terrain.width) + 0.5_f32).clamp(0_f32, 1_f32)
          v = ((lz / terrain.depth) + 0.5_f32).clamp(0_f32, 1_f32)
          best_g = grid.green(u, v)
        end
      end
      best_g
    end

    def sample_height(world : Garnet::World, world_x : Float32, world_z : Float32) : Float32?
      best : Float32? = nil
      world.query(Components::Terrain3D) do |entity, terrain|
        next if entity.dead?
        origin = @scene.world_position_3d(entity)
        lx = world_x - origin.x
        lz = world_z - origin.z
        next unless terrain.contains_local?(lx, lz)
        y = origin.y + terrain.sample_local_height(lx, lz)
        best = best ? {best.not_nil!, y}.max : y
      end
      best
    end

    def sample_normal(world : Garnet::World, world_x : Float32, world_z : Float32) : V
      best_y = -Float32::INFINITY
      best_n = V.new(0_f32, 1_f32, 0_f32)
      world.query(Components::Terrain3D) do |entity, terrain|
        next if entity.dead?
        origin = @scene.world_position_3d(entity)
        lx = world_x - origin.x
        lz = world_z - origin.z
        next unless terrain.contains_local?(lx, lz)
        y = origin.y + terrain.sample_local_height(lx, lz)
        if y > best_y
          best_y = y
          best_n = terrain.sample_local_normal(lx, lz)
        end
      end
      best_n
    end
  end

  # Swappable behavior plugin that builds `Drawables3D` for `Terrain3D`
  # entities and installs `TerrainSampler` as a World resource.
  class Terrain3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics

    getter sampler : TerrainSampler
    @texture_resolver : Proc(String, Garnet::Graphics::Texture?)?
    @built = {} of UInt64 => Components::Terrain3D
    @pending = {} of UInt64 => Pending

    # A terrain's mesh and textures, prepared off the World.
    record Prepared, mesh : G::Mesh3D, atlas : G::Texture?, normal_atlas : G::Texture?, splat : G::Texture?,
      grid : SplatGrid?

    private record Pending, entity : Garnet::Entity, terrain : Components::Terrain3D,
      future : Garnet::Jobs::Future(Prepared)

    def initialize(@texture_resolver : Proc(String, Garnet::Graphics::Texture?)? = nil,
                   @sampler : TerrainSampler = TerrainSampler.new)
    end

    # Terrain meshes and splatmaps are prepared on the World's `Jobs` pool
    # (inline without worker threads) and attached on the frame they finish,
    # so adopting a scene with terrain doesn't stall a frame. Heights are
    # sampled from the component, so they work at once.
    def build(world : Garnet::World) : Nil
      world.resource(TerrainSampler) { @sampler }
      world.on_add(Components::Terrain3D) { |entity, terrain| sync_entity(entity, terrain, world.jobs) }
      world.on_remove(Components::Terrain3D) do |entity, _|
        @built.delete(entity.object_id)
        @pending.delete(entity.object_id)
        @sampler.settling = @pending.size
        @sampler.unregister_splat(entity.object_id)
      end
      world.schedule.add(:prepare_render, order: -50, name: "garnet.terrain3d.sync") do |w, _|
        attach_finished
        w.query(Components::Terrain3D) do |entity, terrain|
          next if entity.dead?
          next if @pending[entity.object_id]?.try(&.terrain.==(terrain))
          if @built[entity.object_id]? != terrain || !entity.has_component?(Components::Drawables3D)
            sync_entity(entity, terrain, w.jobs)
          end
        end
        attach_finished
      end
    end

    def close(world : Garnet::World) : Nil
      @built.clear
      @pending.clear
      world.remove_resource(TerrainSampler) if world.resource?(TerrainSampler).same?(@sampler)
    end

    private def attach_finished : Nil
      @pending.reject! do |_, pending|
        next false unless pending.future.done?
        attach(pending.entity, pending.terrain, pending.future.wait) unless pending.entity.dead?
        true
      end
      @sampler.settling = @pending.size
    end

    # Starts preparing *terrain*'s mesh and textures on *jobs*. Texture
    # handles resolve here; decoding and mesh building run on the job.
    private def sync_entity(entity : Garnet::Entity, terrain : Components::Terrain3D, jobs : Garnet::Jobs) : Nil
      return if entity.dead?
      atlas = terrain.atlas_texture || terrain.atlas_asset.try { |id| @texture_resolver.try(&.call(id)) }
      normal_atlas = terrain.normal_atlas_texture || terrain.normal_atlas_asset.try { |id| @texture_resolver.try(&.call(id)) }
      splat = terrain.splat_texture || terrain.splat_asset.try { |id| @texture_resolver.try(&.call(id)) }
      future = jobs.submit { Terrain3DPlugin.prepare(terrain, atlas, normal_atlas, splat) }
      @pending[entity.object_id] = Pending.new(entity, terrain, future)
      @sampler.settling = @pending.size
      attach_finished
    end

    # Builds *terrain*'s mesh, linearizes its normal atlas and splatmap, and
    # decodes the splatmap for sampling (synthesizing one from height and
    # slope when there is an atlas but no splatmap). Pure.
    def self.prepare(terrain : Components::Terrain3D, atlas : G::Texture?, normal_atlas : G::Texture?,
                     splat : G::Texture?) : Prepared
      normal_atlas = ensure_linear_texture(normal_atlas) if normal_atlas
      splat = ensure_linear_texture(splat) if splat
      splat ||= build_auto_splat(terrain) if atlas
      Prepared.new(terrain.build_mesh, atlas, normal_atlas, splat, splat.try { |value| TerrainSampler.splat_grid(value) })
    end

    private def attach(entity : Garnet::Entity, terrain : Components::Terrain3D, prepared : Prepared) : Nil
      mesh, atlas, normal_atlas, splat = prepared.mesh, prepared.atlas, prepared.normal_atlas, prepared.splat
      @sampler.register_splat_grid(entity.object_id, prepared.grid)
      material = if atlas && splat
                   G::Materials3D.terrain_splat(atlas, splat,
                     normal_atlas: normal_atlas, normal_scale: terrain.normal_scale,
                     tile_scale: terrain.tile_scale, cliff_slope: terrain.cliff_slope,
                     water_y: terrain.water_y, tint: terrain.tint)
                 else
                   G::Material3D.new(terrain.tint, atlas, casts_shadow: false, double_sided: false)
                 end
      entity << Components::Drawables3D.new([G::Draw3D.new(mesh, material: material)])
      @built[entity.object_id] = terrain
    end

    private def self.ensure_linear_texture(texture : G::Texture) : G::Texture
      return texture if texture.resource.info.color_space.linear?
      res = texture.resource
      dec = res.decoder
      src = res.source
      return texture unless dec && src.is_a?(Garnet::Content::Source)
      img = src.open { |io| dec.decode(io) }
      G::Texture.new(G::Image.new(img.width, img.height, img.bytes, img.row_stride,
        color_space: G::ColorSpace::Linear, alpha_mode: img.alpha_mode))
    rescue
      texture
    end

    # Synthesizes a smooth RGBA splatmap from terrain height and slope when an
    # atlas texture is provided without an explicit splat texture.
    private def self.build_auto_splat(terrain : Components::Terrain3D) : G::Texture
      res = 64
      bytes = Bytes.new(res * res * 4)
      wy = terrain.water_y || -0.32_f32
      res.times do |rz|
        vz = rz.to_f32 / (res - 1).to_f32
        lz = -terrain.depth * 0.5_f32 + vz * terrain.depth
        res.times do |cx|
          ux = cx.to_f32 / (res - 1).to_f32
          lx = -terrain.width * 0.5_f32 + ux * terrain.width
          h = terrain.sample_local_height(lx, lz)
          n = terrain.sample_local_normal(lx, lz)
          slope = (1.0_f32 - n.y).clamp(0.0_f32, 1.0_f32)
          # Layer 0 (R): sand/shore (quad 0,0), Layer 1 (G): grass/meadow (quad 1,0),
          # Layer 2 (B): earth/path (quad 0,1), Layer 3 (1 - R - G - B): cliff/rock (quad 1,1).
          # Alpha is always 255 so premultiplication never corrupts RGB weights.
          rock = ((slope - terrain.cliff_slope * 0.65_f32) / 0.25_f32).clamp(0.0_f32, 1.0_f32)
          sand = (1.0_f32 - ((h - (wy + 0.65_f32)) / 1.4_f32)).clamp(0.0_f32, 1.0_f32) * (1.0_f32 - rock)
          grass = (1.0_f32 - sand - rock).clamp(0.0_f32, 1.0_f32)
          sum = {sand + grass + rock, 0.001_f32}.max
          i = (rz * res + cx) * 4
          bytes[i] = ((sand / sum) * 255_f32).round.clamp(0_f32, 255_f32).to_u8
          bytes[i + 1] = ((grass / sum) * 255_f32).round.clamp(0_f32, 255_f32).to_u8
          bytes[i + 2] = 0_u8
          bytes[i + 3] = 255_u8
        end
      end
      G::Texture.new(G::Image.new(res, res, bytes, color_space: G::ColorSpace::Linear))
    end
  end

  # Swappable behavior plugin that builds `Drawables3D` for `WaterPlane3D`
  # entities using `Materials3D.stylized_water`.
  class WaterPlane3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics

    @built = {} of UInt64 => Components::WaterPlane3D

    def build(world : Garnet::World) : Nil
      world.on_add(Components::WaterPlane3D) { |entity, water| sync_entity(entity, water) }
      world.on_remove(Components::WaterPlane3D) { |entity, _| @built.delete(entity.object_id) }
      world.schedule.add(:prepare_render, order: -45, name: "garnet.water3d.sync") do |w, _|
        w.query(Components::WaterPlane3D) do |entity, water|
          next if entity.dead?
          if @built[entity.object_id]? != water || !entity.has_component?(Components::Drawables3D)
            sync_entity(entity, water)
          end
        end
      end
    end

    def close(world : Garnet::World) : Nil
      @built.clear
    end

    private def sync_entity(entity : Garnet::Entity, water : Components::WaterPlane3D) : Nil
      return if entity.dead?
      mesh = water.build_mesh
      material = G::Materials3D.stylized_water(
        shallow_color: water.shallow_color,
        deep_color: water.deep_color,
        wave_scale: water.wave_scale,
        foam_distance: water.foam_distance,
        reflection_strength: water.reflection_strength,
        clarity: water.clarity,
      )
      entity << Components::Drawables3D.new([G::Draw3D.new(mesh, material: material)])
      @built[entity.object_id] = water
    end
  end

  # Swappable behavior plugin that scatters batched wind-animated foliage
  # (`FoliageField3D`) over `TerrainSampler` while automatically excluding
  # `Collider3D` footprints, and advances `Environment3D` time + player
  # interactor position each frame.
  class Foliage3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics

    # The vertex data of one scattered foliage field, built off the World.
    record Scatter, positions : Array(Float32), normals : Array(Float32), uvs : Array(Float32), indices : Array(UInt32)

    private record Pending, entity : Garnet::Entity, field : Components::FoliageField3D, collider_sig : UInt64,
      future : Garnet::Jobs::Future(Scatter)

    @texture_resolver : Proc(String, Garnet::Graphics::Texture?)?
    @built = {} of UInt64 => Tuple(Components::FoliageField3D, UInt64)
    @pending = {} of UInt64 => Pending
    @scene = Garnet::Scene.new
    @elapsed = 0_f32

    def initialize(@texture_resolver : Proc(String, Garnet::Graphics::Texture?)? = nil)
    end

    # Fields are scattered on the World's `Jobs` pool against snapshots of
    # its terrains and colliders, and their meshes attached on a later frame
    # once built, so a streamed-in scene's foliage doesn't stall a frame.
    # Without worker threads the scatter runs inline.
    def build(world : Garnet::World) : Nil
      world.on_remove(Components::FoliageField3D) do |entity, _|
        @built.delete(entity.object_id)
        @pending.delete(entity.object_id)
      end
      # Wind sway follows the world's time scale.
      world.schedule.add(:prepare_render, order: -40, name: "garnet.foliage3d.sync", delta: :scaled) do |w, seconds|
        @elapsed += seconds
        sync_environment_uniforms(w)
        attach_finished
        # Scatter against final splatmaps: wait while terrains are being prepared.
        next if w.resource?(TerrainSampler).try(&.settling?)
        collider_sig = collider_signature(w)
        snapshots = nil.as(Tuple(TerrainSnapshot?, CollisionSnapshot?)?)
        w.query(Components::FoliageField3D) do |entity, field|
          next if entity.dead?
          if pending = @pending[entity.object_id]?
            next if pending.field == field && (!field.exclude_colliders? || pending.collider_sig == collider_sig)
          end
          prev = @built[entity.object_id]?
          if prev.nil? || prev[0] != field || (field.exclude_colliders? && prev[1] != collider_sig) ||
             !entity.has_component?(Components::Drawables3D)
            snapshots ||= {w.resource?(TerrainSampler).try(&.snapshot(w)), w.resource?(CollisionWorld3D).try(&.snapshot(w))}
            terrain, collision = snapshots
            origin = @scene.world_position_3d(entity)
            future = w.jobs.submit { Foliage3DPlugin.scatter(field, origin, terrain, collision) }
            @pending[entity.object_id] = Pending.new(entity, field, collider_sig, future)
          end
        end
        attach_finished
      end
    end

    def close(world : Garnet::World) : Nil
      @built.clear
      @pending.clear
    end

    private def attach_finished : Nil
      @pending.reject! do |id, pending|
        next false unless pending.future.done?
        attach(pending.entity, pending.field, pending.future.wait) unless pending.entity.dead?
        @built[id] = {pending.field, pending.collider_sig}
        true
      end
    end

    private def sync_environment_uniforms(world : Garnet::World) : Nil
      interactor = Garnet::Math::Vec3.new
      radius = 0_f32
      world.query(Components::CharacterController3D, Components::Transform3D) do |entity, ctrl, _|
        next if entity.dead?
        interactor = @scene.world_position_3d(entity)
        radius = ctrl.radius + 0.55_f32
        break
      end

      world.query(Components::Environment3D) do |entity, env_comp|
        next if entity.dead?
        env = env_comp.environment
        updated = Garnet::Graphics::Environment3D.new(
          env.ambient, env.lights, env.fog, env.ground_fog,
          time: @elapsed,
          wind_direction: env.wind_direction,
          wind_strength: env.wind_strength,
          interactor: interactor,
          interactor_radius: radius,
        )
        entity << Components::Environment3D.new(updated)
      end
    end

    private def collider_signature(world : Garnet::World) : UInt64
      hash = 14695981039346656037_u64
      world.query(Components::Collider3D) do |entity, col|
        next if entity.dead? || !col.solid?
        pos = @scene.world_position_3d(entity)
        hash = (hash ^ entity.object_id) &* 1099511628211_u64
        hash = (hash ^ (pos.x * 10).round.to_i64.to_u64!) &* 1099511628211_u64
        hash = (hash ^ (pos.z * 10).round.to_i64.to_u64!) &* 1099511628211_u64
        hash = (hash ^ col.hash) &* 1099511628211_u64
      end
      hash
    end

    private def attach(entity : Garnet::Entity, field : Components::FoliageField3D, scatter : Scatter) : Nil
      if scatter.positions.empty?
        entity.delete(Components::Drawables3D)
        return
      end
      mesh = G::Mesh3D.new(
        G::Stream(Float32).new(scatter.positions),
        G::Stream(UInt32).new(scatter.indices),
        uvs: G::Stream(Float32).new(scatter.uvs),
        normals: G::Stream(Float32).new(scatter.normals),
      )
      tex = field.texture || field.texture_asset.try { |id| @texture_resolver.try(&.call(id)) }
      material = if tex
                   G::Materials3D.foliage_wind(tex, field.mode,
                     sway_amplitude: field.sway_amplitude,
                     translucency: field.translucency,
                     tint: field.tint)
                 else
                   G::Material3D.new(field.tint, nil, alpha: G::Alpha3D::Opaque, double_sided: true, casts_shadow: false)
                 end
      entity << Components::Drawables3D.new([G::Draw3D.new(mesh, material: material)])
    end

    # Scatters *field* placed at *origin* over *terrain*, avoiding
    # *collision*: a stratified, jittered grid of blades in one mesh. Pure,
    # so it runs on any thread.
    def self.scatter(field : Components::FoliageField3D, origin : Garnet::Math::Vec3,
                     terrain : TerrainSnapshot?, collision : CollisionSnapshot?) : Scatter
      scattered = Scatter.new([] of Float32, [] of Float32, [] of Float32, [] of UInt32)
      rng = Random.new(field.seed)
      # Stratified jittered grid produces plush, continuous meadow coverage
      # without clumping or barren gaps, all in a single merged Mesh3D draw.
      target_count = field.count.clamp(1, 30000)
      step = ::Math.sqrt((field.width.to_f64 * field.depth.to_f64) / target_count.to_f64).to_f32.clamp(0.45_f32, 8.0_f32)
      cols = {(field.width / step).ceil.to_i, 1}.max
      rows = {(field.depth / step).ceil.to_i, 1}.max
      rows.times do |gz|
        cols.times do |gx|
          scatter_cell(scattered, field, origin, terrain, collision, rng, step, gx, gz)
        end
      end
      scattered
    end

    private def self.scatter_cell(scattered : Scatter, field : Components::FoliageField3D, origin : Garnet::Math::Vec3,
                                  terrain : TerrainSnapshot?, collision : CollisionSnapshot?, rng : Random,
                                  step : Float32, gx : Int32, gz : Int32) : Nil
      half_w = field.width * 0.5_f32
      half_d = field.depth * 0.5_f32
      jx = (rng.rand.to_f32 - 0.5_f32) * step * 0.82_f32
      jz = (rng.rand.to_f32 - 0.5_f32) * step * 0.82_f32
      lx = -half_w + (gx.to_f32 + 0.5_f32) * step + jx
      lz = -half_d + (gz.to_f32 + 0.5_f32) * step + jz
      return if lx.abs > half_w || lz.abs > half_d
      wx = origin.x + lx
      wz = origin.z + lz
      wy = terrain.try(&.sample_height(wx, wz)) || origin.y
      return if wy < field.min_y || wy > field.max_y

      normal = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)
      grass_scale = 1.0_f32
      gw = 1.0_f32
      if terrain
        n = terrain.sample_normal(wx, wz)
        return if (1.0_f32 - n.y) > field.max_slope
        # Blend terrain normal toward upward hemisphere for seamless hillside shading
        bnx = n.x * 0.55_f32; bny = 1.0_f32; bnz = n.z * 0.55_f32
        nlen = ::Math.sqrt((bnx * bnx + bny * bny + bnz * bnz).to_f64).to_f32
        normal = Garnet::Math::Vec3.new(bnx / nlen, bny / nlen, bnz / nlen)
        if field.min_grass_weight > 0_f32 && (sampled_g = terrain.sample_splat_green(wx, wz))
          gw = sampled_g
          return if gw < field.min_grass_weight
          feather_end = field.min_grass_weight + 0.24_f32
          if gw < feather_end
            keep = (gw - field.min_grass_weight) / 0.24_f32
            return if rng.rand.to_f32 > keep
            grass_scale = 0.56_f32 + 0.44_f32 * keep
          end
        end
      end
      return if field.exclude_colliders? && collision && collision.blocked?(wx, wz, field.collider_padding)

      ly = wy - origin.y - 0.05_f32
      scale = (0.82_f32 + rng.rand.to_f32 * 0.36_f32) * grass_scale
      yaw = (rng.rand.to_f32 - 0.5_f32) * 0.72_f32
      hw = field.blade_width * 0.5_f32 * scale
      bh = field.blade_height * scale
      flip = rng.rand.to_f32 > 0.5_f32
      # Primary strip with gentle camera-facing tilt + interleaved cross-strip on dense cells
      strips = (((gx + gz) & 1) == 0 && gw > 0.45_f32) ? 2 : 1
      strips.times do |quad|
        a = quad == 0 ? yaw : yaw + (flip ? 0.68_f32 : -0.68_f32)
        ox = quad == 0 ? 0_f32 : (rng.rand.to_f32 - 0.5_f32) * 0.22_f32
        oz = quad == 0 ? 0_f32 : (rng.rand.to_f32 - 0.5_f32) * 0.22_f32
        shw = quad == 0 ? hw : hw * 0.88_f32
        sbh = quad == 0 ? bh : bh * 0.86_f32
        mirrored = quad == 0 ? flip : !flip
        u0 = mirrored ? 1_f32 : 0_f32
        add_blade(scattered, lx + ox, ly, lz + oz, a, shw, sbh, normal, u0)
      end
    end

    private def self.add_blade(scattered : Scatter, px : Float32, ly : Float32, pz : Float32, angle : Float32,
                               shw : Float32, sbh : Float32, normal : Garnet::Math::Vec3, u0 : Float32) : Nil
      ca = ::Math.cos(angle).to_f32
      sa = ::Math.sin(angle).to_f32
      tilt = 0.14_f32
      ux = -sa * sbh * tilt; uy = sbh * 0.99_f32; uz = ca * sbh * tilt
      positions = scattered.positions
      base = (positions.size // 3).to_u32
      positions << (px - ca * shw) << ly << (pz - sa * shw)
      positions << (px + ca * shw) << ly << (pz + sa * shw)
      positions << (px + ca * shw + ux) << (ly + uy) << (pz + sa * shw + uz)
      positions << (px - ca * shw + ux) << (ly + uy) << (pz - sa * shw + uz)
      4.times { scattered.normals << normal.x << normal.y << normal.z }
      u1 = 1_f32 - u0
      scattered.uvs << u0 << 1_f32 << u1 << 1_f32 << u1 << 0_f32 << u0 << 0_f32
      scattered.indices << base << (base + 1_u32) << (base + 2_u32)
      scattered.indices << base << (base + 2_u32) << (base + 3_u32)
    end
  end
end
