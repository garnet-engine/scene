class Garnet::Scene
  alias G = Graphics
  alias C = Graphics::Components
  alias S = Components
  private alias Dependencies = Set(Tuple(UInt64, Bool))

  # Extracts *root* through an explicit `Camera`. Drawables may skip content
  # outside the camera's viewport.
  def extract(root : Entity, camera : Camera) : G::Drawing
    extract(root, camera.view, bounds: {camera.viewport_x, camera.viewport_y, camera.width, camera.height})
  end

  # Composes local transforms from *entity* to the root of its world.
  #
  # Uses the cached `GlobalTransform` when it is provably current and
  # composes the hierarchy otherwise. Raises `ArgumentError` if the entity is
  # dead or detached.
  def world_transform(entity : Entity) : Garnet::Math::Mat4
    raise ArgumentError.new("World transform requires a live World entity") if entity.dead? || !entity.world
    if cached = Transforms.cached?(entity)
      return cached
    end
    transform = local_transform(entity)
    parent = entity.parent
    while node = parent
      transform = local_transform(node) * transform
      parent = node.parent
    end
    transform
  end

  # World-space X and Y of *entity*'s origin. See `#world_transform`.
  def world_position(entity : Entity) : Tuple(Float32, Float32)
    world_transform(entity).translation_2d
  end

  def reparent_keep_world(entity : Entity, parent : Entity?) : Nil
    owner = entity.world || raise ArgumentError.new("Reparenting requires a World entity")
    if entity.dead? || (parent && (!parent.world.same?(owner) || parent.dead?))
      raise ArgumentError.new("Reparenting requires live entities in the same World")
    end
    owner.defer do
      unless entity.dead? || parent.try(&.dead?) || entity.parent.same?(parent)
        identity = Garnet::Math::Mat4.identity
        parent_world = parent ? world_transform(parent) : identity
        inverse = parent_world.inverse_affine_2d? || raise ArgumentError.new("New parent requires an invertible affine transform")
        previous = entity.parent.try { |current| world_transform(current) } || identity
        placement = entity[S::Placement]? || S::Placement.new
        affine = entity[S::Affine]?.try(&.matrix) || identity
        unplace = identity.translate(-placement.x, -placement.y)
        result = S::Affine.new(unplace * inverse * previous * placement.matrix * affine)
        owner.reparent(entity, parent)
        entity << result
      end
    end
  end

  # Extracts *root* and its descendants into an immutable drawing.
  #
  # *transform* is the view applied to the root. *bounds* optionally names
  # the visible output rectangle `{x, y, width, height}` so drawables such as
  # `Components::TileMap` can skip offscreen content. The root's own
  # ancestors are ignored. Finite snapshots are produced synchronously on the
  # calling (World owner) thread.
  def extract(root : Entity, transform : Garnet::Math::Mat4 = Garnet::Math::Mat4.identity, *,
              bounds : Tuple(Float32, Float32, Float32, Float32)? = nil) : G::Drawing
    extract_all({root}, transform, bounds: bounds)
  end

  # Extracts several *roots* in order into one drawing through *transform*.
  #
  # When every root is a World root and the world has `GlobalTransform`s
  # (from `Scene::Plugin` or `Transforms.propagate`), pass `cached: true` to
  # use them instead of composing local frames. Only do so right after
  # propagation, as `Scene::Plugin` does.
  def extract_all(roots : Enumerable(Entity), transform : Garnet::Math::Mat4 = Garnet::Math::Mat4.identity, *,
                  bounds : Tuple(Float32, Float32, Float32, Float32)? = nil, cached : Bool = false) : G::Drawing
    context = DrawContext.new(self)
    world = nil.as(World?)
    mixed = false
    roots.each_with_index do |root, index|
      if index == 0
        world = root.world
      elsif !root.world.same?(world)
        mixed = true
      end
    end
    # Presence shortcuts only hold when every root belongs to one World.
    context.prepare(mixed ? nil : world, transform, bounds, cached && !mixed)
    # Size the output like the previous extraction of the same first root,
    # so a steady scene doesn't regrow (and discard) the array every frame.
    key = 0_u64
    roots.each { |root| key = G.cache_key(root); break }
    if key != 0 && key == @operations_hint_key
      context.operations = Array(G::DrawingOp).new(@operations_hint)
    end
    roots.each do |root|
      validate_detached_tree(root) unless root.world
      emit(root, transform, context, context.global? && !root.world.nil? && root.parent.nil?)
    end
    operations = context.operations
    @operations_hint_key, @operations_hint = key, operations.size
    # The context is dropped here, so the drawing can own its list.
    G::Drawing.adopt(operations)
  end

  @operations_hint_key = 0_u64
  @operations_hint = 0
  @validate_active = Set(UInt64).new
  @validate_seen = Set(UInt64).new

  # Renders *root* and its descendants into a retained GPU texture. Coordinates
  # are local to *root*: its placement is omitted and child placements are kept.
  #
  # Pass *target* to set the output size and format, or attach a `Viewport` to
  # *root* to supply the default. Call on the renderer's owning thread.
  def render_to_texture(renderer, root : Entity, target : G::RenderTarget? = nil) : G::Texture
    output = capture_target(root, target)
    renderer.render(local_contents(root, Dependencies.new), output)
  end

  # Captures the entity subtree as top-down RGBA8 pixels in its local coordinates.
  # This synchronizes with the GPU. For composition, use `Surface` or keep the
  # texture returned by `#render_to_texture` on the GPU.
  def capture(renderer, root : Entity, target : G::RenderTarget? = nil) : G::Image
    output = capture_target(root, target)
    raise ArgumentError.new("Entity capture requires an RGBA8 target") if output.format.hdr?
    renderer.readback(render_to_texture(renderer, root, output))
  end

  # :nodoc:
  def capture_viewport(source : Entity, context : DrawContext) : G::Drawing
    validate_detached_tree(source) unless source.world
    if source.world.nil? || !source.world.same?(context.world)
      # A source outside the extracted World needs its own presence shortcuts.
      inner = DrawContext.new(self, context.active)
      inner.prepare(source.world, Garnet::Math::Mat4.identity, nil, false)
      return inner.collect(nil) { emit(source, Garnet::Math::Mat4.identity, inner, false, viewport_content: true) }
    end
    context.collect(nil) { emit(source, Garnet::Math::Mat4.identity, context, false, viewport_content: true) }
  end

  # :nodoc:
  # Extracts *root*'s contents in its local frame (viewport content).
  def local_contents(root : Entity, active : Dependencies) : G::Drawing
    context = DrawContext.new(self, active)
    context.prepare(root.world, Garnet::Math::Mat4.identity, nil, false)
    capture_viewport(root, context)
  end

  private def capture_target(root, target) : G::RenderTarget
    target || root[C::Viewport]?.try(&.target) ||
      raise ArgumentError.new("Provide a RenderTarget or attach a Viewport to the entity")
  end

  private def validate_detached_tree(root : Entity) : Nil
    @validate_active.clear
    @validate_seen.clear
    begin
      validate_tree(root, @validate_active, @validate_seen)
    ensure
      @validate_active.clear
      @validate_seen.clear
    end
  end

  private def validate_tree(entity, active, seen)
    id = G.cache_key(entity)
    raise ArgumentError.new("Scene hierarchy cycle") if active.includes?(id)
    raise ArgumentError.new("Scene entity has multiple parents") unless seen.add?(id)
    active.add(id)
    entity.children.each { |child| validate_tree(child, active, seen) }
    active.delete(id)
  end

  # Emits *entity*'s operations into the context's current output.
  # *global* means `parent` is the view times the parent's `GlobalTransform`.
  private def emit(entity : Entity, parent : Garnet::Math::Mat4, context : DrawContext, global : Bool,
                   viewport_content = false) : Nil
    return if entity.dead?
    return if context.visibility? && entity[S::Visibility]?.try(&.visible?) == false
    return if entity[Garnet::Disabled]? # a disabled subtree draws nothing
    viewport = context.viewport? ? entity[C::Viewport]? : nil
    # Only viewport entities can be re-entered through a composition reference.
    id = {G.cache_key(entity), false}
    if viewport
      raise ArgumentError.new("Scene composition dependency cycle") unless context.active.add?(id)
    end
    begin
      world = if viewport_content
                Garnet::Math::Mat4.identity
              elsif global && (cached = entity[S::GlobalTransform]?)
                context.view * cached.matrix
              elsif local = Scene.local_frame_2d(entity)
                parent * local
              else
                parent
              end
      if viewport && !viewport_content
        # Re-enter the same entity in local viewport coordinates, preserving the
        # dependency guard for any references from its descendants back to it.
        content = context.collect(nil) { contents(entity, Garnet::Math::Mat4.identity, context, false) }
        placement = world * Garnet::Math::Mat4.identity.scale(viewport.target.width.to_f32, viewport.target.height.to_f32)
        context << G::SurfaceOp.new(content, viewport.target, G::Drawing::QUAD, placement)
        return
      end
      contents(entity, world, context, global && !viewport_content)
    ensure
      context.active.delete(id) if viewport
    end
  end

  private def local_transform(entity : Entity) : Garnet::Math::Mat4
    Scene.local_frame_2d(entity) || Garnet::Math::Mat4.identity
  end

  private def contents(entity : Entity, world : Garnet::Math::Mat4, context : DrawContext, global : Bool) : Nil
    mask = context.mask? ? entity[C::Mask]? : nil
    if mask
      source = mask.source
      unless !source.dead? && entity.children.any?(&.same?(source))
        raise ArgumentError.new("Mask source must be a live direct child")
      end
    end
    effects = context.effects? ? entity[C::Effects]? : nil
    opacity = context.layer? ? (entity[C::Layer]?.try(&.opacity) || 1_f32) : 1_f32
    clip = context.clip? ? entity[C::Clip]? : nil
    blend = context.blend? ? entity[C::Blend]? : nil

    unless effects || mask || opacity != 1 || clip || blend
      draw_self_and_children(entity, world, context, global, nil)
      return
    end

    if !effects && !mask && opacity == 1 && !blend && clip
      result = context.collect { draw_self_and_children(entity, world, context, global, nil) }
      primitive = clip.primitive
      if primitive.is_a?(G::RectangleClip)
        context << G::RectangleClipOp.new(result, primitive, world)
      else
        coverage = G::Drawing.adopt([G::PrimitiveOp.new(G::CoveragePrimitive.new(primitive), world).as(G::DrawingOp)])
        context << G::LayerOp.new(result, 1_f32, coverage)
      end
      return
    end

    result = context.collect { draw_self_and_children(entity, world, context, global, mask) }
    if effects
      result = G::Drawing.adopt([G::EffectsOp.new(result, effects.chain).as(G::DrawingOp)])
    end
    if mask || opacity != 1
      input = mask.try { |m| context.collect { emit(m.source, world, context, global) } }
      result = G::Drawing.adopt([G::LayerOp.new(result, opacity, input, mask.try(&.mode) || G::MaskMode::Alpha, mask.try(&.inverted?) || false).as(G::DrawingOp)])
    end
    if clip
      primitive = clip.primitive
      operation = if primitive.is_a?(G::RectangleClip)
                    G::RectangleClipOp.new(result, primitive, world)
                  else
                    coverage = G::Drawing.adopt([G::PrimitiveOp.new(G::CoveragePrimitive.new(primitive), world).as(G::DrawingOp)])
                    G::LayerOp.new(result, 1_f32, coverage)
                  end
      result = G::Drawing.adopt([operation.as(G::DrawingOp)])
    end
    if blend
      result = G::Drawing.adopt([G::BlendOp.new(result, blend.mode).as(G::DrawingOp)])
    end
    result.each { |operation| context << operation }
  end

  private def draw_self_and_children(entity : Entity, world : Garnet::Math::Mat4, context : DrawContext,
                                     global : Bool, mask : C::Mask?) : Nil
    context.drawables.each { |extractor| extractor.call(entity, world, context) }
    children = entity.children
    return if children.empty?
    if context.z? && children.any? { |child| child[S::Z]? }
      # Original index explicitly breaks ties; transparency never sorts by texture.
      ordered = children.each_with_index.to_a.sort_by! { |(child, index)| {-(child[S::Z]?.try(&.z) || 0_f32), index} }
      ordered.each do |(child, _)|
        next if mask && child.same?(mask.source)
        emit(child, world, context, global)
      end
    else
      children.each do |child|
        next if mask && child.same?(mask.source)
        emit(child, world, context, global)
      end
    end
  end
end
