class Garnet::Scene
  module Components
    # Trauma-based shake for a `Camera3D`, the 3D counterpart of
    # `CameraShake`.
    #
    # Add trauma (0..1) on impacts; it decays linearly to zero over
    # *recovery*. The shake amount is trauma raised to *exponent* (2 by
    # default, as in `CameraShake`), and each axis follows its own smooth,
    # deterministic Perlin noise at *frequency* hertz. *translation* is the
    # largest offset along the camera's local X (right), Y (up) and Z (back)
    # axes in world units; *rotation* the largest pitch (X), yaw (Y) and roll
    # (Z) in radians. A zero axis doesn't shake.
    #
    # `#add_shake` stacks extra shakes, each with its own trauma, recovery,
    # amplitudes and frequency; their offsets add up, and each is dropped once
    # its trauma reaches zero. The same *seed* and the same sequence of
    # `#add_trauma`/`#add_shake` calls give the same motion.
    #
    # The offset is applied when rendering and picking (`Scene#camera_world_3d`)
    # and never written to the camera's `Transform3D`. The shake system runs on
    # unscaled time, so a camera keeps shaking through a hit-stop
    # (`World#time_scale`).
    #
    # ```
    # camera << CameraShake3D.new(translation: Vec3.new(0.3, 0.3, 0), seed: 7)
    # camera.mut(CameraShake3D).add_trauma(0.5)
    # camera.mut(CameraShake3D).add_shake(0.8, recovery: 300.milliseconds, frequency: 25)
    # ```
    struct CameraShake3D < Garnet::Component
      # One shake: trauma with its own decay, amplitudes and noise.
      struct Layer
        getter trauma : Float32
        getter recovery : Time::Span
        getter translation : Garnet::Math::Vec3
        getter rotation : Garnet::Math::Vec3
        getter frequency : Float32
        getter exponent : Float32
        getter seed : Int32
        # :nodoc:
        getter time : Float32 = 0_f32

        def initialize(trauma : Number, @recovery : Time::Span, @translation : Garnet::Math::Vec3,
                       @rotation : Garnet::Math::Vec3, frequency : Number, exponent : Number, @seed : Int32)
          @trauma = trauma.to_f32.clamp(0_f32, 1_f32)
          @frequency = frequency.to_f32
          @exponent = exponent.to_f32
          values = {@trauma, @frequency, @exponent, @translation.x, @translation.y, @translation.z,
                    @rotation.x, @rotation.y, @rotation.z}
          unless values.all?(&.finite?) && @frequency >= 0 && @exponent > 0
            raise ArgumentError.new("CameraShake3D requires finite amplitudes, a nonnegative frequency and a positive exponent")
          end
          raise ArgumentError.new("CameraShake3D recovery must be positive") unless @recovery.positive?
        end

        # Trauma raised to the exponent: how strongly this layer shakes now.
        def amount : Float32
          @trauma == 0 ? 0_f32 : @trauma ** @exponent
        end

        # :nodoc:
        def add_trauma(amount : Float32) : Nil
          @trauma = (@trauma + amount).clamp(0_f32, 1_f32)
        end

        # :nodoc:
        def advance(seconds : Float32) : Nil
          @trauma = {@trauma - seconds / @recovery.total_seconds.to_f32, 0_f32}.max
          @time += seconds
        end

        # :nodoc:
        # Adds this layer's current offset to the accumulators.
        def accumulate(offset : StaticArray(Float32, 6)) : StaticArray(Float32, 6)
          strength = amount
          return offset if strength == 0
          t = @time * @frequency
          amplitudes = {@translation.x, @translation.y, @translation.z, @rotation.x, @rotation.y, @rotation.z}
          6.times do |axis|
            amplitude = amplitudes[axis]
            next if amplitude == 0
            offset[axis] += amplitude * strength * CameraShake3D.noise(@seed &+ axis, t)
          end
          offset
        end
      end

      # The base layer, driven by `#add_trauma`.
      getter base : Layer
      # Extra shakes from `#add_shake`, dropped once their trauma reaches zero.
      getter layers : Array(Layer)
      getter seed : Int32
      # Current camera-local translation, updated by the shake system.
      getter offset : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32)
      # Current pitch (X), yaw (Y) and roll (Z) in radians, updated by the
      # shake system.
      getter angles : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32)
      @added = 0

      def initialize(trauma : Number = 0, recovery : Time::Span = 1.second,
                     translation : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0.25_f32, 0.25_f32, 0_f32),
                     rotation : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0.02_f32, 0.02_f32, 0.04_f32),
                     frequency : Number = 15, exponent : Number = 2, @seed : Int32 = 0)
        @base = Layer.new(trauma, recovery, translation, rotation, frequency, exponent, @seed)
        @layers = [] of Layer
      end

      # Adds *amount* trauma to the base layer, capped at 1.
      def add_trauma(amount : Number) : Nil
        @base.add_trauma(amount.to_f32)
      end

      # Stacks another shake starting at *trauma*. Unset amplitudes,
      # frequency and exponent come from the base layer; *axes* then scales
      # the translation and rotation per axis, like a feedback preset's
      # `"axes": [1, 1, 0.2]`.
      def add_shake(trauma : Number, *, recovery : Time::Span = @base.recovery,
                    translation : Garnet::Math::Vec3 = @base.translation, rotation : Garnet::Math::Vec3 = @base.rotation,
                    axes : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(1_f32, 1_f32, 1_f32),
                    frequency : Number = @base.frequency, exponent : Number = @base.exponent) : Nil
        @added += 1
        # Seeds depend only on the base seed and how many shakes came before.
        seed = @seed &+ @added &* 7919
        @layers << Layer.new(trauma, recovery, scale(translation, axes), scale(rotation, axes), frequency, exponent, seed)
      end

      # Total trauma across the base layer and every stacked shake.
      def trauma : Float32
        @layers.sum(@base.trauma, &.trauma)
      end

      # Reports whether any layer still shakes or an offset is still applied.
      def active? : Bool
        trauma > 0 || offset != Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32) || angles != Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32)
      end

      # Camera-local transform of the current offset: translation, then yaw,
      # pitch and roll. Multiply it after the camera's world transform.
      def matrix : Garnet::Math::Mat4
        Garnet::Math::Mat4.translation(offset).rotate_y(angles.y).rotate_x(angles.x).rotate_z(angles.z)
      end

      # :nodoc:
      def advance(seconds : Float32) : Nil
        @base.advance(seconds)
        @layers.map! do |layer|
          layer.advance(seconds)
          layer
        end
        @layers.reject! { |layer| layer.trauma == 0 }
        sums = @layers.reduce(@base.accumulate(StaticArray(Float32, 6).new(0_f32))) { |offset, layer| layer.accumulate(offset) }
        @offset = Garnet::Math::Vec3.new(sums[0], sums[1], sums[2])
        @angles = Garnet::Math::Vec3.new(sums[3], sums[4], sums[5])
      end

      private def scale(value : Garnet::Math::Vec3, axes : Garnet::Math::Vec3) : Garnet::Math::Vec3
        Garnet::Math::Vec3.new(value.x * axes.x, value.y * axes.y, value.z * axes.z)
      end

      # :nodoc:
      # Deterministic 1D Perlin (gradient) noise in -1..1.
      def self.noise(seed : Int32, t : Float32) : Float32
        cell = t.floor
        fraction = t - cell
        i = cell.to_i64
        a = gradient(seed, i) * fraction
        b = gradient(seed, i + 1) * (fraction - 1_f32)
        fade = fraction * fraction * fraction * (fraction * (fraction * 6_f32 - 15_f32) + 10_f32)
        # A 1D gradient lattice peaks at ±0.5; double it to span -1..1.
        ((a + (b - a) * fade) * 2_f32).clamp(-1_f32, 1_f32)
      end

      private def self.gradient(seed : Int32, i : Int64) : Float32
        h = (i.to_u64! &* 0x9E3779B97F4A7C15_u64) ^ (seed.to_u64! &* 0xBF58476D1CE4E5B9_u64)
        h ^= h >> 31
        h &*= 0x94D049BB133111EB_u64
        h ^= h >> 29
        ((h >> 40).to_f32 / (1 << 24).to_f32) * 2_f32 - 1_f32
      end
    end
  end

  # 3D camera systems. Install through `Scene::Plugin`, or call directly.
  module Cameras3D
    # Advances `CameraShake3D` trauma and offsets by *seconds*.
    def self.shake(world : World, seconds : Float32) : Nil
      world.query(Mut(Components::CameraShake3D)) do |_entity, shake|
        value = shake.value
        next unless value.active?
        value.advance(seconds)
        shake.value = value
      end
    end
  end

  # *camera*'s world transform as rendered: its `Transform3D` world transform
  # with any `CameraShake3D` offset applied in camera space. Rendering,
  # `#view_projection_3d` and `#world_to_screen_3d` use it.
  def camera_world_3d(camera : Entity) : Garnet::Math::Mat4
    world = world_transform_3d(camera)
    if shake = camera[Components::CameraShake3D]?
      world = world * shake.matrix if shake.active?
    end
    world
  end
end
