require "../scene"
require "./environment"
require "./visuals"

class Garnet::Scene
  module Components
    # Pure data component marking an elevated walkable deck, pier, bridge, or
    # sloped stair ramp attached to an entity.
    struct WalkSurface3D < Garnet::Component
      getter width : Float32
      getter depth : Float32
      getter surface_y : Float32
      getter slope_z : Float32
      getter step_height : Float32

      def initialize(@width = 4.0_f32, @depth = 4.0_f32, @surface_y = 0.0_f32,
                     @slope_z = 0.0_f32, @step_height = 1.4_f32)
      end
    end

    # Pure data component configuring top-down / HD-2D / 3D character movement.
    #
    # The character is an upright capsule of `radius` and total `height`
    # standing on its transform's position. Height matters once
    # `CollisionWorld3D#step_clearance` is set (see `CollisionWorld3D#move`).
    struct CharacterController3D < Garnet::Component
      alias V = Garnet::Math::Vec3

      getter move_speed : Float32
      getter sprint_speed : Float32
      getter radius : Float32
      getter height : Float32
      getter acceleration : Float32
      getter? input_enabled : Bool
      getter velocity : V
      getter facing : V

      def initialize(@move_speed = 7.5_f32, @sprint_speed = 11.5_f32, @radius = 0.45_f32,
                     @acceleration = 18.0_f32, @input_enabled = true,
                     @velocity = V.new, @facing = V.new(0_f32, 0_f32, 1_f32), *, @height = 1.8_f32)
      end

      def moving? : Bool
        velocity.x * velocity.x + velocity.z * velocity.z > 0.04_f32
      end

      def with_motion(velocity : V, facing : V) : self
        CharacterController3D.new(@move_speed, @sprint_speed, @radius, @acceleration,
          @input_enabled, velocity, facing, height: @height)
      end
    end

    # Pure data component for a smooth 3D camera rig following a target entity.
    struct CameraFollow3D < Garnet::Component
      alias V = Garnet::Math::Vec3

      getter target : Garnet::Entity?
      getter offset : V
      getter look_offset : V
      getter smoothing : Float32
      getter pitch : Float32?
      getter yaw : Float32
      getter? spring_arm : Bool

      def initialize(@target = nil,
                     @offset = V.new(0_f32, 14.0_f32, 24.0_f32),
                     @look_offset = V.new(0_f32, 1.2_f32, 0_f32),
                     @smoothing = 8.0_f32,
                     @pitch = nil, @yaw = 0.0_f32, @spring_arm = false)
      end
    end
  end

  # World resource answering movement queries: solid obstacles through the
  # World's `Obstacles3D` resource, and ground height across
  # `TerrainSampler` and elevated `WalkSurface3D` decks and ramps.
  #
  # `garnet-physics3d-scene` supplies the obstacles from its physics
  # colliders. By default queries are planar: a mover is a vertical column
  # and any collider it overlaps blocks it, whatever its height. With a
  # `step_clearance` movement is height-aware (`#move`): a mover is a
  # capsule that steps onto colliders up to that high, stands on them and
  # passes under ones above its head.
  class CollisionWorld3D
    alias V = Garnet::Math::Vec3

    # Height above a mover's feet that colliders must reach to block it, so
    # floors and curbs below it don't. `nil` (the default) ignores height,
    # as authored colliders have always behaved; set it once colliders'
    # vertical extents match their props, which turns on `#move`'s
    # height-aware path.
    property step_clearance : Float32? = nil

    @scene = Garnet::Scene.new

    # The obstacles answering queries for *world*, or `nil` when no
    # collision engine installed any (then nothing blocks).
    def obstacles(world : Garnet::World) : Obstacles3D?
      world.resource?(Obstacles3D)
    end

    # Returns true if a circle at `(x, z)` with *radius* overlaps a solid
    # collider. With *above*, only colliders reaching higher than it count.
    def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32,
                 *, ignore : Garnet::Entity? = nil, above : Float32? = nil) : Bool
      !!obstacles(world).try(&.blocked?(world, x, z, radius, above: above, ignore: ignore))
    end

    # Resolves XZ overlap for a moving circle with its feet at *pos* and
    # *radius* against the solid colliders of *world*, sliding along walls.
    # With a `step_clearance`, colliders lower than `pos.y + step_clearance`
    # don't block.
    def resolve_xz(world : Garnet::World, pos : V, radius : Float32,
                   *, ignore : Garnet::Entity? = nil, iterations : Int32 = 3) : V
      obstacles = obstacles(world) || return pos
      above = step_clearance.try { |clearance| pos.y + clearance }
      x, z = obstacles.resolve_xz(world, pos.x, pos.z, radius,
        above: above, ignore: ignore, iterations: iterations)
      V.new(x, pos.y, z)
    end

    # Moves a character with its feet at *pos* by *delta* (only X and Z are
    # used) and returns its new feet position, standing on the ground.
    #
    # Without a `step_clearance` the character is a column: it slides out of
    # every collider it overlaps (`#resolve_xz`) and stands on
    # `#sample_ground_y`. With one it is an upright capsule of *radius* and
    # *height*, moved by `Obstacles3D#move`: colliders lower than the
    # clearance are stepped onto and stood on, and ones above its head don't
    # block. It stands on the higher of the collider under it and
    # `#sample_ground_y`.
    def move(world : Garnet::World, pos : V, delta : V, radius : Float32, height : Float32 = 1.8_f32,
             *, ignore : Garnet::Entity? = nil) : V
      target = V.new(pos.x + delta.x, pos.y, pos.z + delta.z)
      unless (clearance = step_clearance) && (obstacles = obstacles(world))
        resolved = resolve_xz(world, target, radius, ignore: ignore)
        return V.new(resolved.x, sample_ground_y(world, resolved.x, resolved.z, pos.y), resolved.z)
      end
      feet, on_collider = obstacles.move(world, pos, V.new(delta.x, 0_f32, delta.z), radius, height,
        step: clearance, ignore: ignore)
      ground = sample_ground_y(world, feet.x, feet.z, feet.y)
      V.new(feet.x, on_collider ? {feet.y, ground}.max : ground, feet.z)
    end

    # Samples walkable ground Y at `(x, z)` across `TerrainSampler` and all
    # `WalkSurface3D` decks/bridges/ramps within `step_height` of *current_y*.
    def sample_ground_y(world : Garnet::World, x : Float32, z : Float32,
                        current_y : Float32? = nil) : Float32
      terrain_y = world.resource?(TerrainSampler).try(&.sample_height(world, x, z))
      best = terrain_y
      world.query(Components::WalkSurface3D) do |entity, surf|
        next if entity.dead?
        mat = @scene.world_transform_3d(entity)
        ox = mat[0, 3]
        oy = mat[1, 3]
        oz = mat[2, 3]
        yaw = ::Math.atan2(mat[0, 2].to_f64, mat[2, 2].to_f64).to_f32
        ca = ::Math.cos(yaw.to_f64).to_f32
        sa = ::Math.sin(yaw.to_f64).to_f32
        dx = x - ox
        dz = z - oz
        lx = dx * ca - dz * sa
        lz = dx * sa + dz * ca
        next unless lx.abs <= surf.width * 0.5_f32 && lz.abs <= surf.depth * 0.5_f32
        sy = oy + surf.surface_y + lz * surf.slope_z
        if cur = current_y
          next if sy > cur + surf.step_height
        end
        best = best ? {best.not_nil!, sy}.max : sy
      end
      best || current_y || 0_f32
    end

    # The solid colliders' and walkable decks' footprints as a
    # `CollisionSnapshot`, which answers `blocked?` without touching the World
    # (used by foliage scattering so grass does not grow through floors/decks).
    def snapshot(world : Garnet::World) : CollisionSnapshot
      prints = (obstacles(world).try(&.footprints(world)) || [] of Footprint3D).dup
      world.query(Components::WalkSurface3D) do |entity, surf|
        next if entity.dead? || surf.surface_y > 3.2_f32
        mat = @scene.world_transform_3d(entity)
        yaw = ::Math.atan2(mat[0, 2].to_f64, mat[2, 2].to_f64).to_f32
        prints << Footprint3D.new(mat[0, 3], mat[2, 3], surf.width * 0.5_f32, surf.depth * 0.5_f32, yaw)
      end
      CollisionSnapshot.new(prints)
    end

    # Changes whenever the solid colliders' or walkable decks' footprints change.
    def signature(world : Garnet::World) : UInt64
      sig = obstacles(world).try(&.signature(world)) || 0_u64
      walk_count = 0_u64
      world.query(Components::WalkSurface3D) do |entity, surf|
        walk_count &+= 1 unless entity.dead? || surf.surface_y > 3.2_f32
      end
      sig ^ (walk_count &* 0x9e3779b97f4a7c15_u64)
    end
  end

  # Swappable behavior plugin moving `CharacterController3D` entities from
  # `Input::Devices` (WASD/Arrows + Shift) or a custom *input_provider*,
  # through `CollisionWorld3D#move` (height-aware once it has a
  # `step_clearance`), standing on the ground it finds, and
  # syncing `Flipbook3D` directional animation rows automatically.
  class CharacterController3DPlugin
    include Garnet::Plugin

    alias InputProvider = Proc(Garnet::World, Tuple(Float32, Float32, Bool))

    @scene = Garnet::Scene.new
    @input_provider : InputProvider?

    def initialize(@input_provider : InputProvider? = nil)
    end

    def build(world : Garnet::World) : Nil
      world.resource(CollisionWorld3D) { CollisionWorld3D.new }
      world.schedule.add(:update, order: 10, name: "garnet.character_controller3d.update") do |w, seconds|
        dt = seconds.clamp(0_f32, 0.05_f32)
        next if dt <= 0_f32
        mx, mz, sprint = sample_input(w)
        collision = w.resource(CollisionWorld3D)

        updates = [] of Tuple(Garnet::Entity, Components::CharacterController3D, Components::Transform3D, Components::Flipbook3D?)
        w.query(Components::CharacterController3D, Components::Transform3D) do |entity, ctrl, _|
          next if entity.dead?
          in_x = ctrl.input_enabled? ? mx : 0_f32
          in_z = ctrl.input_enabled? ? mz : 0_f32
          mag = ::Math.sqrt(in_x * in_x + in_z * in_z).to_f32
          if mag > 1.0_f32
            in_x /= mag
            in_z /= mag
          end
          speed = sprint ? ctrl.sprint_speed : ctrl.move_speed
          target_vx = in_x * speed
          target_vz = in_z * speed
          blend = (1.0_f32 - ::Math.exp((-ctrl.acceleration * dt).to_f64)).to_f32
          vx = ctrl.velocity.x + (target_vx - ctrl.velocity.x) * blend
          vz = ctrl.velocity.z + (target_vz - ctrl.velocity.z) * blend
          vx = 0_f32 if vx.abs < 0.01_f32 && target_vx == 0_f32
          vz = 0_f32 if vz.abs < 0.01_f32 && target_vz == 0_f32

          pos = @scene.world_position_3d(entity)
          final_pos = collision.move(w, pos, Garnet::Math::Vec3.new(vx * dt, 0_f32, vz * dt), ctrl.radius, ctrl.height,
            ignore: entity)

          facing = if mag > 0.05_f32
                     Garnet::Math::Vec3.new(in_x / {mag, 1.0_f32}.max, 0_f32, in_z / {mag, 1.0_f32}.max)
                   else
                     ctrl.facing
                   end
          next_ctrl = ctrl.with_motion(Garnet::Math::Vec3.new(vx, 0_f32, vz), facing)

          next_fb : Components::Flipbook3D? = nil
          if fb = entity[Components::Flipbook3D]?
            moving = next_ctrl.moving?
            row = if facing.x.abs > facing.z.abs
                    facing.x < 0_f32 ? fb.left_row : fb.right_row
                  else
                    facing.z < 0_f32 ? fb.up_row : fb.down_row
                  end
            next_fb = fb.with_playback(row: row, frame: moving ? fb.frame : 0, playing: moving)
          end

          updates << {entity, next_ctrl, Components::Transform3D.new(final_pos.x, final_pos.y, final_pos.z), next_fb}
        end

        updates.each do |(entity, ctrl, xform, fb)|
          entity << ctrl
          entity << xform
          entity << fb if fb
        end
      end
    end

    private def sample_input(world : Garnet::World) : Tuple(Float32, Float32, Bool)
      if provider = @input_provider
        return provider.call(world)
      end
      {% if Garnet.has_constant?(:Input) %}
        if devices = world.resource?(Garnet::Input::Devices)
          kb = devices.keyboard
          mx = ((kb.held?(Garnet::Input::Key::D) || kb.held?(Garnet::Input::Key::Right)) ? 1_f32 : 0_f32) -
               ((kb.held?(Garnet::Input::Key::A) || kb.held?(Garnet::Input::Key::Left)) ? 1_f32 : 0_f32)
          mz = ((kb.held?(Garnet::Input::Key::S) || kb.held?(Garnet::Input::Key::Down)) ? 1_f32 : 0_f32) -
               ((kb.held?(Garnet::Input::Key::W) || kb.held?(Garnet::Input::Key::Up)) ? 1_f32 : 0_f32)
          sprint = kb.held?(Garnet::Input::Key::LeftShift) || kb.held?(Garnet::Input::Key::RightShift)
          return {mx, mz, sprint}
        end
      {% end %}
      {0_f32, 0_f32, false}
    end
  end

  # Swappable behavior plugin smoothly tracking `CameraFollow3D` rigs behind
  # their target entity (or the active `CharacterController3D`) in `:post_update`.
  class CameraFollow3DPlugin
    include Garnet::Plugin
    alias V = Garnet::Math::Vec3

    @scene = Garnet::Scene.new
    @initialized = Set(UInt64).new

    def build(world : Garnet::World) : Nil
      world.on_remove(Components::CameraFollow3D) { |entity, _| @initialized.delete(entity.id) }
      world.schedule.add(:post_update, order: 50, name: "garnet.camera_follow3d.update") do |w, seconds|
        dt = seconds.clamp(0_f32, 0.1_f32)
        default_target = find_default_target(w)
        collision = w.resource?(CollisionWorld3D)

        updates = [] of Tuple(Garnet::Entity, Components::Transform3D)
        w.query(Components::CameraFollow3D) do |entity, follow|
          next if entity.dead?
          target = follow.target
          target = nil if target && target.dead?
          target ||= default_target
          next unless target

          tpos = @scene.world_position_3d(target)
          desired = Garnet::Math::Vec3.new(
            tpos.x + follow.offset.x,
            tpos.y + follow.offset.y,
            tpos.z + follow.offset.z,
          )
          if follow.spring_arm? && collision && collision.blocked?(w, desired.x, desired.z, 0.4_f32, ignore: target)
            # Pull camera halfway toward target along XZ when obstructed
            desired = Garnet::Math::Vec3.new(
              tpos.x + follow.offset.x * 0.55_f32,
              tpos.y + follow.offset.y * 0.75_f32,
              tpos.z + follow.offset.z * 0.55_f32,
            )
          end

          pos = if !@initialized.includes?(entity.id) || follow.smoothing <= 0_f32 || dt <= 0_f32
                  @initialized << entity.id
                  desired
                else
                  cur = @scene.world_position_3d(entity)
                  alpha = (1.0_f32 - ::Math.exp((-follow.smoothing * dt).to_f64)).to_f32
                  Garnet::Math::Vec3.new(
                    cur.x + (desired.x - cur.x) * alpha,
                    cur.y + (desired.y - cur.y) * alpha,
                    cur.z + (desired.z - cur.z) * alpha,
                  )
                end

          look = Garnet::Math::Vec3.new(
            tpos.x + follow.look_offset.x,
            tpos.y + follow.look_offset.y,
            tpos.z + follow.look_offset.z,
          )
          matrix = CameraFollow3DPlugin.orient_matrix(pos, look, follow)
          updates << {entity, Components::Transform3D.new(matrix)}
        end

        updates.each { |(entity, xform)| entity << xform }
      end
    end

    def close(world : Garnet::World) : Nil
      @initialized.clear
    end

    # Computes the settled `Transform3D` for a `CameraFollow3D` camera tracking
    # its explicit target or the first `CharacterController3D` in *root* (used
    # by the editor's Scene View camera preview without mutating the document).
    def self.resolve_transform(scene : Garnet::Scene, camera : Garnet::Entity, root : Garnet::Entity) : Components::Transform3D?
      follow = camera[Components::CameraFollow3D]? || return
      target = follow.target
      target = nil if target && target.dead?
      target ||= find_default_target_in(root)
      return unless target
      tpos = scene.world_position_3d(target)
      pos = Garnet::Math::Vec3.new(
        tpos.x + follow.offset.x,
        tpos.y + follow.offset.y,
        tpos.z + follow.offset.z,
      )
      look = Garnet::Math::Vec3.new(
        tpos.x + follow.look_offset.x,
        tpos.y + follow.look_offset.y,
        tpos.z + follow.look_offset.z,
      )
      Components::Transform3D.new(orient_matrix(pos, look, follow))
    end

    def self.orient_matrix(pos : Garnet::Math::Vec3, look : Garnet::Math::Vec3,
                           follow : Components::CameraFollow3D) : Garnet::Math::Mat4
      if pitch = follow.pitch
        Garnet::Math::Mat4.identity
          .translate(pos.x, pos.y, pos.z)
          .rotate_y(follow.yaw)
          .rotate_x(pitch)
      else
        look_at_matrix(pos, look)
      end
    end

    private def self.find_default_target_in(entity : Garnet::Entity) : Garnet::Entity?
      return nil if entity.dead?
      return entity if entity[Components::CharacterController3D]? && entity[Components::Transform3D]?
      entity.children.each do |child|
        if found = find_default_target_in(child)
          return found
        end
      end
      nil
    end

    private def find_default_target(world : Garnet::World) : Garnet::Entity?
      found : Garnet::Entity? = nil
      world.query(Components::CharacterController3D, Components::Transform3D) do |entity, _, _|
        next if entity.dead?
        found = entity
        break
      end
      found
    end

    def self.look_at_matrix(eye : Garnet::Math::Vec3, target : Garnet::Math::Vec3) : Garnet::Math::Mat4
      forward = V.new(target.x - eye.x, target.y - eye.y, target.z - eye.z).normalized? || V.new(0_f32, 0_f32, -1_f32)
      z_axis = V.new(-forward.x, -forward.y, -forward.z)
      up = V.new(0_f32, 1_f32, 0_f32)
      x_axis = up.cross(z_axis).normalized? || V.new(1_f32, 0_f32, 0_f32)
      y_axis = z_axis.cross(x_axis)
      Garnet::Math::Mat4.new(StaticArray[
        x_axis.x, x_axis.y, x_axis.z, 0_f32,
        y_axis.x, y_axis.y, y_axis.z, 0_f32,
        z_axis.x, z_axis.y, z_axis.z, 0_f32,
        eye.x, eye.y, eye.z, 1_f32,
      ])
    end
  end
end
