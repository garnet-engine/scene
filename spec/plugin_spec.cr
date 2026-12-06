require "spec"
require "../src/garnet-scene"

private alias PS = Garnet::Scene::Components
private alias PC = Garnet::Graphics::Components
private alias PG = Garnet::Graphics

private def region
  PG::TextureRegion.new(PG::Drawing.white)
end

private def plugin_world(width = 200, height = 100)
  world = Garnet::World.new
  world.add_plugin(Garnet::Scene::Plugin.new)
  world.resource(Garnet::Scene::Screen).resize(width, height)
  world
end

private def first_origin(drawing : PG::Drawing) : Tuple(Float32, Float32)
  drawing[0].as(PG::PrimitiveOp).transform.transform(0_f32, 0_f32)
end

describe Garnet::Scene::Plugin do
  it "renders world roots with an identity view when there is no camera" do
    world = plugin_world
    sprite = Garnet::Scene.sprite(region, at: {10, 20}, width: 4, height: 4)
    world.adopt(sprite)
    world.frame(0.016_f32)
    queue = world.resource(Garnet::Scene::RenderQueue)
    entries = queue.entries
    entries.size.should eq(1)
    entries[0].layer.should eq(Garnet::Scene::RenderQueue::WORLD)
    first_origin(entries[0].drawing).should eq({10_f32, 20_f32})
    world.schedule.systems.compact_map(&.name).should contain("scene.extract")
  end

  it "skips ScreenSpace roots and renders through an active Camera2D" do
    world = plugin_world
    world.adopt(Garnet::Scene.sprite(region, at: {50, 50}))
    hud = Garnet::Scene.sprite(region, at: {0, 0})
    hud << PS::ScreenSpace.new
    world.adopt(hud)
    world.adopt(Garnet::Scene.camera(at: {50, 50}, zoom: 2, clear_color: Garnet::Color::BLACK))
    world.frame(0.016_f32)
    queue = world.resource(Garnet::Scene::RenderQueue)
    drawing = queue.entries[0].drawing
    drawing.size.should eq(1)
    first_origin(drawing).should eq({100_f32, 50_f32}) # centred
    queue.clear_color.should eq(Garnet::Color::BLACK)
  end

  it "supports split screen with viewport rectangles and priorities" do
    world = plugin_world(200, 100)
    world.adopt(Garnet::Scene.sprite(region, at: {0, 0}))
    world.adopt(Garnet::Scene.camera(viewport: {0.5, 0, 0.5, 1}, priority: 1))
    world.adopt(Garnet::Scene.camera(viewport: {0, 0, 0.5, 1}, priority: 0, clear_color: Garnet::Color::WHITE))
    world.frame(0.016_f32)
    entries = world.resource(Garnet::Scene::RenderQueue).entries
    entries.size.should eq(2)
    left = entries[0].drawing
    left[0].should be_a(PG::PrimitiveOp) # viewport fill
    clip = left[1].as(PG::RectangleClipOp)
    clip.rectangle.width.should eq(100_f32)
    first_origin(clip.content).should eq({50_f32, 50_f32})
    right = entries[1].drawing[0].as(PG::RectangleClipOp)
    right.transform[0, 3].should eq(100_f32)
    first_origin(right.content).should eq({150_f32, 50_f32})
  end

  it "follows a target with deadzone, smoothing and offset after propagation" do
    world = plugin_world
    hero = Garnet::Scene.sprite(region, at: {0, 0})
    world.adopt(hero)
    camera = Garnet::Scene.camera(follow: hero, deadzone: {10, 10}, offset: {0, 0})
    world.adopt(camera)
    world.frame(0.016_f32)
    hero.mut(PS::Transform).x = 4 # inside the deadzone
    world.frame(0.016_f32)
    camera[PS::Transform].x.should eq(0)
    hero.mut(PS::Transform).x = 30
    world.frame(0.016_f32)
    camera[PS::Transform].x.should eq(25) # edge of the deadzone trails the target

    smooth = Garnet::Scene.camera(follow: hero, smoothing: 1.second)
    world.adopt(smooth)
    world.frame(0.5_f32)
    smooth[PS::Transform].x.should eq(30) # starts on the target
    hero.mut(PS::Transform).x = 60
    world.frame(0.5_f32)
    smooth[PS::Transform].x.should be > 30
    smooth[PS::Transform].x.should be < 60
  end

  it "clamps the view to CameraBounds" do
    world = plugin_world(200, 100)
    hero = Garnet::Scene.sprite(region, at: {0, 0})
    world.adopt(hero)
    camera = Garnet::Scene.camera(follow: hero, bounds: {0, 0, 1000, 1000})
    world.adopt(camera)
    world.frame(0.016_f32)
    world.frame(0.016_f32)
    camera[PS::Transform].x.should eq(100)
    camera[PS::Transform].y.should eq(50)
    hero.mut(PS::Transform).x = 500
    world.frame(0.016_f32)
    camera[PS::Transform].x.should eq(500)
  end

  it "shakes with decaying trauma without moving the camera transform" do
    world = plugin_world
    camera = Garnet::Scene.camera(shake: PS::CameraShake.new(recovery: 1.second, max_offset_x: 10, max_offset_y: 10, seed: 3))
    world.adopt(camera)
    world.frame(0.016_f32)
    camera.mut(PS::CameraShake).add_trauma(1)
    camera[PS::CameraShake].trauma.should eq(1_f32)
    world.frame(0.25_f32)
    shake = camera[PS::CameraShake]
    shake.trauma.should be_close(0.75_f32, 1e-4)
    (shake.offset_x.abs + shake.offset_y.abs).should be > 0
    camera[PS::Transform].x.should eq(0)
    view = Garnet::Scene.new.camera_view(camera, world.resource(Garnet::Scene::Screen))
    view.transform(0_f32, 0_f32).should_not eq({100_f32, 50_f32})
    world.frame(1_f32)
    camera[PS::CameraShake].trauma.should eq(0)
    camera[PS::CameraShake].offset_x.should eq(0)
  end

  it "converts between screen and world through a camera" do
    world = plugin_world(200, 100)
    camera = Garnet::Scene.camera(at: {10, 10}, zoom: 2)
    world.adopt(camera)
    world.frame(0.016_f32)
    scene = Garnet::Scene.new
    screen = world.resource(Garnet::Scene::Screen)
    scene.world_to_screen(camera, screen, 10, 10).should eq({100_f32, 50_f32})
    scene.screen_to_world(camera, screen, 120, 50).should eq({20_f32, 10_f32})
  end
end

private def cube_root(world : Garnet::World) : Garnet::Entity
  root = world.spawn(PS::Scene3DRoot.new)
  world.spawn(PS::MeshDrawable3D.new(PG::Mesh3D::PLANE), PS::Transform3D.new(0, 0, -4), parent: root)
  root
end

private def eye(world : Garnet::World, parent : Garnet::Entity? = nil, screen = PS::ScreenCamera3D.new) : Garnet::Entity
  world.spawn(PS::Camera3D.perspective(1.0), PS::Transform3D.new(0, 0, 0), screen, parent: parent)
end

private struct Extent2D < Garnet::Component
  getter width : Float32, height : Float32

  def initialize(width : Number, height : Number)
    @width, @height = width.to_f32, height.to_f32
  end
end

describe "Scene::Plugin 3D cameras" do
  it "renders Scene3DRoots through a ScreenCamera3D at pixel resolution and skips them in 2D" do
    world = plugin_world(200, 100)
    world.resource(Garnet::Scene::Screen).resize(200, 100, 2)
    root = cube_root(world)
    eye(world, root, PS::ScreenCamera3D.new(clear_color: Garnet::Color::BLACK))
    world.adopt(Garnet::Scene.sprite(region, at: {5, 6}))
    world.frame(0.016_f32)
    queue = world.resource(Garnet::Scene::RenderQueue)
    entries = queue.entries
    entries.size.should eq(2)
    view = entries[0].drawing[0].as(PG::View3DOp)
    view.frame.target.width.should eq(400)
    view.frame.target.height.should eq(200)
    view.frame.clear.should eq(Garnet::Color::BLACK)
    view.frame.draws.size.should eq(1)
    view.transform.transform(1_f32, 1_f32).should eq({200_f32, 100_f32})
    queue.clear_color.should eq(Garnet::Color::BLACK)
    # The 2D root draws after the 3D camera with the implicit identity view.
    entries[1].drawing.size.should eq(1)
    first_origin(entries[1].drawing).should eq({5_f32, 6_f32})
  end

  it "orders 2D and 3D cameras by priority and scopes roots by layer mask or explicit root" do
    world = plugin_world(200, 100)
    a = cube_root(world)
    b = world.spawn(PS::Scene3DRoot.new(2_u32))
    world.spawn(PS::MeshDrawable3D.new(PG::Mesh3D::PLANE), PS::Transform3D.new(0, 0, -4), parent: b)
    world.spawn(PS::MeshDrawable3D.new(PG::Mesh3D::PLANE), PS::Transform3D.new(0, 1, -4), parent: b)
    hidden = cube_root(world)
    hidden << PS::Visibility.new(false)
    world.adopt(Garnet::Scene.camera(priority: 1))
    both = eye(world, nil, PS::ScreenCamera3D.new(layers: 3_u32, priority: 2, viewport: {0.5, 0, 0.5, 1}))
    only_b = eye(world, nil, PS::ScreenCamera3D.new(root: b, priority: 0, layer: 5))
    world.frame(0.016_f32)
    entries = world.resource(Garnet::Scene::RenderQueue).entries
    entries.map(&.layer).should eq([0, 0, 5])
    by_layer = entries.to_h { |entry| {entry.layer, entry} }
    by_layer[5].drawing.size.should eq(1)
    by_layer[5].drawing[0].as(PG::View3DOp).frame.draws.size.should eq(2)
    # priority 1 (2D) precedes priority 2 (3D, two passes: roots a and b)
    world_entries = entries.select(&.layer.==(0))
    world_entries[0].drawing.should be_empty # the 2D camera (no 2D roots)
    passes = world_entries[1].drawing.map(&.as(PG::View3DOp))
    passes.size.should eq(2)
    passes[0].transform.transform(0_f32, 0_f32).should eq({100_f32, 0_f32})
    passes[1].frame.clear.should eq(Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32))
    both.should_not be(only_b)
    a.should_not be(hidden)
  end

  it "projects world points and casts rays through a 3D camera viewport" do
    world = plugin_world(200, 100)
    root = cube_root(world)
    camera = eye(world, root, PS::ScreenCamera3D.new(viewport: {0.5, 0, 0.5, 1}))
    world.frame(0.016_f32)
    scene = Garnet::Scene.new
    centre = scene.world_to_screen_3d(camera, Garnet::Math::Vec3.new(0_f32, 0_f32, -5_f32)).not_nil!
    centre[0].should be_close(150_f32, 1e-3_f32)
    centre[1].should be_close(50_f32, 1e-3_f32)
    scene.world_to_screen_3d(camera, Garnet::Math::Vec3.new(0_f32, 0_f32, 5_f32)).should be_nil
    up = scene.world_to_screen_3d(camera, Garnet::Math::Vec3.new(0_f32, 1_f32, -5_f32)).not_nil!
    up[1].should be < 50_f32
    ray = scene.screen_to_ray(camera, 150, 50)
    hit = ray.on_plane(Garnet::Math::Vec3.new(0_f32, 0_f32, -5_f32), Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32)).not_nil!
    hit.x.should be_close(0_f32, 1e-3_f32)
    hit.y.should be_close(0_f32, 1e-3_f32)
    vp = scene.view_projection_3d(camera)
    vp.should eq(PS::Camera3D.perspective(1.0).projection(1_f32) * Garnet::Math::Mat4.identity)
  end
end

describe "Camera2D fitting and anchoring" do
  it "fits a world rectangle below an inset, top-aligned, and clips to the viewport" do
    world = plugin_world(200, 120)
    world.adopt(Garnet::Scene.sprite(region, at: {0, 0}))
    world.adopt(Garnet::Scene.camera(at: {999, 999}, zoom: 7, inset: {0, 20, 0, 0}, fit: {0, 0, 50, 20}, align: {0.5, 0}))
    world.frame(0.016_f32)
    drawing = world.resource(Garnet::Scene::RenderQueue).entries[0].drawing
    clip = drawing[0].as(PG::RectangleClipOp)
    clip.rectangle.width.should eq(200_f32)
    clip.rectangle.height.should eq(100_f32)
    clip.transform[1, 3].should eq(20_f32)
    # zoom = min(200 / 50, 100 / 20) = 4; world (0, 0) maps to the viewport's top-left
    first_origin(clip.content).should eq({0_f32, 20_f32})
  end

  it "covers and contains with centred alignment and keeps pixel-aligned zoom integral" do
    contain = PS::Camera2D.new(fit: {0, 0, 100, 50})
    contain.fitted(200_f32, 200_f32).should eq({2_f32, 50_f32, 25_f32})
    cover = PS::Camera2D.new(fit: {0, 0, 100, 50}, fit_mode: :cover)
    cover.fitted(200_f32, 200_f32).should eq({4_f32, 50_f32, 25_f32})
    PS::Camera2D.new(fit: {0, 0, 30, 30}, pixel_aligned: true).fitted(100_f32, 100_f32).not_nil![0].should eq(3_f32)
    PS::Camera2D.new.fitted(10_f32, 10_f32).should be_nil
    expect_raises(ArgumentError) { PS::Camera2D.new(fit: {0, 0, 0, 1}) }
  end

  it "anchors a viewport to a node's screen rectangle through ScreenRect or a registered reader" do
    world = plugin_world(200, 100)
    world.adopt(Garnet::Scene.sprite(region, at: {0, 0}))
    stage = Garnet::Entity.new
    camera = Garnet::Scene.camera(anchor: stage, fit: {0, 0, 10, 10}, clear_color: Garnet::Color::WHITE)
    world.adopt(camera)
    world.frame(0.016_f32)
    world.resource(Garnet::Scene::RenderQueue).entries.should be_empty # unresolved anchor
    world.resource(Garnet::Scene::RenderQueue).clear
    stage << PS::ScreenRect.new(30, 34, 60, 40)
    world.frame(0.016_f32)
    drawing = world.resource(Garnet::Scene::RenderQueue).entries[0].drawing
    drawing[0].as(PG::PrimitiveOp).transform.transform(0_f32, 0_f32).should eq({30_f32, 34_f32})
    clip = drawing[1].as(PG::RectangleClipOp)
    clip.rectangle.width.should eq(60_f32)
    # zoom 4: world (0, 0) lands 20 units left and up of the viewport's centre (60, 54)
    first_origin(clip.content).should eq({40_f32, 34_f32})

    reader = Garnet::Scene.screen_rects(world).register(Extent2D) { |extent| {1_f32, 2_f32, extent.width, extent.height} }
    other = world.spawn(Extent2D.new(8, 6))
    Garnet::Scene.new.screen_rect(other).should eq({1_f32, 2_f32, 8_f32, 6_f32})
    reader.should be_a(Garnet::Scene::ScreenRectReader)
  end

  it "anchors to a node outside the world through the camera world's readers" do
    world = plugin_world(200, 100)
    world.adopt(Garnet::Scene.sprite(region, at: {0, 0}))
    panel = Garnet::Entity.new
    panel << Extent2D.new(60, 40)
    world.adopt(Garnet::Scene.camera(anchor: panel, fit: {0, 0, 10, 10}))
    world.frame(0.016_f32)
    world.resource(Garnet::Scene::RenderQueue).entries.should be_empty
    Garnet::Scene.screen_rects(world).register(Extent2D) { |extent| {30_f32, 34_f32, extent.width, extent.height} }
    world.frame(0.016_f32)
    clip = world.resource(Garnet::Scene::RenderQueue).entries[0].drawing[0].as(PG::RectangleClipOp)
    clip.rectangle.width.should eq(60_f32)
    clip.transform.transform(0_f32, 0_f32).should eq({30_f32, 34_f32})
  end

  it "keeps screen-rectangle readers separate per world" do
    first = Garnet::World.new
    second = Garnet::World.new
    Garnet::Scene.screen_rects(first).register(Extent2D) { |extent| {1_f32, 2_f32, extent.width, extent.height} }
    Garnet::Scene.screen_rects(second).register(Extent2D) { |extent| {5_f32, 6_f32, extent.width, extent.height} }
    scene = Garnet::Scene.new
    a = first.spawn(Extent2D.new(8, 6))
    b = second.spawn(Extent2D.new(8, 6))
    scene.screen_rect(a).should eq({1_f32, 2_f32, 8_f32, 6_f32})
    scene.screen_rect(b).should eq({5_f32, 6_f32, 8_f32, 6_f32})
    detached = Garnet::Entity.new
    detached << Extent2D.new(8, 6)
    scene.screen_rect(detached).should be_nil
    scene.screen_rect(detached, second).should eq({5_f32, 6_f32, 8_f32, 6_f32})
    third = Garnet::World.new
    scene.screen_rect(third.spawn(Extent2D.new(8, 6))).should be_nil
    scene.screen_rect(third.spawn(PS::ScreenRect.new(3, 4, 5, 6))).should eq({3_f32, 4_f32, 5_f32, 6_f32})
  end
end

describe "Sprite animation" do
  it "advances frames, emits markers and finishes once clips" do
    frames = PG::TextureRegion.new(PG::Texture.new(PG::Image.new(4, 1, Bytes.new(16, 255_u8)))).grid(1, 1)
    frames.size.should eq(4)
    clip = Garnet::Scene::SpriteClip.new(frames[0, 3], fps: 10, mode: :once, events: {1 => "step"})
    world = plugin_world
    actor = Garnet::Scene.animated_sprite(clip, at: {0, 0})
    world.adopt(actor)
    markers = [] of String
    finished = 0
    world.schedule.add(:post_update, order: 0) do |w, _|
      w.events(Garnet::Scene::AnimationEvent) { |event| markers << event.name }
      w.events(Garnet::Scene::AnimationFinished) { finished += 1 }
    end
    actor[PC::Sprite].region.should eq(frames[0])
    world.frame(0.1_f32)
    actor[PS::SpriteAnimation].frame.should eq(1)
    actor[PC::Sprite].region.should eq(frames[1])
    markers.should eq(["step"])
    world.frame(0.25_f32)
    actor[PS::SpriteAnimation].frame.should eq(2)
    actor[PS::SpriteAnimation].finished?.should be_true
    finished.should eq(1)
  end

  it "ping-pongs, loops, pauses and scales by speed" do
    frames = PG::TextureRegion.new(PG::Texture.new(PG::Image.new(3, 1, Bytes.new(12, 255_u8)))).grid(1, 1)
    pong = Garnet::Scene::SpriteClip.new(frames, durations: [1.second] * 3, mode: :ping_pong)
    animation = PS::SpriteAnimation.new(pong)
    seen = [] of Int32
    4.times { animation.advance(1_f32) { |frame| seen << frame } }
    seen.should eq([1, 2, 1, 0])

    loop_clip = Garnet::Scene::SpriteClip.new(frames, fps: 1)
    looping = PS::SpriteAnimation.new(loop_clip, speed: 2)
    looping.advance(1.5_f32) { }
    looping.frame.should eq(0) # 3 frames at double speed wraps
    looping.pause
    looping.advance(5_f32) { }
    looping.frame.should eq(0)
    looping.resume
    looping.play(pong)
    looping.clip.should be(pong)
    looping.frame.should eq(0)
  end
end

describe Garnet::Scene::Components::TileMap do
  it "draws only tiles visible through the camera and caches the range" do
    tile = PG::Tile.new(region)
    map = PG::TileMap.new(100, 100, 16, 16, [Array.new(100 * 100, 1)], {1 => tile})
    world = plugin_world(64, 32)
    level = Garnet::Scene.tilemap(map)
    world.adopt(level)
    world.adopt(Garnet::Scene.camera(at: {160, 160}))
    world.frame(0.016_f32)
    picture = world.resource(Garnet::Scene::RenderQueue).entries[0].drawing[0].as(PG::PictureOp)
    picture.content.size.should eq(1) # merged into a single batched chunk mesh
    culled_quads = 0
    picture.content.first.as(PG::PrimitiveOp).primitive.each_draw { |draw| culled_quads += draw.mesh.vertex_count // 4 }
    culled_quads.should be < 30 # 5x3 tiles visible (+ partial edges), not 10_000
    culled_quads.should be > 0
    first = picture.content
    world.resource(Garnet::Scene::RenderQueue).clear
    world.frame(0.016_f32)
    world.resource(Garnet::Scene::RenderQueue).entries[0].drawing[0].as(PG::PictureOp).content.should be(first)

    component = level[PS::TileMap]
    component.visible_range(Garnet::Math::Mat4.identity, {0_f32, 0_f32, 33_f32, 16_f32}).should eq({0, 3, 0, 1})
    full_picture = Garnet::Scene.new.extract(level)[0].as(PG::PictureOp).content
    full_picture.size.should eq(1)
    full_quads = 0
    full_picture.first.as(PG::PrimitiveOp).primitive.each_draw { |draw| full_quads += draw.mesh.vertex_count // 4 }
    full_quads.should eq(10_000)
  end
end

describe "Graphics sprite sheets" do
  it "slices a region into a grid with margin and spacing" do
    texture = PG::Texture.new(PG::Image.new(10, 7, Bytes.new(280, 255_u8)))
    frames = PG::TextureRegion.new(texture).grid(2, 2, margin: 1, spacing: 1)
    frames.size.should eq(6) # 3 columns x 2 rows
    frames[1].x.should eq(4)
    frames[3].y.should eq(4)
    PG::TextureRegion.new(texture).grid(2, 2, count: 2).size.should eq(2)
    expect_raises(ArgumentError) { PG::TextureRegion.new(texture).grid(20, 2) }
  end

  it "lists atlas frames by prefix in natural order" do
    image = ->(width : Int32) { PG::Image.new(width, 1, Bytes.new(width * 4, 255_u8)) }
    atlas = PG::SpriteAtlas.pack({"run_10" => image.call(3), "run_2" => image.call(2), "idle" => image.call(1)}, width: 64, max_height: 16)
    atlas.frames("run_").map(&.width).should eq([2, 3])
    atlas.has?("idle").should be_true
  end
end
