class Garnet::Scene
  # Builders return detached entities, like the UI widget factories. Attach
  # one with `world.adopt(entity)`, `world.adopt(entity, parent)` or
  # `parent << entity`. Positions use `at: {x, y}`.

  # Builds a sprite entity.
  #
  # *anchor* is a fraction of the size (`{0.5, 0.5}` centers it). Pass
  # *animation* to play a `SpriteClip` (the first frame is shown at once).
  #
  # ```
  # hero = Garnet::Scene.sprite(frames[0], at: {64, 64}, anchor: {0.5, 1}, z: 1)
  # world.adopt(hero)
  # ```
  def self.sprite(region : Graphics::TextureRegion, *, at : Tuple(Number, Number) = {0, 0},
                  width : Number? = nil, height : Number? = nil, anchor : Tuple(Number, Number) = {0, 0},
                  angle : Number = 0, scale : Number | Tuple(Number, Number) = 1,
                  tint : Garnet::Color = Garnet::Color::WHITE, flip_x : Bool = false, flip_y : Bool = false,
                  z : Number? = nil, animation : SpriteClip? = nil, name : String? = nil) : Entity
    entity = node(at: at, angle: angle, scale: scale, z: z, name: name)
    region = animation.frames[0] if animation
    entity << Graphics::Components::Sprite.new(region, width, height, anchor[0], anchor[1], tint, flip_x: flip_x, flip_y: flip_y)
    entity << Components::SpriteAnimation.new(animation) if animation
    entity
  end

  # Builds a sprite entity that plays *clip*.
  def self.animated_sprite(clip : SpriteClip, **options) : Entity
    sprite(clip.frames[0], **options, animation: clip)
  end

  # Builds a positioned group entity holding *children*.
  def self.group(*children : Entity, at : Tuple(Number, Number) = {0, 0}, angle : Number = 0,
                 scale : Number | Tuple(Number, Number) = 1, z : Number? = nil, name : String? = nil) : Entity
    entity = node(at: at, angle: angle, scale: scale, z: z, name: name)
    children.each { |child| entity << child }
    entity
  end

  # Builds an entity drawing an immutable `Graphics::Drawing`.
  def self.picture(drawing : Graphics::Drawing, *, at : Tuple(Number, Number) = {0, 0}, angle : Number = 0,
                   scale : Number | Tuple(Number, Number) = 1, z : Number? = nil, name : String? = nil) : Entity
    entity = node(at: at, angle: angle, scale: scale, z: z, name: name)
    entity << Graphics::Components::Picture.new(drawing)
    entity
  end

  # Builds an entity drawing a `Graphics::TileMap` (visible region only).
  def self.tilemap(map : Graphics::TileMap, *, at : Tuple(Number, Number) = {0, 0}, z : Number? = nil,
                   sampler : Graphics::Sampler = Graphics::Sampler.new(filter: :nearest), name : String? = nil) : Entity
    entity = node(at: at, angle: 0, scale: 1, z: z, name: name)
    entity << Components::TileMap.new(map, sampler)
    entity
  end

  # Builds a 2D camera entity.
  #
  # *follow* adds `CameraFollow` with *smoothing*, *deadzone* and
  # *lookahead*; *bounds* (`{min_x, min_y, max_x, max_y}`) adds
  # `CameraBounds`; *shake* adds `CameraShake`. *inset*, *fit*, *fit_mode*
  # and *align* are `Camera2D` settings, and *anchor* adds a
  # `ViewportAnchor` to that node.
  #
  # ```
  # world.adopt(Garnet::Scene.camera(zoom: 2, follow: hero, smoothing: 150.milliseconds,
  #   bounds: {0, 0, level_width, level_height}, shake: true))
  # ```
  def self.camera(*, at : Tuple(Number, Number) = {0, 0}, zoom : Number = 1, rotation : Number = 0,
                  viewport : Tuple(Number, Number, Number, Number)? = nil, priority : Int32 = 0,
                  clear_color : Garnet::Color? = nil, pixel_aligned : Bool = false,
                  follow : Entity? = nil, smoothing : Time::Span = Time::Span.zero,
                  deadzone : Tuple(Number, Number) = {0, 0}, offset : Tuple(Number, Number) = {0, 0},
                  lookahead : Time::Span = Time::Span.zero,
                  bounds : Tuple(Number, Number, Number, Number)? = nil,
                  shake : Bool | Components::CameraShake = false, name : String? = nil,
                  inset : Tuple(Number, Number, Number, Number) = {0, 0, 0, 0},
                  fit : Tuple(Number, Number, Number, Number)? = nil, fit_mode : CameraFit = CameraFit::Contain,
                  align : Tuple(Number, Number) = {0.5, 0.5}, anchor : Entity? = nil) : Entity
    entity = node(at: at, angle: 0, scale: 1, z: nil, name: name)
    entity << Components::Camera2D.new(zoom, rotation, viewport, clear_color, true, priority, pixel_aligned: pixel_aligned,
      inset: inset, fit: fit, fit_mode: fit_mode, align: align)
    entity << Components::ViewportAnchor.new(anchor) if anchor
    if target = follow
      entity << Components::CameraFollow.new(target, smoothing, deadzone[0], deadzone[1], offset[0], offset[1], lookahead)
    end
    if limits = bounds
      entity << Components::CameraBounds.new(*limits)
    end
    case shake
    when Components::CameraShake then entity << shake
    when true                    then entity << Components::CameraShake.new
    end
    entity
  end

  # Builds a 3D camera entity at *eye* looking at *target*. Pass *screen*
  # (a `Components::ScreenCamera3D`) to render it to the screen through
  # `Scene::Plugin`. *shake* adds `CameraShake3D` (`true` for the defaults).
  #
  # ```
  # world.adopt(Garnet::Scene.camera_3d(Components::Camera3D.perspective(1.0),
  #   eye: Vec3.new(0, 5, 10), target: Vec3.new(0, 0, 0), screen: Components::ScreenCamera3D.new))
  # ```
  def self.camera_3d(camera : Components::Camera3D, *, eye : Garnet::Math::Vec3,
                     target : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0_f32, 0_f32, 0_f32),
                     up : Garnet::Math::Vec3 = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32), name : String? = nil,
                     screen : Components::ScreenCamera3D? = nil,
                     shake : Bool | Components::CameraShake3D = false) : Entity
    entity = Entity.new
    entity << Garnet::Name.new(name) if name
    entity << camera
    entity << screen if screen
    case shake
    when Components::CameraShake3D then entity << shake
    when true                      then entity << Components::CameraShake3D.new
    end
    entity << Components::Transform3D.look_at(eye, target, up)
    entity
  end

  private def self.node(*, at, angle, scale, z, name) : Entity
    entity = Entity.new
    entity << Garnet::Name.new(name) if name
    sx, sy = scale.is_a?(Tuple) ? scale : {scale, scale}
    entity << Components::Transform.new(at[0], at[1], angle, sx, sy)
    entity << Components::Z.new(z) if z
    entity
  end
end
