require "../scene"

class Garnet::Scene
  module Components
    # Pure data component referencing an external 3D model asset (`.glb`/`.gltf`)
    # with optional animation clip playback and shadow casting.
    struct Model3D < Garnet::Component
      getter asset : String
      getter clip : String
      getter? loop : Bool
      getter scale : Float32
      getter? casts_shadow : Bool

      def initialize(@asset = "", @clip = "", @loop = true, @scale = 1.0_f32, @casts_shadow = true)
      end
    end

    # Pure data component for a temporary floating text popup (damage numbers,
    # status alerts, interaction callouts) anchored in 3D or 2D space.
    struct FloatingPopup < Garnet::Component
      alias V = Garnet::Math::Vec3

      getter text : String
      getter color : Garnet::Color
      getter lifetime : Float32
      getter elapsed : Float32
      getter rise_speed : Float32
      getter offset : V

      def initialize(@text = "", @color = Garnet::Color::WHITE,
                     @lifetime = 1.2_f32, @elapsed = 0.0_f32,
                     @rise_speed = 1.4_f32, @offset = V.new(0_f32, 1.8_f32, 0_f32))
      end

      def progress : Float32
        lifetime > 0_f32 ? (elapsed / lifetime).clamp(0_f32, 1_f32) : 1_f32
      end

      def expired? : Bool
        elapsed >= lifetime
      end

      def alpha : Float32
        p = progress
        p < 0.7_f32 ? 1.0_f32 : (1.0_f32 - (p - 0.7_f32) / 0.3_f32).clamp(0_f32, 1_f32)
      end

      def advance(seconds : Float32) : self
        FloatingPopup.new(@text, @color, @lifetime, @elapsed + seconds, @rise_speed,
          V.new(@offset.x, @offset.y + @rise_speed * seconds, @offset.z))
      end
    end
  end

  # Swappable behavior plugin resolving `Components::Model3D` assets into
  # `Drawables3D` (with automatic multi-tier QEM LOD chains and distant-object
  # crushing when enabled).
  #
  # Accepts a custom *model_loader* proc returning `Array(Graphics::Draw3D)` (and
  # optionally a *lod_loader* returning pre-cooked `Array(LODDrawablesLevel3D)`
  # from cooked `.glb` artifacts) without forcing `garnet-scene` to depend on
  # `garnet-model-gltf`.
  class Model3DLoaderPlugin
    include Garnet::Plugin

    alias Loader = Proc(String, Array(Garnet::Graphics::Draw3D)?)
    alias LODLoader = Proc(String, Array(Components::LODDrawablesLevel3D)?)

    @loader : Loader?
    @lod_loader : LODLoader?
    @loaded = {} of UInt64 => Components::Model3D
    @cache = {} of String => Array(Components::LODDrawablesLevel3D)
    @resident = Set(String).new
    @loading = {} of String => Garnet::Jobs::Future(Array(Components::LODDrawablesLevel3D)?)
    @missing = Set(String).new
    @stylized : Bool
    @auto_lod : Bool
    @lod_config : AutoLODConfig3D
    @world : Garnet::World?

    def initialize(@loader : Loader? = nil, @stylized : Bool = true, *,
                   @lod_loader : LODLoader? = nil,
                   @auto_lod : Bool = true,
                   @lod_config : AutoLODConfig3D = AutoLODConfig3D.new)
    end

    # Models load (and generate QEM LOD chains when needed) on the World's
    # `Jobs` pool, so adopting a scene with high-poly models doesn't stall a
    # frame; entities get their drawables on the frame the load finishes.
    # Without worker threads loading runs inline.
    def build(world : Garnet::World) : Nil
      @world = world
      world.on_add(Components::Model3D) { |entity, model| sync_model(entity, model) }
      world.on_remove(Components::Model3D) { |entity, _| @loaded.delete(entity.id) }
      world.schedule.add(:prepare_render, order: -48, name: "garnet.model3d.sync") do |w, _|
        @resident.clear
        w.query(Components::Model3D) do |entity, model|
          next if entity.dead?
          @resident << model.asset
          if @loaded[entity.id]? != model || !entity.has_component?(Components::Drawables3D)
            sync_model(entity, model)
          end
        end
        # Use the final set of users for this frame. An asset can move
        # between cells or change on an existing entity in either order.
        @cache.reject! { |asset, _| !@resident.includes?(asset) }
        @loading.reject! { |asset, _| !@resident.includes?(asset) }
        @missing.reject! { |asset| !@resident.includes?(asset) }
      end
    end

    def close(world : Garnet::World) : Nil
      @resident.clear
      @loaded.clear
      @cache.clear
      @loading.clear
      @missing.clear
      @world = nil
    end

    # The LOD tiers of *asset*, once loaded; starts loading it otherwise.
    private def lod_levels(asset : String) : Array(Components::LODDrawablesLevel3D)?
      if cached = @cache[asset]?
        return cached
      end
      return if @missing.includes?(asset)
      return unless @lod_loader || @loader
      future = @loading[asset] ||= begin
        stylized = @stylized
        auto_lod = @auto_lod
        lod_config = @lod_config
        lod_loader = @lod_loader
        loader = @loader
        jobs = @world.try(&.jobs) || Garnet::Jobs.shared
        jobs.submit do
          Model3DLoaderPlugin.load_and_prepare(asset, lod_loader, loader, stylized, auto_lod, lod_config)
        end
      end
      return unless future.done?
      @loading.delete(asset)
      if loaded = future.wait
        @cache[asset] = loaded
      else
        @missing << asset
        nil
      end
    end

    protected def self.load_and_prepare(asset : String, lod_loader : LODLoader?, loader : Loader?,
                                        stylized : Bool, auto_lod : Bool,
                                        lod_config : AutoLODConfig3D) : Array(Components::LODDrawablesLevel3D)?
      if raw_levels = lod_loader.try(&.call(asset))
        unless raw_levels.empty?
          return prepare_precooked_levels(raw_levels, stylized, auto_lod, lod_config)
        end
      end
      loaded = loader.try(&.call(asset)) || return
      finalize_single_tier(loaded, stylized, auto_lod, lod_config)
    end

    private def self.prepare_precooked_levels(raw_levels : Array(Components::LODDrawablesLevel3D),
                                              stylized : Bool, auto_lod : Bool,
                                              lod_config : AutoLODConfig3D) : Array(Components::LODDrawablesLevel3D)
      return finalize_single_tier(raw_levels.first.draws, stylized, auto_lod, lod_config) if raw_levels.size <= 1
      raw_levels.map_with_index do |tier, idx|
        tier_draws = tier.draws.map { |draw| style_tier_draw(draw, idx, stylized, lod_config) }
        Components::LODDrawablesLevel3D.new(tier_draws, tier.min_screen_fraction, tier.error)
      end
    end

    private def self.style_tier_draw(draw : Garnet::Graphics::Draw3D, idx : Int32,
                                     stylized : Bool, lod_config : AutoLODConfig3D) : Garnet::Graphics::Draw3D
      styled = stylized ? Model3DLoaderPlugin.stylized(draw) : draw
      return styled unless idx >= 2 && lod_config.distant_mip_bias > 0_f32
      Garnet::Graphics::Draw3D.new(
        styled.mesh, styled.transform,
        material: Scene.bias_material_lod(styled.material, lod_config.distant_mip_bias * (idx - 1)),
        surface: styled.surface, skin: styled.skin,
        highlighted: styled.highlighted?, morph_weights: styled.morph_weights,
      )
    end

    private def self.finalize_single_tier(draws : Array(Garnet::Graphics::Draw3D), stylized : Bool,
                                          auto_lod : Bool, lod_config : AutoLODConfig3D) : Array(Components::LODDrawablesLevel3D)
      styled = stylized ? draws.map { |draw| Model3DLoaderPlugin.stylized(draw) } : draws
      auto_lod ? Components::Drawables3D.build_auto_lod_levels(styled, lod_config) : [Components::LODDrawablesLevel3D.new(styled, 0_f32, 0_f32)]
    end

    private def sync_model(entity : Garnet::Entity, model : Components::Model3D) : Nil
      return if entity.dead? || model.asset.empty?
      if levels = lod_levels(model.asset)
        needs_scale = model.scale != 1.0_f32
        scale_mat = needs_scale ? Garnet::Math::Mat4.identity.scale(model.scale, model.scale, model.scale) : Garnet::Math::Mat4.identity
        disable_shadow = !model.casts_shadow?

        transformed_levels = if needs_scale || disable_shadow
                               levels.map do |tier|
                                 draws = tier.draws.map do |draw|
                                   mat = disable_shadow ? without_shadow(draw.material) : draw.material
                                   xform = needs_scale ? scale_mat * draw.transform : draw.transform
                                   Garnet::Graphics::Draw3D.new(draw.mesh, xform, material: mat, surface: draw.surface,
                                     skin: draw.skin, highlighted: draw.highlighted?, morph_weights: draw.morph_weights)
                                 end
                                 Components::LODDrawablesLevel3D.new(draws, tier.min_screen_fraction, tier.error)
                               end
                             else
                               levels
                             end

        if transformed_levels.size > 1
          entity << Components::Drawables3D.with_lods(
            transformed_levels,
            hysteresis: @lod_config.hysteresis,
            cull_fraction: @lod_config.cull_fraction,
            shadow_lod_bias: @lod_config.shadow_lod_bias,
            shadow_cull_fraction: @lod_config.shadow_cull_fraction,
          )
        else
          entity << Components::Drawables3D.new(transformed_levels.first.draws)
        end
        @loaded[entity.id] = model
      end
    end

    private def without_shadow(m : Garnet::Graphics::Material3D) : Garnet::Graphics::Material3D
      return m unless m.casts_shadow?
      Garnet::Graphics::Material3D.new(
        m.tint, m.texture, m.sampler, m.alpha, m.cutoff, m.unlit?, m.double_sided?,
        region: m.region, program: m.program, parameters: m.parameters, casts_shadow: false,
        physical: m.physical, outline_pixels: m.outline_pixels, outline_distance: m.outline_distance,
        soft_depth: m.soft_depth, reads_scene_depth: m.reads_scene_depth?, depth_write: m.depth_write?,
        receives_planar_reflection: m.receives_planar_reflection?, uv_set: m.uv_set,
        lightmap: m.lightmap, vertex: m.vertex,
      )
    end

    # Upgrades standard glTF lit materials to `Materials3D::STYLIZED_LIT_PROGRAM`
    # so models with tangent-space normal/height maps receive full directional
    # radiance, derivative TBN normal relief, height micro-shadowing, POM, and
    # PCSS shadows consistent with terrain and foliage.
    def self.stylized(draw : Garnet::Graphics::Draw3D) : Garnet::Graphics::Draw3D
      m = draw.material
      return draw if m.unlit? || !m.program.nil?
      params = Garnet::Graphics::Shaders::StylizedLit::StylizedLitParameters.new
      params.specular_strength = 0.32_f32
      params.world_variation = 0.08_f32
      mat = Garnet::Graphics::Material3D.new(
        m.tint, m.texture, m.sampler, m.alpha, m.cutoff, false, m.double_sided?,
        region: m.region,
        program: Garnet::Graphics::Materials3D::STYLIZED_LIT_PROGRAM,
        parameters: Garnet::Graphics::ShaderParameters.new(params),
        casts_shadow: m.casts_shadow?,
        physical: m.physical,
      )
      Garnet::Graphics::Draw3D.new(draw.mesh, draw.transform, material: mat, skin: draw.skin)
    end
  end

  # Swappable behavior plugin that advances active `FloatingPopup` components
  # and removes them (or destroys popup-only entities) once expired.
  class FloatingPopupPlugin
    include Garnet::Plugin

    def build(world : Garnet::World) : Nil
      world.schedule.add(:update, order: 40, name: "garnet.floating_popup.update") do |w, seconds|
        dt = seconds.clamp(0_f32, 0.1_f32)
        next if dt <= 0_f32
        updates = [] of Tuple(Garnet::Entity, Components::FloatingPopup)
        expired = [] of Garnet::Entity
        w.query(Components::FloatingPopup) do |entity, popup|
          next if entity.dead?
          next_popup = popup.advance(dt)
          if next_popup.expired?
            expired << entity
          else
            updates << {entity, next_popup}
          end
        end
        updates.each { |(entity, popup)| entity << popup }
        expired.each { |entity| entity.delete(Components::FloatingPopup) unless entity.dead? }
      end
    end
  end
end
