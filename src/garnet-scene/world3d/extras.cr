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
  # `Drawables3D` (and `Model::Scene::Animator` when animated).
  #
  # Accepts a custom *model_loader* proc returning `Array(Graphics::Draw3D)` for
  # any asset ID (allowing `Garnet::GLTF`, cached prefabs, or procedural fallback
  # meshes without forcing `garnet-scene` to depend on `garnet-model-gltf`).
  class Model3DLoaderPlugin
    include Garnet::Plugin

    alias Loader = Proc(String, Array(Garnet::Graphics::Draw3D)?)

    @loader : Loader?
    @loaded = {} of UInt64 => Components::Model3D
    @cache = {} of String => Array(Garnet::Graphics::Draw3D)
    @loading = {} of String => Garnet::Jobs::Future(Array(Garnet::Graphics::Draw3D)?)
    @missing = Set(String).new
    @stylized : Bool
    @world : Garnet::World?

    def initialize(@loader : Loader? = nil, @stylized : Bool = true)
    end

    # Models load on the World's `Jobs` pool, so adopting a scene with new
    # models doesn't stall a frame; entities get their drawables on the frame
    # the load finishes. Without worker threads loading runs inline.
    def build(world : Garnet::World) : Nil
      @world = world
      world.on_add(Components::Model3D) { |entity, model| sync_model(entity, model) }
      world.on_remove(Components::Model3D) { |entity, _| @loaded.delete(entity.object_id) }
      world.schedule.add(:prepare_render, order: -48, name: "garnet.model3d.sync") do |w, _|
        w.query(Components::Model3D) do |entity, model|
          next if entity.dead?
          if @loaded[entity.object_id]? != model || !entity.has_component?(Components::Drawables3D)
            sync_model(entity, model)
          end
        end
      end
    end

    def close(world : Garnet::World) : Nil
      @loaded.clear
      @cache.clear
      @loading.clear
      @missing.clear
      @world = nil
    end

    # The draws of *asset*, once loaded; starts loading it otherwise.
    private def draws(asset : String) : Array(Garnet::Graphics::Draw3D)?
      if cached = @cache[asset]?
        return cached
      end
      return if @missing.includes?(asset)
      loader = @loader || return
      future = @loading[asset] ||= begin
        stylized = @stylized
        jobs = @world.try(&.jobs) || Garnet::Jobs.shared
        jobs.submit do
          loader.call(asset).try { |loaded| stylized ? loaded.map { |draw| Model3DLoaderPlugin.stylized(draw) } : loaded }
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

    private def sync_model(entity : Garnet::Entity, model : Components::Model3D) : Nil
      return if entity.dead? || model.asset.empty?
      if d = draws(model.asset)
        scaled = if model.scale != 1.0_f32
                   s = Garnet::Math::Mat4.identity.scale(model.scale, model.scale, model.scale)
                   d.map { |draw| Garnet::Graphics::Draw3D.new(draw.mesh, s * draw.transform, material: draw.material, skin: draw.skin) }
                 else
                   d
                 end
        entity << Components::Drawables3D.new(scaled)
        @loaded[entity.object_id] = model
      end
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
