class Garnet::Scene
  # Output and services handed to a 2D drawable extractor registered with
  # `Scene#register_drawable` or `Scene::Drawables#register`.
  #
  # Append operations with `#<<`. Operation transforms are in output
  # coordinates: use the `transform` the extractor receives, which already
  # includes the extraction view (camera).
  class DrawContext
    # The scene performing the extraction.
    getter scene : Scene
    # View applied to the extraction root (identity unless a camera is used).
    getter view : Garnet::Math::Mat4 = Garnet::Math::Mat4.identity
    # :nodoc:
    property operations : Array(Graphics::DrawingOp) = [] of Graphics::DrawingOp
    # :nodoc:
    property bounds : Tuple(Float32, Float32, Float32, Float32)? = nil
    # :nodoc:
    getter active : Set(Tuple(UInt64, Bool))
    # :nodoc:
    getter drawables : Array(DrawableExtractor2D) = [] of DrawableExtractor2D
    # :nodoc:
    getter world : World? = nil
    # :nodoc: Presence of optional structural components in the extracted world.
    getter? visibility = true, viewport = true, mask = true, effects = true, layer = true, clip = true, blend = true, z = true
    # :nodoc:
    getter? sprite_materials = true, post_materials = true
    getter? global = false

    # :nodoc:
    def initialize(@scene : Scene, @active = Set(Tuple(UInt64, Bool)).new)
    end

    # :nodoc:
    def prepare(@world : World?, @view : Garnet::Math::Mat4, @bounds, trusted : Bool) : Nil
      @scene.active_drawables(world, @drawables)
      if world
        @visibility = world.count(Components::Visibility) > 0
        @viewport = world.count(Graphics::Components::Viewport) > 0
        @mask = world.count(Graphics::Components::Mask) > 0
        @effects = world.count(Graphics::Components::Effects) > 0
        @sprite_materials = world.count(Components::MaterialRef2D) > 0
        @post_materials = world.count(Components::PostProcessRef2D) > 0
        @layer = world.count(Graphics::Components::Layer) > 0
        @clip = world.count(Graphics::Components::Clip) > 0
        @blend = world.count(Graphics::Components::Blend) > 0
        @z = world.count(Components::Z) > 0
        @global = trusted && world.count(Components::GlobalTransform) > 0
      end
    end

    # Combine native effects and a shared post pass without changing the
    # original chain or adding an intermediate layer.
    def effect_chain(entity : Entity) : Graphics::EffectChain?
      chain = effects? ? entity[Graphics::Components::Effects]?.try(&.chain) : nil
      if post_materials? && (ref = entity[Components::PostProcessRef2D]?) && (material = lookup(entity, ref.material))
        passes = chain.try(&.effects) || [] of Graphics::ImageEffect
        passes << material.pass
        return Graphics::EffectChain.new(passes, fuse_color_grade: chain.nil? || chain.fuse_color_grade?)
      end
      chain
    end

    def sprite_primitive(entity, sprite)
      if sprite_materials? && (ref = entity[Components::MaterialRef2D]?) && (material = lookup(entity, ref.material))
        return material.primitive(sprite)
      end
      sprite.primitive
    end

    private def lookup(entity, id)
      entity.world.try(&.resource?(MaterialLibrary2D)).try(&.[id]?)
    end

    # Appends *operation* to the entity's output.
    def <<(operation : Graphics::DrawingOp) : self
      @operations << operation
      self
    end

    # Output-space rectangle `{x, y, width, height}` known to be visible, or
    # `nil` when the whole output is unknown (for example inside a capture).
    # Extractors may skip content outside it.
    def visible_bounds : Tuple(Float32, Float32, Float32, Float32)?
      @bounds
    end

    # Extracts *source*'s `Viewport` contents in its local coordinates,
    # guarding against composition dependency cycles.
    def capture(source : Entity) : Graphics::Drawing
      @scene.capture_viewport(source, self)
    end

    # Extracts a 3D frame of *root* through *camera*, guarding against cycles.
    def extract_3d(root : Entity, camera : Entity, target : Graphics::RenderTarget,
                   clear : Garnet::Color = Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32)) : Graphics::Frame3D
      @scene.nested_3d(root, camera, target, clear, @active)
    end

    # :nodoc:
    # Runs the block with a fresh output list and returns it as a drawing.
    def collect(bounds = @bounds, &) : Graphics::Drawing
      outer, outer_bounds = @operations, @bounds
      @operations = [] of Graphics::DrawingOp
      @bounds = bounds
      begin
        yield
        Graphics::Drawing.adopt(@operations)
      ensure
        @operations, @bounds = outer, outer_bounds
      end
    end
  end

  # Output and services handed to a 3D drawable extractor registered with
  # `Scene#register_drawable_3d` or `Scene::Drawables#register_3d`.
  class DrawContext3D
    # Projection from world space to clip space for culling.
    getter projection : Garnet::Math::Mat4
    # Camera world matrix (for billboards and sorting).
    getter camera : Garnet::Math::Mat4
    # Main camera world matrix used for LOD screen-space sizing (matches `#camera`
    # in the main pass; preserves player camera sizing during shadow passes).
    getter lod_camera : Garnet::Math::Mat4
    # Main camera view-projection matrix used for LOD screen-space sizing.
    getter lod_projection : Garnet::Math::Mat4
    # True when extracting shadow casters rather than the primary camera view.
    getter? shadow_pass : Bool
    # Optional scene-root `LODSettings3D` quality / distant-crushing policy.
    getter lod_settings : Components::LODSettings3D?
    # Reports whether the entity carries `Highlight3D`.
    getter? highlighted : Bool = false
    # Reports whether an ancestor (or the entity) already captured this
    # subtree onto a `Plane2D`.
    getter? captured : Bool = false
    @entity : Entity? = nil

    # :nodoc:
    def initialize(@scene : Scene, @active : Set(Tuple(UInt64, Bool)), @projection, @camera, @culler : Culler3D, *,
                   @shadow_pass : Bool = false,
                   lod_camera : Garnet::Math::Mat4? = nil,
                   lod_projection : Garnet::Math::Mat4? = nil,
                   @lod_settings : Components::LODSettings3D? = nil)
      @lod_camera = lod_camera || @camera
      @lod_projection = lod_projection || @projection
    end

    # Extracts *entity*'s 2D contents in its local frame (for planes in 3D).
    def capture(entity : Entity) : Graphics::Drawing
      @scene.local_contents(entity, @active)
    end

    # Selects a LOD tier for *entity* using per-scene hysteresis state and any
    # root-level `LODSettings3D` / shadow-pass bias.
    def select_lod(entity : Entity, group : Components::LODGroup3D, screen_fraction : Float32) : Int32?
      @scene.select_lod(entity, group, screen_fraction, @lod_settings, shadow_pass: @shadow_pass)
    end

    # Selects a LOD tier for a multi-draw `Drawables3D` entity.
    def select_drawables_lod(entity : Entity, model : Components::Drawables3D, screen_fraction : Float32) : Int32?
      @scene.select_drawables_lod(entity, model, screen_fraction, @lod_settings, shadow_pass: @shadow_pass)
    end

    # :nodoc:
    def at(@entity : Entity, @highlighted : Bool, @captured : Bool) : self
      self
    end

    # Appends *draw* unless it lies entirely outside the view.
    #
    # The view test runs after traversal, in parallel for large scenes, and
    # draws keep the order they were appended in.
    def <<(draw : Graphics::Draw3D) : self
      @culler.add(draw, @entity.not_nil!, visible: false)
      self
    end

    # :nodoc:
    # Appends *draw* without a view test, for extractors that already ran
    # `#visible?` (for example before capturing a surface).
    def append_visible(draw : Graphics::Draw3D) : self
      @culler.add(draw, @entity.not_nil!, visible: true)
      self
    end

    # Reports whether a unit-bounds mesh under *transform* may be visible.
    def visible?(bounds : Garnet::Math::Bounds3D, transform : Garnet::Math::Mat4) : Bool
      @culler.in_view? { |view| bounds.intersects_clip?(view * transform) }
    end
  end

  # A registered drawable extractor. Close it to unregister.
  abstract class DrawableExtractor
    # Lower orders extract first within an entity.
    getter order : Int32
    getter? closed = false
    # :nodoc: Built-in extractors never override a World's registrations.
    getter? builtin = false

    # :nodoc:
    def initialize(@order : Int32)
    end

    # :nodoc:
    def builtin! : Nil
      @builtin = true
    end

    # Unregisters the extractor.
    def close : Nil
      @closed = true
    end

    # :nodoc:
    abstract def present?(world : World?) : Bool

    # :nodoc: Reports whether *other* extracts the same component type.
    abstract def same_type?(other : DrawableExtractor) : Bool
  end

  # :nodoc:
  abstract class DrawableExtractor2D < DrawableExtractor
    abstract def call(entity : Entity, transform : Garnet::Math::Mat4, context : DrawContext) : Nil
  end

  # :nodoc:
  class TypedDrawable(T) < DrawableExtractor2D
    def initialize(order : Int32, @block : Proc(Entity, T, Garnet::Math::Mat4, DrawContext, Nil))
      super(order)
    end

    def present?(world : World?) : Bool
      world.nil? || world.count(T) > 0
    end

    def same_type?(other : DrawableExtractor) : Bool
      other.is_a?(TypedDrawable(T))
    end

    def call(entity : Entity, transform : Garnet::Math::Mat4, context : DrawContext) : Nil
      if component = entity[T]?
        @block.call(entity, component, transform, context)
      end
    end
  end

  # :nodoc:
  abstract class DrawableExtractor3D < DrawableExtractor
    abstract def call(entity : Entity, transform : Garnet::Math::Mat4, context : DrawContext3D) : Nil
  end

  # :nodoc:
  class TypedDrawable3D(T) < DrawableExtractor3D
    def initialize(order : Int32, @block : Proc(Entity, T, Garnet::Math::Mat4, DrawContext3D, Nil))
      super(order)
    end

    def present?(world : World?) : Bool
      world.nil? || world.count(T) > 0
    end

    def same_type?(other : DrawableExtractor) : Bool
      other.is_a?(TypedDrawable3D(T))
    end

    def call(entity : Entity, transform : Garnet::Math::Mat4, context : DrawContext3D) : Nil
      if component = entity[T]?
        @block.call(entity, component, transform, context)
      end
    end
  end

  # This scene's extractors, built-ins first, kept in ascending order.
  # Built lazily so scenes used only for transforms allocate none.
  @drawables : Array(DrawableExtractor2D)? = nil
  @drawables_3d : Array(DrawableExtractor3D)? = nil

  # A `World`'s drawable extractors, consulted by every `Scene` that extracts
  # that world, so registering once covers all of them. Two worlds keep
  # separate registrations. Get it with `Scene.drawables(world)`.
  #
  # A scene's own registration (`Scene#register_drawable`) for a component
  # type overrides this world's registrations for that type in that scene's
  # passes; other scenes still use the world's. Built-in drawables always
  # run and never override. Extractors from both run in ascending order,
  # the scene's first when orders tie.
  #
  # ```
  # Garnet::Scene.drawables(world).register(Healthbar, order: 800) do |entity, bar, transform, output|
  #   output << Garnet::Graphics::PrimitiveOp.new(bar.primitive, transform)
  # end
  # ```
  class Drawables
    # :nodoc:
    getter extractors_2d = [] of DrawableExtractor2D
    # :nodoc:
    getter extractors_3d = [] of DrawableExtractor3D

    # Registers a 2D extractor for component *type* in this world. Arguments
    # and block are as for `Scene#register_drawable`. Close the returned
    # extractor to unregister it.
    def register(type : T.class, order : Int32 = 1000,
                 &block : Entity, T, Garnet::Math::Mat4, DrawContext -> Nil) : DrawableExtractor forall T
      Scene.insert(@extractors_2d, TypedDrawable(T).new(order, block))
    end

    # Registers a 3D extractor for component *type* in this world. Arguments
    # and block are as for `Scene#register_drawable_3d`.
    def register_3d(type : T.class, order : Int32 = 1000,
                    &block : Entity, T, Garnet::Math::Mat4, DrawContext3D -> Nil) : DrawableExtractor forall T
      Scene.insert(@extractors_3d, TypedDrawable3D(T).new(order, block))
    end
  end

  # *world*'s `Drawables` resource, added on first use.
  def self.drawables(world : World) : Drawables
    world.resource(Drawables) { Drawables.new }
  end

  # Registers a 2D extractor for component *type* on this scene. The scene
  # owns its extraction pass, so registrations reach every world this scene
  # extracts and no other scene; register on `Scene::Plugin#scene` to draw a
  # component in one scene, or with `Scene.drawables(world)` to draw it in
  # every scene extracting that world. A registration here overrides the
  # world's registrations for the same *type* (see `Drawables`).
  #
  # The block receives the entity, its component, its output transform (view
  # included) and a `DrawContext` to append operations to. Extractors run in
  # ascending *order*; built-in drawables use orders 0–700. Children draw
  # after all of an entity's own drawables. Close the returned extractor to
  # unregister it.
  #
  # ```
  # scene.register_drawable(Healthbar) do |entity, bar, transform, output|
  #   output << Garnet::Graphics::PrimitiveOp.new(bar.primitive, transform)
  # end
  # ```
  def register_drawable(type : T.class, order : Int32 = 1000,
                        &block : Entity, T, Garnet::Math::Mat4, DrawContext -> Nil) : DrawableExtractor forall T
    Scene.insert(drawables_2d, TypedDrawable(T).new(order, block))
  end

  # Registers a 3D extractor for component *type* on this scene.
  #
  # The block receives the entity, its component, its world (or billboarded)
  # matrix and a `DrawContext3D`; append `Graphics::Draw3D` values with `<<`.
  def register_drawable_3d(type : T.class, order : Int32 = 1000,
                           &block : Entity, T, Garnet::Math::Mat4, DrawContext3D -> Nil) : DrawableExtractor forall T
    Scene.insert(drawables_3d, TypedDrawable3D(T).new(order, block))
  end

  # :nodoc:
  def self.insert(list : Array(E), extractor : E) : E forall E
    list.reject!(&.closed?)
    index = list.index { |existing| existing.order > extractor.order } || list.size
    list.insert(index, extractor)
    extractor
  end

  private def drawables_2d : Array(DrawableExtractor2D)
    @drawables ||= begin
      list = [] of DrawableExtractor2D
      Scene.register_builtin_drawables(list)
      list.each(&.builtin!)
      list
    end
  end

  private def drawables_3d : Array(DrawableExtractor3D)
    @drawables_3d ||= begin
      list = [] of DrawableExtractor3D
      Scene.register_builtin_drawables_3d(list)
      list.each(&.builtin!)
      list
    end
  end

  # :nodoc:
  # Fills *result* with the active extractors for a pass over *world*: this
  # scene's, then the world's `Drawables` not overridden by this scene, in
  # order. Each pass owns its *result*, since nested passes (viewport
  # captures, nested 3D views) may extract another world mid-iteration.
  def active_drawables(world : World?, result : Array(DrawableExtractor2D) = [] of DrawableExtractor2D) : Array(DrawableExtractor2D)
    select_active(drawables_2d, world.try(&.resource?(Drawables)).try(&.extractors_2d), world, result)
  end

  # :nodoc:
  def active_drawables_3d(world : World?, result : Array(DrawableExtractor3D) = [] of DrawableExtractor3D) : Array(DrawableExtractor3D)
    select_active(drawables_3d, world.try(&.resource?(Drawables)).try(&.extractors_3d), world, result)
  end

  private def select_active(list : Array(E), shared : Array(E)?, world : World?, result : Array(E)) : Array(E) forall E
    result.clear
    list.each { |extractor| result << extractor if !extractor.closed? && extractor.present?(world) }
    shared.try &.each do |extractor|
      next if extractor.closed? || !extractor.present?(world)
      next if list.any? { |own| !own.builtin? && !own.closed? && own.same_type?(extractor) }
      index = result.index { |existing| existing.order > extractor.order } || result.size
      result.insert(index, extractor)
    end
    result
  end

  # :nodoc:
  protected def self.register_builtin_drawables(list : Array(DrawableExtractor2D)) : Nil
    insert(list, TypedDrawable(Graphics::Components::Picture).new(0, ->(_entity : Entity, picture : Graphics::Components::Picture, transform : Garnet::Math::Mat4, output : DrawContext) {
      output << Graphics::PictureOp.new(picture.drawing, transform)
      nil
    }))
    insert(list, TypedDrawable(Components::View3D).new(100, ->(_entity : Entity, view : Components::View3D, transform : Garnet::Math::Mat4, output : DrawContext) {
      frame = output.extract_3d(view.source, view.camera, view.target, view.clear)
      placement = transform.scale(view.target.width.to_f32, view.target.height.to_f32)
      output << Graphics::View3DOp.new(frame, Graphics::Drawing::QUAD, placement)
      nil
    }))
    insert(list, TypedDrawable(Graphics::Components::Drawable).new(200, ->(_entity : Entity, drawable : Graphics::Components::Drawable, transform : Garnet::Math::Mat4, output : DrawContext) {
      output << Graphics::PrimitiveOp.new(drawable.primitive, transform)
      nil
    }))
    insert(list, TypedDrawable(Graphics::Components::MeshDrawable).new(300, ->(_entity : Entity, mesh : Graphics::Components::MeshDrawable, transform : Garnet::Math::Mat4, output : DrawContext) {
      output << Graphics::PrimitiveOp.new(Graphics::MeshPrimitive.new(Graphics::Draw.new(mesh.mesh, mesh.material)), transform)
      nil
    }))
    insert(list, TypedDrawable(Graphics::Components::Sprite).new(400, ->(entity : Entity, sprite : Graphics::Components::Sprite, transform : Garnet::Math::Mat4, output : DrawContext) {
      output << Graphics::PrimitiveOp.new(output.sprite_primitive(entity, sprite), sprite.placement(transform))
      nil
    }))
    insert(list, TypedDrawable(Graphics::Components::Surface).new(500, ->(_entity : Entity, surface : Graphics::Components::Surface, transform : Garnet::Math::Mat4, output : DrawContext) {
      source = surface.source
      raise ArgumentError.new("Viewport source is dead") if source.dead?
      viewport = source[Graphics::Components::Viewport]? || raise ArgumentError.new("Surface source requires a Viewport")
      output << Graphics::SurfaceOp.new(output.capture(source), viewport.target, surface.mesh, transform)
      nil
    }))
    insert(list, TypedDrawable(Graphics::Components::Pattern).new(600, ->(_entity : Entity, pattern : Graphics::Components::Pattern, transform : Garnet::Math::Mat4, output : DrawContext) {
      source = pattern.source
      raise ArgumentError.new("Pattern source is dead") if source.dead?
      viewport = source[Graphics::Components::Viewport]? || raise ArgumentError.new("Pattern source requires a Viewport")
      output << Graphics::PatternOp.new(output.capture(source), viewport.target, pattern.primitive, pattern.mapping, transform)
      nil
    }))
    insert(list, TypedDrawable(Components::TileMap).new(700, ->(_entity : Entity, tiles : Components::TileMap, transform : Garnet::Math::Mat4, output : DrawContext) {
      tiles.extract(transform, output)
      nil
    }))
  end

  # *material* of draw *index* as the entity's `MaterialRef3D` (resolved
  # through the world's `MaterialLibrary3D`), `ShaderMaterial3D` and
  # `Lightmapped3D` change it.
  protected def self.entity_material(entity : Entity, index : Int32, material : Graphics::Material3D) : Graphics::Material3D
    if (ref = entity[Components::MaterialRef3D]?) && (library = entity.world.try(&.resource?(MaterialLibrary3D)))
      material = library.apply(ref, index, material, entity)
    end
    entity[Components::ShaderMaterial3D]?.try { |shader| material = shader.apply(material) }
    if (baked = entity[Components::Lightmapped3D]?.try(&.lightmap_for(index))) && material.lightmap != baked
      material = material.with_lightmap(baked)
    end
    material
  end

  # :nodoc:
  protected def self.register_builtin_drawables_3d(list : Array(DrawableExtractor3D)) : Nil
    insert(list, TypedDrawable3D(Components::MeshDrawable3D).new(0, ->(entity : Entity, drawable : Components::MeshDrawable3D, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      material = entity_material(entity, 0, drawable.material)
      output << Graphics::Draw3D.new(drawable.mesh, transform, material: material, highlighted: output.highlighted?)
      nil
    }))
    insert(list, TypedDrawable3D(Components::LODGroup3D).new(50, ->(entity : Entity, group : Components::LODGroup3D, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      fraction = Scene.projected_screen_fraction(group.levels.first.mesh.bounds, transform, output.lod_camera, output.lod_projection)
      if idx = output.select_lod(entity, group, fraction)
        level = group.levels[idx]
        material = entity_material(entity, idx, level.material)
        output << Graphics::Draw3D.new(level.mesh, transform, material: material, highlighted: output.highlighted?)
      end
      nil
    }))
    insert(list, TypedDrawable3D(Components::Drawables3D).new(100, ->(entity : Entity, model : Components::Drawables3D, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      if (levels = model.lod_levels) && (bounds = model.lod_bounds) && levels.size > 1
        fraction = Scene.projected_screen_fraction(bounds, transform, output.lod_camera, output.lod_projection)
        idx = output.select_drawables_lod(entity, model, fraction)
        return nil unless idx
        active_draws = levels[idx].draws
        active_draws.each_with_index do |draw, index|
          material = entity_material(entity, index, draw.material)
          output << Graphics::Draw3D.new(draw.mesh, transform * draw.transform, material: material, surface: draw.surface,
            skin: draw.skin, highlighted: output.highlighted? || draw.highlighted?, morph_weights: draw.morph_weights)
        end
      else
        index = 0
        model.each do |draw|
          material = entity_material(entity, index, draw.material)
          index += 1
          output << Graphics::Draw3D.new(draw.mesh, transform * draw.transform, material: material, surface: draw.surface,
            skin: draw.skin, highlighted: output.highlighted? || draw.highlighted?, morph_weights: draw.morph_weights)
        end
      end
      nil
    }))
    insert(list, TypedDrawable3D(Components::Plane2D).new(150, ->(entity : Entity, plane : Components::Plane2D, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      return nil if output.captured?
      local = transform.scale(plane.width, plane.height, 1_f32)
      if plane.material.vertex || output.visible?(Graphics::Mesh3D::PLANE.bounds, local)
        surface = Graphics::Surface3D.new(output.capture(entity), plane.target)
        output.append_visible(Graphics::Draw3D.new(Graphics::Mesh3D::PLANE, local, material: plane.material, surface: surface, highlighted: output.highlighted?))
      end
      nil
    }))
    insert(list, TypedDrawable3D(Graphics::Components::Sprite).new(200, ->(entity : Entity, sprite : Graphics::Components::Sprite, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      return nil if output.captured? || entity[Components::Plane2D]? || sprite.width <= 0 || sprite.height <= 0
      style = entity[Components::Sprite3DStyle]?
      local = transform
      local = local.rotate_x(style.tilt_x) if style && style.tilt_x != 0_f32
      local = local.translate(-sprite.anchor_x * sprite.width, sprite.anchor_y * sprite.height, 0_f32)
        .scale(sprite.width, sprite.height, 1_f32)
      local = local.translate(1_f32, 0_f32, 0_f32).scale(-1_f32, 1_f32, 1_f32) if sprite.flip_x?
      local = local.translate(0_f32, -1_f32, 0_f32).scale(1_f32, -1_f32, 1_f32) if sprite.flip_y?
      if output.visible?(Graphics::Mesh3D::PLANE.bounds, local)
        material = if style
                     Graphics::Material3D.new(tint: sprite.tint, unlit: !style.lit?, alpha: style.alpha,
                       cutoff: style.cutoff, double_sided: style.double_sided?, casts_shadow: style.casts_shadow?,
                       region: sprite.region, sampler: style.sampler, program: style.program,
                       parameters: style.parameters)
                   else
                     Graphics::Material3D.new(tint: sprite.tint, unlit: true, alpha: :blend, region: sprite.region,
                       sampler: Graphics::Sampler3D.new(filter: :nearest))
                   end
        output.append_visible(Graphics::Draw3D.new(Graphics::Mesh3D::PLANE, local, material: material))
      end
      nil
    }))
    insert(list, TypedDrawable3D(Components::Decal3D).new(250, ->(entity : Entity, decal : Components::Decal3D, transform : Garnet::Math::Mat4, output : DrawContext3D) {
      return if decal.opacity <= 0_f32
      local = transform.scale(decal.size.x, decal.size.y, decal.size.z)
      if output.visible?(Graphics::Mesh3D::UNIT_BOX.bounds, local) && local.inverse_affine_3d?
        material = Graphics::Materials3D.projected_decal(local,
          albedo: decal.albedo, normal_map: decal.normal_map, orm_map: decal.orm_map,
          occlusion_map: decal.occlusion_map, emissive_map: decal.emissive_map,
          tint: decal.tint, opacity: decal.opacity, metallic: decal.metallic,
          roughness: decal.roughness, normal_scale: decal.normal_scale,
          occlusion_strength: decal.occlusion_strength, emission: decal.emission,
          angle_cutoff: decal.angle_cutoff, angle_fade: decal.angle_fade,
          depth_fade: decal.depth_fade, edge_fade: decal.edge_fade,
          orm_packed: decal.orm_packed?, unlit: decal.unlit?, sampler: decal.sampler)
        if (ref = entity[Components::MaterialRef3D]?) && (library = entity.world.try(&.resource?(MaterialLibrary3D)))
          material = library.apply_decal(ref, material)
        end
        output.append_visible(Graphics::Draw3D.new(Graphics::Mesh3D::UNIT_BOX, local, material: material))
      end
    }))
  end
end
