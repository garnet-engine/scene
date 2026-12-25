class Garnet::Scene
  module Components
    # Marks a world root that cameras must not extract, for example a UI
    # tree drawn by another plugin in screen space.
    struct ScreenSpace < Garnet::Component
    end
  end

  # `PrepareRender` order of camera extraction.
  EXTRACT_ORDER = 0

  # Bundles scene systems for a `World`:
  #
  # - `PostUpdate`: sprite animation (`ANIMATION_ORDER`), transform
  #   propagation (`TRANSFORM_ORDER`), camera follow, bounds, and 2D and 3D
  #   camera shake (`CameraShake`, `CameraShake3D`, on unscaled time);
  # - `PrepareRender`: brings `GlobalTransform` up to date, then renders
  #   through every active `Components::Camera2D` and
  #   `Components::ScreenCamera3D`, in ascending priority (3D before 2D at
  #   equal priority), submitting each camera's drawing to the `RenderQueue`
  #   resource at its layer (`RenderQueue::WORLD` by default). 2D cameras
  #   extract `World#roots` except `Components::ScreenSpace` and
  #   `Components::Scene3DRoot` roots (and roots that are `Camera3D`s); 3D
  #   cameras render their `Scene3DRoot`s. Without a 2D camera, the 2D roots
  #   are drawn with an identity view, so logical screen units equal world
  #   units.
  #
  # The `Screen` resource supplies the output size; the plugin adds `Screen`
  # and `RenderQueue` resources if no host plugin has.
  #
  # ```
  # world.add_plugin(Garnet::Scene::Plugin.new)
  # world.adopt(Garnet::Scene.sprite(hero_region, at: {100, 80}))
  # ```
  class Plugin
    include Garnet::Plugin

    # The scene used for extraction. Register per-scene drawables on it.
    getter scene : Scene

    # A camera to draw this frame: its entity, settings, priority, kind (0
    # for 3D, 1 for 2D) and query order. `nil` settings stand for the
    # implicit identity 2D camera.
    private alias Pending = Tuple(Entity?, Components::Camera2D | Components::ScreenCamera3D | Nil, Int32, Int32, Int32)

    @roots = [] of Entity
    @roots_3d = [] of Entity
    @cameras = [] of Pending

    def initialize(@scene : Scene = Scene.new)
    end

    def build(world : World) : Nil
      world.require_plugin(TransformPlugin)
      world.resource(Screen) { Screen.new }
      world.resource(RenderQueue) { RenderQueue.new }
      scene = @scene
      schedule = world.schedule
      schedule.add(:post_update, order: ANIMATION_ORDER, name: "scene.sprite_animation") do |w, seconds|
        Animations.advance(w, seconds)
        w.resource?(MaterialLibrary2D).try(&.advance(seconds))
      end
      schedule.add(:post_update, order: CAMERA_FOLLOW_ORDER, name: "scene.camera_follow") do |w, seconds|
        Cameras.follow(w, seconds, scene)
      end
      schedule.add(:post_update, order: CAMERA_BOUNDS_ORDER, name: "scene.camera_bounds") do |w, _|
        Cameras.bounds(w, scene)
      end
      # Shake keeps moving through a hit-stop, so it runs on unscaled time.
      schedule.add(:post_update, order: CAMERA_SHAKE_ORDER, name: "scene.camera_shake", delta: :unscaled) do |w, seconds|
        Cameras.shake(w, seconds)
      end
      schedule.add(:post_update, order: CAMERA_SHAKE_ORDER, name: "scene.camera_shake3d", delta: :unscaled) do |w, seconds|
        Cameras3D.shake(w, seconds)
      end
      schedule.add(:prepare_render, order: EXTRACT_ORDER, name: "scene.extract") do |w, _|
        Transforms.propagate(w)
        submit(w)
      end
    end

    # Extracts the world through its cameras and submits the drawings.
    # The `scene.extract` system calls this each frame.
    def submit(world : World) : Nil
      queue = world.resource(RenderQueue) { RenderQueue.new }
      screen = world.resource(Screen) { Screen.new }
      # Reused between frames; extraction copies nothing out of either list.
      roots = @roots.clear
      world.each_root do |root|
        next if root[Components::ScreenSpace]? || root[Components::Scene3DRoot]? || root[Components::Camera3D]?
        roots << root
      end
      cameras = @cameras.clear
      has_2d = false
      world.query(Components::Camera2D) do |entity, camera|
        next unless camera.active?
        cameras << {entity, camera, camera.priority, 1, cameras.size}
        has_2d = true
      end
      world.query(Components::ScreenCamera3D, has: {Components::Camera3D}) do |entity, camera|
        cameras << {entity, camera, camera.priority, 0, cameras.size} if camera.active?
      end
      if !has_2d && cameras.empty?
        bounds = screen.visible? ? {0_f32, 0_f32, screen.width, screen.height} : nil
        queue.submit(@scene.extract_all(roots, cached: true, bounds: bounds), RenderQueue::WORLD)
        return
      end
      return unless screen.visible?
      # Without a 2D camera, the 2D roots draw through an identity view at
      # priority 0, after 3D cameras of that priority.
      cameras << {nil, nil, 0, 1, cameras.size} if !has_2d && !roots.empty?
      cameras.sort_by! { |pending| {pending[2], pending[3], pending[4]} } if cameras.size > 1
      cameras.each do |(entity, camera, _, _, _)|
        if camera.is_a?(Components::Camera2D)
          submit_2d(queue, screen, roots, entity.not_nil!, camera)
        elsif camera.is_a?(Components::ScreenCamera3D)
          submit_3d(world, queue, screen, entity.not_nil!, camera)
        else
          queue.submit(@scene.extract_all(roots, cached: true, bounds: {0_f32, 0_f32, screen.width, screen.height}), RenderQueue::WORLD)
        end
      end
    end

    # Extracts a standalone `Graphics::Drawing` for any single `Camera2D` or
    # `Camera3D` *entity* at arbitrary pixel dimensions *width*x*height*,
    # without modifying `RenderQueue`. Useful for picture-in-picture, offscreen
    # snapshots, and per-camera video recording/streaming (`App::VideoCamera`).
    def extract_camera(world : World, entity : Entity, width : Int32, height : Int32,
                       *, clear_color : Garnet::Color? = nil) : Graphics::Drawing?
      return nil if entity.dead? || width <= 0 || height <= 0
      w = width.to_f32
      h = height.to_f32
      rect = {0_f32, 0_f32, w, h}
      transparent = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)

      if entity[Components::Camera3D]?
        cam3d = entity[Components::ScreenCamera3D]?
        roots = [] of Entity
        if root = cam3d.try(&.root)
          roots << root unless root.dead? || !root.world.same?(world)
        else
          layers = cam3d ? cam3d.layers : UInt32::MAX
          world.each_root do |candidate|
            sroot = candidate[Components::Scene3DRoot]? || next
            next if (sroot.layers & layers) == 0 || candidate[Components::Visibility]?.try(&.visible?) == false || candidate[Garnet::Disabled]?
            roots << candidate
          end
        end
        clear = clear_color || cam3d.try(&.clear_color) || Garnet::Color.new(0_f32, 0_f32, 0_f32, 1_f32)
        target = Graphics::RenderTarget.new(width, height)
        if entity[Components::PostProcess3D]? && !roots.empty?
          bounds = Garnet::Math::Rect.new(0_f32, 0_f32, w, h)
          return Graphics::Drawing.record do |canvas|
            roots.each_with_index do |root, idx|
              @scene.draw_3d(canvas, root, entity, target, bounds, idx == 0 ? clear : transparent)
            end
          end
        end
        ops = [] of Graphics::DrawingOp
        placement = Garnet::Math::Mat4.identity.scale(w, h)
        ops << fill(rect, clear) if roots.empty?
        roots.each_with_index do |root, idx|
          frame = @scene.extract_3d(root, entity, target, idx == 0 ? clear : transparent)
          ops << Graphics::View3DOp.new(frame, Graphics::Drawing::QUAD, placement)
        end
        return Graphics::Drawing.adopt(ops)
      end

      if cam2d = entity[Components::Camera2D]?
        roots = [] of Entity
        world.each_root do |root|
          next if root[Components::ScreenSpace]? || root[Components::Scene3DRoot]? || root[Components::Camera3D]?
          roots << root
        end
        view = @scene.camera_for(entity, cam2d, w, h) || return nil
        drawing = @scene.extract_all(roots, view.view, bounds: rect, cached: true)
        clear = clear_color || cam2d.clear_color
        return drawing unless clear
        ops = [fill(rect, clear)] of Graphics::DrawingOp
        drawing.each { |op| ops << op }
        return Graphics::Drawing.adopt(ops)
      end

      nil
    end

    private def submit_2d(queue : RenderQueue, screen : Screen, roots : Array(Entity), entity : Entity, camera : Components::Camera2D) : Nil
      view = @scene.camera_for(entity, camera, screen.width, screen.height) || return
      bounds = {view.viewport_x, view.viewport_y, view.width, view.height}
      drawing = @scene.extract_all(roots, view.view, bounds: bounds, cached: true)
      if view.width > 0_f32 && view.height > 0_f32 && (lighting = @scene.extract_lighting_2d_all(roots, view.view))
        pass = Graphics::Lighting2DPass.new(lighting, view.width, view.height)
        chain = Graphics::EffectChain.new([pass] of Graphics::ImageEffect)
        drawing = Graphics::Drawing.adopt([Graphics::EffectsOp.new(drawing, chain)] of Graphics::DrawingOp)
      end
      full = covers?(bounds, screen)
      operations = [] of Graphics::DrawingOp
      if color = camera.clear_color
        if full
          queue.clear_color = color
        else
          operations << fill(bounds, color)
        end
      end
      if !full
        clip = Graphics::RectangleClip.new(view.width, view.height)
        operations << Graphics::RectangleClipOp.new(drawing, clip, Garnet::Math::Mat4.identity.translate(view.viewport_x, view.viewport_y))
        queue.submit(Graphics::Drawing.adopt(operations), camera.layer)
      elsif operations.empty?
        queue.submit(drawing, camera.layer)
      else
        drawing.each { |operation| operations << operation }
        queue.submit(Graphics::Drawing.adopt(operations), camera.layer)
      end
    end

    private def submit_3d(world : World, queue : RenderQueue, screen : Screen, entity : Entity, camera : Components::ScreenCamera3D) : Nil
      target, rect = @scene.screen_target_3d(entity, screen) || return
      roots = @roots_3d.clear
      if root = camera.root
        roots << root unless root.dead? || !root.world.same?(world)
      else
        world.each_root do |candidate|
          scene = candidate[Components::Scene3DRoot]? || next
          next if scene.layers & camera.layers == 0 || candidate[Components::Visibility]?.try(&.visible?) == false || candidate[Garnet::Disabled]?
          roots << candidate
        end
      end
      full = covers?(rect, screen)
      clear = camera.clear_color
      queue.clear_color = clear if clear && full
      transparent = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)
      if entity[Components::PostProcess3D]? && !roots.empty?
        bounds = Garnet::Math::Rect.new(rect[0], rect[1], rect[2], rect[3])
        drawing = Graphics::Drawing.record do |canvas|
          roots.each_with_index do |root, index|
            @scene.draw_3d(canvas, root, entity, target, bounds, index == 0 && clear ? clear : transparent)
          end
        end
        queue.submit(drawing, camera.layer)
        return
      end
      operations = [] of Graphics::DrawingOp
      placement = Garnet::Math::Mat4.identity.translate(rect[0], rect[1]).scale(rect[2], rect[3])
      operations << fill(rect, clear) if clear && roots.empty? && !full
      roots.each_with_index do |root, index|
        frame = @scene.extract_3d(root, entity, target, index == 0 && clear ? clear : transparent)
        operations << Graphics::View3DOp.new(frame, Graphics::Drawing::QUAD, placement)
      end
      queue.submit(Graphics::Drawing.adopt(operations), camera.layer) unless operations.empty?
    end

    private def covers?(rect : Tuple(Float32, Float32, Float32, Float32), screen : Screen) : Bool
      rect[0] <= 0 && rect[1] <= 0 && rect[0] + rect[2] >= screen.width && rect[1] + rect[3] >= screen.height
    end

    private def fill(rect : Tuple(Float32, Float32, Float32, Float32), color : Garnet::Color) : Graphics::DrawingOp
      paint = Graphics::Draw.new(Graphics::Drawing::QUAD, Graphics::Material.new(Graphics::TextureRegion.new(Graphics::Drawing.white), tint: color))
      placement = Garnet::Math::Mat4.identity.translate(rect[0], rect[1]).scale(rect[2], rect[3])
      Graphics::PrimitiveOp.new(Graphics::MeshPrimitive.new(paint), placement)
    end
  end
end
