class Garnet::Scene
  module Components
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

      def initialize(levels : Enumerable(LODLevel3D), *,
                     hysteresis : Number = 0.02_f32,
                     cull_fraction : Number = 0_f32)
        list = levels.to_a
        raise ArgumentError.new("LODGroup3D requires at least one level") if list.empty?
        h = hysteresis.to_f32
        c = cull_fraction.to_f32
        raise ArgumentError.new("LODGroup3D hysteresis must be finite and nonnegative") unless h.finite? && h >= 0_f32
        raise ArgumentError.new("LODGroup3D cull_fraction must be finite and nonnegative") unless c.finite? && c >= 0_f32
        @levels = list.sort_by { |level| -level.min_screen_fraction }
        @hysteresis = h
        @cull_fraction = c
      end

      # Selects the active LOD level index for a projected vertical screen
      # height fraction (`0..1`), or `nil` when culled below `#cull_fraction`.
      # Passing *previous* applies `#hysteresis` around transition thresholds.
      def select_level(screen_fraction : Float32, previous : Int32? = nil) : Int32?
        if @cull_fraction > 0_f32
          cull_band = {@hysteresis, @cull_fraction * 0.5_f32}.min
          cutoff = previous ? @cull_fraction - cull_band : @cull_fraction
          return if screen_fraction < cutoff
        end

        chosen = @levels.size - 1
        @levels.each_with_index do |level, idx|
          threshold = level.min_screen_fraction
          if previous
            if previous <= idx
              threshold = (threshold - @hysteresis).clamp(0_f32, 1_f32)
            else
              threshold = (threshold + @hysteresis).clamp(0_f32, 1_f32)
            end
          end
          if screen_fraction >= threshold
            chosen = idx
            break
          end
        end
        chosen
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
  def select_lod(entity : Entity, group : Components::LODGroup3D, screen_fraction : Float32) : Int32?
    key = G.cache_key(entity)
    previous = @lod_history[key]?
    selected = group.select_level(screen_fraction, previous)
    if selected
      @lod_history[key] = selected
    else
      @lod_history.delete(key)
    end
    selected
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
