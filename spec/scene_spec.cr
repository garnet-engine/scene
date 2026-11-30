require "spec"
require "../src/garnet-scene"
alias ScenePlacement = Garnet::Scene::Components
alias SceneDrawing = Garnet::Graphics::Components
alias SceneGraphics = Garnet::Graphics

it "keeps drawable size out of inherited placement" do
  root, child, leaf = Garnet::Entity.new, Garnet::Entity.new, Garnet::Entity.new
  root << ScenePlacement::Transform.new(x: 10_f32)
  child << ScenePlacement::Transform.new(x: 20_f32)
  child << SceneDrawing::Sprite.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white), width: 200_f32, height: 100_f32)
  leaf << ScenePlacement::Transform.new(x: 30_f32)
  leaf << SceneDrawing::MeshDrawable.new(SceneGraphics::Drawing::QUAD, SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white)))
  root << child
  child << leaf
  drawing = Garnet::Scene.new.extract(root)
  drawing.size.should eq(2)
  drawing[1].as(SceneGraphics::PrimitiveOp).transform.transform(0_f32, 0_f32)[0].should eq(60_f32)
end

it "extracts a mask child only as a composition input and rejects cycles" do
  root, mask = Garnet::Entity.new, Garnet::Entity.new
  mask << SceneDrawing::MeshDrawable.new(SceneGraphics::Drawing::QUAD, SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white)))
  root << mask
  root << SceneDrawing::Layer.new(opacity: 0.5_f32)
  root << SceneDrawing::Mask.new(mask)
  drawing = Garnet::Scene.new.extract(root)
  layer = drawing[0].as(SceneGraphics::LayerOp)
  layer.content.should be_empty
  layer.mask.not_nil!.size.should eq(1)
  mask << root
  expect_raises(ArgumentError, "cycle") { Garnet::Scene.new.extract(root) }
end

it "rejects live viewport dependency cycles and missing mask sources" do
  a, b = Garnet::Entity.new, Garnet::Entity.new
  a << SceneDrawing::Viewport.new(16, 16)
  b << SceneDrawing::Viewport.new(16, 16)
  a << SceneDrawing::Surface.new(b)
  b << SceneDrawing::Surface.new(a)
  expect_raises(ArgumentError, "cycle") { Garnet::Scene.new.extract(a) }
  a.delete(SceneDrawing::Surface)
  a << SceneDrawing::Mask.new(b)
  expect_raises(ArgumentError, "live direct child") { Garnet::Scene.new.extract(a) }
end

it "rejects a child shared by two parents" do
  root, left, right, child = Array(Garnet::Entity).new(4) { Garnet::Entity.new }
  root << left; root << right; left << child; right << child
  expect_raises(ArgumentError, "multiple parents") { Garnet::Scene.new.extract(root) }
end

it "preserves geometric subtree clipping independently of a primitive's paint" do
  root = Garnet::Entity.new
  geometry = SceneGraphics::MeshPrimitive.new(SceneGraphics::Draw.new(SceneGraphics::Drawing::QUAD,
    SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white), tint: Garnet::Color.new(0_f32, 0_f32, 0_f32, 0_f32))))
  root << SceneDrawing::Clip.new(geometry)
  layer = Garnet::Scene.new.extract(root)[0].as(SceneGraphics::LayerOp)
  layer.mask.not_nil![0].as(SceneGraphics::PrimitiveOp).primitive.each_draw do |draw|
    draw.material.tint.alpha.should eq(1_f32)
  end
end

it "snapshots live pattern sources and keeps tile resolution separate from paint size" do
  source, consumer = Garnet::Entity.new, Garnet::Entity.new
  source << SceneDrawing::Viewport.new(8, 4)
  source << ScenePlacement::Transform.new(x: 500_f32)
  primitive = SceneGraphics::MeshPrimitive.new(SceneGraphics::Draw.new(SceneGraphics::Drawing::QUAD,
    SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white))))
  source << SceneDrawing::Drawable.new(primitive)
  consumer << SceneDrawing::Pattern.new(source, primitive, SceneGraphics::PatternMapping.new(32, 16))
  consumer << ScenePlacement::Transform.new(x: 12_f32)
  first = Garnet::Scene.new.extract(consumer)[0].as(SceneGraphics::PatternOp)
  first.target.width.should eq(8)
  first.mapping.width.should eq(32_f32)
  first.transform.transform(0_f32, 0_f32)[0].should eq(12_f32)
  first.content[0].as(SceneGraphics::PrimitiveOp).transform.transform(0_f32, 0_f32)[0].should eq(0_f32)
  source.delete(SceneDrawing::Drawable)
  first.content.size.should eq(1)
  Garnet::Scene.new.extract(consumer)[0].as(SceneGraphics::PatternOp).content.should be_empty
end

it "rejects missing viewport and mixed surface-pattern dependency cycles" do
  a, b = Garnet::Entity.new, Garnet::Entity.new
  primitive = SceneGraphics::MeshPrimitive.new(SceneGraphics::Draw.new(SceneGraphics::Drawing::QUAD,
    SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white))))
  a << SceneDrawing::Pattern.new(b, primitive)
  expect_raises(ArgumentError, "Viewport") { Garnet::Scene.new.extract(a) }
  a << SceneDrawing::Viewport.new(8, 8)
  b << SceneDrawing::Viewport.new(8, 8)
  b << SceneDrawing::Surface.new(a)
  expect_raises(ArgumentError, "cycle") { Garnet::Scene.new.extract(a) }
  b.delete(SceneDrawing::Surface)
  b.dead = true
  expect_raises(ArgumentError, "dead") { Garnet::Scene.new.extract(a) }
end

it "instances an immutable drawing inside the ordinary scene hierarchy" do
  drawing = SceneGraphics::Drawing.record do |r|
    r.draw_mesh(SceneGraphics::Drawing.quad, SceneGraphics::Material.new(SceneGraphics::TextureRegion.new(SceneGraphics::Drawing.white)))
  end
  entity = Garnet::Entity.new
  entity << SceneDrawing::Picture.new(drawing)
  entity << ScenePlacement::Transform.new(x: 12_f32)
  picture = Garnet::Scene.new.extract(entity)[0].as(SceneGraphics::PictureOp)
  picture.content.same?(drawing).should be_true
  picture.transform.transform(0_f32, 0_f32)[0].should eq(12_f32)
end

it "extracts a scene from an explicit orthographic camera" do
  camera = Garnet::Scene::Camera.new(200_f32, 120_f32, x: 20_f32, y: 40_f32, zoom: 2_f32)
  camera.view.transform(20_f32, 40_f32).should eq({100_f32, 60_f32})
  camera.view.transform(25_f32, 45_f32).should eq({110_f32, 70_f32})
end

it "snaps an integer-zoom camera's translation to pixels" do
  camera = Garnet::Scene::Camera.new(101_f32, 101_f32, x: 1.35_f32, y: 2.7_f32, zoom: 3_f32, pixel_aligned: true)
  camera.view.transform(0_f32, 0_f32).should eq({46_f32, 42_f32})
  camera.view.transform(1_f32, 1_f32).should eq({49_f32, 45_f32})
  expect_raises(ArgumentError) do
    Garnet::Scene::Camera.new(100_f32, 100_f32, zoom: 1.5_f32, pixel_aligned: true)
  end
end

it "reparents a World entity while preserving its full world affine transform" do
  world = Garnet::World.new
  first = world.create
  second = world.create
  entity = world.create(first)
  first << Garnet::Scene::Components::Transform.new(x: 31_f32, y: 24_f32, angle: 0.4_f32, scale_x: 2_f32)
  second << Garnet::Scene::Components::Transform.new(x: -8_f32, y: 9_f32, angle: -0.6_f32, scale_y: 3_f32)
  placement = Garnet::Scene::Components::Placement.new(5_f32, 7_f32)
  visual = Garnet::Scene::Components::Transform.new(x: 2_f32, angle: 0.2_f32, scale_x: 0_f32)
  entity << placement
  entity << visual
  scene = Garnet::Scene.new
  before = scene.world_transform(entity)
  world.boundary do
    scene.reparent_keep_world(entity, second)
    entity.parent.should be(first)
  end
  after = scene.world_transform(entity)
  entity.parent.should be(second)
  entity[Garnet::Scene::Components::Placement].should eq(placement)
  entity[Garnet::Scene::Components::Transform].should eq(visual)
  4.times { |row| 4.times { |column| after[row, column].should be_close(before[row, column], 1e-4_f32) } }

  first << Garnet::Scene::Components::Transform.new(scale_y: 0_f32)
  expect_raises(ArgumentError, "invertible") { scene.reparent_keep_world(entity, first) }
  entity.parent.should be(second)
end
