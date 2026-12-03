class Garnet::Scene
  # How `Components::Camera2D#fit` frames its world rectangle.
  enum CameraFit
    # Show the whole rectangle; spare viewport space shows the surroundings.
    Contain
    # Fill the viewport; the rectangle is cropped on one axis.
    Cover
  end

  module Components
    # Makes a camera's viewport follow a node's laid-out rectangle instead of
    # a fraction of the screen, for example a UI panel the game is shown in.
    #
    # The rectangle comes from the first screen-rectangle reader that knows
    # the node: a reader in its world's `Scene::ScreenRects` resource (for
    # example for a UI layout's published bounds), or its `ScreenRect`
    # component. Until one does, the camera draws nothing.
    #
    # ```
    # camera << ViewportAnchor.new(board_panel)
    # ```
    struct ViewportAnchor < Garnet::Component
      getter node : Entity

      def initialize(@node)
      end

      # Compares nodes by identity.
      def ==(other : self) : Bool
        node.same?(other.node)
      end
    end

    # A node's rectangle on screen (`{x, y, width, height}` in logical
    # units), written by a layout system or the game, for `ViewportAnchor`.
    struct ScreenRect < Garnet::Component
      getter rect : Tuple(Float32, Float32, Float32, Float32)

      def initialize(x : Number, y : Number, width : Number, height : Number)
        @rect = {x.to_f32, y.to_f32, width.to_f32, height.to_f32}
        raise ArgumentError.new("ScreenRect must be finite") unless @rect.all?(&.finite?)
      end
    end

    # Marks a world root as a 3D scene: 2D cameras skip it and
    # `ScreenCamera3D`s whose *layers* intersect its *layers* render it.
    #
    # ```
    # level = world.spawn(Scene3DRoot.new, Environment3D.new(env))
    # ```
    struct Scene3DRoot < Garnet::Component
      getter layers : UInt32

      def initialize(@layers : UInt32 = 1_u32)
      end
    end

    # Renders a `Camera3D` entity's view to the screen through
    # `Scene::Plugin`, alongside `Camera2D`s.
    #
    # The camera renders *root* when given, and otherwise every live, visible
    # world root carrying `Scene3DRoot` whose layers intersect *layers*, each
    # as its own depth-tested pass in root order. *viewport* (fractions of
    # the screen), *inset*, a `ViewportAnchor`, *priority*, *active* and
    # *layer* (the `RenderQueue` layer) behave as for `Camera2D`; at equal
    # priority 3D cameras draw before 2D ones, so 2D content overlays them.
    # *clear_color* fills the viewport behind the first pass (and sets the
    # frame's clear color when the camera covers the whole screen); `nil`
    # leaves earlier layers visible. The scene renders at the viewport's
    # pixel size unless *target* fixes a resolution, which is then stretched
    # over the viewport.
    #
    # ```
    # camera = world.spawn(Camera3D.perspective(0.8), ScreenCamera3D.new(clear_color: sky),
    #   Transform3D.look_at(eye, target), parent: level)
    # ```
    struct ScreenCamera3D < Garnet::Component
      getter root : Entity?
      getter layers : UInt32
      getter viewport : Tuple(Float32, Float32, Float32, Float32)?
      getter inset : Tuple(Float32, Float32, Float32, Float32)
      getter clear_color : Garnet::Color?
      getter? active : Bool
      getter priority : Int32
      getter layer : Int32
      getter target : Graphics::RenderTarget?

      def initialize(*, @root : Entity? = nil, @layers : UInt32 = 1_u32, viewport : Tuple(Number, Number, Number, Number)? = nil,
                     inset : Tuple(Number, Number, Number, Number) = {0, 0, 0, 0}, @clear_color : Garnet::Color? = nil,
                     @active = true, @priority = 0, @layer = RenderQueue::WORLD, @target : Graphics::RenderTarget? = nil)
        @viewport = Viewports.fraction(viewport, "ScreenCamera3D")
        @inset = Viewports.inset(inset, "ScreenCamera3D")
      end

      # The viewport in logical screen units for a *width* by *height* screen
      # (before any `ViewportAnchor`), with *inset* applied.
      def viewport_rect(width : Float32, height : Float32) : Tuple(Float32, Float32, Float32, Float32)
        Viewports.inset_rect(Viewports.screen_rect(viewport, width, height), inset)
      end

      # Compares roots by identity.
      def ==(other : self) : Bool
        root.same?(other.root) && layers == other.layers && viewport == other.viewport && inset == other.inset &&
          clear_color == other.clear_color && active? == other.active? && priority == other.priority &&
          layer == other.layer && target == other.target
      end
    end
  end

  # :nodoc:
  module Viewports
    alias Rect = Tuple(Float32, Float32, Float32, Float32)

    def self.fraction(viewport : Tuple(Number, Number, Number, Number)?, owner : String) : Rect?
      rect = viewport.try { |(x, y, w, h)| {x.to_f32, y.to_f32, w.to_f32, h.to_f32} } || return
      x, y, w, h = rect
      unless rect.all?(&.finite?) && w > 0 && h > 0 && x >= 0 && y >= 0 && x + w <= 1.0001 && y + h <= 1.0001
        raise ArgumentError.new("#{owner} viewport must be a fraction of the screen within 0..1")
      end
      rect
    end

    def self.inset(inset : Tuple(Number, Number, Number, Number), owner : String) : Rect
      rect = {inset[0].to_f32, inset[1].to_f32, inset[2].to_f32, inset[3].to_f32}
      raise ArgumentError.new("#{owner} inset must be finite") unless rect.all?(&.finite?)
      rect
    end

    def self.screen_rect(fraction : Rect?, width : Float32, height : Float32) : Rect
      if rect = fraction
        {rect[0] * width, rect[1] * height, rect[2] * width, rect[3] * height}
      else
        {0_f32, 0_f32, width, height}
      end
    end

    def self.inset_rect(rect : Rect, inset : Rect) : Rect
      {rect[0] + inset[0], rect[1] + inset[1], rect[2] - inset[0] - inset[2], rect[3] - inset[1] - inset[3]}
    end
  end

  # Reads a node's screen rectangle for `Components::ViewportAnchor`.
  abstract class ScreenRectReader
    abstract def rect(entity : Entity) : Tuple(Float32, Float32, Float32, Float32)?
  end

  # :nodoc:
  class TypedScreenRect(T) < ScreenRectReader
    def initialize(@block : Proc(T, Tuple(Float32, Float32, Float32, Float32)?))
    end

    def rect(entity : Entity) : Tuple(Float32, Float32, Float32, Float32)?
      entity[T]?.try { |component| @block.call(component) }
    end
  end

  # A `World`'s screen-rectangle readers for `Components::ViewportAnchor`.
  # Plugins register readers into their world's resource, so two worlds in
  # one process keep separate registrations. `Components::ScreenRect` is
  # always read, after every registered reader.
  #
  # ```
  # Garnet::Scene.screen_rects(world).register(UI::Bounds) do |bounds|
  #   bounds.rect.try { |rect| {rect.x, rect.y, rect.width, rect.height} }
  # end
  # ```
  class ScreenRects
    @readers = [] of ScreenRectReader

    # Registers how the screen rectangle (`{x, y, width, height}` in logical
    # units) of a node carrying a *type* component is read, such as the
    # bounds a UI layout publishes. The block returns `nil` while the
    # rectangle is unknown. Registering a type again replaces its reader;
    # later registrations are consulted first.
    def register(type : T.class, &block : T -> Tuple(Float32, Float32, Float32, Float32)?) : ScreenRectReader forall T
      reader = TypedScreenRect(T).new(block)
      @readers.reject!(TypedScreenRect(T))
      @readers.unshift(reader)
      reader
    end

    # Returns *node*'s rectangle from the first registered reader that knows
    # it, or `nil` (without consulting `Components::ScreenRect`).
    def rect(node : Entity) : Tuple(Float32, Float32, Float32, Float32)?
      @readers.each do |reader|
        if rect = reader.rect(node)
          return rect
        end
      end
    end
  end

  # *world*'s `ScreenRects` resource, added on first use.
  def self.screen_rects(world : World) : ScreenRects
    world.resource(ScreenRects) { ScreenRects.new }
  end

  @@legacy_screen_rects = ScreenRects.new

  # Registers a screen-rectangle reader for every world.
  @[Deprecated("Register into the world's resource: `Garnet::Scene.screen_rects(world).register(type) { ... }`")]
  def self.register_screen_rect(type : T.class, &block : T -> Tuple(Float32, Float32, Float32, Float32)?) : ScreenRectReader forall T
    @@legacy_screen_rects.register(type, &block)
  end

  # Returns *node*'s screen rectangle (`{x, y, width, height}` in logical
  # units) from the first reader in *world*'s `ScreenRects` that knows it,
  # then its `Components::ScreenRect`, or `nil`. *world* defaults to the
  # node's own; pass the camera's world for a node outside any world, such
  # as a UI tree the game did not adopt.
  def screen_rect(node : Entity, world : World? = node.world) : Tuple(Float32, Float32, Float32, Float32)?
    return if node.dead?
    if rect = world.try(&.resource?(ScreenRects)).try(&.rect(node))
      return rect
    end
    if rect = @@legacy_screen_rects.rect(node)
      return rect
    end
    node[Components::ScreenRect]?.try(&.rect)
  end

  # Returns *camera*'s viewport in logical units for a *width* by *height*
  # screen (`ViewportAnchor`, fraction and inset applied), or `nil` while it
  # is empty or its anchor unresolved.
  def viewport_rect(camera : Entity, settings : Components::Camera2D | Components::ScreenCamera3D,
                    width : Float32, height : Float32) : Tuple(Float32, Float32, Float32, Float32)?
    rect = if anchor = camera[Components::ViewportAnchor]?
             Viewports.inset_rect(screen_rect(anchor.node, anchor.node.world || camera.world) || return, settings.inset)
           else
             settings.viewport_rect(width, height)
           end
    rect if rect[2] > 0 && rect[3] > 0 && rect.all?(&.finite?)
  end

  # Returns the render target *camera* (a `Camera3D` entity) renders to on
  # *screen* and its logical viewport, or `nil` while the viewport is empty.
  # Cameras without `ScreenCamera3D` cover the whole screen.
  def screen_target_3d(camera : Entity, screen : Screen) : Tuple(Graphics::RenderTarget, Tuple(Float32, Float32, Float32, Float32))?
    settings = camera[Components::ScreenCamera3D]?
    rect = if settings
             viewport_rect(camera, settings, screen.width, screen.height) || return
           else
             return unless screen.visible?
             {0_f32, 0_f32, screen.width, screen.height}
           end
    target = settings.try(&.target) || Graphics::RenderTarget.new(
      {(rect[2] * screen.scale).round.to_i, 1}.max, {(rect[3] * screen.scale).round.to_i, 1}.max)
    {target, rect}
  end

  # Returns *camera*'s view-projection matrix (world to clip space) as
  # rendered on *screen* (the camera's World `Screen` resource by default).
  def view_projection_3d(camera : Entity, screen : Screen? = nil) : Garnet::Math::Mat4
    target, _ = screen_target_3d(camera, screen || screen_of(camera)) || raise ArgumentError.new("3D camera viewport is empty")
    view_projection_3d(camera, target)
  end

  # :nodoc:
  def view_projection_3d(camera : Entity, target : Graphics::RenderTarget) : Garnet::Math::Mat4
    lens = camera[Components::Camera3D]? || raise ArgumentError.new("3D camera entity requires Camera3D")
    view = camera_world_3d(camera).inverse_affine_3d? || raise ArgumentError.new("3D camera transform must be invertible")
    lens.projection(target.width.to_f32 / target.height) * view
  end

  # Projects the world-space *point* through *camera* (a `Camera3D`
  # entity) to logical screen coordinates on *screen* (the camera's World
  # `Screen` resource by default), honouring its `ScreenCamera3D` viewport.
  # Returns `nil` when the point is behind the camera or outside its depth
  # range.
  #
  # ```
  # if at = scene.world_to_screen_3d(camera, speaker_head)
  #   bubble << Transform.new(x: at[0], y: at[1])
  # end
  # ```
  def world_to_screen_3d(camera : Entity, point : Garnet::Math::Vec3, screen : Screen? = nil) : Tuple(Float32, Float32)?
    target, rect = screen_target_3d(camera, screen || screen_of(camera)) || return
    x, y, depth, w = view_projection_3d(camera, target).transform(point.x, point.y, point.z)
    return unless w > 0 && 0 <= depth <= w
    {rect[0] + (x / w + 1) * rect[2] * 0.5_f32, rect[1] + (1 - y / w) * rect[3] * 0.5_f32}
  end

  # Casts a ray through the logical screen point (*x*, *y*) from *camera*,
  # spanning its near to far planes, for picking with
  # `Graphics::ViewportRay#hit` or `#on_plane`.
  #
  # ```
  # ray = scene.screen_to_ray(camera, mouse_x, mouse_y)
  # ground = ray.on_plane(Vec3.new(0, 0, 0), Vec3.new(0, 1, 0))
  # ```
  def screen_to_ray(camera : Entity, x : Number, y : Number, screen : Screen? = nil) : Graphics::ViewportRay
    target, rect = screen_target_3d(camera, screen || screen_of(camera)) || raise ArgumentError.new("3D camera viewport is empty")
    projection = Graphics::ViewportProjection.new(Garnet::Math::Rect.new(*rect), target, view_projection_3d(camera, target))
    projection.ray(x, y)
  end

  private def screen_of(camera : Entity) : Screen
    world = camera.world || raise ArgumentError.new("Camera must belong to a World, or pass a Screen")
    world.resource?(Screen) || raise ArgumentError.new("World has no Screen resource; pass a Screen")
  end
end
