class Garnet::Scene
  # `PostUpdate` order of floating-origin recentering (before `TRANSFORM_ORDER`).
  FLOATING_ORIGIN_ORDER = TRANSFORM_ORDER - 20

  module Components
    # Double-precision 64-bit world coordinate for large-world 3D entities.
    # Paired with `FloatingOriginPlugin`, this automatically updates the
    # entity's `Transform3D` to a precision-safe camera-relative `Float32`
    # local position whenever the floating origin shifts.
    struct WorldPos3D < Garnet::Component
      getter position : Garnet::Math::Vec3d
      getter rotation : Garnet::Math::Quaternion
      getter scale : Garnet::Math::Vec3

      def initialize(@position : Garnet::Math::Vec3d = Garnet::Math::Vec3d.zero,
                     @rotation : Garnet::Math::Quaternion = Garnet::Math::Quaternion.new,
                     @scale : Garnet::Math::Vec3 = Garnet::Math::Vec3.one)
      end

      def self.new(x : Float64, y : Float64, z : Float64, *,
                   rotation : Garnet::Math::Quaternion = Garnet::Math::Quaternion.new,
                   scale : Garnet::Math::Vec3 = Garnet::Math::Vec3.one) : self
        new(Garnet::Math::Vec3d.new(x, y, z), rotation, scale)
      end
    end

    # Marker component identifying the focal entity (typically the active
    # player or camera) whose `WorldPos3D` drives `FloatingOrigin` recentering.
    struct OriginAnchor3D < Garnet::Component
    end
  end

  # Event emitted whenever `FloatingOriginPlugin` shifts the world origin.
  record OriginShifted3D, old_origin : Garnet::Math::Vec3d, new_origin : Garnet::Math::Vec3d,
    delta : Garnet::Math::Vec3d

  # ECS plugin providing automatic large-world floating-origin rebasing.
  #
  # Installs a `Garnet::Math::FloatingOrigin` resource and updates `Transform3D`
  # for every entity carrying `Components::WorldPos3D` relative to the current
  # origin before transform propagation runs.
  class FloatingOriginPlugin
    include Garnet::Plugin

    getter threshold : Float64

    def initialize(@threshold : Float64 = 1000.0)
      raise ArgumentError.new("FloatingOriginPlugin threshold must be positive") unless @threshold.finite? && @threshold > 0.0
    end

    def build(world : World) : Nil
      world.resource(Garnet::Math::FloatingOrigin) { Garnet::Math::FloatingOrigin.new(threshold: @threshold) }
      world.schedule.add(:post_update, order: FLOATING_ORIGIN_ORDER, name: "scene.floating_origin") do |target, _|
        FloatingOriginPlugin.sync(target)
      end
    end

    # Recenters the world's `FloatingOrigin` against the first `OriginAnchor3D`
    # entity (if any) and synchronizes every `WorldPos3D` entity's
    # `Transform3D` to its camera-relative `Float32` local position.
    def self.sync(world : World) : Bool
      origin = world.resource(Garnet::Math::FloatingOrigin) { Garnet::Math::FloatingOrigin.new }
      shifted = false
      old_origin = origin.origin

      world.query(Components::WorldPos3D, has: {Components::OriginAnchor3D}) do |_, anchor|
        if delta = origin.recenter_if_needed(anchor.position)
          shifted = true
          world.emit(OriginShifted3D.new(old_origin, origin.origin, delta))
        end
        break
      end

      world.query(Components::WorldPos3D) do |entity, world_pos|
        local = origin.to_local(world_pos.position)
        existing = entity[Components::Transform3D]?
        if shifted || existing.nil? ||
           existing.position != local ||
           existing.rotation != world_pos.rotation ||
           existing.scale != world_pos.scale
          entity << Components::Transform3D.new(
            position: local,
            rotation: world_pos.rotation,
            scale: world_pos.scale
          )
        end
      end

      shifted
    end
  end
end
