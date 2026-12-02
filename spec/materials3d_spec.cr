require "spec"
require "../src/garnet-scene"

private alias MatM = Garnet::Math
private alias MatG = Garnet::Graphics
private alias MatC = Garnet::Scene::Components

private def triangle : MatG::Mesh3D
  MatG::Mesh3D.new(MatG::Stream(Float32).new([-1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 1_f32, 0_f32]),
    MatG::Stream(UInt32).new([0_u32, 1_u32, 2_u32]))
end

describe Garnet::Scene::MaterialLibrary3D do
  it "draws an entity's meshes with shared materials looked up every frame" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    root = world.create
    camera = world.create(root)
    camera << MatC::Transform3D.new(position: MatM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << MatC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    model = world.create(root)
    own = MatG::Material3D.new(tint: Garnet::Color::WHITE)
    model << MatC::Drawables3D.new([MatG::Draw3D.new(triangle, material: own), MatG::Draw3D.new(triangle, material: own),
                                    MatG::Draw3D.new(triangle, material: own)])
    model << MatC::MaterialRef3D.new("wood", slots: ["", "brass"])
    target = MatG::RenderTarget.new(40, 40)

    # Unknown materials keep each draw's own.
    scene.extract_3d(root, camera, target).draws.map(&.material.tint).uniq!.should eq([Garnet::Color::WHITE])

    wood = Garnet::Color.new(0.5_f32, 0.3_f32, 0.1_f32, 1_f32)
    brass = Garnet::Color.new(0.9_f32, 0.7_f32, 0.2_f32, 1_f32)
    library["wood"] = MatG::Material3D.new(tint: wood, double_sided: false)
    library["brass"] = MatG::Material3D.new(tint: brass)
    tints = scene.extract_3d(root, camera, target).draws.map(&.material.tint)
    tints.should eq([wood, brass, wood])

    revision = library.revision
    library["wood"] = MatG::Material3D.new(tint: brass)
    library.revision.should be > revision
    scene.extract_3d(root, camera, target).draws.first.material.tint.should eq(brass)
    library.delete("wood")
    scene.extract_3d(root, camera, target).draws.first.material.tint.should eq(Garnet::Color::WHITE)
  end

  it "keeps a draw's own texture when the shared material has none" do
    texture = MatG::Texture.new(MatG::Image.new(1, 1, Bytes[255, 0, 0, 255]))
    textured = MatG::Material3D.new(tint: Garnet::Color::WHITE, texture: texture)
    shared = MatG::Material3D.new(tint: Garnet::Color.new(0.2_f32, 0.2_f32, 0.2_f32, 1_f32), alpha: :cutout, double_sided: false)
    merged = Garnet::Scene::MaterialLibrary3D.merge(shared, textured)
    merged.texture.should eq(texture)
    merged.tint.should eq(shared.tint)
    merged.alpha.should eq(MatG::Alpha3D::Cutout)
    merged.double_sided?.should be_false

    own_texture = MatG::Material3D.new(tint: Garnet::Color::WHITE, texture: MatG::Texture.new(MatG::Image.new(1, 1, Bytes[0, 0, 255, 255])))
    Garnet::Scene::MaterialLibrary3D.merge(own_texture, textured).texture.should eq(own_texture.texture)
  end

  it "keeps a draw's program when the shared material has none" do
    stylized = MatG::Material3D.new.with_program(MatG::Materials3D::STYLIZED_LIT_PROGRAM)
    plain = MatG::Material3D.new(tint: Garnet::Color.new(0.4_f32, 0.4_f32, 0.4_f32, 1_f32))
    merged = Garnet::Scene::MaterialLibrary3D.merge(plain, stylized)
    merged.program.should eq(MatG::Materials3D::STYLIZED_LIT_PROGRAM)
    merged.tint.should eq(plain.tint)
    glow = MatG::Material3D.new.with_program(MatG::Materials3D::LIGHT_SHAFT_PROGRAM)
    Garnet::Scene::MaterialLibrary3D.merge(glow, stylized).program.should eq(MatG::Materials3D::LIGHT_SHAFT_PROGRAM)
  end
end
