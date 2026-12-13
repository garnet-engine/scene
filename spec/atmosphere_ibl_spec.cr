require "spec"
require "../src/garnet-scene"
require "../src/garnet-scene/world3d"

describe Garnet::Scene::Atmosphere3DPlugin do
  it "preserves and mood-scales diffuse probe and specular environment across preset switches" do
    world = Garnet::World.new
    world.require_plugin(Garnet::Scene::Atmosphere3DPlugin)

    north = [255_u8, 200_u8, 120_u8, 255_u8] * 16
    south = [80_u8, 140_u8, 220_u8, 255_u8] * 16
    env_tex = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(8, 4, north + south), mipmaps: true)
    probe = Garnet::Graphics::DiffuseProbe3D.hemisphere(
      Garnet::Color.new(0.4_f32, 0.6_f32, 1.0_f32, 1_f32),
      Garnet::Color.new(0.8_f32, 0.8_f32, 0.7_f32, 1_f32),
      Garnet::Color.new(0.5_f32, 0.4_f32, 0.3_f32, 1_f32),
      intensity: 0.5_f32,
    )
    spec_env = Garnet::Graphics::SpecularEnvironment3D.new(env_tex, 0.8_f32)

    root = world.spawn
    root << Garnet::Scene::Components::Environment3D.new(
      Garnet::Graphics::Environment3D.new(
        Garnet::Color.new(0.2_f32, 0.2_f32, 0.2_f32, 1_f32),
        diffuse_probe: probe,
        specular_environment: spec_env,
      )
    )
    morning = Garnet::Scene::Components::AtmospherePreset.new(
      name: "morning",
      sun_intensity: 1.8_f32,
      skybox_tint: Garnet::Color::WHITE,
    )
    dusk = Garnet::Scene::Components::AtmospherePreset.new(
      name: "dusk",
      sun_intensity: 0.5_f32,
      skybox_tint: Garnet::Color.new(0.2_f32, 0.3_f32, 0.6_f32, 1_f32),
    )
    root << Garnet::Scene::Components::AtmospherePresets3D.new([morning, dusk], active: "morning")
    world.schedule.run(:update, 0.016)

    env_morning = root[Garnet::Scene::Components::Environment3D].environment
    env_morning.diffuse_probe.should_not be_nil
    spec_morning = env_morning.specular_environment || fail("expected morning specular env")
    spec_morning.intensity.should be_close(0.8_f32, 0.001_f32)

    ctrl = world.resource(Garnet::Scene::AtmosphereController)
    ctrl.set_mood(world, "dusk", instant: true)
    world.schedule.run(:update, 0.016)

    env_dusk = root[Garnet::Scene::Components::Environment3D].environment
    probe_dusk = env_dusk.diffuse_probe || fail("expected dusk diffuse probe")
    spec_dusk = env_dusk.specular_environment || fail("expected dusk specular env")
    spec_dusk.intensity.should be_close(0.8_f32 * 0.35_f32, 0.001_f32)
    probe_dusk.faces[2].blue.should be_close(0.5_f32 * 0.6_f32 * 0.35_f32, 0.001_f32)
  end
end
