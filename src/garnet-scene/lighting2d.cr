class Garnet::Scene
  module Components
    # Dynamic 2D light source (`Garnet::Graphics::Light2D`) attached to a 2D
    # scene entity. Its local position and direction are transformed by the
    # entity's 2D world transform when extracted.
    struct Light2D < Garnet::Component
      getter light : G::Light2D

      def initialize(@light : G::Light2D)
      end
    end

    # 2D shadow-casting polygon/polyline occluder (`Garnet::Graphics::Occluder2D`)
    # attached to a 2D scene entity.
    struct Occluder2D < Garnet::Component
      getter occluder : G::Occluder2D

      def initialize(@occluder : G::Occluder2D)
      end
    end

    # Root-level 2D lighting ambient and enablement settings.
    struct Lighting2D < Garnet::Component
      getter ambient : Garnet::Color
      getter? enabled : Bool

      def initialize(@ambient : Garnet::Color = Garnet::Color.new(0.15_f32, 0.15_f32, 0.2_f32, 1_f32),
                     @enabled : Bool = true)
      end
    end
  end

  # Extracts all active `Components::Light2D` and `Components::Occluder2D`
  # nodes under *root* (in world 2D space) into a `Garnet::Graphics::Lighting2D`
  # lighting solver.
  def extract_lighting_2d(root : Entity) : G::Lighting2D
    settings = root[S::Lighting2D]?
    ambient = settings ? settings.ambient : Garnet::Color.new(0.15_f32, 0.15_f32, 0.2_f32, 1_f32)
    lighting = G::Lighting2D.new(ambient: ambient)
    return lighting if settings && !settings.enabled?
    parent = root.parent.try { |entity| world_transform(entity) } || Garnet::Math::Mat4.identity
    extract_lighting_2d_node(root, parent, lighting)
    lighting
  end

  # Extracts active 2D lights and occluders across *roots*, transformed by
  # *view* (typically a 2D camera's world-to-viewport matrix). Returns `nil`
  # when no root enables `Components::Lighting2D` and no `Components::Light2D`
  # exists, so unlit 2D scenes pay zero post-pass overhead.
  def extract_lighting_2d_all(roots : Enumerable(Entity), view : Garnet::Math::Mat4 = Garnet::Math::Mat4.identity) : G::Lighting2D?
    settings = nil.as(S::Lighting2D?)
    roots.each do |root|
      if found = root[S::Lighting2D]?
        settings = found
        break
      end
    end
    return if settings && !settings.enabled?
    ambient = settings ? settings.ambient : Garnet::Color.new(0.15_f32, 0.15_f32, 0.2_f32, 1_f32)
    lighting = G::Lighting2D.new(ambient: ambient)
    roots.each do |root|
      next if root.dead? || root[S::Lighting2D]?.try(&.enabled?) == false
      parent = root.parent.try { |entity| view * world_transform(entity) } || view
      extract_lighting_2d_node(root, parent, lighting)
    end
    return if settings.nil? && lighting.lights.empty?
    lighting
  end

  private def extract_lighting_2d_node(entity : Entity, parent : Garnet::Math::Mat4, lighting : G::Lighting2D) : Nil
    return if entity.dead? || entity[S::Visibility]?.try(&.visible?) == false || entity[Garnet::Disabled]?
    world = parent * (Scene.local_frame_2d(entity) || Garnet::Math::Mat4.identity)
    if comp = entity[S::Light2D]?
      lighting.add_light(transform_light_2d(comp.light, world))
    end
    if comp = entity[S::Occluder2D]?
      lighting.add_occluder(transform_occluder_2d(comp.occluder, world))
    end
    entity.children.each { |child| extract_lighting_2d_node(child, world, lighting) }
  end

  private def transform_light_2d(light : G::Light2D, world : Garnet::Math::Mat4) : G::Light2D
    px, py, _, _ = world.transform(light.position.x, light.position.y, 0_f32, 1_f32)
    dx, dy, _, _ = world.transform(light.direction.x, light.direction.y, 0_f32, 0_f32)
    dir = Garnet::Math::Vec2.new(dx, dy)
    dir = dir.length > 1e-6_f32 ? dir.normalized : light.direction
    G::Light2D.new(
      light.kind,
      position: Garnet::Math::Vec2.new(px, py),
      direction: dir,
      color: light.color,
      intensity: light.intensity,
      radius: light.radius,
      height: light.height,
      inner_cos: light.inner_cos,
      outer_cos: light.outer_cos,
      casts_shadows: light.casts_shadows?
    )
  end

  private def transform_occluder_2d(occluder : G::Occluder2D, world : Garnet::Math::Mat4) : G::Occluder2D
    pts = occluder.points.map do |point|
      px, py, _, _ = world.transform(point.x, point.y, 0_f32, 1_f32)
      Garnet::Math::Vec2.new(px, py)
    end
    G::Occluder2D.new(pts, closed: occluder.closed?)
  end
end
