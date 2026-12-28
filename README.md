# Garnet scene

`require "garnet-scene"` extracts the existing ECS entities into backend-neutral `Graphics::Drawing` snapshots. No renderer, window or vector dependency is required. Use `garnet-vector` when vector primitives are wanted. Extraction runs on the World owner thread. Call the backend on its renderer owner thread.

```crystal
require "garnet-scene"
require "garnet-vector"
alias C = Garnet::Graphics::Components
alias S = Garnet::Scene::Components

panel = Garnet::Entity.new
panel << S::Transform.new(x: 100_f32, y: 80_f32)
panel << C::Layer.new(opacity: 0.8_f32)
shape = Garnet::Entity.new
shape << C::Drawable.new(Garnet::Vector::Shape.new(
  Garnet::Vector::Path.circle(40, 40, 30), Garnet::Color::WHITE))
panel << shape

drawing = Garnet::Scene.new.extract(panel)
texture = renderer.render(drawing, Garnet::Graphics::RenderTarget.new(640, 480))
```

## Making a 2D game

Add `Garnet::Scene::Plugin` to a `World`. It animates sprites, propagates
transforms, runs camera systems and, in `PrepareRender`, extracts every world
root through each active camera and submits the drawing to the `RenderQueue`
resource at `RenderQueue::WORLD`. A renderer plugin presents the queue. The
`Screen` resource (updated by the host plugin) supplies the logical size.
With no camera, the world is drawn with an identity view, so world units are
logical screen pixels.

```crystal
require "garnet-scene"
alias S = Garnet::Scene::Components

world = Garnet::World.new
world.add_plugin(Garnet::Scene::Plugin.new)

frames = Garnet::Graphics::TextureRegion.new(sheet_texture).grid(32, 32)
run = Garnet::Scene::SpriteClip.new(frames[0, 6], fps: 12, events: {2 => "step", 5 => "step"})

hero = Garnet::Scene.animated_sprite(run, at: {64, 64}, anchor: {0.5, 1}, z: 1)
world.adopt(hero)
world.adopt(Garnet::Scene.tilemap(level_map))
world.adopt(Garnet::Scene.camera(zoom: 2, follow: hero, smoothing: 150.milliseconds,
  deadzone: {32, 16}, bounds: {0, 0, level_width, level_height}, shake: true))

world.schedule.add(:update, name: "hero.input") do |w, seconds|
  w.query(Garnet::Mut(S::Transform), Garnet::Mut(Garnet::Graphics::Components::Sprite), has: {Hero}) do |_, transform, sprite|
    transform.x += speed * seconds
    sprite.value = sprite.value.copy_with(flip_x: speed < 0)
  end
  w.events(Garnet::Scene::AnimationEvent) { |event| play_footstep if event.name == "step" }
end
world.run
```

The builders (`Scene.sprite`, `Scene.animated_sprite`, `Scene.group`,
`Scene.picture`, `Scene.tilemap`, `Scene.camera`, `Scene.camera_3d`) return
detached entities like the UI widget factories. Attach them with
`world.adopt(entity)`, `world.adopt(entity, parent)` or `parent << entity`.
Positions are `at: {x, y}`; numbers of any type are accepted.

Plugin systems, all named for `schedule.enable`/`disable`:

| System | Phase | Order |
| --- | --- | --- |
| `scene.sprite_animation` | `PostUpdate` | `ANIMATION_ORDER` (-1100) |
| `scene.transforms` | `PostUpdate` | `TRANSFORM_ORDER` (-1000) |
| `scene.camera_follow` | `PostUpdate` | `CAMERA_FOLLOW_ORDER` (-900) |
| `scene.camera_bounds` | `PostUpdate` | `CAMERA_BOUNDS_ORDER` (-800) |
| `scene.camera_shake` | `PostUpdate` | `CAMERA_SHAKE_ORDER` (-700) |
| `scene.camera_shake3d` | `PostUpdate` | `CAMERA_SHAKE_ORDER` (-700) |
| `scene.extract` | `PrepareRender` | `EXTRACT_ORDER` (0) |

Gameplay that reads `GlobalTransform` should run in `PostUpdate` after
`TRANSFORM_ORDER`. Mark roots drawn elsewhere (such as a UI tree) with
`Components::ScreenSpace` so cameras skip them, and 3D roots with
`Components::Scene3DRoot` (see [3D cameras on screen](#3d-cameras-on-screen)).
`Scene::TransformPlugin` installs only transform propagation.

**Time scale.** `World#time_scale` (from `garnet-ecs`) slows, freezes or
hit-stops the world. Sprite animation, camera follow and the other
`PostUpdate`/`Update` systems receive the scaled delta, and so do the 3D
particle (`garnet.particles3d.update`) and foliage wind
(`garnet.foliage3d.sync`) updates, though they run in `PrepareRender`. Both
camera shake systems run on unscaled time, so a camera keeps shaking through
a hit-stop. Extraction and rendering never depend on the delta.

### Coordinate conventions

2D is X-right, **Y-down**, with the origin at the top-left of the screen when
no camera is used; positive angles rotate clockwise on screen. 3D is
right-handed and **Y-up**; cameras look down their local -Z. When 2D
components (`Transform`, `Placement`, ...) sit inside a 3D hierarchy they are
flipped (`flip * local_2d * flip` with `flip = scale(1, -1, 1)`), so authored
2D content keeps reading top-down on its plane.

### Transforms

An entity's 2D local frame is `Placement * Pose * Socket * Affine * Transform`
and its 3D local frame is `Pose3D * Transform3D` (followed by the flipped 2D
frame). The transform system maintains `Components::GlobalTransform`
(every entity) and `Components::GlobalTransform3D` (entities with 3D
components and their descendants). Each pass walks the hierarchy but only
recomputes entities whose local components changed (by revision), were added
or removed, or were reparented, plus their descendants; a pass with no world
changes returns immediately. Call `Scene::Transforms.propagate(world)` when
driving a world without the plugin.

`scene.world_transform(entity)`, `scene.world_position(entity)`,
`scene.world_transform_3d(entity)` and `scene.world_position_3d(entity)`
return the cached matrix when it is provably current (no local frame on the
ancestor chain changed since its pass), and compose the hierarchy otherwise.
`GlobalTransform` offers `x`, `y`, `position` (a tuple), `translation` (a
`Vec2`) and `angle`; `GlobalTransform3D#position` returns a `Vec3`.

`Transform` also works with `Garnet::Math::Vec2`: `Transform.new(position,
angle, scale)`, `#position`, `#scale`, `#with_position`, `#translated` and
`#look_at(target)`, which turns the local +X axis toward *target*.

`Transform`, `Placement`, `Z`, `Sprite`, `Camera3D.perspective`/`orthographic`
and `Transform3D` accept any `Number`. `Transform.new(x: 1, y: 2, scale: 3)`
sets a uniform scale.

### Cameras

`Components::Camera2D.new(zoom:, rotation:, viewport:, clear_color:, active:,
priority:, layer:, pixel_aligned:)` makes an entity a camera centred on its
world position. `viewport` is `{x, y, width, height}` in fractions of the
screen; two cameras with half-screen viewports give split screen (each is
clipped to its rectangle and its `clear_color` fills it). Cameras draw in
ascending `priority`. A camera without a viewport sets the frame clear color.

- `CameraFollow.new(target, smoothing, deadzone_width, deadzone_height,
  offset_x, offset_y, lookahead)` moves the camera's `Transform` toward the
  target's world position. `smoothing` is an exponential time constant
  (`Time::Span`, zero snaps; the first frame always snaps), the deadzone is a
  box the target can move in freely, and `lookahead` leads the target by its
  velocity times that span.
- `CameraBounds.new(min_x, min_y, max_x, max_y)` keeps the visible area inside
  a world rectangle, centring when the rectangle is smaller than the view.
- `CameraShake.new(recovery: 1.second, max_offset_x:, max_offset_y:,
  max_angle:, frequency:, seed:)` is trauma based:
  `camera.mut(CameraShake).add_trauma(0.5)`. Trauma decays linearly over
  `recovery`; the displacement is trauma squared times the maxima, applied
  only when rendering.

`scene.camera_view(camera, screen)`, `scene.screen_to_world(camera, screen,
x, y)` and `scene.world_to_screen(...)` convert between spaces, for example
for mouse picking.

#### Fitting and anchoring

`Camera2D.new(fit: {x, y, width, height})` frames a world rectangle in the
viewport each frame, deriving zoom and centre (the entity position and `zoom`
are then ignored; shake still applies). `fit_mode: :contain` (default) shows
all of it, `:cover` fills the viewport and crops. `align: {ax, ay}` places
the rectangle in spare space or picks the visible part (`{0.5, 0.5}`
centres, `{0.5, 0}` keeps its top edge at the viewport's top). With
`pixel_aligned`, a fitted zoom of at least 1 is floored to an integer.

`inset: {left, top, right, bottom}` (logical units) shrinks the viewport, for
example to keep the field below a HUD bar:

```crystal
world.spawn(Camera2D.new(inset: {0, 102, 0, 0}, fit: {-18, 0, 676, 418}, align: {0.5, 0}))
```

`Components::ViewportAnchor.new(node)` replaces the fractional viewport with
a node's rectangle on screen (insets still apply). The rectangle comes from
a reader in the node's world's `Scene::ScreenRects` resource, registered with
`Scene.screen_rects(world).register(Type) { |component| {x, y, w, h} or nil }`,
or from the node's `Components::ScreenRect`. Each world keeps its own
readers. `UI::Plugin` registers `UI::Bounds` in its world, so a UI node's laid-out rectangle works
directly. The camera draws nothing until the rectangle is known.
`scene.screen_rect(node)` returns it.

```crystal
stage << UI::Bounds.new # with UI::Plugin installed
camera << Garnet::Scene::Components::ViewportAnchor.new(stage)
```

#### 3D cameras on screen

Mark each 3D world root with `Components::Scene3DRoot.new(layers = 1)`:
2D cameras skip it (as they skip `ScreenSpace` roots and `Camera3D` roots).
Add `Components::ScreenCamera3D` to a `Camera3D` entity and `Scene::Plugin`
renders it to the screen alongside the 2D cameras:

```crystal
level = world.spawn(S::Scene3DRoot.new, S::Environment3D.new(environment))
camera = world.spawn(S::Camera3D.perspective(0.8), S::Transform3D.look_at(eye, target),
  S::ScreenCamera3D.new(clear_color: sky), parent: level)
```

`ScreenCamera3D.new(root:, layers:, viewport:, inset:, clear_color:,
active:, priority:, layer:, target:)` renders *root* when given, otherwise
every visible `Scene3DRoot` whose layers intersect its *layers* (each as its
own depth-tested pass, in root order). Viewport, inset, `ViewportAnchor`,
priority, activity and `RenderQueue` layer work as for `Camera2D`; at equal
priority 3D cameras draw before 2D cameras (including the implicit identity
camera used when there is no `Camera2D`), so 2D sprites overlay the 3D view.
The scene renders at the viewport's framebuffer pixel size unless *target*
fixes a resolution. *clear_color* fills the viewport behind the first pass
(and sets the frame clear color for a full-screen camera). Shadow cameras
and other `Camera3D`s without `ScreenCamera3D` are not drawn.

`CameraShake3D` shakes a `Camera3D` the way `CameraShake` shakes a 2D
camera, with Perlin noise per axis:

```crystal
camera << S::CameraShake3D.new(recovery: 1.second,
  translation: Vec3.new(0.25, 0.25, 0),     # max right/up/back offset, world units
  rotation: Vec3.new(0.02, 0.02, 0.04),     # max pitch/yaw/roll, radians
  frequency: 15, exponent: 2, seed: 7)
camera.mut(S::CameraShake3D).add_trauma(0.5)
camera.mut(S::CameraShake3D).add_shake(0.8, recovery: 300.milliseconds, axes: Vec3.new(1, 1, 0.2))
```

Trauma decays linearly over `recovery`, and the shake amount is trauma raised
to `exponent`. `add_shake` stacks another shake with its own trauma, decay,
amplitudes and frequency (defaulting to the base layer's; `axes` scales them
per axis); stacked offsets add up, and each shake is dropped when its trauma
runs out. The same seed and the same calls give the same motion. The offset
is applied in camera space when rendering and picking
(`scene.camera_world_3d(camera)`, used by `view_projection_3d`,
`world_to_screen_3d` and `screen_to_ray`) and never written to the camera's
`Transform3D`. Shadow cameras don't shake. `Scene.camera_3d(..., shake: true)`
adds one with the defaults.

`scene.world_to_screen_3d(camera, point)` projects a world point to logical
screen coordinates through the camera's on-screen viewport (`nil` behind the
camera), for speech bubbles, health bars or hit sparks.
`scene.screen_to_ray(camera, x, y)` returns a `Graphics::ViewportRay` for
picking, and `scene.view_projection_3d(camera)` the matrix both use. They
read the camera's World `Screen` resource unless a `Screen` is passed.

To draw a 3D root yourself, `scene.draw_3d(canvas, root, camera, target, rect)`
records it with the camera's `PostProcess3D` stack (skybox, depth-of-field,
bloom, tone map, ColorLUT, vignette, FXAA). Pass
`debug_view: Graphics::DebugView3D::Normals` (or `Wireframe`, `Albedo`,
`Depth`, `Overdraw`, `ShadowCascades`) to show a debug view instead: the
frame carries the view and the post stack is skipped, so the raw debug image
renders straight into *target*.

Attach `Components::SkyMaterial3D.new("sky")` to draw a shared
`MaterialLibrary2D` pass behind the first visible 3D root, before camera
effects. A Sky Direction graph receives the camera's world-space rays,
including camera shake, field of view and viewport aspect. Translation
has no effect. Orthographic rays stay parallel. The camera skybox supplies
the source image and tint, with a white texture as the default. Disabling
the component or removing the material restores the original background.
Debug views bypass the sky.

Attach `Components::PostProcessRef3D.new("film")` to a 3D camera to run
the world's `MaterialLibrary2D["film"]` pass after FXAA. This also works
without a native lens stack. Screen cameras and `Plugin#extract_camera`
filter their visible roots as one image. Other cameras and screen-space UI
are unaffected. Set `enabled: false` to bypass the pass without losing the
reference. Missing materials and debug views bypass it automatically.
Raw `extract_3d` and `render_to_texture` still return the unfiltered view.

To show a 3D view inside UI geometry instead (where UI panels must draw
behind and in front of it), keep using a `View3D` node in the UI tree.

`CascadedShadow3D.max_distance` limits the fitted shadow frusta independently
of the main camera's far plane. The shadow pass keeps objects intersecting
any slice, including close casters outside a narrow camera's last slice.
Projected model size still uses the viewing camera.

### Sprites, sheets and animation

`Graphics::Components::Sprite.new(region, width, height, anchor_x, anchor_y,
tint, flip_x: false, flip_y: false)` mirrors the image inside its rectangle
with `flip_x`/`flip_y`. `sprite.with_region(region)` swaps the image and
keeps the rest.

A sprite can use a shared shader without changing its atlas or animation.
Register a compiled `Graphics::CanvasShaderPass` in the world's library.
Use `MaterialRef2D` on a sprite to affect only its draw. For a whole
subtree, put `PostProcessRef2D` on its root.

```crystal
library = world.resource(Garnet::Scene::MaterialLibrary2D) { Garnet::Scene::MaterialLibrary2D.new }
library["glow"] = Garnet::Scene::Material2D.new(glow_pass, blend: :additive)
hero << Garnet::Scene::Components::MaterialRef2D.new("glow")
group << Garnet::Scene::Components::PostProcessRef2D.new("glow")
```

Sprite tint multiplies material tint. Post-processing uses just the pass
after any existing effects, before masking and opacity. Replacing or deleting
the entry takes effect on the next extraction. Missing materials preserve
the original drawing. For animated shaders, use `library.animate(id)`
with a block taking elapsed seconds and returning a `Material2D`. The
scene plugin advances this clock with scaled simulation time. A material
is sampled once per time across all draws and cameras. Without the plugin,
call `library.advance(seconds)` once per simulation step.

`Graphics::TextureRegion#grid(frame_width, frame_height, columns:, rows:,
margin:, spacing:, count:)` slices a sheet (or an atlas region) into frames in
row-major order. `SpriteAtlas#frames("run_")` returns the named regions with
a prefix in natural order.

`Scene::SpriteClip.new(frames, fps: 12)` or `SpriteClip.new(frames,
durations: [...])` describes a clip with `mode: :loop | :once | :ping_pong`
and optional `events: {frame => "name"}` markers.
`Components::SpriteAnimation.new(clip, speed: 1)` plays it on the entity's
sprite; control it with `entity.mut(SpriteAnimation).play(other_clip)`,
`.pause`, `.resume` and `.restart`. The system emits
`Scene::AnimationEvent(entity, clip, name, frame)` when playback enters a
marked frame and `Scene::AnimationFinished(entity, clip)` when a `once` clip
ends; read them with `world.events`.

### Tile maps

`Components::TileMap.new(map, sampler)` draws a `Graphics::TileMap` with tile
(0, 0) at the entity origin. When the extraction knows its visible output
rectangle (camera extraction, or `scene.extract(root, camera)`), only visible
columns and rows are drawn, and the drawing for a visible range is cached
until the range changes.

### Custom drawables

Extraction runs through a registry of drawable extractors. The built-in
components (`Picture`, `View3D`, `Drawable`, `MeshDrawable`, `Sprite`,
`Surface`, `Pattern`, `TileMap`, orders 0–700) use the same mechanism, so
games and other shards can add their own. Each `Scene` owns its registry
(there is no process-wide one), so register on the scene that extracts the
world, such as `Scene::Plugin#scene`:

```crystal
plugin.scene.register_drawable(Healthbar, order: 800) do |entity, bar, transform, output|
  output << Garnet::Graphics::PrimitiveOp.new(bar.primitive, transform)
end
```

The block receives the entity, its component, its output transform (view
included) and a `Scene::DrawContext`. Append operations with `<<`; use
`output.visible_bounds` to cull, and `output.capture(viewport_entity)` or
`output.extract_3d(...)` for nested content with dependency-cycle checks.
Closing the returned `DrawableExtractor` unregisters it.
`scene.register_drawable_3d` does the same for 3D extraction (`MeshDrawable3D`, `Drawables3D`, `Plane2D`
and `Sprite` are built in); its `DrawContext3D#<<` culls `Draw3D`s against the
view.

To draw a component in every scene that extracts a world (for example the
game's scene plus an editor preview or minimap scene), register once on the
world's `Scene::Drawables` resource instead:

```crystal
Garnet::Scene.drawables(world).register(Healthbar, order: 800) do |entity, bar, transform, output|
  output << Garnet::Graphics::PrimitiveOp.new(bar.primitive, transform)
end
```

`register_3d` is the 3D counterpart. Each world keeps its own registrations.
When a scene and its world both register the same component type, the
scene's registration wins in that scene's passes (other scenes keep using the
world's); closing it restores the world's. Built-in drawables always run.
Extractors from both run in ascending order, the scene's first on a tie.

### Extraction cost

Extraction writes operations straight into the parent's list (a nested
drawing is only allocated for effects, layers, masks, clips, blends and
viewports), skips lookups for component types no entity in the world has,
reuses each sprite's primitive, sorts children only when one has a `Z`, and
skips per-node validation for World entities (the World already guarantees a
tree). With the plugin, extraction reads `GlobalTransform` instead of
recomposing frames.

## Components and composition

`Scene::Components::Transform` supplies translation, rotation in radians and scale. Drawable extent/anchor belongs to `Graphics::Components::Sprite`, never inherited placement. `MeshDrawable` consumes existing meshes/materials; `Drawable` consumes any immutable `Graphics::Primitive`. Children inherit all ancestor transforms. Descending `Scene::Components::Z` and insertion-order ties preserve existing drawing order.

`Graphics::Components::Picture.new(drawing)` instances an existing immutable `Graphics::Drawing` under the entity's normal transform and composition. This works for code-recorded drawings and loaded SVG documents alike. Extraction emits a neutral `PictureOp`; the picture retains its internal groups, masks, patterns and ordering without requiring a separate scene hierarchy.

`Scene::Components::Placement.new(x, y)` supplies a generated positioning offset
before the authored `Transform`: `T(placement) * affine_frame * visual_transform`.
`Scene::Components::Affine.new(matrix)` supplies an optional finite 2D affine
frame for generated positioning such as skeletal sockets, retaining shear and
reflections. Its default is identity. Layout can
therefore update placement without overwriting game-authored animation.
`Scene::Components::Visibility.new(false)` suppresses an entity's entire rendered
subtree. These components have no UI dependency.

`Clip(primitive)` restricts the entity and all descendants to geometric coverage, ignoring the primitive's color, texture and alpha. Clips can nest with masks and layers. `Layer(opacity:)` applies opacity after composing the entity and its descendants. `Mask(source, mode: :alpha | :luminance, inverted: false)` identifies a **live direct child** as an input subtree. The child uses the parent's coordinate system and is excluded from ordinary color drawing. The source may contain meshes, images, vectors, and nested groups. Missing/dead/detached sources raise explicitly; no automatic reparenting occurs. Hierarchy cycles, duplicate parents within an extracted hierarchy, and composition dependency cycles raise.

`Viewport(width, height)` rasterizes a subtree in local coordinates and displays the result as an extent-sized quad when encountered in normal traversal. Its entity placement applies once to that quad. `scene.render_to_texture(renderer, viewport_entity)` explicitly captures just its local contents into a retained texture version. `Surface(source_viewport, mesh)` samples a viewport's current extracted contents on an arbitrary mesh. Keep a source viewport outside the displayed root if it should only be an input. Each extraction observes current entity components; previously extracted drawings and rendered textures remain unchanged. Viewports currently rerender per use and do not implement incremental caching.

For a screenshot from any 2D entity, call `scene.capture(renderer, entity, target)`.
The target sets the pixel dimensions. Omit it when the entity has a `Viewport`.
Both `capture` and `render_to_texture` ignore the 2D root's placement and use
its local origin. For a 3D subtree use `scene.capture(renderer, entity, camera, target)`
or the corresponding `render_to_texture` overload. The 3D camera and subtree
use their world transforms.

`capture` waits for GPU readback and returns a top-down RGBA8 image.
`image.bytes` returns the byte slice. For GPU-only composition, reference the
source viewport from a `Surface` in another scene or keep the texture returned
by `render_to_texture`. Without ECS, render a `Graphics::Drawing` or
`Graphics::Frame3D` directly and call `renderer.readback(texture)` as needed.

`Pattern(source_viewport, primitive, mapping = nil)` paints a primitive with the source viewport's current contents. It adds its own drawable operation, as `Surface` does. Consumer placement, clips, masks and group opacity apply normally. The source uses its local viewport coordinates, independently of the source entity's placement in another scene. Missing/dead sources and dependency cycles through patterns, surfaces or nested viewports raise explicitly.

```crystal
tile = Garnet::Entity.new
tile << C::Viewport.new(16, 16)
tile << C::Drawable.new(Garnet::Vector::Shape.new(
  Garnet::Vector::Path.circle(8, 8, 5), Garnet::Color::WHITE))
panel << C::Pattern.new(tile, Garnet::Vector::Shape.new(
  Garnet::Vector::Path.rect(0, 0, 200, 80), Garnet::Color::WHITE),
  Garnet::Graphics::PatternMapping.new(32, 32))
```

Modify the tile's ordinary components or children and extract again to update the pattern. Each extraction seals its source contents into a neutral `PatternOp`; earlier drawings and GPU outputs retain their versions. Mapping controls tile size/addressing/filtering independently of viewport resolution. Omitted mapping uses viewport dimensions. Sources can mix vector and raster content and nested patterns. The source stays an ordinary entity subtree: a source also attached under the displayed root is drawn there normally. Tiles currently rerender per use; resolution is explicit and no incremental tile cache is implemented.

Ordinary containers do not create offscreen passes. Masked/translucent groups and explicit viewports do. Initial layers use full-target intermediate textures; tight bounds, pooling, generic filters, arbitrary blend modes, and input routing through viewports remain later work. `extract(root, transform, bounds: {x, y, w, h})` accepts an explicit view transform and an optional visible output rectangle, and `extract_all(roots, transform)` extracts several roots into one drawing. The existing card system supplies a centered view; standalone drawings use top-left pixel coordinates.

This replaces `garnet-renderer-gl-scene` and its GL-namespaced components. The card example now uses `Sprite` for size/anchor and `Transform` for placement. ECS storage, update scheduling, and custom components remain the existing system; this change does not introduce a second scene hierarchy.

`Graphics::Components::Effects.new(chain)` applies an immutable graphics `EffectChain` to the combined subtree. `Graphics::Components::Blend.new(:multiply)` blends that subtree with preceding siblings. Extraction applies effects first, then layer opacity/mask and clip, then blending. The ordinary scene nesting controls isolation; the same behavior is available without ECS through graphics recorder operations. Blur widths are output pixels, independent of entity scale.

For World entities, `scene.world_transform(entity)` accumulates the live
hierarchy. `scene.reparent_keep_world(entity, parent)` preserves the accumulated
affine transform and the entity's authored placement and visual transform.
A singular destination is rejected before changing the hierarchy.
`Scene::Camera` provides an explicit orthographic view with viewport origin,
rotation and zoom. Set `pixel_aligned: true` with an integer zoom and zero
rotation to snap translation to output pixels.

## 2D and 3D in one World

`Scene#extract` produces a 2D drawing, optionally through `Scene::Camera`
for pixel-space pan, zoom and rotation (`Components::Camera2D` entities do the
same through `Scene::Plugin`). `Scene#extract_3d(root, camera,
target)` produces a depth-tested frame from the same World. Put
`Components::Camera3D.orthographic(height)` or
`Components::Camera3D.perspective(fov_y)` on the camera entity and place
it with `Transform3D`. The orthographic view preserves apparent size.
Both projections can show meshes and planes.

```crystal
alias S = Garnet::Scene::Components
alias G = Garnet::Graphics
alias M = Garnet::Math

world = Garnet::World.new
root = world.create
camera = world.create(root)
camera << S::Camera3D.orthographic(10)
camera << S::Transform3D.new(0, 0, 8)

actor = world.create(root)
actor << G::Components::Sprite.new(sprite_region, width: 1_f32, height: 2_f32)
actor << S::Billboard3D.new(upright: true)

model = world.create(root)
model << S::Drawables3D.new(model_pose.draws)

scene = Garnet::Scene.new
frame = scene.extract_3d(root, camera, G::RenderTarget.new(800, 600))
texture = renderer.render(frame)
```

`Transform3D` stores `position`, `rotation` (a `Quaternion`) and `scale`,
with readable getters (`x`, `y`, `z`, `forward`, `right`, `up`) and a derived
`matrix`. Construct it with `Transform3D.new(x, y, z, rotation:, scale:)`,
`Transform3D.new(position:, rotation:, scale:)` or from a matrix (the exact
matrix, including shear, is kept until a field is replaced). Change it with
`entity.mut(Transform3D).position = ...` or `copy_with`.
`Transform3D.look_at(eye, target, up)` and `transform.look_at(target)` aim
-Z at a point; `Scene.camera_3d(Camera3D.perspective(1.0), eye:, target:)`
builds a camera entity.

A 3D node inherits the parent frame, then applies `Transform3D` and its
ordinary 2D placement, affine and transform. The latter retain X-right,
Y-down authored coordinates on the plane, which maps into the Y-up world.
A sprite keeps its existing size, anchor, tint and atlas UV mapping. Rotate
its entity to place the plane or attach `Billboard3D` to face the selected
camera. `reparent_keep_world_3d` preserves the composed frame when both the
new parent and the 2D placement are invertible.

Use `Plane2D.new(target, world_width, world_height)` on a node to capture
its 2D drawing and descendants, including UI, vector effects and clipped
groups. The target describes pixel resolution and the two floats describe
world extent. Its 3D descendants continue through the normal 3D traversal.
Nested 2D content inside the capture shares its canvas. Set a cutout
`Material3D` for a captured sprite that should write depth.

Put `View3D.new(source, camera, target)` on a 2D node to display a world
view inside HUD or UI geometry. Both embedding directions resolve the
current snapshot on the GPU. Extraction rejects dependency cycles.
Add `Light3D` components for world lights, `Environment3D` for ambient and
fog, and `ShadowView3D` on the 3D root with a second orthographic camera
for directional shadows. `PointShadow3D` supplies an alternative shadow view
from a point-light entity. Attach `Components::Shadows3D` with up to four
`ShadowCaster3D` bindings for independent lights. The indices refer to the
frame's light order, with environment lights followed by scene lights.
`Highlight3D` marks geometry for the root's optional `Outline3D`.

## Streaming 3D worlds

The world-building plugins do their heavy work on the World's `Jobs` pool,
so a scene adopted mid-game (see `SceneData::SceneManager#load_async`)
doesn't stall a frame:

- `Model3DLoaderPlugin` shares one worker load per model across all live
  users. Entities get their `Drawables3D` on the frame the load finishes.
  A frame with no remaining references releases the cached mesh and its
  LODs, including pending and missing entries. Revisiting reloads the model.
- `Terrain3DPlugin` builds terrain meshes and decodes or synthesizes
  splatmaps on a worker (`Terrain3DPlugin.prepare`). Heights come from the
  `Terrain3D` component, so `TerrainSampler` answers at once. For streamed
  tiles use `entity << terrain.copy_with(mesh_step: 4)` to render every
  fourth sample in the interior. The default step is one. Sampling,
  collisions and splat coordinates keep their original resolution. Adjacent
  tiles sharing the same edge samples match even at different steps. The
  previous mesh remains visible while its replacement builds.
  `TerrainSampler#settling?` is true while meshes are being prepared.
- `Foliage3DPlugin` scatters each field on a worker
  (`Foliage3DPlugin.scatter`) once the terrains have settled.

Workers can't touch the World, so these jobs work from snapshots.
`TerrainSampler#snapshot` and `CollisionWorld3D#snapshot` capture terrains
and solid collider footprints as plain data (`TerrainSnapshot`,
`CollisionSnapshot` of `Footprint3D`s)
that answer the same height, normal, splat and overlap queries. Sampling a
snapshot also avoids a World query for every sample.

Without worker threads (no `-Dpreview_mt`), every job runs inline, so the
results are the same, and they still come at once.

## Collision

`CollisionWorld3D` answers the movement queries of
`CharacterController3DPlugin`, `CameraFollow3DPlugin` and the
`garnet-behaviors` agents: `move`, `blocked?`, `resolve_xz`,
`sample_ground_y` and `snapshot`. Ground comes from `TerrainSampler` and
`WalkSurface3D`. Solid obstacles come from the World's `Obstacles3D`
resource, which a collision engine installs: `garnet-physics3d-scene`
answers from its physics colliders.

By default queries are planar. A mover is a vertical column, and any
collider it overlaps blocks it, whatever its height. Set `step_clearance`
(for example 0.3) to make movement height-aware; this needs colliders whose
heights match their props. `CollisionWorld3D#move`, which
`CharacterController3DPlugin` uses, then moves an upright capsule of the
controller's `radius` and `height` through `Obstacles3D#move`
(garnet-physics3d-scene runs Rapier's kinematic character controller): it
slides along walls, climbs slopes, steps onto colliders up to the clearance
high and stands on them, and walks under colliders above its head. It stands
on the higher of the collider below it and `sample_ground_y`. The column
queries take the clearance too: only colliders rising above the mover's feet
plus the clearance block.

Without an `Obstacles3D` resource nothing blocks movers; ground snapping
still works. The former `Components::Collider3D` and `Collision3DPlugin`
were removed: use `Garnet::Physics3D::Scene::Collider`, whose scene data
(`garnet.collider3d` version 2) loads version 1 documents unchanged.

## Shared materials

`MaterialLibrary3D` is a World resource holding `Graphics::Material3D`
values by ID. `Components::MaterialRef3D` draws an entity's meshes
(`MeshDrawable3D`, `Drawables3D`) with materials from it:
- `MaterialRef3D.new("props.wood")` applies one material to every draw;
- `MaterialRef3D.new(slots: ["props.wood", "", "props.brass"])` names one
  per draw in order, where an empty slot keeps the draw's own material;
- `slots` and the shared `material` can be combined: draws past the end or
  with an empty slot use `material`.

Extraction looks materials up every frame, so changing one in the library
(`library["props.wood"] = material`) restyles every entity that uses it on
the next frame. A shared material without a texture keeps each draw's own
texture, sampler, UV set and physical maps (`MaterialLibrary3D.merge`), so
one material can dress differently textured meshes. A shared material with
no custom shaders keeps both of the draw's shader stages and their parameters.
If the shared material defines either stage, it supplies the whole shader pair
and parameter block. An omitted lightmap inherits the draw's lightmap.
`SceneData` fills the library from material assets.

A terrain graph can end its parameter block with `float4 mgTerrainState`.
On meshes prepared by `Terrain3DPlugin`, the scene supplies the tile scale,
cliff slope threshold, water level and flags in that order. Flag 1 means
the linear splat texture is bound to the occlusion sampler (slot 5), and
flag 2 enables the water level. Painted splats work without an atlas.
The binding tracks the prepared mesh while its replacement is loading.
Ordinary graphs keep all five texture slots.

For `ParticleEmitter3D`, a graph with a trailing `float4 mgParticleState`
receives normalized age, seed, intensity and the emitter kind plus one.
The zero block is reserved for previews. Emitter and instance tints
multiply. Each particle gets its own parameter copy while the graph
retains its textures, blend mode and depth settings.

On a `Decal3D`, `MaterialRef3D` uses slot zero. A shared PBR material
supplies its texture and physical maps where present and multiplies the
decal tint. The projector still controls transform, opacity, angle and
edge fades, scene depth sampling and blending. Missing assets and
incompatible programs leave the original decal intact.

A custom fragment shader opts into projection by ending its parameter
block with an aligned `float4 mgDecalProjector[7]`. The scene copies the
stock `ProjectedDecalParameters` bytes into that field for each draw,
leaving shared parameters unchanged. The first four vectors hold the
inverse transform columns. The next two hold forward with opacity and
right with angle cutoff. The last holds angle, depth and edge fades and
the packed ORM flag. The shader must reconstruct the receiver from scene
depth and clip to the box. Custom vertex programs are unsupported.

Custom vertex shaders can move geometry beyond its original bounds. Scene
extraction keeps these draws through frustum, BVH and software Hi-Z tests,
including captured planes. A displaced mesh cannot serve as an automatic
`Occluder3D` because the CPU cannot predict its silhouette. Supply an explicit
`Occluder3D.new(proxy_mesh)` only when the proxy remains covered throughout
the deformation. Authored visibility ranges and LOD policies still apply.

## Baked lightmaps

`Components::Lightmapped3D` lights an entity's meshes with baked lightmaps
(`Graphics::Lightmap3D`) instead of ambient and probe light, whatever
material they draw with, shared materials included. Give it one lightmap
for every draw, or `slots` with one per draw in order. Bake with
`Graphics::LightmapBaker.bake_instances` and draw the meshes the bake
returns, which carry lightmap UVs in set 1 (generated where the source mesh
had none; see the graphics README):

```crystal
bake = Graphics::LightmapBaker.bake_instances(instances, lights, settings)
entity << Components::MeshDrawable3D.new(bake.meshes[0], material)
entity << Components::Lightmapped3D.new(bake.lightmap(0))
```

## LOD, Occlusion, Floating Origin & 2D Lighting

- **3D LOD & distant-object crushing (`lod3d.cr`)**: `Components::LODGroup3D` (including `LODGroup3D.auto`) and multi-draw `Components::Drawables3D.with_lods` / `Drawables3D.auto_lod` select discrete QEM detail tiers by projected screen-height fraction with per-entity hysteresis, distant mipmap LOD bias, small-object screen-size culling (`cull_fraction`), and coarse shadow-caster LODs (`shadow_lod_bias`, `shadow_cull_fraction`). Attach `Components::LODSettings3D` (`.ultra`, `.high`, `.medium`, `.low`) to a 3D root for global quality scaling. `Model3DLoaderPlugin` uses pre-cooked `LODLoader` tiers when available and automatically builds QEM LOD chains on the background `Jobs` pool for high-poly models. `Components::VisibilityRange3D` skips extraction outside `[min_distance, max_distance]`.
- **Hi-Z Occlusion Culling (`lod3d.cr`)**: Attach `Components::OcclusionCulling3D` to a 3D root and `Components::Occluder3D` to large occluders to rasterize a conservative Hi-Z depth pyramid (`Graphics::OcclusionCuller3D`) and reject hidden draws.
- **SSR, TAA & Upscaling (`lod3d.cr`)**: Attach `Components::SSR3D`, `Components::TAA3D`, or `Components::Upscaler3D` to a 3D root to forward settings directly onto the extracted `Graphics::Frame3D`.
- **Large-World Floating Origin (`floating_origin.cr`)**: Install `Scene::FloatingOriginPlugin`, tag the focal entity with `Components::OriginAnchor3D`, and store 64-bit world coordinates in `Components::WorldPos3D` so `Transform3D` stays camera-relative in `Float32` precision with automatic `OriginShifted3D` events.
- **2D Dynamic Lighting (`lighting2d.cr`)**: Attach `Components::Lighting2D` on a 2D root plus `Components::Light2D` / `Components::Occluder2D` on entities, then call `scene.extract_lighting_2d(root)` to produce a world-space `Graphics::Lighting2D` solver.

### Authored sprite poses

`Flipbook3D` accepts a normalized pivot measured from the top left of the
displayed cell. The default `pivot_x: 0.5_f32, pivot_y: 1_f32` anchors the
feet. For timeline playback set `playing: false` and supply the desired
`frame`, `row` and `flip_x`. The flipbook plugin refreshes geometry after
external pose changes, retaining it across unchanged frames.

For irregular sheets set Flipbook3D's normalized crop_x, crop_y, crop_width
and crop_height. Positive crop dimensions select a packed rectangle. A zero
dimension restores grid playback. Mirroring stays inside the selected region.

Use `scene.drawable_transform_3d(entity, camera)` for sprite sockets and
other points on a billboard. This applies the same facing and inherited
scale as rendering. With no camera it returns the ordinary world transform.
