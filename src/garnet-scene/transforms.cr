class Garnet::Scene
  module Components
    # Cached 2D world matrix, maintained by `Scene::Transforms.propagate`
    # (installed by `Scene::Plugin` and `Scene::TransformPlugin`).
    #
    # It composes every ancestor's 2D local frame
    # (`Placement * Pose * Socket * Affine * Transform`). Read it after
    # `PostUpdate` order `Scene::TRANSFORM_ORDER`; do not write it.
    struct GlobalTransform < Garnet::Component
      # Local-to-world matrix.
      getter matrix : Garnet::Math::Mat4
      # :nodoc:
      # Parent identity as `Graphics.cache_key`, so a stored id never keeps
      # a destroyed parent alive.
      getter parent_id : UInt64
      # :nodoc:
      getter mask : UInt8
      # :nodoc:
      getter stamp : UInt64

      # :nodoc:
      def initialize(@matrix, @parent_id = 0_u64, @mask = 0_u8, @stamp = 0_u64)
      end

      # World-space X and Y of the entity origin.
      def position : Tuple(Float32, Float32)
        matrix.translation_2d
      end

      # World translation as a vector.
      def translation : Garnet::Math::Vec2
        matrix.translation_xy
      end

      # World-space X of the entity origin.
      def x : Float32
        matrix[0, 3]
      end

      # World-space Y of the entity origin.
      def y : Float32
        matrix[1, 3]
      end

      # World-space rotation in radians.
      def angle : Float32
        matrix.rotation_2d
      end
    end

    # Cached 3D world matrix for entities that have `Transform3D` or `Pose3D`,
    # or whose ancestor does. See `GlobalTransform`.
    struct GlobalTransform3D < Garnet::Component
      # Local-to-world matrix.
      getter matrix : Garnet::Math::Mat4
      # :nodoc:
      # Parent identity as `Graphics.cache_key`, so a stored id never keeps
      # a destroyed parent alive.
      getter parent_id : UInt64
      # :nodoc:
      getter mask : UInt8
      # :nodoc:
      getter stamp : UInt64

      # :nodoc:
      def initialize(@matrix, @parent_id = 0_u64, @mask = 0_u8, @stamp = 0_u64)
      end

      # World-space position of the entity origin.
      def position : Garnet::Math::Vec3
        matrix.translation
      end
    end
  end

  # `PostUpdate` order of the transform propagation system. Systems that
  # read `GlobalTransform` (camera follow, attachments) should use a larger order.
  TRANSFORM_ORDER = -1000

  # :nodoc:
  IDENTITY = Garnet::Math::Mat4.identity

  # Builds `translate(x, y) * rotate_z(angle) * scale(sx, sy)` directly.
  def self.trs_2d(x : Float32, y : Float32, angle : Float32, sx : Float32, sy : Float32) : Garnet::Math::Mat4
    if angle == 0
      sine, cosine = 0_f32, 1_f32
    else
      sine, cosine = ::Math.sin(angle), ::Math.cos(angle)
    end
    Garnet::Math::Mat4.new(StaticArray[
      cosine * sx, sine * sx, 0_f32, 0_f32,
      -sine * sy, cosine * sy, 0_f32, 0_f32,
      0_f32, 0_f32, 1_f32, 0_f32,
      x, y, 0_f32, 1_f32,
    ])
  end

  # Keeps `GlobalTransform` and `GlobalTransform3D` current.
  #
  # Each pass walks the hierarchy from `World#roots` and recomputes only
  # entities whose local frame components changed (by component revision),
  # were added or removed, or were reparented, plus their descendants.
  module Transforms
    # :nodoc:
    class State
      property revision = 0_u64
    end

    # :nodoc:
    record Stores,
      placement : World::ComponentStore(Components::Placement)?,
      pose : World::ComponentStore(Components::Pose)?,
      socket : World::ComponentStore(Components::Socket)?,
      affine : World::ComponentStore(Components::Affine)?,
      transform : World::ComponentStore(Components::Transform)?,
      transform_3d : World::ComponentStore(Components::Transform3D)?,
      pose_3d : World::ComponentStore(Components::Pose3D)?,
      global : World::ComponentStore(Components::GlobalTransform)?,
      global_3d : World::ComponentStore(Components::GlobalTransform3D)? do
      def self.of(world : World) : self
        new(world.store?(Components::Placement), world.store?(Components::Pose), world.store?(Components::Socket),
          world.store?(Components::Affine), world.store?(Components::Transform), world.store?(Components::Transform3D),
          world.store?(Components::Pose3D), world.store?(Components::GlobalTransform), world.store?(Components::GlobalTransform3D))
      end

      # Presence mask of the 2D local frame components (bits 0-4) and 3D ones (bits 5-6).
      # Sets *changed* when any present component has a revision after *baseline*.
      @[AlwaysInline]
      def scan(slot : Int32, baseline : UInt64) : Tuple(UInt8, Bool, Bool)
        mask = 0_u8
        changed_2d = false
        changed_3d = false
        {% for name, bit in %w(placement pose socket affine transform transform_3d pose_3d) %}
          if store = {{name.id}}
            offset = store.index(slot)
            if offset >= 0
              mask |= {{1 << bit}}_u8
              {% if bit < 5 %}
                changed_2d = true if store.revision_at(offset) > baseline
              {% else %}
                changed_3d = true if store.revision_at(offset) > baseline
              {% end %}
            end
          end
        {% end %}
        {mask, changed_2d, changed_3d}
      end

      # Local 2D frame for components present in *mask*.
      def local_2d(slot : Int32, mask : UInt8) : Garnet::Math::Mat4?
        result = nil.as(Garnet::Math::Mat4?)
        {% for name, bit in %w(placement pose socket affine transform) %}
          if mask & {{1 << bit}}_u8 != 0
            store = {{name.id}}.not_nil!
            value = store.value_at(store.index(slot)).matrix
            result = result ? result * value : value
          end
        {% end %}
        result
      end
    end

    # Recomputes stale `GlobalTransform` and `GlobalTransform3D` values in *world*.
    #
    # `Scene::Plugin` runs this in `PostUpdate` and again before extraction.
    # Call it directly when driving a world without the plugin.
    def self.propagate(world : World) : Nil
      state = world.resource(State) { State.new }
      # Nothing at all changed since the previous pass (including hierarchy).
      return if state.revision != 0 && world.revision == state.revision
      baseline = state.revision
      stamp = world.revision
      stores = Stores.of(world)
      world.boundary do
        if baseline != 0 && world.structure_revision <= baseline
          # Only component values changed: recompute just the moved subtrees.
          incremental(world, stores, baseline, stamp)
        else
          world.roots.each do |root|
            visit(world, stores, root, IDENTITY, nil, false, false, baseline, stamp)
          end
        end
      end
      state.revision = world.revision
    end

    # Recomputes the subtrees under entities whose local frame components
    # changed after *baseline*, when the hierarchy and component sets did not.
    private def self.incremental(world : World, stores : Stores, baseline : UInt64, stamp : UInt64) : Nil
      moved = Set(Entity).new
      {% for name in %w(placement pose socket affine transform transform_3d pose_3d) %}
        if store = stores.{{name.id}}
          slots = store.slots
          offset = 0
          size = store.size
          while offset < size
            if store.revision_at(offset) > baseline
              if entity = world.entity_at?(slots.unsafe_fetch(offset))
                moved << entity
              end
            end
            offset += 1
          end
        end
      {% end %}
      return if moved.empty?
      moved.each do |entity|
        next if entity.dead?
        # Skip entities below another moved entity; its subtree covers them.
        ancestor = entity.parent
        covered = false
        while node = ancestor
          if moved.includes?(node)
            covered = true
            break
          end
          ancestor = node.parent
        end
        next if covered
        parent = entity.parent
        parent_2d = parent.try { |node| stores.global.try(&.get?(node.handle.slot)).try(&.matrix) } || IDENTITY
        parent_3d = parent.try { |node| stores.global_3d.try(&.get?(node.handle.slot)).try(&.matrix) }
        visit(world, stores, entity, parent_2d, parent_3d, true, true, baseline, stamp)
      end
    end

    private def self.visit(world : World, stores : Stores, entity : Entity, parent : Garnet::Math::Mat4,
                           parent_3d : Garnet::Math::Mat4?, dirty : Bool, dirty_3d : Bool,
                           baseline : UInt64, stamp : UInt64) : Nil
      return if entity.dead?
      slot = entity.handle.slot
      parent_id = entity.parent.try { |node| Garnet::Graphics.cache_key(node) } || 0_u64
      mask, changed, changed_3d = stores.scan(slot, baseline)
      planar = mask & 0x1f_u8

      current = stores.global.try(&.get?(slot))
      dirty ||= changed || current.nil? || current.mask != planar || current.parent_id != parent_id
      matrix = if dirty || current.nil?
                 local = stores.local_2d(slot, planar)
                 value = local ? parent * local : parent
                 world.set(entity, Components::GlobalTransform.new(value, parent_id, planar, stamp))
                 value
               else
                 current.matrix
               end

      # 3D: track entities with 3D components and all their descendants.
      matrix_3d = nil.as(Garnet::Math::Mat4?)
      if parent_3d || mask & 0x60_u8 != 0
        current_3d = stores.global_3d.try(&.get?(slot))
        dirty_3d ||= dirty || changed_3d || current_3d.nil? || current_3d.mask != mask || current_3d.parent_id != parent_id
        if dirty_3d || current_3d.nil?
          base = parent_3d || entity.parent.try { |node| Scene.compose_world_3d(node) } || IDENTITY
          value = base * Scene.local_frame_3d(entity)
          world.set(entity, Components::GlobalTransform3D.new(value, parent_id, mask, stamp))
          matrix_3d = value
        else
          matrix_3d = current_3d.matrix
        end
      end

      entity.children.each do |child|
        visit(world, stores, child, matrix, matrix_3d, dirty, dirty_3d, baseline, stamp)
      end
    end

    # Returns the cached 2D world matrix of *entity* when it is provably current.
    def self.cached?(entity : Entity) : Garnet::Math::Mat4?
      world = entity.world || return
      global = world.store?(Components::GlobalTransform) || return
      stores = Stores.of(world)
      result = nil.as(Garnet::Math::Mat4?)
      child_stamp = UInt64::MAX
      node = entity.as(Entity?)
      while current = node
        slot = current.handle.slot
        offset = global.index(slot)
        return if offset < 0
        cached = global.value_at(offset)
        return if cached.stamp > child_stamp
        return unless cached.parent_id == (current.parent.try { |node| Garnet::Graphics.cache_key(node) } || 0_u64)
        mask, changed, _ = stores.scan(slot, cached.stamp)
        return if changed || mask & 0x1f_u8 != cached.mask
        result ||= cached.matrix
        child_stamp = cached.stamp
        node = current.parent
      end
      result
    end

    # Returns the cached 3D world matrix of *entity* when it is provably current.
    def self.cached_3d?(entity : Entity) : Garnet::Math::Mat4?
      world = entity.world || return
      global = world.store?(Components::GlobalTransform3D) || return
      stores = Stores.of(world)
      offset = global.index(entity.handle.slot)
      return if offset < 0
      result = global.value_at(offset).matrix
      child_stamp = UInt64::MAX
      node = entity.as(Entity?)
      while current = node
        slot = current.handle.slot
        offset = global.index(slot)
        if offset < 0
          # Above the topmost 3D entity: only 2D frames remain, which must be unchanged.
          mask, changed, changed_3d = stores.scan(slot, child_stamp)
          return if changed || changed_3d
          node = current.parent
          next
        end
        cached = global.value_at(offset)
        return if cached.stamp > child_stamp
        return unless cached.parent_id == (current.parent.try { |node| Garnet::Graphics.cache_key(node) } || 0_u64)
        mask, changed, changed_3d = stores.scan(slot, cached.stamp)
        return if changed || changed_3d || mask != cached.mask
        child_stamp = cached.stamp
        node = current.parent
      end
      result
    end
  end

  # Installs only transform propagation (`GlobalTransform`, `GlobalTransform3D`)
  # in `PostUpdate` at `TRANSFORM_ORDER`. `Scene::Plugin` requires it.
  class TransformPlugin
    include Garnet::Plugin

    def build(world : World) : Nil
      world.schedule.add(:post_update, order: TRANSFORM_ORDER, name: "scene.transforms") do |w, _|
        Transforms.propagate(w)
      end
    end
  end

  # :nodoc:
  def self.compose_world_3d(entity : Entity) : Garnet::Math::Mat4
    result = Garnet::Math::Mat4.identity
    node = entity.as(Entity?)
    while current = node
      result = local_frame_3d(current) * result
      node = current.parent
    end
    result
  end

  # :nodoc:
  def self.local_frame_2d(entity : Entity) : Garnet::Math::Mat4?
    result = nil.as(Garnet::Math::Mat4?)
    {% for type in %w(Placement Pose Socket Affine Transform) %}
      if component = entity[Components::{{type.id}}]?
        value = component.matrix
        result = result ? result * value : value
      end
    {% end %}
    result
  end

  # :nodoc:
  FLIP_Y = Garnet::Math::Mat4.identity.scale(1_f32, -1_f32, 1_f32)

  # :nodoc:
  def self.local_frame_3d(entity : Entity) : Garnet::Math::Mat4
    spatial = entity[Components::Transform3D]?.try(&.matrix) || IDENTITY
    if pose = entity[Components::Pose3D]?
      spatial = pose.matrix * spatial
    end
    if planar = local_frame_2d(entity)
      spatial * (FLIP_Y * planar * FLIP_Y)
    else
      spatial
    end
  end
end
