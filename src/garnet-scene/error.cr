class Garnet::Scene
  # Base class for errors raised by `garnet-scene` and its adapters, such as
  # using a `Scene::Reactive` after `#close`. Invalid arguments (dead
  # entities, hierarchy cycles) still raise `ArgumentError`.
  class Error < Garnet::Error
  end
end
