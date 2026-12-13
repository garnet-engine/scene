class Garnet::Scene
  # Configuration for automatic runtime QEM LOD generation and distant-object
  # crushing (`Drawables3D.auto_lod`, `LODGroup3D.auto`, `Model3DLoaderPlugin`).
  record AutoLODConfig3D,
    ratios : Array(Float32) = [1.0_f32, 0.5_f32, 0.22_f32, 0.08_f32],
    screen_fractions : Array(Float32) = [0.35_f32, 0.14_f32, 0.05_f32, 0.0_f32],
    min_triangles : Int32 = 256,
    hysteresis : Float32 = 0.02_f32,
    cull_fraction : Float32 = 0.008_f32,
    shadow_lod_bias : Int32 = 1,
    shadow_cull_fraction : Float32 = 0.02_f32,
    distant_mip_bias : Float32 = 1.0_f32,
    preserve_seams : Bool = true,
    lock_boundaries : Bool = false do
    def screen_fraction_for(index : Int32, count : Int32) : Float32
      return 0_f32 if count <= 1 || index >= count - 1
      if frac = @screen_fractions[index]?
        frac
      else
        (0.35_f32 / (2.5_f32 ** index)).clamp(0.01_f32, 0.9_f32)
      end
    end
  end

  module Components
    # Single detail tier in a multi-draw LOD chain (`Drawables3D.with_lods`).
    #
    # *min_screen_fraction* is the minimum projected vertical screen height
    # fraction (`0..1`) at which this tier stays active; below it the next
    # coarser level is selected.
    record LODDrawablesLevel3D,
      draws : Array(G::Draw3D),
      min_screen_fraction : Float32 = 0_f32,
      error : Float32 = 0_f32

    # Scene-root quality and distant-object crushing policy applied during 3D
    # extraction to all `LODGroup3D` and LOD-enabled `Drawables3D` entities.
    #
    # * `lod_bias`: multiplier applied to projected screen fraction (`< 1.0`
    #   switches to coarser LODs earlier; `> 1.0` preserves detail further).
    # * `min_lod`: minimum active LOD tier index (e.g. `1` skips LOD0 on
    #   constrained hardware).
    # * `cull_fraction`: global minimum screen-height fraction floor below
    #   which distant LOD objects are culled.
    # * `shadow_lod_bias`: extra LOD tiers dropped during shadow-map passes.
    # * `shadow_cull_fraction`: minimum screen-height fraction to cast shadows.
    struct LODSettings3D < Garnet::Component
      getter lod_bias : Float32
      getter min_lod : Int32
      getter cull_fraction : Float32
      getter shadow_lod_bias : Int32
      getter shadow_cull_fraction : Float32

      def initialize(lod_bias : Number = 1.0_f32, *,
                     @min_lod : Int32 = 0,
                     cull_fraction : Number = 0.0_f32,
                     @shadow_lod_bias : Int32 = 1,
                     shadow_cull_fraction : Number = 0.0_f32)
        @lod_bias = lod_bias.to_f32
        @cull_fraction = cull_fraction.to_f32
        @shadow_cull_fraction = shadow_cull_fraction.to_f32
        raise ArgumentError.new("LODSettings3D lod_bias must be positive and finite") unless @lod_bias.finite? && @lod_bias > 0_f32
        raise ArgumentError.new("LODSettings3D min_lod must be nonnegative") if @min_lod < 0
        raise ArgumentError.new("LODSettings3D shadow_lod_bias must be nonnegative") if @shadow_lod_bias < 0
        raise ArgumentError.new("LODSettings3D cull_fraction must be finite and nonnegative") unless @cull_fraction.finite? && @cull_fraction >= 0_f32
        raise ArgumentError.new("LODSettings3D shadow_cull_fraction must be finite and nonnegative") unless @shadow_cull_fraction.finite? && @shadow_cull_fraction >= 0_f32
      end

      def self.ultra : self
        new(1.35_f32, min_lod: 0, cull_fraction: 0.004_f32, shadow_lod_bias: 0, shadow_cull_fraction: 0.01_f32)
      end

      def self.high : self
        new(1.0_f32, min_lod: 0, cull_fraction: 0.008_f32, shadow_lod_bias: 1, shadow_cull_fraction: 0.02_f32)
      end

      def self.medium : self
        new(0.75_f32, min_lod: 0, cull_fraction: 0.014_f32, shadow_lod_bias: 2, shadow_cull_fraction: 0.035_f32)
      end

      def self.low : self
        new(0.55_f32, min_lod: 1, cull_fraction: 0.022_f32, shadow_lod_bias: 2, shadow_cull_fraction: 0.05_f32)
      end
    end

    # Single detail tier in a `LODGroup3D`.
    #
    # *min_screen_fraction* is the minimum projected vertical screen height
    # fraction (`0..1`) at which this tier stays active; below it the next
    # coarser level is selected.
    record LODLevel3D,
      mesh : G::Mesh3D,
      material : G::Material3D = G::Material3D.new,
      min_screen_fraction : Float32 = 0_f32

    # Discrete multi-LOD 3D drawable with screen-size threshold selection and
    # hysteresis band to prevent boundary popping.
    struct LODGroup3D < Garnet::Component
      getter levels : Array(LODLevel3D)
      getter hysteresis : Float32
      getter cull_fraction : Float32
      getter shadow_lod_bias : Int32
      getter shadow_cull_fraction : Float32

      def initialize(levels : Enumerable(LODLevel3D), *,
                     hysteresis : Number = 0.02_f32,
                     cull_fraction : Number = 0_f32,
                     @shadow_lod_bias : Int32 = 1,
                     shadow_cull_fraction : Number = 0_f32)
        list = levels.to_a
        raise ArgumentError.new("LODGroup3D requires at least one level") if list.empty?
        h = hysteresis.to_f32
        c = cull_fraction.to_f32
        sc = shadow_cull_fraction.to_f32
        raise ArgumentError.new("LODGroup3D hysteresis must be finite and nonnegative") unless h.finite? && h >= 0_f32
        raise ArgumentError.new("LODGroup3D cull_fraction must be finite and nonnegative") unless c.finite? && c >= 0_f32
        raise ArgumentError.new("LODGroup3D shadow_cull_fraction must be finite and nonnegative") unless sc.finite? && sc >= 0_f32
        raise ArgumentError.new("LODGroup3D shadow_lod_bias must be nonnegative") if @shadow_lod_bias < 0
        @levels = list.sort_by { |level| -level.min_screen_fraction }
        @hysteresis = h
        @cull_fraction = c
        @shadow_cull_fraction = sc
      end

      # Builds a multi-tier `LODGroup3D` automatically from a high-detail *mesh*
      # using UV-seam-safe QEM simplification.
      def self.auto(mesh : G::Mesh3D, material : G::Material3D = G::Material3D.new,
                    config : AutoLODConfig3D = AutoLODConfig3D.new) : self
        tris = mesh.indices.size // 3
        if tris < config.min_triangles || config.ratios.size <= 1
          return new([LODLevel3D.new(mesh, material, 0_f32)],
            hysteresis: config.hysteresis, cull_fraction: config.cull_fraction,
            shadow_lod_bias: config.shadow_lod_bias, shadow_cull_fraction: config.shadow_cull_fraction)
        end
        chain = G::MeshSimplifier.build_lod_chain(
          mesh, config.ratios,
          preserve_seams: config.preserve_seams,
          lock_boundaries: config.lock_boundaries,
        )
        levels = chain.map_with_index do |entry, idx|
          tier_mat = (idx >= 2 && config.distant_mip_bias > 0_f32) ? Scene.bias_material_lod(material, config.distant_mip_bias * (idx - 1)) : material
          LODLevel3D.new(entry.mesh, tier_mat, config.screen_fraction_for(idx, chain.size))
        end
        new(levels,
          hysteresis: config.hysteresis,
          cull_fraction: config.cull_fraction,
          shadow_lod_bias: config.shadow_lod_bias,
          shadow_cull_fraction: config.shadow_cull_fraction)
      end

      # Selects the active LOD level index for a projected vertical screen
      # height fraction (`0..1`), or `nil` when culled below `#cull_fraction`.
      # Passing *previous* applies `#hysteresis` around transition thresholds.
      def select_level(screen_fraction : Float32, previous : Int32? = nil, *,
                       settings : LODSettings3D? = nil, shadow_pass : Bool = false) : Int32?
        bias = settings ? settings.lod_bias : 1.0_f32
        effective = (screen_fraction * bias).clamp(0_f32, 1_f32)
        return if culled?(effective, previous, settings, shadow_pass)

        chosen = match_threshold(effective, shadow_pass ? nil : previous)
        apply_lod_bounds(chosen, settings, shadow_pass)
      end

      private def culled?(effective : Float32, previous : Int32?, settings : LODSettings3D?, shadow_pass : Bool) : Bool
        cull_floor = settings ? {@cull_fraction, settings.cull_fraction}.max : @cull_fraction
        if shadow_pass
          shadow_cull = settings ? {@shadow_cull_fraction, settings.shadow_cull_fraction, cull_floor}.max : {@shadow_cull_fraction, cull_floor}.max
          shadow_cull > 0_f32 && effective < shadow_cull
        elsif cull_floor > 0_f32
          cull_band = {@hysteresis, cull_floor * 0.5_f32}.min
          cutoff = previous ? cull_floor - cull_band : cull_floor
          effective < cutoff
        else
          false
        end
      end

      private def match_threshold(effective : Float32, previous : Int32?) : Int32
        @levels.each_with_index do |level, idx|
          threshold = level.min_screen_fraction
          if previous
            delta = previous <= idx ? -@hysteresis : @hysteresis
            threshold = (threshold + delta).clamp(0_f32, 1_f32)
          end
          return idx if effective >= threshold
        end
        @levels.size - 1
      end

      private def apply_lod_bounds(chosen : Int32, settings : LODSettings3D?, shadow_pass : Bool) : Int32
        min_idx = settings ? settings.min_lod : 0
        chosen = min_idx if chosen < min_idx
        if shadow_pass
          extra = settings ? {@shadow_lod_bias, settings.shadow_lod_bias}.max : @shadow_lod_bias
          chosen += extra
        end
        chosen.clamp(0, @levels.size - 1)
      end
    end

    # Distance-based visibility range (`[min_distance, max_distance]`) for a 3D
    # entity. Entities outside the range skip 3D draw extraction.
    struct VisibilityRange3D < Garnet::Component
      getter min_distance : Float32
      getter max_distance : Float32
      getter fade_margin : Float32

      def initialize(min_distance : Number = 0_f32, max_distance : Number = Float32::INFINITY,
                     *, fade_margin : Number = 0_f32)
        @min_distance = min_distance.to_f32
        @max_distance = max_distance.to_f32
        @fade_margin = fade_margin.to_f32
        raise ArgumentError.new("VisibilityRange3D min_distance must be nonnegative") if @min_distance < 0_f32 || @min_distance.nan?
        raise ArgumentError.new("VisibilityRange3D max_distance must be >= min_distance") if @max_distance < @min_distance || @max_distance.nan?
        raise ArgumentError.new("VisibilityRange3D fade_margin must be nonnegative") if @fade_margin < 0_f32 || @fade_margin.nan?
      end

      def visible_at?(distance : Float32) : Bool
        distance >= @min_distance && distance <= @max_distance
      end

      # Smooth visibility weight in `0..1` accounting for `#fade_margin`.
      def fade_factor(distance : Float32) : Float32
        return 0_f32 unless visible_at?(distance)
        return 1_f32 if @fade_margin <= 0_f32
        near_alpha = @min_distance > 0_f32 ? ((distance - @min_distance) / @fade_margin).clamp(0_f32, 1_f32) : 1_f32
        far_alpha = @max_distance.finite? ? ((@max_distance - distance) / @fade_margin).clamp(0_f32, 1_f32) : 1_f32
        {near_alpha, far_alpha}.min
      end
    end

    # Marks a 3D entity as an occlusion caster for software Hi-Z occlusion
    # culling (`OcclusionCulling3D`). Uses *mesh* when supplied, otherwise falls
    # back to the entity's `MeshDrawable3D`.
    struct Occluder3D < Garnet::Component
      getter mesh : G::Mesh3D?

      def initialize(@mesh : G::Mesh3D? = nil)
      end
    end

    # Root-level component enabling conservative software Hi-Z occlusion culling
    # (`Garnet::Graphics::OcclusionCuller3D`) against `Occluder3D` entities
    # during 3D scene extraction.
    struct OcclusionCulling3D < Garnet::Component
      getter width : Int32
      getter height : Int32

      def initialize(@width : Int32 = 128, @height : Int32 = 64)
        raise ArgumentError.new("OcclusionCulling3D dimensions must be positive") unless @width > 0 && @height > 0
      end
    end

    # Screen-space reflections configuration attached to a 3D scene root.
    struct SSR3D < Garnet::Component
      getter settings : G::SSR3D

      def initialize(@settings : G::SSR3D = G::SSR3D.new)
      end
    end

    # Temporal anti-aliasing configuration attached to a 3D scene root.
    struct TAA3D < Garnet::Component
      getter settings : G::TAA3D

      def initialize(@settings : G::TAA3D = G::TAA3D.new)
      end
    end

    # Spatial/temporal upscaling configuration attached to a 3D scene root.
    struct Upscaler3D < Garnet::Component
      getter settings : G::Upscaler3D

      def initialize(@settings : G::Upscaler3D = G::Upscaler3D.new)
      end
    end
  end

  @lod_history = {} of UInt64 => Int32

  # Selects and caches the active LOD index for *entity* with hysteresis across frames.
  def select_lod(entity : Entity, group : Components::LODGroup3D, screen_fraction : Float32,
                 settings : Components::LODSettings3D? = nil, *, shadow_pass : Bool = false) : Int32?
    if shadow_pass
      return group.select_level(screen_fraction, nil, settings: settings, shadow_pass: true)
    end
    key = G.cache_key(entity)
    previous = @lod_history[key]?
    selected = group.select_level(screen_fraction, previous, settings: settings, shadow_pass: false)
    if selected
      @lod_history[key] = selected
    else
      @lod_history.delete(key)
    end
    selected
  end

  # Selects and caches the active LOD tier for a multi-draw `Drawables3D` entity.
  def select_drawables_lod(entity : Entity, model : Components::Drawables3D, screen_fraction : Float32,
                           settings : Components::LODSettings3D? = nil, *, shadow_pass : Bool = false) : Int32?
    if shadow_pass
      return model.select_lod_level(screen_fraction, nil, settings: settings, shadow_pass: true)
    end
    key = G.cache_key(entity)
    previous = @lod_history[key]?
    selected = model.select_lod_level(screen_fraction, previous, settings: settings, shadow_pass: false)
    if selected
      @lod_history[key] = selected
    else
      @lod_history.delete(key)
    end
    selected
  end

  # Computes a combined local `Bounds3D` covering every draw in *draws*.
  def self.combined_bounds(draws : Indexable(G::Draw3D)) : Garnet::Math::Bounds3D
    return Garnet::Math::Bounds3D.new(Garnet::Math::Vec3.zero, Garnet::Math::Vec3.zero) if draws.empty?
    min_x = min_y = min_z = Float32::INFINITY
    max_x = max_y = max_z = -Float32::INFINITY
    draws.each do |draw|
      b = draw.mesh.bounds
      {b.minimum.x, b.maximum.x}.each do |coord_x|
        {b.minimum.y, b.maximum.y}.each do |coord_y|
          {b.minimum.z, b.maximum.z}.each do |coord_z|
            wx, wy, wz, _ = draw.transform.transform(coord_x, coord_y, coord_z, 1_f32)
            min_x = wx if wx < min_x
            max_x = wx if wx > max_x
            min_y = wy if wy < min_y
            max_y = wy if wy > max_y
            min_z = wz if wz < min_z
            max_z = wz if wz > max_z
          end
        end
      end
    end
    return Garnet::Math::Bounds3D.new(Garnet::Math::Vec3.zero, Garnet::Math::Vec3.zero) unless min_x.finite?
    Garnet::Math::Bounds3D.new(
      Garnet::Math::Vec3.new(min_x, min_y, min_z),
      Garnet::Math::Vec3.new(max_x, max_y, max_z),
    )
  end

  # Returns a copy of *material* with mipmap *lod_bias* added to mipmapped base
  # and PBR texture samplers (for coarse distant LOD tiers to cut texture
  # bandwidth while keeping full PBR maps intact).
  def self.bias_material_lod(material : G::Material3D, lod_bias : Float32) : G::Material3D
    return material if lod_bias <= 0_f32
    base_sampler = bias_sampler_lod(material.sampler, lod_bias)
    phys = material.physical.try do |physical|
      G::PhysicalMaterial3D.new(
        metallic: physical.metallic, roughness: physical.roughness, emission: physical.emission,
        metallic_roughness_map: physical.metallic_roughness_map.try { |map| G::MaterialMap3D.new(map.texture, bias_sampler_lod(map.sampler, lod_bias), uv_set: map.uv_set) },
        normal_map: physical.normal_map.try { |map| G::MaterialMap3D.new(map.texture, bias_sampler_lod(map.sampler, lod_bias), uv_set: map.uv_set) },
        occlusion_map: physical.occlusion_map.try { |map| G::MaterialMap3D.new(map.texture, bias_sampler_lod(map.sampler, lod_bias), uv_set: map.uv_set) },
        emissive_map: physical.emissive_map.try { |map| G::MaterialMap3D.new(map.texture, bias_sampler_lod(map.sampler, lod_bias), uv_set: map.uv_set) },
        normal_scale: physical.normal_scale, occlusion_strength: physical.occlusion_strength,
      )
    end
    G::Material3D.new(
      material.tint, material.texture, base_sampler, material.alpha, material.cutoff,
      material.unlit?, material.double_sided?, region: material.region, program: material.program,
      parameters: material.parameters, casts_shadow: material.casts_shadow?, physical: phys,
      outline_pixels: material.outline_pixels, outline_distance: material.outline_distance,
      soft_depth: material.soft_depth, reads_scene_depth: material.reads_scene_depth?,
      depth_write: material.depth_write?, receives_planar_reflection: material.receives_planar_reflection?,
      uv_set: material.uv_set, lightmap: material.lightmap, vertex: material.vertex,
    )
  end

  private def self.bias_sampler_lod(sampler : G::Sampler3D, lod_bias : Float32) : G::Sampler3D
    return sampler unless sampler.mipmapped?
    G::Sampler3D.new(
      sampler.mag, sampler.wrap_u, sampler.wrap_v,
      min: sampler.min, mag: sampler.mag, mip: sampler.mip,
      anisotropy: sampler.anisotropy,
      lod_bias: sampler.lod_bias + lod_bias,
      min_lod: sampler.min_lod,
      max_lod: sampler.max_lod,
    )
  end

  # Estimates the projected vertical screen-height fraction (`0..1`) of a local
  # `Bounds3D` transformed by *world* under *camera_world* and *projection*.
  def self.projected_screen_fraction(bounds : Garnet::Math::Bounds3D, world : Garnet::Math::Mat4,
                                     camera_world : Garnet::Math::Mat4,
                                     projection : Garnet::Math::Mat4) : Float32
    center = bounds.center
    wx, wy, wz, _ = world.transform(center.x, center.y, center.z, 1_f32)
    ext = (bounds.maximum - bounds.minimum) * 0.5_f32
    sx = ::Math.sqrt(world[0, 0] ** 2 + world[1, 0] ** 2 + world[2, 0] ** 2).to_f32
    sy = ::Math.sqrt(world[0, 1] ** 2 + world[1, 1] ** 2 + world[2, 1] ** 2).to_f32
    sz = ::Math.sqrt(world[0, 2] ** 2 + world[1, 2] ** 2 + world[2, 2] ** 2).to_f32
    radius = ::Math.sqrt((ext.x * sx) ** 2 + (ext.y * sy) ** 2 + (ext.z * sz) ** 2).to_f32
    return 0_f32 if radius <= 1e-6_f32

    up = Garnet::Math::Vec3.new(camera_world[0, 1], camera_world[1, 1], camera_world[2, 1]).normalized
    _, cy0, _, cw0 = projection.transform(wx - up.x * radius, wy - up.y * radius, wz - up.z * radius, 1_f32)
    _, cy1, _, cw1 = projection.transform(wx + up.x * radius, wy + up.y * radius, wz + up.z * radius, 1_f32)
    return 1_f32 if cw0 <= 1e-4_f32 || cw1 <= 1e-4_f32
    ndc_height = (cy1 / cw1 - cy0 / cw0).abs.to_f32
    (ndc_height * 0.5_f32).clamp(0_f32, 1_f32)
  end
end
