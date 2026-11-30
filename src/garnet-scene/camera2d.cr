class Garnet::Scene
  module Components
    # A 2D camera entity. `Scene::Plugin` renders the world through every
    # active camera. The camera looks at its entity's world position (from
    # `Transform`/`Placement`), at the centre of its viewport.
    #
    # *viewport* is a rectangle in fractions of the screen (`{x, y, width,
    # height}`, each 0..1); `nil` covers the whole screen. Use two cameras with
    # half-screen viewports for split screen. Cameras draw in ascending
    # *priority*. *clear_color* fills the viewport before drawing (the whole
    # frame's clear color when the camera has no viewport). *rotation* is in
    # radians. *layer* is the `RenderQueue` layer the camera submits to.
    #
    # *inset* (`{left, top, right, bottom}` in logical units) shrinks the
    # viewport, for example to keep the world out from under a HUD bar. A
    # `ViewportAnchor` on the camera entity replaces *viewport* with a node's
    # laid-out rectangle (such as a UI panel); *inset* still applies.
    #
    # *fit* frames a world rectangle (`{x, y, width, height}`) in the
    # viewport: the zoom and centre are derived from it every frame, and the
    # entity's position and *zoom* are ignored (shake still applies).
    # `CameraFit::Contain` shows the whole rectangle (letterboxed by the
    # viewport's spare space); `CameraFit::Cover` fills the viewport and crops.
    # *align* places the rectangle within spare space (`{0, 0}` top-left,
    # `{0.5, 0.5}` centred) or chooses the visible part when covering. With
    # *pixel_aligned*, a fitted zoom of at least 1 is rounded down to an
    # integer.
    #
    # ```
    # world.spawn(Camera2D.new(zoom: 2), Transform.new(x: 100, y: 50))
    # # The 640 x 400 field below an 80-unit HUD, top-aligned:
    # world.spawn(Camera2D.new(inset: {0, 80, 0, 0}, fit: {0, 0, 640, 400}, align: {0.5, 0}))
    # ```
    struct Camera2D < Garnet::Component
      getter zoom : Float32
      getter rotation : Float32
      getter viewport : Tuple(Float32, Float32, Float32, Float32)?
      getter clear_color : Garnet::Color?
      getter? active : Bool
      getter priority : Int32
      getter layer : Int32
      getter? pixel_aligned : Bool
      getter inset : Tuple(Float32, Float32, Float32, Float32)
      getter fit : Tuple(Float32, Float32, Float32, Float32)?
      getter fit_mode : CameraFit
      getter align : Tuple(Float32, Float32)

      def initialize(zoom : Number = 1, rotation : Number = 0, viewport : Tuple(Number, Number, Number, Number)? = nil,
                     @clear_color : Garnet::Color? = nil, @active = true, @priority = 0, *,
                     @layer = RenderQueue::WORLD, @pixel_aligned = false,
                     inset : Tuple(Number, Number, Number, Number) = {0, 0, 0, 0},
                     fit : Tuple(Number, Number, Number, Number)? = nil, @fit_mode : CameraFit = CameraFit::Contain,
                     align : Tuple(Number, Number) = {0.5, 0.5})
        @zoom = zoom.to_f32
        @rotation = rotation.to_f32
        @viewport = Viewports.fraction(viewport, "Camera2D")
        @inset = Viewports.inset(inset, "Camera2D")
        @fit = fit.try { |(x, y, w, h)| {x.to_f32, y.to_f32, w.to_f32, h.to_f32} }
        @align = {align[0].to_f32, align[1].to_f32}
        raise ArgumentError.new("Camera2D zoom must be finite and positive") unless @zoom.finite? && @zoom > 0
        raise ArgumentError.new("Camera2D rotation must be finite") unless @rotation.finite?
        if rect = @fit
          unless rect.all?(&.finite?) && rect[2] > 0 && rect[3] > 0
            raise ArgumentError.new("Camera2D fit must be a finite rectangle with positive size")
          end
        end
        raise ArgumentError.new("Camera2D align must be finite") unless @align.all?(&.finite?)
      end

      # The viewport in logical screen units for a *width* by *height* screen
      # (before any `ViewportAnchor`), with *inset* applied.
      def viewport_rect(width : Float32, height : Float32) : Tuple(Float32, Float32, Float32, Float32)
        Viewports.inset_rect(Viewports.screen_rect(viewport, width, height), inset)
      end

      # The zoom and world centre that frame *fit* in a *width* by *height*
      # viewport, or `nil` without *fit*.
      def fitted(width : Float32, height : Float32) : Tuple(Float32, Float32, Float32)?
        x, y, w, h = fit || return
        zoom = fit_mode.contain? ? {width / w, height / h}.min : {width / w, height / h}.max
        zoom = zoom.floor if pixel_aligned? && zoom >= 1
        visible_w, visible_h = width / zoom, height / zoom
        {zoom, x + align[0] * (w - visible_w) + visible_w / 2, y + align[1] * (h - visible_h) + visible_h / 2}
      end
    end

    # Moves its entity (usually a `Camera2D`) toward *target*'s world position.
    #
    # *smoothing* is the time constant of exponential easing (zero snaps).
    # The camera stays still while the target is inside the *deadzone_width*
    # by *deadzone_height* box around it. *offset_x*/*offset_y* shift the
    # framing, and *lookahead* leads the target by its velocity times that
    # duration. The system writes the entity's `Transform` (adding one if
    # needed) in `PostUpdate` after transform propagation.
    struct CameraFollow < Garnet::Component
      getter target : Entity
      getter smoothing : Time::Span
      getter deadzone_width : Float32, deadzone_height : Float32
      getter offset_x : Float32, offset_y : Float32
      getter lookahead : Time::Span
      # :nodoc:
      getter last_x : Float32 = 0_f32, last_y : Float32 = 0_f32
      # :nodoc:
      getter lead_x : Float32 = 0_f32, lead_y : Float32 = 0_f32
      # :nodoc:
      getter? tracking : Bool = false

      def initialize(@target, @smoothing = Time::Span.zero, deadzone_width : Number = 0, deadzone_height : Number = 0,
                     offset_x : Number = 0, offset_y : Number = 0, @lookahead = Time::Span.zero)
        @deadzone_width, @deadzone_height = deadzone_width.to_f32, deadzone_height.to_f32
        @offset_x, @offset_y = offset_x.to_f32, offset_y.to_f32
        unless {@deadzone_width, @deadzone_height, @offset_x, @offset_y}.all?(&.finite?) && @deadzone_width >= 0 && @deadzone_height >= 0
          raise ArgumentError.new("CameraFollow requires finite offsets and a nonnegative deadzone")
        end
        raise ArgumentError.new("CameraFollow durations must be nonnegative") if @smoothing.negative? || @lookahead.negative?
      end

      # Compares targets by identity (entities are not compared structurally).
      def ==(other : self) : Bool
        target.same?(other.target) && smoothing == other.smoothing && deadzone_width == other.deadzone_width &&
          deadzone_height == other.deadzone_height && offset_x == other.offset_x && offset_y == other.offset_y &&
          lookahead == other.lookahead && last_x == other.last_x && last_y == other.last_y &&
          lead_x == other.lead_x && lead_y == other.lead_y && tracking? == other.tracking?
      end
    end

    # Trauma-based screen shake for a `Camera2D`.
    #
    # Add trauma (0..1) on impacts; it decays linearly to zero over
    # *recovery*. The shake amount is trauma squared, scaled by
    # *max_offset_x*/*max_offset_y* (world units) and *max_angle* (radians),
    # and varies smoothly at *frequency* hertz. The offset is applied when
    # rendering and never written to the camera's `Transform`.
    #
    # ```
    # camera.mut(CameraShake).add_trauma(0.5)
    # ```
    struct CameraShake < Garnet::Component
      getter trauma : Float32
      getter recovery : Time::Span
      getter max_offset_x : Float32, max_offset_y : Float32, max_angle : Float32
      getter frequency : Float32
      getter seed : Int32
      # Current shake offset, updated by the shake system.
      getter offset_x : Float32 = 0_f32, offset_y : Float32 = 0_f32, angle : Float32 = 0_f32
      # :nodoc:
      getter time : Float32 = 0_f32

      def initialize(trauma : Number = 0, @recovery = 1.second, max_offset_x : Number = 16, max_offset_y : Number = 16,
                     max_angle : Number = 0.1, frequency : Number = 15, @seed = 0)
        @trauma = trauma.to_f32.clamp(0_f32, 1_f32)
        @max_offset_x, @max_offset_y, @max_angle = max_offset_x.to_f32, max_offset_y.to_f32, max_angle.to_f32
        @frequency = frequency.to_f32
        unless {@trauma, @max_offset_x, @max_offset_y, @max_angle, @frequency}.all?(&.finite?) && @frequency >= 0
          raise ArgumentError.new("CameraShake requires finite amplitudes and a nonnegative frequency")
        end
        raise ArgumentError.new("CameraShake recovery must be positive") unless @recovery.positive?
      end

      # Adds *amount* trauma, capped at 1.
      def add_trauma(amount : Number) : Nil
        @trauma = (@trauma + amount.to_f32).clamp(0_f32, 1_f32)
      end

      # :nodoc:
      def advance(seconds : Float32) : Nil
        @trauma = {@trauma - seconds / @recovery.total_seconds.to_f32, 0_f32}.max
        @time += seconds
        shake = @trauma * @trauma
        if shake == 0
          @offset_x = @offset_y = @angle = 0_f32
        else
          t = @time * @frequency
          @offset_x = @max_offset_x * shake * CameraShake.noise(@seed, t)
          @offset_y = @max_offset_y * shake * CameraShake.noise(@seed &+ 1, t)
          @angle = @max_angle * shake * CameraShake.noise(@seed &+ 2, t)
        end
      end

      # :nodoc:
      # Smooth deterministic value noise in -1..1.
      def self.noise(seed : Int32, t : Float32) : Float32
        cell = t.floor
        fraction = t - cell
        i = cell.to_i64
        a = lattice(seed, i)
        b = lattice(seed, i + 1)
        smooth = fraction * fraction * (3_f32 - 2_f32 * fraction)
        a + (b - a) * smooth
      end

      private def self.lattice(seed : Int32, i : Int64) : Float32
        h = (i.to_u64! &* 0x9E3779B97F4A7C15_u64) ^ (seed.to_u64! &* 0xBF58476D1CE4E5B9_u64)
        h ^= h >> 31
        h &*= 0x94D049BB133111EB_u64
        h ^= h >> 29
        ((h >> 40).to_f32 / (1 << 24).to_f32) * 2_f32 - 1_f32
      end
    end

    # Keeps a camera's visible area inside a world rectangle. When the
    # rectangle is smaller than the view on an axis, the camera centres on it.
    # Rotation is ignored when computing the visible area.
    struct CameraBounds < Garnet::Component
      getter min_x : Float32, min_y : Float32, max_x : Float32, max_y : Float32

      def initialize(min_x : Number, min_y : Number, max_x : Number, max_y : Number)
        @min_x, @min_y, @max_x, @max_y = min_x.to_f32, min_y.to_f32, max_x.to_f32, max_y.to_f32
        unless {@min_x, @min_y, @max_x, @max_y}.all?(&.finite?) && @min_x <= @max_x && @min_y <= @max_y
          raise ArgumentError.new("CameraBounds requires a finite, ordered rectangle")
        end
      end
    end
  end

  # `PostUpdate` order of camera follow, after `TRANSFORM_ORDER`.
  CAMERA_FOLLOW_ORDER = -900
  # `PostUpdate` order of camera bounds clamping.
  CAMERA_BOUNDS_ORDER = -800
  # `PostUpdate` order of camera shake.
  CAMERA_SHAKE_ORDER = -700

  # 2D camera systems. Install through `Scene::Plugin`, or call directly.
  module Cameras
    alias S = Components

    # Moves `CameraFollow` entities toward their targets.
    def self.follow(world : World, seconds : Float32, scene : Scene = Scene.new) : Nil
      missing = [] of Entity
      world.query(Mut(S::CameraFollow), without: {S::Transform}) { |entity, _| missing << entity }
      missing.each { |entity| entity << S::Transform.new }
      world.query(Mut(S::CameraFollow), Mut(S::Transform)) do |entity, follow, transform|
        rule = follow.value
        target = rule.target
        next if target.dead? || !target.world.same?(world)
        tx, ty = scene.world_position(target)
        lead_x, lead_y = rule.lead_x, rule.lead_y
        if rule.lookahead.positive? && rule.tracking? && seconds > 0
          vx = (tx - rule.last_x) / seconds
          vy = (ty - rule.last_y) / seconds
          lead_x = vx * rule.lookahead.total_seconds.to_f32
          lead_y = vy * rule.lookahead.total_seconds.to_f32
        end
        goal_x = tx + rule.offset_x + lead_x
        goal_y = ty + rule.offset_y + lead_y

        world_matrix = scene.world_transform(entity)
        cx, cy = world_matrix.translation_2d
        dx, dy = goal_x - cx, goal_y - cy
        half_w, half_h = rule.deadzone_width / 2, rule.deadzone_height / 2
        dx = dx.abs <= half_w ? 0_f32 : dx - half_w * dx.sign
        dy = dy.abs <= half_h ? 0_f32 : dy - half_h * dy.sign
        if rule.tracking? && rule.smoothing.positive?
          amount = 1_f32 - ::Math.exp(-seconds / rule.smoothing.total_seconds).to_f32
          dx *= amount
          dy *= amount
        end
        follow.value = rule.copy_with(last_x: tx, last_y: ty, lead_x: lead_x, lead_y: lead_y, tracking: true)
        next if dx == 0 && dy == 0
        Cameras.move_to(world, entity, transform, cx + dx, cy + dy, scene)
      end
    end

    # Clamps `CameraBounds` entities so their view stays in bounds.
    def self.bounds(world : World, scene : Scene = Scene.new) : Nil
      screen = world.resource?(Screen)
      world.query(S::CameraBounds, Mut(S::Transform)) do |entity, limits, transform|
        half_w = half_h = 0_f32
        if screen && (camera = entity[S::Camera2D]?)
          next if camera.fit
          _, _, w, h = scene.viewport_rect(entity, camera, screen.width, screen.height) || next
          half_w, half_h = w / camera.zoom / 2, h / camera.zoom / 2
        end
        cx, cy = scene.world_position(entity)
        x = clamp_axis(cx, limits.min_x, limits.max_x, half_w)
        y = clamp_axis(cy, limits.min_y, limits.max_y, half_h)
        Cameras.move_to(world, entity, transform, x, y, scene) unless x == cx && y == cy
      end
    end

    # Advances `CameraShake` trauma and offsets.
    def self.shake(world : World, seconds : Float32) : Nil
      world.query(Mut(S::CameraShake)) do |_entity, shake|
        value = shake.value
        next if value.trauma == 0 && value.offset_x == 0 && value.offset_y == 0 && value.angle == 0
        value.advance(seconds)
        shake.value = value
      end
    end

    private def self.clamp_axis(value : Float32, low : Float32, high : Float32, half : Float32) : Float32
      if high - low <= half * 2
        (low + high) / 2
      else
        value.clamp(low + half, high - half)
      end
    end

    # :nodoc:
    # Writes *transform* so *entity*'s world origin lands on (*x*, *y*).
    def self.move_to(world : World, entity : Entity, transform : Mut(S::Transform), x : Float32, y : Float32, scene : Scene) : Nil
      # The origin is prefix * (transform.x, transform.y), where prefix is the
      # parent's world frame times every generated local frame.
      prefix = entity.parent.try { |parent| scene.world_transform(parent) }
      {% for type in %w(Placement Pose Socket Affine) %}
        if component = entity[S::{{type.id}}]?
          prefix = prefix ? prefix * component.matrix : component.matrix
        end
      {% end %}
      if prefix
        inverse = prefix.inverse_affine_2d? || return
        x, y = inverse.transform(x, y)
      end
      transform.value = transform.value.copy_with(x: x, y: y)
    end
  end

  # Returns *camera*'s view matrix (world to logical screen) for *screen*.
  #
  # *camera* must carry `Components::Camera2D`. Includes `CameraShake` offsets.
  def camera_view(camera : Entity, screen : Screen) : Garnet::Math::Mat4
    settings = camera[S::Camera2D]? || raise ArgumentError.new("Camera entity requires Camera2D")
    view = camera_for(camera, settings, screen.width, screen.height) || raise ArgumentError.new("Camera viewport is empty or unresolved")
    view.view
  end

  # Converts logical screen coordinates to world coordinates through *camera*.
  def screen_to_world(camera : Entity, screen : Screen, x : Number, y : Number) : Tuple(Float32, Float32)
    inverse = camera_view(camera, screen).inverse_affine_2d? || raise ArgumentError.new("Camera view is not invertible")
    inverse.transform(x.to_f32, y.to_f32)
  end

  # Converts world coordinates to logical screen coordinates through *camera*.
  def world_to_screen(camera : Entity, screen : Screen, x : Number, y : Number) : Tuple(Float32, Float32)
    camera_view(camera, screen).transform(x.to_f32, y.to_f32)
  end

  # :nodoc:
  # The camera's view for a *width* by *height* screen, or `nil` while its
  # viewport is empty or its `ViewportAnchor` is unresolved.
  def camera_for(camera : Entity, settings : S::Camera2D, width : Float32, height : Float32) : Camera?
    vx, vy, vw, vh = viewport_rect(camera, settings, width, height) || return
    zoom = settings.zoom
    if fitted = settings.fitted(vw, vh)
      zoom, x, y = fitted
    else
      x, y = world_position(camera)
    end
    angle = settings.rotation
    if shake = camera[S::CameraShake]?
      x += shake.offset_x
      y += shake.offset_y
      angle += shake.angle unless settings.pixel_aligned?
    end
    Camera.new(vw, vh, x, y, zoom, angle, vx, vy, pixel_aligned: settings.pixel_aligned? && zoom == zoom.round)
  end
end
