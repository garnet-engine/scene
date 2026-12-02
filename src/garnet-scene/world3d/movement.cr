require "../scene"
require "./environment"
require "./visuals"

class Garnet::Scene
  module Components
    # Pure data component defining a solid or queryable 3D collision volume
    # attached to an entity. Moving or rotating the entity automatically moves
    # and rotates its collider.
    struct Collider3D < Garnet::Component
      alias V = Garnet::Math::Vec3

      enum Shape
        Box
        Cylinder
        Sphere
      end

      getter shape : Shape
      getter half_extents : V
      getter radius : Float32
      getter height : Float32
      getter offset : V
      getter? solid : Bool
      getter tag : String

      def initialize(@shape = Shape::Box,
                     @half_extents = V.new(1.0_f32, 1.0_f32, 1.0_f32),
                     @radius = 1.0_f32, @height = 2.0_f32,
                     @offset = V.new, @solid = true, @tag = "")
      end

      def self.box(hx : Float32, hy : Float32, hz : Float32, *, offset = V.new, solid = true, tag = "") : self
        new(Shape::Box, V.new(hx, hy, hz), {hx, hz}.max, hy * 2_f32, offset, solid, tag)
      end

      def self.cylinder(radius : Float32, height : Float32 = 2.0_f32, *, offset = V.new, solid = true, tag = "") : self
        new(Shape::Cylinder, V.new(radius, height * 0.5_f32, radius), radius, height, offset, solid, tag)
      end

      def self.sphere(radius : Float32, *, offset = V.new, solid = true, tag = "") : self
        new(Shape::Sphere, V.new(radius, radius, radius), radius, radius * 2_f32, offset, solid, tag)
      end
    end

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
    struct CharacterController3D < Garnet::Component
      alias V = Garnet::Math::Vec3

      getter move_speed : Float32
      getter sprint_speed : Float32
      getter radius : Float32
      getter acceleration : Float32
      getter? input_enabled : Bool
      getter velocity : V
      getter facing : V

      def initialize(@move_speed = 7.5_f32, @sprint_speed = 11.5_f32, @radius = 0.45_f32,
                     @acceleration = 18.0_f32, @input_enabled = true,
                     @velocity = V.new, @facing = V.new(0_f32, 0_f32, 1_f32))
      end

      def moving? : Bool
        velocity.x * velocity.x + velocity.z * velocity.z > 0.04_f32
      end

      def with_motion(velocity : V, facing : V) : self
        CharacterController3D.new(@move_speed, @sprint_speed, @radius, @acceleration,
          @input_enabled, velocity, facing)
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

  # World resource providing XZ collision resolution against `Collider3D`s
  # (supporting rotated OBB boxes, cylinders, and spheres) and ground height
  # sampling across `TerrainSampler` + elevated `WalkSurface3D` decks/ramps.
  class CollisionWorld3D
    alias V = Garnet::Math::Vec3

    @scene = Garnet::Scene.new

    # Returns true if a circle at `(x, z)` with *radius* overlaps any solid `Collider3D`.
    def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32,
                 *, ignore : Garnet::Entity? = nil) : Bool
      hit = false
      world.query(Components::Collider3D) do |entity, col|
        next if entity.dead? || !col.solid? || entity.same?(ignore)
        px, pz = pushout_xz(entity, col, x, z, radius)
        if px != 0_f32 || pz != 0_f32
          hit = true
          break
        end
      end
      hit
    end

    # Resolves XZ overlap for a moving circle at *pos* with *radius* against all
    # solid `Collider3D` entities in *world* (sliding cleanly along walls).
    def resolve_xz(world : Garnet::World, pos : V, radius : Float32,
                   *, ignore : Garnet::Entity? = nil, iterations : Int32 = 3) : V
      x = pos.x
      z = pos.z
      iterations.times do
        moved = false
        world.query(Components::Collider3D) do |entity, col|
          next if entity.dead? || !col.solid? || entity.same?(ignore)
          px, pz = pushout_xz(entity, col, x, z, radius)
          if px != 0_f32 || pz != 0_f32
            x += px
            z += pz
            moved = true
          end
        end
        break unless moved
      end
      V.new(x, pos.y, z)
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

    # The solid colliders of *world* as a `CollisionSnapshot`, which answers
    # `blocked?` like this resource without touching the World.
    def snapshot(world : Garnet::World) : CollisionSnapshot
      shapes = [] of Tuple(Garnet::Math::Mat4, Components::Collider3D)
      world.query(Components::Collider3D) do |entity, col|
        next if entity.dead? || !col.solid?
        shapes << {@scene.world_transform_3d(entity), col}
      end
      CollisionSnapshot.new(shapes)
    end

    private def pushout_xz(entity : Garnet::Entity, col : Components::Collider3D,
                           x : Float32, z : Float32, radius : Float32) : Tuple(Float32, Float32)
      CollisionWorld3D.pushout_xz(@scene.world_transform_3d(entity), col, x, z, radius)
    end

    # How far to push a circle at `(x, z)` with *radius* out of collider
    # *col* whose world transform is *mat*, in world XZ; zero when apart.
    def self.pushout_xz(mat : Garnet::Math::Mat4, col : Components::Collider3D,
                        x : Float32, z : Float32, radius : Float32) : Tuple(Float32, Float32)
      cx = mat[0, 3] + col.offset.x
      cz = mat[2, 3] + col.offset.z
      dx = x - cx
      dz = z - cz

      case col.shape
      in .cylinder?, .sphere?
        # Account for uniform/XZ scale from transform
        sx = ::Math.sqrt(mat[0, 0] * mat[0, 0] + mat[2, 0] * mat[2, 0]).to_f32
        sz = ::Math.sqrt(mat[0, 2] * mat[0, 2] + mat[2, 2] * mat[2, 2]).to_f32
        scale = {sx, sz, 0.001_f32}.max
        min_dist = col.radius * scale + radius
        d2 = dx * dx + dz * dz
        return {0_f32, 0_f32} if d2 >= min_dist * min_dist
        d = ::Math.sqrt(d2.to_f64).to_f32
        if d < 0.0001_f32
          {min_dist, 0_f32}
        else
          push = min_dist - d
          {(dx / d) * push, (dz / d) * push}
        end
      in .box?
        sx = {::Math.sqrt(mat[0, 0] * mat[0, 0] + mat[2, 0] * mat[2, 0]).to_f32, 0.001_f32}.max
        sz = {::Math.sqrt(mat[0, 2] * mat[0, 2] + mat[2, 2] * mat[2, 2]).to_f32, 0.001_f32}.max
        yaw = ::Math.atan2(mat[0, 2].to_f64, mat[2, 2].to_f64).to_f32
        ca = ::Math.cos(yaw.to_f64).to_f32
        sa = ::Math.sin(yaw.to_f64).to_f32
        # Transform circle center into box local XZ
        lx = dx * ca - dz * sa
        lz = dx * sa + dz * ca
        hx = col.half_extents.x * sx
        hz = col.half_extents.z * sz
        clamped_x = lx.clamp(-hx, hx)
        clamped_z = lz.clamp(-hz, hz)
        rx = lx - clamped_x
        rz = lz - clamped_z
        d2 = rx * rx + rz * rz
        return {0_f32, 0_f32} if d2 >= radius * radius

        lpx, lpz = if d2 > 0.000001_f32
                     d = ::Math.sqrt(d2.to_f64).to_f32
                     push = radius - d
                     {(rx / d) * push, (rz / d) * push}
                   else
                     # Center is inside box: push out along nearest face
                     pen_x = (hx - lx.abs) + radius
                     pen_z = (hz - lz.abs) + radius
                     if pen_x < pen_z
                       {lx >= 0_f32 ? pen_x : -pen_x, 0_f32}
                     else
                       {0_f32, lz >= 0_f32 ? pen_z : -pen_z}
                     end
                   end
        # Rotate pushout back to world XZ
        {lpx * ca + lpz * sa, -lpx * sa + lpz * ca}
      end
    end
  end

  # Swappable plugin installing `CollisionWorld3D` as a World resource.
  class Collision3DPlugin
    include Garnet::Plugin

    getter collision : CollisionWorld3D

    def initialize(@collision : CollisionWorld3D = CollisionWorld3D.new)
    end

    def build(world : Garnet::World) : Nil
      world.resource(CollisionWorld3D) { @collision }
    end

    def close(world : Garnet::World) : Nil
      world.remove_resource(CollisionWorld3D) if world.resource?(CollisionWorld3D).same?(@collision)
    end
  end

  # Swappable behavior plugin moving `CharacterController3D` entities from
  # `Input::Devices` (WASD/Arrows + Shift) or a custom *input_provider*,
  # resolving against `CollisionWorld3D`, snapping to `sample_ground_y`, and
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
          desired = Garnet::Math::Vec3.new(pos.x + vx * dt, pos.y, pos.z + vz * dt)
          resolved = collision.resolve_xz(w, desired, ctrl.radius, ignore: entity)
          ground_y = collision.sample_ground_y(w, resolved.x, resolved.z, pos.y)
          final_pos = Garnet::Math::Vec3.new(resolved.x, ground_y, resolved.z)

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
      world.on_remove(Components::CameraFollow3D) { |entity, _| @initialized.delete(entity.object_id) }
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

          pos = if !@initialized.includes?(entity.object_id) || follow.smoothing <= 0_f32 || dt <= 0_f32
                  @initialized << entity.object_id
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
          matrix = if pitch = follow.pitch
                     Garnet::Math::Mat4.identity
                       .translate(pos.x, pos.y, pos.z)
                       .rotate_y(follow.yaw)
                       .rotate_x(pitch)
                   else
                     look_at_matrix(pos, look)
                   end
          updates << {entity, Components::Transform3D.new(matrix)}
        end

        updates.each { |(entity, xform)| entity << xform }
      end
    end

    def close(world : Garnet::World) : Nil
      @initialized.clear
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

    private def look_at_matrix(eye : Garnet::Math::Vec3, target : Garnet::Math::Vec3) : Garnet::Math::Mat4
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

  # Solid colliders captured from a `World` (see `CollisionWorld3D#snapshot`),
  # for overlap tests off the World, such as on `Jobs` workers.
  class CollisionSnapshot
    getter shapes : Array(Tuple(Garnet::Math::Mat4, Components::Collider3D))

    def initialize(@shapes : Array(Tuple(Garnet::Math::Mat4, Components::Collider3D)))
    end

    # Whether a circle at `(x, z)` with *radius* overlaps any captured collider.
    def blocked?(x : Float32, z : Float32, radius : Float32) : Bool
      @shapes.any? do |(mat, col)|
        px, pz = CollisionWorld3D.pushout_xz(mat, col, x, z, radius)
        px != 0_f32 || pz != 0_f32
      end
    end
  end
end
