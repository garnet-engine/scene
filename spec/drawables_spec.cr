require "spec"
require "../src/garnet-scene"

private alias DS = Garnet::Scene::Components
private alias DC = Garnet::Graphics::Components
private alias DG = Garnet::Graphics
private alias DM = Garnet::Math

private struct Marker < Garnet::Component
  getter size : Float32

  def initialize(size : Number)
    @size = size.to_f32
  end
end

private struct Marker3D < Garnet::Component
end

private def white_region
  DG::TextureRegion.new(DG::Drawing.white)
end

describe "Scene drawable registry" do
  it "extracts game-defined drawables with the entity transform" do
    scene = Garnet::Scene.new
    seen = [] of Float32
    registration = scene.register_drawable(Marker, order: 50) do |_entity, marker, transform, output|
      seen << marker.size
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(marker.size, marker.size), transform)
    end
    root = Garnet::Entity.new
    root << DS::Transform.new(x: 7)
    root << Marker.new(4)
    root << DC::Picture.new(DG::Drawing.new([] of DG::DrawingOp))
    drawing = scene.extract(root)
    seen.should eq([4_f32])
    # Picture (order 0) precedes the marker (order 50).
    drawing[0].should be_a(DG::PictureOp)
    drawing[1].as(DG::PrimitiveOp).transform[0, 3].should eq(7_f32)

    registration.close
    scene.extract(root).size.should eq(1)
  end

  it "registers 3D drawables per scene" do
    scene = Garnet::Scene.new
    registration = scene.register_drawable_3d(Marker3D) do |_entity, _marker, transform, output|
      output << DG::Draw3D.new(DG::Mesh3D::PLANE, transform, material: DG::Material3D.new)
    end
    world = Garnet::World.new
    root = world.create
    camera = world.spawn(DS::Camera3D.orthographic(10), DS::Transform3D.new(0, 0, 6), parent: root)
    world.spawn(Marker3D.new, DS::Transform3D.new(1, 0, 0), parent: root)
    frame = scene.extract_3d(root, camera, DG::RenderTarget.new(32, 32))
    frame.draws.size.should eq(1)
    frame.draws[0].transform[0, 3].should eq(1_f32)
    Garnet::Scene.new.extract_3d(root, camera, DG::RenderTarget.new(32, 32)).draws.should be_empty
    registration.close
    scene.extract_3d(root, camera, DG::RenderTarget.new(32, 32)).draws.should be_empty
  end

  it "keeps drawables separate between two worlds' scene plugins" do
    worlds = {Garnet::World.new, Garnet::World.new}
    plugins = worlds.map do |world|
      plugin = Garnet::Scene::Plugin.new
      world.add_plugin(plugin)
      plugin
    end
    sizes = [] of Float32
    plugins[0].scene.register_drawable(Marker) do |_entity, marker, transform, output|
      sizes << marker.size
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(marker.size, marker.size), transform)
    end
    worlds.each_with_index { |world, index| world.spawn(Marker.new(index + 1), DS::Transform.new) }
    worlds.each(&.frame(0.016_f32))
    sizes.should eq([1_f32])
    worlds[0].resource(Garnet::Scene::RenderQueue).entries.sum(&.drawing.size).should eq(1)
    worlds[1].resource(Garnet::Scene::RenderQueue).entries.sum(&.drawing.size).should eq(0)
  end

  it "reaches every scene in a world from one World registration" do
    world = Garnet::World.new
    sizes = [] of Float32
    registration = Garnet::Scene.drawables(world).register(Marker, order: 50) do |_entity, marker, transform, output|
      sizes << marker.size
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(marker.size, marker.size), transform)
    end
    Garnet::Scene.drawables(world).should be(Garnet::Scene.drawables(world))
    root = world.create
    world.spawn(Marker.new(3), DS::Transform.new, parent: root)
    world.spawn(DC::Picture.new(DG::Drawing.new([] of DG::DrawingOp)), DS::Transform.new, parent: root)
    first, second = Garnet::Scene.new, Garnet::Scene.new
    first.extract(root).size.should eq(2)
    second.extract(root).size.should eq(2)
    sizes.should eq([3_f32, 3_f32])

    registration.close
    first.extract(root).size.should eq(1)
    sizes.size.should eq(2)
  end

  it "lets a scene's registration override the world's for the same type" do
    world = Garnet::World.new
    seen = [] of String
    Garnet::Scene.drawables(world).register(Marker) do |_entity, _marker, transform, output|
      seen << "world"
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(1, 1), transform)
    end
    root = world.create
    world.spawn(Marker.new(2), DS::Transform.new, parent: root)
    overriding = Garnet::Scene.new
    own = overriding.register_drawable(Marker) do |_entity, _marker, transform, output|
      seen << "scene"
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(1, 1), transform)
    end
    overriding.extract(root)
    Garnet::Scene.new.extract(root)
    seen.should eq(["scene", "world"])

    # Closing the scene's registration restores the world's.
    seen.clear
    own.close
    overriding.extract(root)
    seen.should eq(["world"])
  end

  it "runs world and scene extractors for different types in order" do
    world = Garnet::World.new
    seen = [] of String
    root = world.create
    entity = world.spawn(Marker.new(1), DS::Transform.new, parent: root)
    entity << Marker3D.new
    scene = Garnet::Scene.new
    scene.register_drawable(Marker3D, order: 20) { |_entity, _marker, _transform, _output| seen << "scene 20" }
    Garnet::Scene.drawables(world).register(Marker, order: 10) { |_entity, _marker, _transform, _output| seen << "world 10" }
    Garnet::Scene.drawables(world).register(Marker, order: 30) { |_entity, _marker, _transform, _output| seen << "world 30" }
    scene.extract(root)
    seen.should eq(["world 10", "scene 20", "world 30"])
  end

  it "keeps World drawable registrations separate between worlds" do
    worlds = {Garnet::World.new, Garnet::World.new}
    sizes = [] of Float32
    Garnet::Scene.drawables(worlds[0]).register(Marker) do |_entity, marker, _transform, _output|
      sizes << marker.size
    end
    scene = Garnet::Scene.new
    worlds.each_with_index do |world, index|
      root = world.create
      world.spawn(Marker.new(index + 1), DS::Transform.new, parent: root)
      scene.extract(root)
    end
    sizes.should eq([1_f32])
    worlds[1].resource?(Garnet::Scene::Drawables).should be_nil
  end

  it "keeps an outer pass's drawables while capturing a viewport from another world" do
    outer = Garnet::World.new
    inner = Garnet::World.new
    source = inner.spawn(DC::Viewport.new(8, 8), DC::Sprite.new(white_region, 2, 2))
    sizes = [] of Float32
    Garnet::Scene.drawables(outer).register(Marker) do |_entity, marker, transform, output|
      sizes << marker.size
      output << DG::PrimitiveOp.new(DG::RectangleClip.new(marker.size, marker.size), transform)
    end
    consumer = outer.spawn(DC::Surface.new(source), Marker.new(5))
    drawing = Garnet::Scene.new.extract(consumer)
    sizes.should eq([5_f32])
    drawing.size.should eq(2)
    drawing[0].should be_a(DG::SurfaceOp)
  end

  it "registers 3D drawables on a World for every scene" do
    world = Garnet::World.new
    root = world.create
    camera = world.spawn(DS::Camera3D.orthographic(10), DS::Transform3D.new(0, 0, 6), parent: root)
    world.spawn(Marker3D.new, DS::Transform3D.new(1, 0, 0), parent: root)
    registration = Garnet::Scene.drawables(world).register_3d(Marker3D) do |_entity, _marker, transform, output|
      output << DG::Draw3D.new(DG::Mesh3D::PLANE, transform, material: DG::Material3D.new)
    end
    target = DG::RenderTarget.new(32, 32)
    Garnet::Scene.new.extract_3d(root, camera, target).draws.size.should eq(1)
    Garnet::Scene.new.extract_3d(root, camera, target).draws.size.should eq(1)

    overriding = Garnet::Scene.new
    overriding.register_drawable_3d(Marker3D) { |_entity, _marker, _transform, _output| }
    overriding.extract_3d(root, camera, target).draws.should be_empty
    registration.close
    Garnet::Scene.new.extract_3d(root, camera, target).draws.should be_empty
  end

  it "sorts children only by Z and keeps insertion order otherwise" do
    world = Garnet::World.new
    root = world.create
    a = world.spawn(DC::Sprite.new(white_region, 1, 1), DS::Transform.new(x: 1), parent: root)
    b = world.spawn(DC::Sprite.new(white_region, 1, 1), DS::Transform.new(x: 2), parent: root)
    xs = Garnet::Scene.new.extract(root).map { |op| op.as(DG::PrimitiveOp).transform[0, 3] }
    xs.should eq([1_f32, 2_f32])
    a << DS::Z.new(-1)
    b << DS::Z.new(5)
    xs = Garnet::Scene.new.extract(root).map { |op| op.as(DG::PrimitiveOp).transform[0, 3] }
    xs.should eq([2_f32, 1_f32])
  end

  it "flips sprites inside their rectangle and reuses their primitive" do
    sprite = DC::Sprite.new(white_region, 10, 20, anchor_x: 0.5, anchor_y: 1, flip_x: true)
    placement = sprite.placement(DM::Mat4.identity)
    placement.transform(0_f32, 0_f32).should eq({5_f32, -20_f32})
    placement.transform(1_f32, 1_f32).should eq({-5_f32, 0_f32})
    sprite.primitive.should be(sprite.primitive)
    flipped = sprite.copy_with(flip_y: true).placement(DM::Mat4.identity)
    flipped.transform(0_f32, 0_f32).should eq({5_f32, 0_f32})
    tinted = sprite.copy_with(tint: Garnet::Color::BLACK)
    tinted.primitive.should_not be(sprite.primitive)
    sprite.with_region(white_region).flip_x?.should be_true
  end

  it "rebuilds a sprite's primitive once when Mut changes its tint or region" do
    world = Garnet::World.new
    entity = world.spawn(DC::Sprite.new(white_region, 4, 4))
    entity.mut(DC::Sprite).tint = Garnet::Color::BLACK
    retinted = entity[DC::Sprite].primitive
    entity[DC::Sprite].primitive.should be(retinted)
    retinted.each_draw { |draw| draw.material.tint.should eq(Garnet::Color::BLACK) }
    scene = Garnet::Scene.new
    first = scene.extract(entity)[0].as(DG::PrimitiveOp).primitive
    scene.extract(entity)[0].as(DG::PrimitiveOp).primitive.should be(first)
    first.should be(retinted)
    entity.mut(DC::Sprite).set(tint: Garnet::Color::WHITE, width: 8)
    entity[DC::Sprite].primitive.should_not be(retinted)
    entity[DC::Sprite].primitive.each_draw { |draw| draw.material.tint.should eq(Garnet::Color::WHITE) }
    resized = entity[DC::Sprite].primitive
    entity.mut(DC::Sprite).width = 10
    entity[DC::Sprite].primitive.should be(resized)
    DC::Sprite.new(white_region, 4, 4).should eq(DC::Sprite.new(white_region, 4, 4))
  end

  it "captures a detached viewport source from an attached extraction" do
    source = Garnet::Entity.new
    source << DC::Viewport.new(8, 8)
    source << DC::Sprite.new(white_region, 2, 2)
    world = Garnet::World.new
    consumer = world.spawn(DC::Surface.new(source))
    content = Garnet::Scene.new.extract(consumer)[0].as(DG::SurfaceOp).content
    content.size.should eq(1)
  end

  it "extracts a camera view and bounds through Scene::Camera" do
    root = Garnet::Entity.new
    root << DS::Transform.new(x: 20, y: 40)
    root << DC::Sprite.new(white_region, 1, 1)
    camera = Garnet::Scene::Camera.new(200_f32, 120_f32, x: 20_f32, y: 40_f32)
    Garnet::Scene.new.extract(root, camera)[0].as(DG::PrimitiveOp).transform.transform(0_f32, 0_f32).should eq({100_f32, 60_f32})
  end
end

describe "Scene Transform3D" do
  it "stores TRS with readable getters and keeps matrix construction" do
    transform = DS::Transform3D.new(1, 2, 3, scale: 2)
    transform.position.should eq(DM::Vec3.new(1, 2, 3))
    transform.x.should eq(1_f32)
    transform.matrix[0, 0].should eq(2_f32)
    transform.matrix[2, 3].should eq(3_f32)

    rotated = DM::Mat4.identity.translate(4_f32, 5_f32, 6_f32).rotate_y(0.5_f32).scale(1_f32, 3_f32, 1_f32)
    from_matrix = DS::Transform3D.new(rotated)
    from_matrix.matrix.should eq(rotated)
    from_matrix.position.should eq(DM::Vec3.new(4, 5, 6))
    from_matrix.scale.y.should be_close(3_f32, 1e-5)
    rebuilt = DS::Transform3D.new(position: from_matrix.position, rotation: from_matrix.rotation, scale: from_matrix.scale)
    4.times { |r| 4.times { |c| rebuilt.matrix[r, c].should be_close(rotated[r, c], 1e-5) } }

    moved = from_matrix.copy_with(position: DM::Vec3.new(0, 0, 0))
    moved.matrix[0, 3].should eq(0_f32)
    moved.matrix[0, 0].should be_close(rotated[0, 0], 1e-5)
  end

  it "looks at a target along -Z and offers a camera builder" do
    eye = DM::Vec3.new(0, 0, 10)
    look = DS::Transform3D.look_at(eye, DM::Vec3.new(0, 0, 0))
    look.forward.z.should be_close(-1_f32, 1e-5)
    side = DS::Transform3D.new(5, 0, 0).look_at(DM::Vec3.new(0, 0, 0))
    side.forward.x.should be_close(-1_f32, 1e-5)
    side.position.x.should eq(5_f32)

    camera = Garnet::Scene.camera_3d(DS::Camera3D.perspective(1), eye: DM::Vec3.new(0, 4, 8))
    camera[DS::Camera3D].orthographic?.should be_false
    view = camera[DS::Transform3D].matrix.inverse_affine_3d?.not_nil!
    _, _, z, _ = view.transform(0_f32, 0_f32, 0_f32)
    z.should be < 0 # the origin is in front of the camera
  end
end
