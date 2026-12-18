require "../scene"

class Garnet::Scene
  module Components
    # Pure data component describing a stylized 3D particle emitter (flames,
    # rising sparks, campfire smoke, glowing embers).
    struct ParticleEmitter3D < Garnet::Component
      alias Kind = Garnet::Graphics::Materials3D::FireParticleKind

      getter kind : Kind
      getter count : Int32
      getter spawn_radius : Float32
      getter rise_height : Float32
      getter speed : Float32
      getter size : Float32
      getter intensity : Float32
      getter tint : Garnet::Color
      getter seed : UInt32
      getter? emitting : Bool

      def initialize(@kind = Kind::Flame, @count = 10, @spawn_radius = 0.35_f32,
                     @rise_height = 1.8_f32, @speed = 1.0_f32, @size = 0.65_f32,
                     @intensity = 1.1_f32, @tint = Garnet::Color::WHITE,
                     @seed = 42_u32, @emitting = true)
      end
    end

    # Pure data component describing a volumetric light shaft / god-ray cluster.
    struct LightShaft3D < Garnet::Component
      getter width : Float32
      getter height : Float32
      getter count : Int32
      getter tilt_x : Float32
      getter tilt_z : Float32
      getter tint : Garnet::Color
      getter intensity : Float32
      getter dust_strength : Float32
      getter seed : UInt32

      def initialize(@width = 2.6_f32, @height = 12.0_f32, @count = 3,
                     @tilt_x = 0.25_f32, @tilt_z = 0.15_f32,
                     @tint = Garnet::Color.srgb(1.0_f32, 0.90_f32, 0.68_f32),
                     @intensity = 0.24_f32, @dust_strength = 0.35_f32, @seed = 7_u32)
      end
    end

    # Pure data component for an animated HD-2D sprite sheet rendered as a lit,
    # shadow-casting 3D cutout quad.
    struct Flipbook3D < Garnet::Component
      getter columns : Int32
      getter rows : Int32
      getter row : Int32
      getter frame : Int32
      getter fps : Float32
      getter elapsed : Float32
      getter width : Float32
      getter height : Float32
      getter? playing : Bool
      getter? flip_x : Bool
      getter? casts_shadow : Bool
      getter tint : Garnet::Color
      getter texture : Garnet::Graphics::Texture?
      getter texture_asset : String?
      getter pivot_x : Float32
      getter pivot_y : Float32
      getter down_row : Int32
      getter up_row : Int32
      getter left_row : Int32
      getter right_row : Int32
      getter crop_x : Float32
      getter crop_y : Float32
      getter crop_width : Float32
      getter crop_height : Float32

      def initialize(@columns = 4, @rows = 4, @row = 0, @frame = 0, @fps = 8.0_f32,
                     @elapsed = 0.0_f32, @width = 1.4_f32, @height = 1.8_f32,
                     @playing = true, @flip_x = false, @casts_shadow = true,
                     @tint = Garnet::Color::WHITE, @texture = nil, @texture_asset = nil,
                     @down_row = 0, @up_row = 1, @left_row = 2, @right_row = 3,
                     @pivot_x = 0.5_f32, @pivot_y = 1_f32,
                     @crop_x = 0_f32, @crop_y = 0_f32, @crop_width = 0_f32, @crop_height = 0_f32)
        @columns = {@columns, 1}.max
        @rows = {@rows, 1}.max
        @row = @row.clamp(0, @rows - 1)
        @frame = @frame.clamp(0, @columns - 1)
      end

      # Returns a copy with updated playback state.
      def with_playback(*, row : Int32 = @row, frame : Int32 = @frame,
                        elapsed : Float32 = @elapsed, playing : Bool = @playing,
                        flip_x : Bool = @flip_x) : self
        Flipbook3D.new(
          @columns, @rows, row.clamp(0, @rows - 1), frame.clamp(0, @columns - 1),
          @fps, elapsed, @width, @height, playing, flip_x, @casts_shadow,
          @tint, @texture, @texture_asset, @down_row, @up_row, @left_row, @right_row, @pivot_x, @pivot_y, @crop_x, @crop_y, @crop_width, @crop_height,
        )
      end

      def visual_key
        {@columns, @rows, @row, @frame, @width, @height, @flip_x, @casts_shadow, @tint,
         @texture, @texture_asset, @pivot_x, @pivot_y, @crop_x, @crop_y, @crop_width, @crop_height}
      end

      # Returns normalized UV rect `{u0, v0, u1, v1}` for the current `(frame, row)`.
      def uv_bounds : Tuple(Float32, Float32, Float32, Float32)
        if @crop_width > 0 && @crop_height > 0
          left = @crop_x.clamp(0_f32, 1_f32)
          top = @crop_y.clamp(0_f32, 1_f32)
          right = (left + @crop_width).clamp(left, 1_f32)
          bottom = (top + @crop_height).clamp(top, 1_f32)
          return @flip_x ? {right, top, left, bottom} : {left, top, right, bottom}
        end
        u_step = 1.0_f32 / @columns.to_f32
        v_step = 1.0_f32 / @rows.to_f32
        u0 = @frame.to_f32 * u_step
        u1 = u0 + u_step
        v0 = @row.to_f32 * v_step
        v1 = v0 + v_step
        @flip_x ? {u1, v0, u0, v1} : {u0, v0, u1, v1}
      end
    end

    # Optional grounded contact shadow disc placed under a sprite or character.
    struct ContactShadow3D < Garnet::Component
      getter radius : Float32
      getter opacity : Float32
      getter y_offset : Float32

      def initialize(@radius = 0.55_f32, @opacity = 0.42_f32, @y_offset = 0.02_f32)
      end
    end

    # Named lighting, fog, and post-processing mood preset.
    record AtmospherePreset,
      name : String,
      sun_direction : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0.45_f32, 0.85_f32, 0.40_f32),
      sun_color : Garnet::Color = Garnet::Color.srgb(1.0_f32, 0.96_f32, 0.88_f32),
      sun_intensity : Float32 = 1.25_f32,
      ambient_color : Garnet::Color = Garnet::Color.srgb(0.32_f32, 0.36_f32, 0.44_f32),
      fog_color : Garnet::Color = Garnet::Color.srgb(0.68_f32, 0.78_f32, 0.86_f32),
      fog_density : Float32 = 0.012_f32,
      fog_height : Float32 = 4.0_f32,
      exposure : Float32 = 1.0_f32,
      skybox_tint : Garnet::Color = Garnet::Color::WHITE,
      lut_asset : String? = nil,
      lut_intensity : Float32 = 0.34_f32

    # Pure data component storing named atmosphere/time-of-day mood presets on
    # a scene root (e.g. Morning, Golden Hour, Lantern Dusk).
    struct AtmospherePresets3D < Garnet::Component
      getter presets : Array(AtmospherePreset)
      getter active : String
      getter blend_seconds : Float32

      def initialize(@presets = [] of AtmospherePreset, @active = "", @blend_seconds = 0.8_f32)
      end

      def preset?(name : String) : AtmospherePreset?
        @presets.find { |p| p.name == name }
      end

      def next_name(current : String) : String?
        return nil if @presets.empty?
        idx = @presets.index { |p| p.name == current } || -1
        @presets[(idx + 1) % @presets.size].name
      end
    end
  end

  # Swappable behavior plugin animating `ParticleEmitter3D` entities via
  # `Materials3D.fire_particle`.
  class Particles3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics
    alias M = Garnet::Math::Mat4

    @elapsed = 0_f32

    private UNIT_QUAD = G::Mesh3D.new(
      G::Stream(Float32).new([
        -0.5_f32, 0.0_f32, 0.0_f32,
        0.5_f32, 0.0_f32, 0.0_f32,
        0.5_f32, 1.0_f32, 0.0_f32,
        -0.5_f32, 1.0_f32, 0.0_f32,
      ]),
      G::Stream(UInt32).new([0_u32, 1_u32, 2_u32, 0_u32, 2_u32, 3_u32]),
      uvs: G::Stream(Float32).new([0_f32, 1_f32, 1_f32, 1_f32, 1_f32, 0_f32, 0_f32, 0_f32]),
      normals: G::Stream(Float32).new([0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32]),
    )

    def build(world : Garnet::World) : Nil
      # Particles follow the world's time scale, though they update in PrepareRender.
      world.schedule.add(:prepare_render, order: -35, name: "garnet.particles3d.update", delta: :scaled) do |w, seconds|
        @elapsed += seconds
        w.query(Components::ParticleEmitter3D) do |entity, emitter|
          next if entity.dead?
          unless emitter.emitting? && emitter.count > 0
            entity.delete(Components::Drawables3D)
            next
          end
          update_emitter(entity, emitter)
        end
      end
    end

    private def update_emitter(entity : Garnet::Entity, emitter : Components::ParticleEmitter3D) : Nil
      draws = Array(G::Draw3D).new(emitter.count)
      if emitter.kind.ember?
        s = emitter.size
        mat = M.identity.translate(0_f32, 0.08_f32, 0_f32).rotate_x(-::Math::PI.to_f32 * 0.5_f32).translate(0_f32, -0.5_f32 * s, 0_f32).scale(s, s, 1_f32)
        material = G::Materials3D.fire_particle(emitter.kind,
          age: 0.5_f32, seed: emitter.seed.to_f32, intensity: emitter.intensity, tint: emitter.tint)
        draws << G::Draw3D.new(UNIT_QUAD, mat, material: material)
        entity << Components::Drawables3D.new(draws)
        return
      end
      count = emitter.count.clamp(1, 64)
      count.times do |i|
        seed_f = (emitter.seed.to_f32 * 0.137_f32 + i.to_f32 * 1.6180339_f32)
        phase = ((@elapsed * emitter.speed * (0.75_f32 + (i % 5) * 0.1_f32) + i.to_f32 / count.to_f32) % 1.0_f32)
        angle = seed_f * 6.2831853_f32
        r = emitter.spawn_radius * ((i * 37 % 100) / 100.0_f32)
        sway = ::Math.sin((@elapsed * 2.4_f32 + seed_f).to_f64).to_f32 * 0.12_f32 * phase
        px = ::Math.cos(angle.to_f64).to_f32 * r + sway
        pz = ::Math.sin(angle.to_f64).to_f32 * r
        py = phase * emitter.rise_height
        scale = emitter.size * (emitter.kind.smoke? ? (0.6_f32 + phase * 1.4_f32) : (1.0_f32 - phase * 0.55_f32))
        yaw = (i % 4) * (::Math::PI.to_f32 * 0.25_f32)
        mat = M.identity.translate(px, py, pz).rotate_y(yaw).scale(scale, scale, 1_f32)
        material = G::Materials3D.fire_particle(emitter.kind,
          age: phase, seed: seed_f, intensity: emitter.intensity, tint: emitter.tint)
        draws << G::Draw3D.new(UNIT_QUAD, mat, material: material)
      end
      entity << Components::Drawables3D.new(draws)
    end
  end

  # Swappable behavior plugin building volumetric `LightShaft3D` ribbons using
  # `Materials3D.light_shaft`.
  class LightShafts3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics
    alias M = Garnet::Math::Mat4

    @built = {} of UInt64 => Components::LightShaft3D

    def build(world : Garnet::World) : Nil
      world.on_add(Components::LightShaft3D) { |entity, shaft| sync_shaft(entity, shaft) }
      world.on_remove(Components::LightShaft3D) { |entity, _| @built.delete(entity.id) }
      world.schedule.add(:prepare_render, order: -34, name: "garnet.light_shafts3d.sync") do |w, _|
        w.query(Components::LightShaft3D) do |entity, shaft|
          next if entity.dead?
          if @built[entity.id]? != shaft || !entity.has_component?(Components::Drawables3D)
            sync_shaft(entity, shaft)
          end
        end
      end
    end

    def close(world : Garnet::World) : Nil
      @built.clear
    end

    private def sync_shaft(entity : Garnet::Entity, shaft : Components::LightShaft3D) : Nil
      hw = shaft.width * 0.5_f32
      h = shaft.height
      mesh = G::Mesh3D.new(
        G::Stream(Float32).new([
          -hw, 0_f32, 0_f32,
          hw, 0_f32, 0_f32,
          hw, h, 0_f32,
          -hw, h, 0_f32,
        ]),
        G::Stream(UInt32).new([0_u32, 1_u32, 2_u32, 0_u32, 2_u32, 3_u32]),
        uvs: G::Stream(Float32).new([0_f32, 1_f32, 1_f32, 1_f32, 1_f32, 0_f32, 0_f32, 0_f32]),
        normals: G::Stream(Float32).new([0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32]),
      )
      n = shaft.count.clamp(1, 8)
      draws = Array(G::Draw3D).new(n)
      n.times do |i|
        yaw = (i.to_f32 / n.to_f32) * ::Math::PI.to_f32
        mat = M.identity.rotate_x(shaft.tilt_x).rotate_z(shaft.tilt_z).rotate_y(yaw)
        material = G::Materials3D.light_shaft(
          tint: shaft.tint,
          intensity: shaft.intensity,
          seed: shaft.seed.to_f32 + i.to_f32 * 3.17_f32,
          dust_strength: shaft.dust_strength,
        )
        draws << G::Draw3D.new(mesh, mat, material: material)
      end
      entity << Components::Drawables3D.new(draws)
      @built[entity.id] = shaft
    end
  end

  # Swappable behavior plugin advancing `Flipbook3D` animation frames and
  # publishing lit HD-2D sprite `Drawables3D` (+ optional `ContactShadow3D`).
  class Flipbook3DPlugin
    include Garnet::Plugin

    private struct RenderedPose < Garnet::Component
      getter sprite : Components::Flipbook3D
      getter shadow : Components::ContactShadow3D?

      def initialize(@sprite, @shadow)
      end
    end

    alias G = Garnet::Graphics
    alias M = Garnet::Math::Mat4

    @texture_resolver : Proc(String, Garnet::Graphics::Texture?)?

    private SHADOW_DISC = begin
      segs = 12
      positions = [0_f32, 0_f32, 0_f32]
      normals = [0_f32, 1_f32, 0_f32]
      uvs = [0.5_f32, 0.5_f32]
      indices = [] of UInt32
      segs.times do |i|
        a = (i.to_f64 / segs) * ::Math::PI * 2.0
        ca = ::Math.cos(a).to_f32
        sa = ::Math.sin(a).to_f32
        positions << ca << 0_f32 << sa
        normals << 0_f32 << 1_f32 << 0_f32
        uvs << (0.5_f32 + ca * 0.5_f32) << (0.5_f32 + sa * 0.5_f32)
        indices << 0_u32 << (i + 1).to_u32 << ((i + 1) % segs + 1).to_u32
      end
      G::Mesh3D.new(
        G::Stream(Float32).new(positions),
        G::Stream(UInt32).new(indices),
        uvs: G::Stream(Float32).new(uvs),
        normals: G::Stream(Float32).new(normals),
      )
    end

    def initialize(@texture_resolver : Proc(String, Garnet::Graphics::Texture?)? = nil)
    end

    def build(world : Garnet::World) : Nil
      world.on_add(Components::Flipbook3D) { |entity, fb| sync_flipbook(entity, fb) }
      world.schedule.add(:update, order: 20, name: "garnet.flipbook3d.advance") do |w, seconds|
        updates = [] of Tuple(Garnet::Entity, Components::Flipbook3D, Bool)
        w.query(Components::Flipbook3D) do |entity, fb|
          next if entity.dead?
          next_fb = if fb.playing? && fb.fps > 0 && fb.columns > 1
                      elapsed = fb.elapsed + seconds
                      frame_len = 1.0_f32 / fb.fps
                      if elapsed >= frame_len
                        steps = (elapsed / frame_len).floor.to_i
                        fb.with_playback(
                          frame: (fb.frame + steps) % fb.columns,
                          elapsed: elapsed - steps * frame_len,
                        )
                      else
                        fb.with_playback(elapsed: elapsed)
                      end
                    else
                      fb
                    end
          rendered = entity[RenderedPose]?
          needs_sync = rendered.nil? || !entity.has_component?(Components::Drawables3D) ||
                       rendered.sprite.visual_key != next_fb.visual_key ||
                       rendered.shadow != entity[Components::ContactShadow3D]?
          updates << {entity, next_fb, needs_sync} if next_fb != fb || needs_sync
        end
        updates.each do |(entity, fb, needs_sync)|
          entity << fb
          sync_flipbook(entity, fb) if needs_sync
        end
      end
    end

    private def sync_flipbook(entity : Garnet::Entity, fb : Components::Flipbook3D) : Nil
      return if entity.dead?
      u0, v0, u1, v1 = fb.uv_bounds
      left = -fb.width * fb.pivot_x
      right = left + fb.width
      bottom = fb.height * (fb.pivot_y - 1_f32)
      top = bottom + fb.height
      mesh = G::Mesh3D.new(
        G::Stream(Float32).new([
          left, bottom, 0_f32,
          right, bottom, 0_f32,
          right, top, 0_f32,
          left, top, 0_f32,
        ]),
        G::Stream(UInt32).new([0_u32, 1_u32, 2_u32, 0_u32, 2_u32, 3_u32]),
        uvs: G::Stream(Float32).new([u0, v1, u1, v1, u1, v0, u0, v0]),
        normals: G::Stream(Float32).new([0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 1_f32]),
      )
      tex = fb.texture || fb.texture_asset.try { |id| @texture_resolver.try(&.call(id)) }
      material = G::Materials3D.lit_sprite(tex, tint: fb.tint, casts_shadow: fb.casts_shadow?)
      draws = [G::Draw3D.new(mesh, material: material)]
      if shadow = entity[Components::ContactShadow3D]?
        smat = G::Material3D.new(Garnet::Color.new(0_f32, 0_f32, 0_f32, shadow.opacity),
          alpha: G::Alpha3D::Blend, unlit: true, casts_shadow: false, depth_write: false)
        sx = M.identity.translate(0_f32, shadow.y_offset, 0_f32).scale(shadow.radius, 1_f32, shadow.radius)
        draws << G::Draw3D.new(SHADOW_DISC, sx, material: smat)
      end
      entity << Components::Drawables3D.new(draws)
      entity << RenderedPose.new(fb, entity[Components::ContactShadow3D]?)
    end
  end

  # World resource controlling active mood/time-of-day transitions across
  # `Components::AtmospherePresets3D`.
  class AtmosphereController
    getter current_mood : String? = nil
    getter target_mood : String? = nil
    getter blend_progress : Float32 = 1.0_f32
    @from : Components::AtmospherePreset? = nil
    @to : Components::AtmospherePreset? = nil
    @blend_duration : Float32 = 0.8_f32

    def set_mood(world : Garnet::World, name : String, *, instant : Bool = false) : Bool
      preset : Components::AtmospherePreset? = nil
      duration = 0.8_f32
      world.query(Components::AtmospherePresets3D) do |entity, presets|
        next if entity.dead?
        if found = presets.preset?(name)
          preset = found
          duration = presets.blend_seconds
          break
        end
      end
      target = preset || return false
      @from = current_interpolated || target
      @to = target
      @target_mood = target.name
      @blend_duration = instant ? 0_f32 : duration
      @blend_progress = (instant || duration <= 0_f32) ? 1.0_f32 : 0.0_f32
      @current_mood = target.name if @blend_progress >= 1.0_f32
      true
    end

    def cycle_mood(world : Garnet::World, *, instant : Bool = false) : String?
      next_mood : String? = nil
      world.query(Components::AtmospherePresets3D) do |entity, presets|
        next if entity.dead?
        cur = @target_mood || @current_mood || presets.active
        if candidate = presets.next_name(cur)
          next_mood = candidate
          break
        end
      end
      if name = next_mood
        set_mood(world, name, instant: instant)
      end
      next_mood
    end

    def current_interpolated : Components::AtmospherePreset?
      to = @to || return nil
      from = @from || return to
      t = @blend_progress.clamp(0_f32, 1_f32)
      return to if t >= 1_f32
      s = t * t * (3_f32 - 2_f32 * t)
      dir = lerp_vec(from.sun_direction, to.sun_direction, s).normalized? || to.sun_direction
      Components::AtmospherePreset.new(
        name: to.name,
        sun_direction: dir,
        sun_color: lerp_color(from.sun_color, to.sun_color, s),
        sun_intensity: from.sun_intensity + (to.sun_intensity - from.sun_intensity) * s,
        ambient_color: lerp_color(from.ambient_color, to.ambient_color, s),
        fog_color: lerp_color(from.fog_color, to.fog_color, s),
        fog_density: from.fog_density + (to.fog_density - from.fog_density) * s,
        fog_height: from.fog_height + (to.fog_height - from.fog_height) * s,
        exposure: from.exposure + (to.exposure - from.exposure) * s,
        skybox_tint: lerp_color(from.skybox_tint, to.skybox_tint, s),
        lut_asset: to.lut_asset,
        lut_intensity: from.lut_intensity + (to.lut_intensity - from.lut_intensity) * s,
      )
    end

    protected def advance(seconds : Float32) : Components::AtmospherePreset?
      return nil unless @to
      if @blend_progress < 1.0_f32
        step = @blend_duration > 0_f32 ? seconds / @blend_duration : 1.0_f32
        @blend_progress = (@blend_progress + step).clamp(0_f32, 1_f32)
        @current_mood = @target_mood if @blend_progress >= 1.0_f32
      end
      current_interpolated
    end

    private def lerp_vec(a : Garnet::Math::Vec3, b : Garnet::Math::Vec3, t : Float32) : Garnet::Math::Vec3
      Garnet::Math::Vec3.new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
    end

    private def lerp_color(a : Garnet::Color, b : Garnet::Color, t : Float32) : Garnet::Color
      Garnet::Color.new(
        a.red + (b.red - a.red) * t,
        a.green + (b.green - a.green) * t,
        a.blue + (b.blue - a.blue) * t,
        a.alpha + (b.alpha - a.alpha) * t,
      )
    end
  end

  # Swappable behavior plugin applying `AtmospherePresets3D` mood blends to the
  # world's directional `Light3D`, `Environment3D`, and `PostProcess3D`.
  class Atmosphere3DPlugin
    include Garnet::Plugin
    alias G = Garnet::Graphics

    getter controller : AtmosphereController
    @texture_resolver : Proc(String, Garnet::Graphics::Texture?)?
    @base_point_intensities = {} of UInt64 => Float32
    @base_bloom_intensities = {} of UInt64 => Float32
    @base_diffuse_probes = {} of UInt64 => G::DiffuseProbe3D
    @base_specular_envs = {} of UInt64 => G::SpecularEnvironment3D

    def initialize(@texture_resolver : Proc(String, Garnet::Graphics::Texture?)? = nil,
                   @controller : AtmosphereController = AtmosphereController.new)
    end

    def build(world : Garnet::World) : Nil
      ctrl = world.resource(AtmosphereController) { @controller }
      world.on_remove(Components::Light3D) { |entity, _| @base_point_intensities.delete(entity.id) }
      world.on_remove(Components::PostProcess3D) { |entity, _| @base_bloom_intensities.delete(entity.id) }
      world.on_remove(Components::Environment3D) do |entity, _|
        @base_diffuse_probes.delete(entity.id)
        @base_specular_envs.delete(entity.id)
      end
      world.on_add(Components::AtmospherePresets3D) do |_, presets|
        if !presets.active.empty?
          ctrl.set_mood(world, presets.active, instant: true)
        elsif first = presets.presets.first?
          ctrl.set_mood(world, first.name, instant: true)
        end
      end
      world.schedule.add(:update, order: 25, name: "garnet.atmosphere3d.update") do |w, seconds|
        if preset = ctrl.advance(seconds)
          apply_preset(w, preset)
        end
      end
    end

    def close(world : Garnet::World) : Nil
      @base_point_intensities.clear
      @base_bloom_intensities.clear
      @base_diffuse_probes.clear
      @base_specular_envs.clear
      world.remove_resource(AtmosphereController) if world.resource?(AtmosphereController).same?(@controller)
    end

    private def apply_preset(world : Garnet::World, preset : Components::AtmospherePreset) : Nil
      dusk = preset.sun_intensity < 0.85_f32
      golden = !dusk && preset.sun_color.blue < 0.50_f32
      point_scale = dusk ? 2.1_f32 : (golden ? 1.55_f32 : 0.85_f32)
      bloom_scale = dusk ? 1.55_f32 : (golden ? 1.25_f32 : 1.0_f32)

      world.query(Components::Light3D) do |entity, comp|
        next if entity.dead?
        if comp.light.directional?
          entity << Components::Light3D.new(
            G::Light3D.directional(preset.sun_direction, preset.sun_color, preset.sun_intensity)
          )
        elsif comp.light.point?
          base = @base_point_intensities[entity.id] ||= comp.light.intensity
          l = comp.light
          entity << Components::Light3D.new(
            G::Light3D.point(l.vector, l.range, l.color, base * point_scale)
          )
        end
      end
      world.query(Components::Environment3D) do |entity, comp|
        next if entity.dead?
        env = comp.environment
        fog = preset.fog_density > 0_f32 ? G::Fog3D.new(preset.fog_color, preset.fog_density, preset.fog_height) : nil
        ground_fog = env.ground_fog.try do |gf|
          G::Fog3D.new(preset.fog_color, preset.fog_density * 0.78_f32, gf.height, gf.falloff)
        end
        ibl_scale = dusk ? 0.35_f32 : (golden ? 0.85_f32 : 1.0_f32)
        probe = if current = env.diffuse_probe
                  base_probe = @base_diffuse_probes[entity.id] ||= current
                  base_probe.tinted(preset.skybox_tint, ibl_scale)
                end
        spec_env = if current = env.specular_environment
                     base_spec = @base_specular_envs[entity.id] ||= current
                     G::SpecularEnvironment3D.new(base_spec.texture, base_spec.intensity * ibl_scale)
                   end
        entity << Components::Environment3D.new(
          G::Environment3D.new(preset.ambient_color, env.lights, fog, ground_fog,
            diffuse_probe: probe, specular_environment: spec_env,
            time: env.time, wind_direction: env.wind_direction, wind_strength: env.wind_strength,
            interactor: env.interactor, interactor_radius: env.interactor_radius)
        )
      end
      world.query(Components::PostProcess3D) do |entity, pp|
        next if entity.dead?
        tone = pp.tone_map.try { |tm| G::ToneMap.new(exposure: preset.exposure, mode: tm.mode) }
        bloom = pp.bloom.try do |b|
          base_bi = @base_bloom_intensities[entity.id] ||= b.intensity
          G::Bloom.new(threshold: b.threshold, knee: b.knee, intensity: base_bi * bloom_scale, levels: b.levels, radius: b.radius)
        end
        lut = if (id = preset.lut_asset) && (tex = @texture_resolver.try(&.call(id)))
                G::ColorLUT.new(tex, preset.lut_intensity)
              else
                pp.color_lut
              end
        entity << Components::PostProcess3D.new(
          bloom: bloom, depth_of_field: pp.depth_of_field, tone_map: tone,
          color_lut: lut, vignette: pp.vignette, antialias: pp.antialias,
          skybox: pp.skybox, skybox_tint: preset.skybox_tint,
        )
      end
    end
  end
end
