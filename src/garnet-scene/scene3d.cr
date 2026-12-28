class Garnet::Scene
  module Components
    # Projection settings for a 3D camera entity. Place the entity with
    # `Transform3D`; the camera looks down its local -Z axis with +Y up.
    #
    # ```
    # camera = world.spawn(Camera3D.perspective(1.0),
    #   Transform3D.look_at(Vec3.new(0, 4, 10), Vec3.new(0, 0, 0)))
    # ```
    struct Camera3D < Garnet::Component
      getter? orthographic : Bool
      getter near : Float32, far : Float32
      getter vertical : Float32

      private def initialize(@orthographic, @vertical, @near, @far)
        projection(1_f32)
      end

      # Orthographic projection showing *height* world units vertically.
      def self.orthographic(height : Number, near : Number = 0.1, far : Number = 100) : self
        new(true, height.to_f32, near.to_f32, far.to_f32)
      end

      # Perspective projection with a vertical field of view of *fov_y* radians.
      def self.perspective(fov_y : Number, near : Number = 0.1, far : Number = 100) : self
        new(false, fov_y.to_f32, near.to_f32, far.to_f32)
      end

      def projection(aspect : Float32, *, far : Float32 = @far) : Garnet::Math::Mat4
        if orthographic?
          Garnet::Math::Mat4.orthographic(vertical * aspect, vertical, near, far)
        else
          Garnet::Math::Mat4.perspective(vertical, aspect, near, far)
        end
      end
    end

    struct MeshDrawable3D < Garnet::Component
      getter mesh : G::Mesh3D
      getter material : G::Material3D

      def initialize(@mesh, @material = G::Material3D.new)
      end
    end

    # Draws the entity's meshes (`MeshDrawable3D`, `Drawables3D`) with fragment
    # *program* and its *parameters* in place of their materials' own
    # programs, keeping every other material setting. The editor edits the
    # parameters through the schema `SceneData::ShaderMaterials` derives from
    # the program's reflected fields.
    struct ShaderMaterial3D < Garnet::Component
      getter program : G::Fragment3D
      # The parameter values, or nil when the program declares none.
      getter parameters : G::ShaderParameters?

      def initialize(@program, parameters : G::ShaderParameters? = nil)
        if program.parameter_size == 0
          raise ArgumentError.new("#{program.name} declares no parameters") if parameters
          @parameters = nil
        else
          values = parameters || program.default_parameters || raise ArgumentError.new("#{program.name} has no default parameters")
          unless values.size == program.parameter_size
            raise ArgumentError.new("#{program.name} takes #{program.parameter_size} bytes of parameters, not #{values.size}")
          end
          @parameters = values
        end
      end

      # *material* drawn by this program.
      def apply(material : G::Material3D) : G::Material3D
        material.with_program(program, parameters)
      end
    end

    # Capture local X-right, Y-down scene contents onto a world-space plane.
    struct Plane2D < Garnet::Component
      getter target : G::RenderTarget
      getter width : Float32, height : Float32
      getter material : G::Material3D

      def initialize(@target, @width, @height, @material = G::Material3D.new(unlit: true, alpha: :blend))
        unless {width, height}.all? { |value| value.finite? && value > 0 } && !material.texture
          raise ArgumentError.new("Expected positive plane dimensions and a material without a texture")
        end
      end
    end

    struct View3D < Garnet::Component
      getter source : Entity, camera : Entity, target : G::RenderTarget, clear : Garnet::Color

      def initialize(@source, @camera, @target, @clear = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32))
      end
    end

    # A model pose or procedural group contributes local draws through the same hierarchy.
    #
    # Optionally carries a multi-tier LOD chain (`Drawables3D.with_lods` /
    # `Drawables3D.auto_lod`) so high-poly models render at full fidelity up close
    # and progressively simplify, bias mipmaps, drop shadow detail, or cull in
    # the distance. `#each` and `#size` always reflect LOD0 (full fidelity).
    struct Drawables3D < Garnet::Component
      @draws : Array(G::Draw3D)
      getter lod_levels : Array(LODDrawablesLevel3D)?
      getter lod_bounds : Garnet::Math::Bounds3D?
      getter hysteresis : Float32
      getter cull_fraction : Float32
      getter shadow_lod_bias : Int32
      getter shadow_cull_fraction : Float32

      def initialize(draws : Enumerable(G::Draw3D))
        @draws = draws.to_a.dup
        @lod_levels = nil
        @lod_bounds = nil
        @hysteresis = 0.02_f32
        @cull_fraction = 0_f32
        @shadow_lod_bias = 1
        @shadow_cull_fraction = 0_f32
      end

      # Takes *draws* without copying it, for a caller that builds a fresh
      # array each frame and never touches it again.
      def self.adopt(draws : Array(G::Draw3D)) : self
        new(draws, adopt: true)
      end

      # Creates a multi-LOD `Drawables3D` from pre-built detail tiers sorted by
      # descending `min_screen_fraction`. LOD0 is always exposed via `#each` and `#size`.
      def self.with_lods(levels : Enumerable(LODDrawablesLevel3D), *,
                         hysteresis : Number = 0.02_f32,
                         cull_fraction : Number = 0_f32,
                         shadow_lod_bias : Int32 = 1,
                         shadow_cull_fraction : Number = 0_f32) : self
        list = levels.to_a
        raise ArgumentError.new("Drawables3D.with_lods requires at least one level") if list.empty?
        h = hysteresis.to_f32
        c = cull_fraction.to_f32
        sc = shadow_cull_fraction.to_f32
        raise ArgumentError.new("LOD hysteresis must be finite and nonnegative") unless h.finite? && h >= 0_f32
        raise ArgumentError.new("LOD cull_fraction must be finite and nonnegative") unless c.finite? && c >= 0_f32
        raise ArgumentError.new("LOD shadow_cull_fraction must be finite and nonnegative") unless sc.finite? && sc >= 0_f32
        raise ArgumentError.new("LOD shadow_lod_bias must be nonnegative") if shadow_lod_bias < 0
        sorted = list.sort_by { |level| -level.min_screen_fraction }
        lod0 = sorted.first.draws
        bounds = Scene.combined_bounds(lod0)
        new(lod0, sorted, bounds, h, c, shadow_lod_bias, sc)
      end

      # Builds automatic QEM LOD levels for *draws* according to *config*.
      # Returns a single-tier `Drawables3D` when total static triangles are below
      # `config.min_triangles`.
      def self.auto_lod(draws : Enumerable(G::Draw3D), config : AutoLODConfig3D = AutoLODConfig3D.new) : self
        list = draws.to_a
        levels = build_auto_lod_levels(list, config)
        return new(list) if levels.size <= 1
        with_lods(levels,
          hysteresis: config.hysteresis,
          cull_fraction: config.cull_fraction,
          shadow_lod_bias: config.shadow_lod_bias,
          shadow_cull_fraction: config.shadow_cull_fraction)
      end

      # Generates progressive QEM LOD tiers for *draws* (skipping skinned or
      # morphed draws and low-poly sub-meshes below `config.min_triangles`).
      def self.build_auto_lod_levels(draws : Array(G::Draw3D), config : AutoLODConfig3D = AutoLODConfig3D.new) : Array(LODDrawablesLevel3D)
        return [LODDrawablesLevel3D.new(draws, 0_f32, 0_f32)] if draws.empty? || config.ratios.size <= 1
        static_tris = draws.sum(0) do |draw|
          (draw.skin || draw.morph_weights || !draw.mesh.morph_targets.empty?) ? 0 : (draw.mesh.indices.size // 3)
        end
        return [LODDrawablesLevel3D.new(draws, 0_f32, 0_f32)] if static_tris < config.min_triangles

        tier_count = config.ratios.size
        per_draw_chains = draws.map do |draw|
          tris = draw.mesh.indices.size // 3
          if draw.skin || draw.morph_weights || !draw.mesh.morph_targets.empty? || tris < {config.min_triangles // 4, 24}.max
            nil
          else
            G::MeshSimplifier.build_lod_chain(
              draw.mesh, config.ratios,
              preserve_seams: config.preserve_seams,
              lock_boundaries: config.lock_boundaries,
            )
          end
        end

        Array(LODDrawablesLevel3D).new(tier_count) do |tier|
          max_err = 0_f32
          tier_draws = Array(G::Draw3D).new(draws.size)
          draws.each_with_index do |draw, idx|
            chain = per_draw_chains[idx]
            mesh = if chain && (entry = chain[tier]?)
                     max_err = entry.error if entry.error > max_err
                     entry.mesh
                   else
                     draw.mesh
                   end
            mat = if tier >= 2 && config.distant_mip_bias > 0_f32
                    Scene.bias_material_lod(draw.material, config.distant_mip_bias * (tier - 1))
                  else
                    draw.material
                  end
            tier_draws << G::Draw3D.new(mesh, draw.transform, material: mat, surface: draw.surface,
              skin: draw.skin, highlighted: draw.highlighted?, morph_weights: draw.morph_weights)
          end
          LODDrawablesLevel3D.new(tier_draws, config.screen_fraction_for(tier, tier_count), max_err)
        end
      end

      protected def initialize(@draws : Array(G::Draw3D), *, adopt : Bool)
        @lod_levels = nil
        @lod_bounds = nil
        @hysteresis = 0.02_f32
        @cull_fraction = 0_f32
        @shadow_lod_bias = 1
        @shadow_cull_fraction = 0_f32
      end

      protected def initialize(@draws : Array(G::Draw3D), @lod_levels : Array(LODDrawablesLevel3D),
                               @lod_bounds : Garnet::Math::Bounds3D, @hysteresis : Float32,
                               @cull_fraction : Float32, @shadow_lod_bias : Int32,
                               @shadow_cull_fraction : Float32)
      end

      def has_lods? : Bool
        !!@lod_levels.try { |lv| lv.size > 1 }
      end

      def lod_count : Int32
        @lod_levels.try(&.size) || 1
      end

      # Selects the active LOD tier index for *screen_fraction*, or `nil` when culled.
      def select_lod_level(screen_fraction : Float32, previous : Int32? = nil, *,
                           settings : LODSettings3D? = nil, shadow_pass : Bool = false) : Int32?
        levels = @lod_levels || return 0
        bias = settings ? settings.lod_bias : 1.0_f32
        effective_fraction = (screen_fraction * bias).clamp(0_f32, 1_f32)
        cull_floor = settings ? {@cull_fraction, settings.cull_fraction}.max : @cull_fraction
        if shadow_pass
          shadow_cull = settings ? {@shadow_cull_fraction, settings.shadow_cull_fraction, cull_floor}.max : {@shadow_cull_fraction, cull_floor}.max
          return if shadow_cull > 0_f32 && effective_fraction < shadow_cull
        elsif cull_floor > 0_f32
          cull_band = {@hysteresis, cull_floor * 0.5_f32}.min
          cutoff = previous ? cull_floor - cull_band : cull_floor
          return if effective_fraction < cutoff
        end

        chosen = levels.size - 1
        levels.each_with_index do |level, idx|
          threshold = level.min_screen_fraction
          if previous && !shadow_pass
            if previous <= idx
              threshold = (threshold - @hysteresis).clamp(0_f32, 1_f32)
            else
              threshold = (threshold + @hysteresis).clamp(0_f32, 1_f32)
            end
          end
          if effective_fraction >= threshold
            chosen = idx
            break
          end
        end
        min_idx = settings ? settings.min_lod : 0
        chosen = min_idx if chosen < min_idx
        if shadow_pass
          extra = settings ? {@shadow_lod_bias, settings.shadow_lod_bias}.max : @shadow_lod_bias
          chosen += extra
        end
        chosen.clamp(0, levels.size - 1)
      end

      def each(& : G::Draw3D ->) : Nil
        @draws.each { |draw| yield draw }
      end

      def size : Int32
        @draws.size
      end
    end

    # Face the camera, optionally keeping local Y vertical.
    struct Billboard3D < Garnet::Component
      getter? upright : Bool

      def initialize(@upright = false)
      end
    end

    struct Light3D < Garnet::Component
      getter light : G::Light3D

      def initialize(@light)
      end
    end

    struct Environment3D < Garnet::Component
      getter environment : G::Environment3D

      def initialize(@environment)
      end
    end

    struct ShadowView3D < Garnet::Component
      getter camera : Entity, target : G::RenderTarget
      getter bias : Float32, strength : Float32
      getter? filtered : Bool

      def initialize(@camera, @target, @bias = 0.0015_f32, @strength = 1_f32, *, @filtered = false)
      end
    end

    struct PointShadow3D < Garnet::Component
      getter light : Entity, resolution : Int32
      getter near : Float32, bias : Float32, strength : Float32

      def initialize(@light, @resolution : Int32, @near = 0.05_f32, @bias = 0.0004_f32, @strength = 1_f32)
      end
    end

    record ShadowCaster3D, light_index : Int32, view : ShadowView3D | PointShadow3D

    struct Shadows3D < Garnet::Component
      def initialize(casters : Enumerable(ShadowCaster3D))
        @casters = casters.to_a.dup
      end

      def casters : Array(ShadowCaster3D)
        @casters.dup
      end
    end

    struct Highlight3D < Garnet::Component
    end

    # Placed on an extraction root, groups opaque draws (and shadow casters)
    # by material and mesh so backends can instance repeated geometry. Draw
    # order between different materials or meshes may change, so coplanar
    # opaque surfaces should be offset rather than relying on submission order.
    struct GroupedDraws3D < Garnet::Component
    end

    struct Outline3D < Garnet::Component
      getter style : G::Outline3D

      def initialize(@style)
      end
    end

    # Cascaded directional shadow maps fitted to the active 3D camera frustum.
    # When *towards_light* is `nil`, uses the first directional light in the
    # scene's `Environment3D`.
    struct CascadedShadow3D < Garnet::Component
      getter towards_light : Garnet::Math::Vec3?
      getter resolution : Int32
      getter cascades : Int32
      getter lambda : Float32
      getter max_distance : Float32
      getter bias : Float32
      getter strength : Float32
      getter? filtered : Bool
      getter blend : Float32
      getter depth_padding : Float32

      def initialize(@towards_light = nil, @resolution : Int32 = 1024, @cascades : Int32 = 3,
                     lambda : Number = 0.65_f32, max_distance : Number = 60_f32,
                     bias : Number = 0.0015_f32, strength : Number = 1_f32,
                     @filtered : Bool = true, blend : Number = 0.15_f32,
                     depth_padding : Number = 20_f32)
        @lambda = lambda.to_f32
        @max_distance = max_distance.to_f32
        @bias = bias.to_f32
        @strength = strength.to_f32
        @blend = blend.to_f32
        @depth_padding = depth_padding.to_f32
      end
    end

    # Screen-space horizon ambient occlusion (GTAO) attached to a 3D scene root.
    struct SSAO3D < Garnet::Component
      getter settings : G::SSAO3D

      def initialize(@settings = G::SSAO3D.new)
      end
    end

    # Screen-space contour and crease ink lines attached to a 3D scene root.
    struct Edges3D < Garnet::Component
      getter style : G::Edges3D

      def initialize(@style = G::Edges3D.new)
      end
    end

    # Planar reflection plane configuration (e.g. horizontal water at `y`).
    struct PlanarReflection3D < Garnet::Component
      getter plane : G::ClipPlane3D
      getter width : Int32, height : Int32
      getter clear : Garnet::Color?

      def initialize(@plane, @width : Int32 = 512, @height : Int32 = 288, @clear = nil)
      end
    end

    # Camera-space Depth of Field parameters evaluated against the 3D scene's depth pass.
    record DepthOfFieldConfig, focus_distance : Float32 = 12_f32, focus_range : Float32 = 4_f32,
      near_radius : Float32 = 4_f32, far_radius : Float32 = 6_f32

    # Optional 3D material & shading overrides for an entity carrying a 2D
    # `Graphics::Components::Sprite` in a 3D scene (e.g. lit, shadow-casting
    # HD-2D cutout characters with optional slight X-tilt).
    struct Sprite3DStyle < Garnet::Component
      getter? lit : Bool
      getter alpha : G::Alpha3D
      getter cutoff : Float32
      getter? casts_shadow : Bool
      getter? double_sided : Bool
      getter sampler : G::Sampler3D
      getter program : G::Fragment3D?
      getter parameters : G::ShaderParameters?
      getter tilt_x : Float32

      def initialize(*, @lit = true, @alpha = G::Alpha3D::Cutout, cutoff : Number = 0.45_f32,
                     @casts_shadow = true, @double_sided = true,
                     @sampler = G::Sampler3D.new(filter: :nearest),
                     @program = nil, @parameters = nil,
                     tilt_x : Number = 0_f32)
        @cutoff = cutoff.to_f32
        @tilt_x = tilt_x.to_f32
      end
    end

    # Camera background, independent of lens effects and the final pass.
    struct SkyMaterial3D < Garnet::Component
      FIELD = "mgSkyBasis"
      getter material : String
      getter? enabled : Bool

      def initialize(@material, @enabled = true)
      end

      # The last 16 bytes are the canvas time and blend controls.
      def self.basis_field(fragment : G::Fragment2D)
        field = fragment.parameter_fields.last? || return
        return unless field.name == FIELD && field.type == "float4" && field.count == 3
        return if field.attributes.has_key?("Group") || field.offset < 0 || field.offset % 16 != 0
        return unless field.offset.to_i64 + 64 == fragment.parameter_size
        fragment.parameter_fields.each_with_index do |other, index|
          break if index == fragment.parameter_fields.size - 1
          size = other.count ? other.stride.to_i64 * other.elements : other.size
          return if other.name == FIELD || other.offset.to_i64 + size > field.offset
        end
        field
      end

      def resolve(camera : Entity, transform : Garnet::Math::Mat4, aspect : Float32) : G::CanvasShaderPass?
        return unless enabled? && !material.empty?
        pass = camera.world.try(&.resource?(MaterialLibrary2D)).try(&.[material]?).try(&.pass) || return
        field = SkyMaterial3D.basis_field(pass.fragment) || return pass
        params = pass.parameters || return
        lens = camera[Camera3D]
        # Parallel orthographic rays all point forward. A perspective ray
        # spans the projected half-width and half-height at unit distance.
        height = lens.orthographic? ? 0_f32 : ::Math.tan(lens.vertical * 0.5_f32).to_f32
        values = Array(Float32).new(12)
        {height * aspect, height, -1_f32}.each_with_index do |scale, col|
          3.times { |row| values << transform[row, col] * scale }
          values << 1_f32
        end
        G::CanvasShaderPass.new(pass.fragment, params.with(field, values), secondary: pass.secondary, aux: pass.aux)
      end
    end

    # Optional final pass over the camera's composited 3D image. Independent
    # of the lens settings so lighting systems can update them at runtime.
    struct PostProcessRef3D < Garnet::Component
      getter material : String
      getter? enabled : Bool

      def initialize(@material, @enabled = true)
      end

      def resolve(camera : Entity) : G::CanvasShaderPass?
        return unless enabled? && !material.empty?
        camera.world.try(&.resource?(MaterialLibrary2D)).try(&.[material]?).try(&.pass)
      end
    end

    # Per-camera lens and film post-processing stack attached to a `Camera3D`
    # entity (skybox override, depth-driven bokeh DoF, HDR bloom, tone
    # mapping, 3D ColorLUT grading, vignette, FXAA). Only views rendered through
    # that camera receive these passes, keeping editor viewports and secondary
    # render-to-texture cameras isolated.
    struct PostProcess3D < Garnet::Component
      getter bloom : G::Bloom?
      getter depth_of_field : DepthOfFieldConfig?
      getter tone_map : G::ToneMap?
      getter vignette : G::Vignette?
      getter color_lut : G::ColorLUT?
      getter antialias : G::Antialias?
      getter skybox : G::Texture?
      getter skybox_tint : Garnet::Color

      def initialize(@bloom = nil, @depth_of_field = nil, @tone_map = nil,
                     @color_lut = nil, @antialias = nil, @skybox = nil, *,
                     @vignette = nil, @skybox_tint = Garnet::Color::WHITE)
      end
    end

    # Scene-depth PBR projected box decal (`garnet-decal-v1`). Projects onto
    # opaque geometry inside the entity's oriented bounding box of extents
    # *size* along local `-Z` (surfaces facing local `+Z`), supporting
    # Albedo+Alpha, Normal, packed ORM (R=AO, G=Roughness, B=Metallic),
    # occlusion and emissive channels with surface-angle, depth and edge fade.
    struct Decal3D < Garnet::Component
      getter albedo : G::Texture?
      getter normal_map : G::Texture?
      getter orm_map : G::Texture?
      getter occlusion_map : G::Texture?
      getter emissive_map : G::Texture?
      getter size : Garnet::Math::Vec3
      getter tint : Garnet::Color
      getter opacity : Float32
      getter metallic : Float32
      getter roughness : Float32
      getter normal_scale : Float32
      getter occlusion_strength : Float32
      getter emission : Garnet::Color
      getter angle_cutoff : Float32
      getter angle_fade : Float32
      getter depth_fade : Float32
      getter edge_fade : Float32
      getter? orm_packed : Bool
      getter? unlit : Bool
      getter sort_order : Int32
      getter sampler : G::Sampler3D

      def initialize(@albedo = nil, *, @normal_map = nil, @orm_map = nil,
                     @occlusion_map = nil, @emissive_map = nil,
                     @size = Garnet::Math::Vec3.new(1_f32, 1_f32, 1_f32),
                     @tint = Garnet::Color::WHITE,
                     opacity : Number = 1_f32,
                     metallic : Number = 0_f32,
                     roughness : Number = 0.8_f32,
                     normal_scale : Number = 1_f32,
                     occlusion_strength : Number = 1_f32,
                     @emission = Garnet::Color::BLACK,
                     angle_cutoff : Number = 0.25_f32,
                     angle_fade : Number = 0.2_f32,
                     depth_fade : Number = 0.15_f32,
                     edge_fade : Number = 0.05_f32,
                     @orm_packed = true,
                     @unlit = false,
                     @sort_order = 0,
                     @sampler = G::Sampler3D.trilinear(G::Wrap3D::Clamp, G::Wrap3D::Clamp))
        @opacity = opacity.to_f32
        @metallic = metallic.to_f32
        @roughness = roughness.to_f32
        @normal_scale = normal_scale.to_f32
        @occlusion_strength = occlusion_strength.to_f32
        @angle_cutoff = angle_cutoff.to_f32
        @angle_fade = angle_fade.to_f32
        @depth_fade = depth_fade.to_f32
        @edge_fade = edge_fade.to_f32
        unless @size.x.finite? && @size.y.finite? && @size.z.finite? && @size.x > 0 && @size.y > 0 && @size.z > 0
          raise ArgumentError.new("Decal3D size must have positive finite dimensions")
        end
      end
    end
  end

  # Composes 3D local frames from *entity* to the root of its world.
  #
  # Uses the cached `GlobalTransform3D` when it is provably current.
  def world_transform_3d(entity : Entity) : Garnet::Math::Mat4
    raise ArgumentError.new("3D transform requires a live World entity") if entity.dead? || !entity.world
    Transforms.cached_3d?(entity) || Scene.compose_world_3d(entity)
  end

  # World-space position of *entity*'s origin (Y-up). See `#world_transform_3d`.
  def world_position_3d(entity : Entity) : Garnet::Math::Vec3
    world_transform_3d(entity).translation
  end

  def reparent_keep_world_3d(entity : Entity, parent : Entity?) : Nil
    owner = entity.world || raise ArgumentError.new("Reparenting requires a World entity")
    if entity.dead? || (parent && (parent.dead? || !parent.world.same?(owner)))
      raise ArgumentError.new("Reparenting requires live entities in the same World")
    end
    owner.defer do
      unless entity.dead? || parent.try(&.dead?) || entity.parent.same?(parent)
        parent_world = parent ? world_transform_3d(parent) : Garnet::Math::Mat4.identity
        parent_inverse = parent_world.inverse_affine_3d? || raise ArgumentError.new("New parent must be invertible")
        placement = planar_transform_3d(entity).inverse_affine_3d? || raise ArgumentError.new("Planar placement must be invertible")
        local = S::Transform3D.new(parent_inverse * world_transform_3d(entity) * placement)
        owner.reparent(entity, parent)
        entity << local
      end
    end
  end

  def extract_3d(root : Entity, camera : Entity, target : G::RenderTarget,
                 clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)) : G::Frame3D
    extract_3d(root, camera, target, clear, Dependencies.new)
  end

  # Yields visible draws with their owning entities as the frame is extracted.
  # Auxiliary passes and nested captures have separate camera geometry.
  def extract_3d(root : Entity, camera : Entity, target : G::RenderTarget,
                 clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32),
                 &owner : Entity, G::Draw3D -> Nil) : G::Frame3D
    extract_3d(root, camera, target, clear, Dependencies.new, owner)
  end

  # Extracts a 3D scene and records it onto *canvas* inside *rect*, applying
  # any per-camera `PostProcess3D` stack (skybox, depth-of-field, HDR bloom,
  # tone map, ColorLUT, vignette, FXAA) attached to *camera*. Returns the
  # extracted `Frame3D`.
  #
  # A *debug_view* other than `Graphics::DebugView3D::Lit` sets the frame's
  # `Graphics::Frame3D#debug_view` and skips the post-processing stack, so the
  # raw debug image renders straight into *target*.
  def draw_3d(canvas : G::Recorder, root : Entity, camera : Entity, target : G::RenderTarget,
              rect : Garnet::Math::Rect, clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32),
              *, debug_view : G::DebugView3D = G::DebugView3D::Lit,
              &owner : Entity, G::Draw3D -> Nil) : G::Frame3D
    pass = camera[S::PostProcessRef3D]?.try(&.resolve(camera)) if debug_view.lit?
    draw_root_3d(canvas, root, camera, target, rect, clear, debug_view, pass, &owner)
  end

  # :nodoc:
  # A screen camera may see several independent roots. Keep their native
  # lens stacks (including depth) separate, then filter the composition once.
  def draw_camera_3d(roots : Array(Entity), camera : Entity, target : G::RenderTarget,
                     rect : Garnet::Math::Rect, clear : Garnet::Color, *, isolate : Bool = false) : G::Drawing
    pass = camera[S::PostProcessRef3D]?.try(&.resolve(camera))
    # Canvas effects sample the entire destination. Give partial viewports
    # local UVs and prevent opaque passes from covering adjacent cameras.
    if isolate && pass
      bounds = Garnet::Math::Rect.new(0_f32, 0_f32, target.width.to_f32, target.height.to_f32)
      content = camera_content(roots, camera, target, bounds, clear, pass)
      placement = Garnet::Math::Mat4.identity.translate(rect.x, rect.y).scale(rect.width, rect.height)
      surface = G::SurfaceOp.new(content, target, G::Drawing::QUAD, placement)
      return G::Drawing.adopt([surface] of G::DrawingOp)
    end
    camera_content(roots, camera, target, rect, clear, pass)
  end

  private def camera_content(roots, camera, target, rect, clear, pass) : G::Drawing
    transparent = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)
    G::Drawing.record do |canvas|
      paint = ->(final : G::CanvasShaderPass?) do
        roots.each_with_index do |root, index|
          draw_root_3d(canvas, root, camera, target, rect, index == 0 ? clear : transparent, G::DebugView3D::Lit, final, index == 0) { |_, _| }
        end
      end
      if pass && roots.size > 1
        canvas.effects(G::EffectChain.new([pass] of G::ImageEffect)) { paint.call(nil) }
      else
        paint.call(pass)
      end
    end
  end

  private def draw_root_3d(canvas, root, camera, target, rect, clear, debug_view, pass, background = true, &owner : Entity, G::Draw3D -> Nil) : G::Frame3D
    post = debug_view.lit? ? camera[S::PostProcess3D]? : nil
    effective_target = if post && (post.bloom || post.tone_map || post.depth_of_field) && !target.format.hdr?
                         G::RenderTarget.new(target.width, target.height, format: G::ColorFormat::RGBA16F)
                       else
                         target
                       end
    if background && debug_view.lit?
      sky = post.try(&.skybox)
      if ref = camera[S::SkyMaterial3D]?
        sky_pass = ref.resolve(camera, camera_world_3d(camera), target.width.to_f32 / target.height)
      end
    end
    effective_clear = (sky || sky_pass) ? Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32) : clear
    frame = extract_3d(root, camera, effective_target, effective_clear, &owner)
    frame.debug_view = debug_view unless debug_view.lit?
    effects = post ? post_effects(post, camera, frame) : [] of G::ImageEffect
    effects << pass if pass
    paint = -> do
      if sky || sky_pass
        tint = post.try(&.skybox_tint) || Garnet::Color::WHITE
        canvas.save do
          canvas.translate(rect.x, rect.y)
          canvas.scale(rect.width, rect.height)
          canvas.draw_mesh(G::Drawing::QUAD, G::Material.new(G::TextureRegion.new(sky || G::Drawing.white), G::Sampler.new(G::Filter::Linear), tint, effect: sky_pass))
        end
      end
      canvas.draw_view(frame, rect)
    end
    if effects.empty?
      paint.call
    else
      canvas.effects(G::EffectChain.new(effects)) { paint.call }
    end
    frame
  end

  # :ditto:
  def draw_3d(canvas : G::Recorder, root : Entity, camera : Entity, target : G::RenderTarget,
              rect : Garnet::Math::Rect, clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32),
              *, debug_view : G::DebugView3D = G::DebugView3D::Lit) : G::Frame3D
    draw_3d(canvas, root, camera, target, rect, clear, debug_view: debug_view) { |_entity, _draw| }
  end

  private def post_effects(post : S::PostProcess3D, camera : Entity, frame : G::Frame3D) : Array(G::ImageEffect)
    effects = [] of G::ImageEffect
    if dof = post.depth_of_field
      cam = camera[S::Camera3D]
      effects << G::DepthOfField3D.new(frame,
        focus_distance: dof.focus_distance, focus_range: dof.focus_range,
        near: cam.near, far: cam.far,
        near_radius: dof.near_radius, far_radius: dof.far_radius,
        orthographic: cam.orthographic?)
    end
    post.bloom.try { |effect| effects << effect }
    post.tone_map.try { |effect| effects << effect }
    post.color_lut.try { |effect| effects << effect }
    post.vignette.try { |effect| effects << effect }
    post.antialias.try { |effect| effects << effect }
    effects
  end

  # Renders a 3D subtree through *camera* into a retained GPU texture.
  # Root and camera use their current world transforms.
  def render_to_texture(renderer, root : Entity, camera : Entity, target : G::RenderTarget,
                        *, clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)) : G::Texture
    renderer.render(extract_3d(root, camera, target, clear))
  end

  # Captures the 3D subtree through *camera* as top-down RGBA8 pixels.
  def capture(renderer, root : Entity, camera : Entity, target : G::RenderTarget,
              *, clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)) : G::Image
    raise ArgumentError.new("Entity capture requires an RGBA8 target") if target.format.hdr?
    renderer.readback(render_to_texture(renderer, root, camera, target, clear: clear))
  end

  # :nodoc:
  def nested_3d(root : Entity, camera : Entity, target : G::RenderTarget, clear : Garnet::Color,
                active : Dependencies) : G::Frame3D
    extract_3d(root, camera, target, clear, active)
  end

  private def extract_3d(root : Entity, camera : Entity, target : G::RenderTarget, clear : Garnet::Color,
                         active : Dependencies, owner : Proc(Entity, G::Draw3D, Nil)? = nil) : G::Frame3D
    dependency = {G.cache_key(root), true}
    raise ArgumentError.new("Scene composition dependency cycle") unless active.add?(dependency)
    begin
      project_3d(root, camera, target, clear, active, owner)
    ensure
      active.delete(dependency)
    end
  end

  private def project_3d(root : Entity, camera : Entity, target : G::RenderTarget, clear : Garnet::Color,
                         active : Dependencies, owner : Proc(Entity, G::Draw3D, Nil)?) : G::Frame3D
    unless !root.dead? && root.world && root.world.same?(camera.world)
      raise ArgumentError.new("3D scene and camera must belong to the same World")
    end
    settings = camera[S::Camera3D]? || raise ArgumentError.new("3D camera entity requires Camera3D")
    camera_world = camera_world_3d(camera)
    view = camera_world.inverse_affine_3d? || raise ArgumentError.new("3D camera transform must be invertible")
    projection = settings.projection(target.width.to_f32 / target.height) * view
    lights = @lights_scratch
    lights.clear
    parent = root.parent.try { |entity| world_transform_3d(entity) } || Garnet::Math::Mat4.identity
    culler = acquire_culler(projection)
    lod_settings = root[S::LODSettings3D]?
    occluders = root[S::OcclusionCulling3D]? ? [] of Tuple(Entity, G::Mesh3D, Garnet::Math::Mat4) : nil
    begin
      extract_3d_node(root, parent, DrawContext3D.new(self, active, projection, camera_world, culler, lod_settings: lod_settings), active_drawables_3d(root.world), lights, active, false, occluders)
      cull_3d(culler, root.world)
      # Opaque draws keep traversal order; blended ones follow, back to front.
      if (occ_cfg = root[S::OcclusionCulling3D]?) && occluders && !occluders.empty?
        draws = apply_occlusion_culling(culler, view, projection, occ_cfg, occluders, owner)
      else
        draws = culler.ordered(view) { |draw, entity| owner.try &.call(entity, draw) }
      end
    ensure
      release_culler(culler)
    end
    if root[S::GroupedDraws3D]?
      opaque = draws.index(&.material.alpha.translucent?) || draws.size
      draws = group_draws_3d(draws, opaque) if opaque > 1
    end
    eye = Garnet::Math::Vec3.new(camera_world[0, 3], camera_world[1, 3], camera_world[2, 3])
    environment = root[S::Environment3D]?.try(&.environment)
    if !lights.empty?
      base = environment || G::Environment3D.new
      combined = Array(G::Light3D).new(base.light_count + lights.size)
      base.each_light { |l| combined << l }
      lights.each { |l| combined << l }
      if combined.size > G::Environment3D::MAX_LIGHTS
        focus = base.interactor_radius > 0_f32 ? base.interactor : eye
        directional = combined.select(&.directional?)
        local = combined.reject(&.directional?).sort_by do |l|
          d = l.vector - focus
          d.x * d.x + d.y * d.y + d.z * d.z
        end
        slots = {G::Environment3D::MAX_LIGHTS - directional.size, 0}.max
        combined = directional.first(G::Environment3D::MAX_LIGHTS) + local.first(slots)
      end
      environment = G::Environment3D.new(base.ambient, combined, base.fog, base.ground_fog,
        diffuse_probe: base.diffuse_probe, specular_environment: base.specular_environment,
        time: base.time, wind_direction: base.wind_direction, wind_strength: base.wind_strength,
        interactor: base.interactor, interactor_radius: base.interactor_radius)
    end
    lights.clear
    active_env = environment || G::Environment3D::DEFAULT
    shadow = if settings = root[S::ShadowView3D]?
               raise ArgumentError.new("Choose a single shadow view") if root[S::PointShadow3D]? || root[S::CascadedShadow3D]?
               project_shadow_3d(root, parent, settings, active, camera_world, projection, lod_settings)
             elsif settings = root[S::PointShadow3D]?
               raise ArgumentError.new("Choose a single shadow view") if root[S::CascadedShadow3D]?
               project_point_shadow(root, parent, settings, active, camera_world, projection, lod_settings)
             elsif settings = root[S::CascadedShadow3D]?
               project_cascaded_shadow(root, parent, settings, active_env, projection, camera_world,
                 lens: camera[S::Camera3D], aspect: target.width.to_f32 / target.height, view: view,
                 active: active, lod_settings: lod_settings)
             end
    bound = root[S::Shadows3D]?.try do |settings|
      raise ArgumentError.new("Use one shadow configuration per scene view") if shadow
      settings.casters.map do |caster|
        view = caster.view
        native = case view
                 when S::ShadowView3D  then project_shadow_3d(root, parent, view, active, camera_world, projection, lod_settings)
                 when S::PointShadow3D then project_point_shadow(root, parent, view, active, camera_world, projection, lod_settings)
                 else                       raise ArgumentError.new("Unsupported shadow view")
                 end
        G::BoundShadow3D.new(caster.light_index, native)
      end
    end || G::Frame3D::EMPTY_SHADOWS
    outline = target.format.hdr? ? nil : root[S::Outline3D]?.try(&.style)
    frame = G::Frame3D.adopt(draws, projection, target, clear,
      environment: active_env, eye: eye, shadow: shadow, shadows: bound,
      outline: outline, edges: root[S::Edges3D]?.try(&.style), ssao: root[S::SSAO3D]?.try(&.settings))
    if refl = root[S::PlanarReflection3D]?
      frame.planar_reflection = G::Frame3D::PlanarReflection.new(refl.plane, refl.width, refl.height, refl.clear)
    end
    root[S::SSR3D]?.try { |ssr| frame.ssr = ssr.settings }
    root[S::TAA3D]?.try { |taa| frame.taa = taa.settings }
    root[S::Upscaler3D]?.try { |upscaler| frame.upscaler = upscaler.settings }
    frame
  end

  private def apply_occlusion_culling(culler : Culler3D, view : Garnet::Math::Mat4,
                                      projection : Garnet::Math::Mat4,
                                      cfg : S::OcclusionCulling3D,
                                      occluders : Array(Tuple(Entity, G::Mesh3D, Garnet::Math::Mat4)),
                                      owner : Proc(Entity, G::Draw3D, Nil)?) : Array(G::Draw3D)
    hiz = G::OcclusionCuller3D.new(cfg.width, cfg.height)
    occluder_ids = Set(UInt64).new(occluders.size)
    occluders.each do |(entity, mesh, model)|
      occluder_ids << G.cache_key(entity)
      hiz.rasterize_occluder(mesh, model, projection)
    end
    hiz.build_pyramid
    opaque_pairs = [] of Tuple(G::Draw3D, Entity)
    blended_pairs = [] of Tuple(Float32, Int32, G::Draw3D, Entity)
    idx = 0
    culler.ordered(view) do |draw, entity|
      next unless draw.material.vertex || occluder_ids.includes?(G.cache_key(entity)) ||
                  hiz.visible?(draw.mesh.bounds, projection * draw.transform)
      if draw.material.alpha.translucent?
        center = draw.mesh.bounds.center
        depth = (view * draw.transform).transform(center.x, center.y, center.z)[2]
        blended_pairs << {depth, idx, draw, entity}
      else
        opaque_pairs << {draw, entity}
      end
      idx += 1
    end
    blended_pairs.unstable_sort_by! { |entry| {entry[0], entry[1]} }
    kept = [] of G::Draw3D
    opaque_pairs.each do |(draw, entity)|
      kept << draw
      owner.try &.call(entity, draw)
    end
    blended_pairs.each do |(_, _, draw, entity)|
      kept << draw
      owner.try &.call(entity, draw)
    end
    kept
  end

  @lights_scratch = [] of G::Light3D
  @group_ids = {} of Tuple(G::Material3D, UInt64, UInt64, Bool) => Int32
  @group_of = [] of Int32
  @group_starts = [] of Int32
  @group_scratch = [] of G::Draw3D

  # Stable grouping of the first *count* draws by material and mesh streams,
  # in first-appearance order; the rest follow unchanged. Scatters into a
  # reusable scratch buffer and copies back in place so a warmed-up frame
  # allocates nothing.
  private def group_draws_3d(draws : Array(G::Draw3D), count : Int32 = draws.size) : Array(G::Draw3D)
    ids, of, starts, scratch = @group_ids, @group_of, @group_starts, @group_scratch
    ids.clear
    of.clear
    starts.clear
    count.times do |i|
      draw = draws.unsafe_fetch(i)
      mesh = draw.mesh
      key = {draw.material, mesh.positions.object_id, mesh.indices.object_id, !draw.skin.nil? || !draw.surface.nil?}
      id = ids.put_if_absent(key) { ids.size }
      starts << 0 if id == starts.size
      starts[id] += 1
      of << id
    end
    # Every draw its own group: already in order.
    return draws if starts.size == count
    total = 0
    starts.size.times do |g|
      size = starts[g]
      starts[g] = total
      total += size
    end
    scratch.clear
    first = draws.unsafe_fetch(0)
    count.times { scratch << first }
    count.times do |i|
      g = of.unsafe_fetch(i)
      scratch.to_unsafe[starts[g]] = draws.unsafe_fetch(i)
      starts[g] += 1
    end
    draws.to_unsafe.copy_from(scratch.to_unsafe, count)
    scratch.clear
    draws
  end

  private def project_cascaded_shadow(root, parent, settings : S::CascadedShadow3D, environment : G::Environment3D,
                                      camera_vp : Garnet::Math::Mat4, camera_world : Garnet::Math::Mat4, *,
                                      lens : S::Camera3D, aspect : Float32, view : Garnet::Math::Mat4, active : Dependencies,
                                      lod_settings : S::LODSettings3D? = nil) : G::Shadow3D
    direction = settings.towards_light ||
                environment.lights.find { |l| l.range == 0_f32 }.try(&.vector) ||
                Garnet::Math::Vec3.new(0.45_f32, 0.85_f32, 0.40_f32)
    # The slice builder unprojects the camera's far corners. Use a
    # matching truncated lens or the final slice follows the entire
    # horizon, regardless of the configured shadow draw distance.
    far_bound = {lens.far, {settings.max_distance, lens.near + 1_f32}.max}.min
    fitted = far_bound < lens.far ? lens.projection(aspect, far: far_bound) * view : camera_vp
    probe = G::Shadow3D.cascaded(direction, fitted, settings.resolution, [] of G::Draw3D,
      near: lens.near, far: far_bound, cascades: settings.cascades, lambda: settings.lambda,
      bias: settings.bias, strength: settings.strength, filtered: settings.filtered?,
      blend: settings.blend, depth_padding: settings.depth_padding)
    casters = collect_casters(root, parent, probe.cascade_views.last, camera_world, active,
      lod_camera: camera_world, lod_projection: camera_vp, lod_settings: lod_settings, cascades: probe.cascade_views)
    casters = group_draws_3d(casters) if root[S::GroupedDraws3D]?
    G::Shadow3D.cascaded(probe.cascade_views, probe.target, casters,
      splits: probe.cascade_splits, bias: settings.bias, strength: settings.strength,
      filtered: settings.filtered?, blend: settings.blend)
  end

  private def project_shadow_3d(root, parent, settings, active,
                                main_camera : Garnet::Math::Mat4, main_projection : Garnet::Math::Mat4,
                                lod_settings : S::LODSettings3D? = nil) : G::Shadow3D
    camera = settings.camera
    lens = camera[S::Camera3D]?
    unless root.world.same?(camera.world) && lens && lens.orthographic?
      raise ArgumentError.new("Directional shadow camera must be orthographic and belong to the scene World")
    end
    world = world_transform_3d(camera)
    inverse = world.inverse_affine_3d? || raise ArgumentError.new("Shadow camera transform must be invertible")
    target = settings.target
    projection = lens.projection(target.width.to_f32 / target.height) * inverse
    casters = collect_casters(root, parent, projection, world, active,
      lod_camera: main_camera, lod_projection: main_projection, lod_settings: lod_settings)
    casters = group_draws_3d(casters) if root[S::GroupedDraws3D]?
    G::Shadow3D.adopt(projection, target, casters, settings.bias, settings.strength, filtered: settings.filtered?)
  end

  private def project_point_shadow(root, parent, settings, active,
                                   main_camera : Garnet::Math::Mat4, main_projection : Garnet::Math::Mat4,
                                   lod_settings : S::LODSettings3D? = nil) : G::Shadow3D
    node = settings.light
    light = node[S::Light3D]?.try(&.light)
    unless root.world.same?(node.world) && light && light.range > 0
      raise ArgumentError.new("Point shadow requires a point light in the same World")
    end
    world = world_transform_3d(node)
    x, y, z, _ = world.transform(light.vector.x, light.vector.y, light.vector.z)
    range = light.range
    mat = Garnet::Math::Mat4
    bounds = mat.orthographic(range * 2, range * 2, 0_f32, range * 2) * mat.identity.translate(-x, -y, -z - range)
    casters = collect_casters(root, parent, bounds, world, active,
      lod_camera: main_camera, lod_projection: main_projection, lod_settings: lod_settings)
    G::Shadow3D.point(Garnet::Math::Vec3.new(x, y, z), range, settings.resolution, casters,
      near: settings.near, bias: settings.bias, strength: settings.strength)
  end

  # Extracts and culls shadow casters through *projection*.
  private def collect_casters(root, parent, projection, camera, active, *,
                              lod_camera : Garnet::Math::Mat4 = camera,
                              lod_projection : Garnet::Math::Mat4 = projection,
                              lod_settings : S::LODSettings3D? = nil,
                              cascades : Array(Garnet::Math::Mat4)? = nil) : Array(G::Draw3D)
    culler = acquire_culler(projection)
    culler.cascade_views = cascades
    begin
      ctx = DrawContext3D.new(self, active, projection, camera, culler,
        shadow_pass: true, lod_camera: lod_camera, lod_projection: lod_projection, lod_settings: lod_settings)
      extract_3d_node(root, parent, ctx, active_drawables_3d(root.world), nil, active, true)
      cull_3d(culler, root.world)
      culler.visible
    ensure
      release_culler(culler)
    end
  end

  private def planar_transform_3d(entity : Entity) : Garnet::Math::Mat4
    if planar = Scene.local_frame_2d(entity)
      FLIP_Y * planar * FLIP_Y
    else
      Garnet::Math::Mat4.identity
    end
  end

  private def extract_3d_node(entity, parent, context : DrawContext3D, drawables : Array(DrawableExtractor3D), lights : Array(G::Light3D)?,
                              active : Dependencies, captured : Bool,
                              occluders : Array(Tuple(Entity, G::Mesh3D, Garnet::Math::Mat4))? = nil) : Nil
    return if entity.dead? || entity[S::Visibility]?.try(&.visible?) == false || entity[Garnet::Disabled]?
    world = parent * Scene.local_frame_3d(entity)
    if lights && (source = entity[S::Light3D]?)
      lights << source.light.transformed(world)
    end
    in_range = true
    if range = entity[S::VisibilityRange3D]?
      dx = world[0, 3] - context.camera[0, 3]
      dy = world[1, 3] - context.camera[1, 3]
      dz = world[2, 3] - context.camera[2, 3]
      dist = ::Math.sqrt(dx * dx + dy * dy + dz * dz).to_f32
      in_range = range.visible_at?(dist)
    end
    oriented = if billboard = entity[S::Billboard3D]?
                 billboard_transform(world, context.camera, billboard.upright?)
               else
                 world
               end
    if in_range
      if occluders && (occ = entity[S::Occluder3D]?)
        if proxy = occ.mesh
          occluders << {entity, proxy, oriented}
        elsif drawable = entity[S::MeshDrawable3D]?
          # The CPU rasterizer cannot evaluate the resolved vertex stage.
          unless Scene.entity_material(entity, 0, drawable.material).vertex
            occluders << {entity, drawable.mesh, oriented}
          end
        end
      end
      highlighted = !!entity[S::Highlight3D]?
      context.at(entity, highlighted, captured)
      drawables.each { |extractor| extractor.call(entity, oriented, context) }
    end
    captured = true if entity[S::Plane2D]?
    entity.children.each { |child| extract_3d_node(child, world, context, drawables, lights, active, captured, occluders) }
  end

  # The same camera-facing basis used at extraction, including inherited scale.
  # Sprite sockets need this frame because child transforms inherit the
  # original entity transform, not its render-only billboard orientation.
  def drawable_transform_3d(entity : Entity, camera : Entity?) : Garnet::Math::Mat4
    world = world_transform_3d(entity)
    billboard = entity[S::Billboard3D]?
    return world unless camera && billboard
    billboard_transform(world, camera_world_3d(camera), billboard.upright?)
  end

  private def billboard_transform(world, camera, upright)
    vector = Garnet::Math::Vec3
    right = vector.new(camera[0, 0], upright ? 0_f32 : camera[1, 0], camera[2, 0])
    if right.dot(right) <= 1e-10_f32
      right = vector.new(1_f32, 0_f32, 0_f32)
    end
    right = right.normalized
    up = if upright
           vector.new(0_f32, 1_f32, 0_f32)
         else
           vector.new(camera[0, 1], camera[1, 1], camera[2, 1]).normalized
         end
    back = right.cross(up).normalized
    up = back.cross(right)
    matrix = world
    {right, up, back}.each_with_index do |axis, column|
      width = ::Math.sqrt(world[0, column] ** 2 + world[1, column] ** 2 + world[2, column] ** 2)
      3.times { |row| matrix[row, column] = axis[row] * width }
    end
    matrix
  end
end
