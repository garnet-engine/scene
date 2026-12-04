require "../scene"

class Garnet::Scene
  # The XZ footprint of one solid collider: a circle (`round?`, radius
  # `half_x`) or a box with half extents `half_x` and `half_z` turned by
  # `yaw` radians about Y. Plain data, for overlap tests off the World.
  record Footprint3D, center_x : Float32, center_z : Float32, half_x : Float32, half_z : Float32,
    yaw : Float32 = 0_f32, round : Bool = false do
    # A circle of *radius* around `(x, z)`.
    def self.circle(x : Float32, z : Float32, radius : Float32) : self
      new(x, z, radius, radius, 0_f32, true)
    end

    def round? : Bool
      @round
    end

    # How far to push a circle at `(x, z)` with *radius* out of this
    # footprint, in world XZ; zero when apart.
    def pushout(x : Float32, z : Float32, radius : Float32) : Tuple(Float32, Float32)
      dx = x - center_x
      dz = z - center_z
      if round?
        min_dist = half_x + radius
        d2 = dx * dx + dz * dz
        return {0_f32, 0_f32} if d2 >= min_dist * min_dist
        d = ::Math.sqrt(d2.to_f64).to_f32
        return {min_dist, 0_f32} if d < 0.0001_f32
        push = min_dist - d
        return {(dx / d) * push, (dz / d) * push}
      end
      ca = ::Math.cos(yaw.to_f64).to_f32
      sa = ::Math.sin(yaw.to_f64).to_f32
      # The circle's center in box-local XZ.
      lx = dx * ca - dz * sa
      lz = dx * sa + dz * ca
      rx = lx - lx.clamp(-half_x, half_x)
      rz = lz - lz.clamp(-half_z, half_z)
      d2 = rx * rx + rz * rz
      return {0_f32, 0_f32} if d2 >= radius * radius
      lpx, lpz = if d2 > 0.000001_f32
                   d = ::Math.sqrt(d2.to_f64).to_f32
                   push = radius - d
                   {(rx / d) * push, (rz / d) * push}
                 else
                   # The center is inside the box: push out through the nearest face.
                   pen_x = (half_x - lx.abs) + radius
                   pen_z = (half_z - lz.abs) + radius
                   pen_x < pen_z ? {lx >= 0_f32 ? pen_x : -pen_x, 0_f32} : {0_f32, lz >= 0_f32 ? pen_z : -pen_z}
                 end
      {lpx * ca + lpz * sa, -lpx * sa + lpz * ca}
    end

    # Whether a circle at `(x, z)` with *radius* overlaps this footprint.
    def overlaps?(x : Float32, z : Float32, radius : Float32) : Bool
      px, pz = pushout(x, z, radius)
      px != 0_f32 || pz != 0_f32
    end
  end

  # Solid obstacles for `CollisionWorld3D`, supplied by a collision engine.
  #
  # `garnet-physics3d-scene` installs one backed by its physics colliders,
  # as the World resource `Obstacles3D`. Without one, nothing blocks
  # movement. Queries are planar: a vertical column of *radius* around
  # `(x, z)`, reaching from *above* (or from far below when `nil`) upward.
  # *ignore* names an entity whose own collider doesn't count.
  abstract class Obstacles3D
    # Whether the column overlaps a solid collider.
    abstract def blocked?(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
                          above : Float32? = nil, ignore : Garnet::Entity? = nil) : Bool

    # Pushes the column out of the solid colliders it overlaps, moving only
    # in X and Z, and returns the resolved `{x, z}`.
    abstract def resolve_xz(world : Garnet::World, x : Float32, z : Float32, radius : Float32, *,
                            above : Float32? = nil, ignore : Garnet::Entity? = nil,
                            iterations : Int32 = 3) : Tuple(Float32, Float32)

    # Moves an upright character (a capsule of *radius* and total *height*
    # standing with its feet at *feet*) by *delta*, and returns where its
    # feet end up and whether they rest on a collider.
    #
    # Colliders block the character's whole height: one it would pass
    # under or over doesn't block. It steps up onto colliders no higher
    # than *step* above its feet, and while standing on one it follows the
    # one below within *step* as it walks. It doesn't fall: callers combine
    # the result with ground they track themselves (`CollisionWorld3D#move`).
    #
    # This default slides the column at the feet with `#resolve_xz`, letting
    # anything lower than `feet.y + step` pass, and never reports ground.
    # Collision engines override it with a real character sweep.
    def move(world : Garnet::World, feet : Garnet::Math::Vec3, delta : Garnet::Math::Vec3, radius : Float32,
             height : Float32, *, step : Float32, ignore : Garnet::Entity? = nil) : Tuple(Garnet::Math::Vec3, Bool)
      x, z = resolve_xz(world, feet.x + delta.x, feet.z + delta.z, radius, above: feet.y + step, ignore: ignore)
      {Garnet::Math::Vec3.new(x, feet.y, z), false}
    end

    # The XZ footprints of the solid colliders, for work off the World.
    abstract def footprints(world : Garnet::World) : Array(Footprint3D)

    # A value that changes whenever the footprints change. Compare it with
    # an earlier one to decide whether to recompute what they affect.
    abstract def signature(world : Garnet::World) : UInt64
  end

  # Solid collider footprints captured from a `World` (see
  # `CollisionWorld3D#snapshot`), for overlap tests off the World, such as
  # on `Jobs` workers.
  class CollisionSnapshot
    getter footprints : Array(Footprint3D)

    def initialize(@footprints : Array(Footprint3D) = [] of Footprint3D)
    end

    # Whether a circle at `(x, z)` with *radius* overlaps any captured footprint.
    def blocked?(x : Float32, z : Float32, radius : Float32) : Bool
      @footprints.any?(&.overlaps?(x, z, radius))
    end
  end
end
