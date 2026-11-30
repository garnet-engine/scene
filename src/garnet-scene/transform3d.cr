class Garnet::Scene
  module Components
    # Authored 3D placement stored as position, rotation and scale (TRS).
    #
    # 3D space is right-handed and Y-up; cameras look down their local -Z.
    # The matrix is derived from the TRS fields. A transform built from an
    # arbitrary matrix keeps that exact matrix (including shear) until one of
    # its fields is replaced, and reports a best-fit decomposition.
    #
    # ```
    # entity << Transform3D.new(1, 0, -4)
    # entity << Transform3D.new(position: Vec3.new(1, 0, -4), rotation: Quaternion.euler(yaw: 0.5), scale: 2)
    # entity.mut(Transform3D).position = Vec3.new(2, 0, -4)
    # x, y, z = entity[Transform3D].position.x, ...
    # ```
    struct Transform3D < Garnet::Component
      alias V = Garnet::Math::Vec3
      alias Q = Garnet::Math::Quaternion
      alias M = Garnet::Math::Mat4

      # Translation in the parent frame.
      getter position : V
      # Rotation in the parent frame.
      getter rotation : Q
      # Per-axis scale, applied before rotation.
      getter scale : V
      @cached : M
      @cached_position : V
      @cached_rotation : Q
      @cached_scale : V

      # Creates a transform from a finite affine matrix.
      def initialize(matrix : M)
        raise ArgumentError.new("Expected a finite 3D affine transform") unless matrix.affine_3d?
        @position = matrix.translation
        @rotation = Q.from_matrix(matrix)
        sx, sy, sz = {0, 1, 2}.map { |column| V.new(matrix[0, column], matrix[1, column], matrix[2, column]).length }
        determinant = matrix[0, 0] * (matrix[1, 1] * matrix[2, 2] - matrix[2, 1] * matrix[1, 2]) -
                      matrix[0, 1] * (matrix[1, 0] * matrix[2, 2] - matrix[2, 0] * matrix[1, 2]) +
                      matrix[0, 2] * (matrix[1, 0] * matrix[2, 1] - matrix[2, 0] * matrix[1, 1])
        sx = -sx if determinant < 0
        @scale = V.new(sx, sy, sz)
        @cached = matrix
        @cached_position, @cached_rotation, @cached_scale = @position, @rotation, @scale
      end

      # Creates a transform from TRS parts. *orientation* is an older name for *rotation*.
      # *scale* may be a vector or a uniform number.
      def initialize(*, position : V = V.new, rotation : Q? = nil, orientation : Q? = nil, scale : V | Number = V.one)
        @position = position
        @rotation = rotation || orientation || Q.new
        @scale = scale.is_a?(Number) ? V.new(scale.to_f32, scale.to_f32, scale.to_f32) : scale
        unless {@position.x, @position.y, @position.z, @scale.x, @scale.y, @scale.z}.all?(&.finite?)
          raise ArgumentError.new("Expected finite 3D translation and scale")
        end
        @cached = Transform3D.compose(@position, @rotation, @scale)
        @cached_position, @cached_rotation, @cached_scale = @position, @rotation, @scale
      end

      # Creates a transform at (*x*, *y*, *z*).
      def self.new(x : Number, y : Number, z : Number, *, rotation : Q = Q.new, scale : V | Number = V.one) : self
        new(position: V.new(x.to_f32, y.to_f32, z.to_f32), rotation: rotation, scale: scale)
      end

      # Creates a transform at *eye* whose -Z axis faces *target*.
      def self.look_at(eye : V, target : V, up : V = V.new(0_f32, 1_f32, 0_f32)) : self
        new(position: eye, rotation: Q.look_rotation(target - eye, up))
      end

      # Returns a copy that keeps position and scale and faces *target*.
      def look_at(target : V, up : V = V.new(0_f32, 1_f32, 0_f32)) : self
        Transform3D.new(position: position, rotation: Q.look_rotation(target - position, up), scale: scale)
      end

      # Returns a copy moved by the given offset in the parent frame.
      def translated(dx : Number, dy : Number, dz : Number) : self
        Transform3D.new(position: V.new(position.x + dx.to_f32, position.y + dy.to_f32, position.z + dz.to_f32),
          rotation: rotation, scale: scale)
      end

      # Returns a copy with *by* applied after the current rotation.
      def rotated(by : Q) : self
        Transform3D.new(position: position, rotation: by * rotation, scale: scale)
      end

      # Older name for `#rotation`.
      def orientation : Q
        rotation
      end

      # X coordinate of `#position`.
      def x : Float32
        position.x
      end

      # Y coordinate of `#position`.
      def y : Float32
        position.y
      end

      # Z coordinate of `#position`.
      def z : Float32
        position.z
      end

      # Unit vector along local -Z in the parent frame (where a camera looks).
      def forward : V
        rotation.rotate(V.new(0_f32, 0_f32, -1_f32))
      end

      # Unit vector along local +X in the parent frame.
      def right : V
        rotation.rotate(V.new(1_f32, 0_f32, 0_f32))
      end

      # Unit vector along local +Y in the parent frame.
      def up : V
        rotation.rotate(V.new(0_f32, 1_f32, 0_f32))
      end

      # Local-to-parent matrix: translate * rotate * scale.
      def matrix : M
        if same_vector?(@cached_position, @position) && same_vector?(@cached_scale, @scale) && @cached_rotation == @rotation
          @cached
        else
          Transform3D.compose(@position, @rotation, @scale)
        end
      end

      def ==(other : self) : Bool
        matrix == other.matrix
      end

      # :nodoc:
      def self.compose(position : V, rotation : Q, scale : V) : M
        result = rotation.matrix
        3.times do |row|
          result[row, 0] = result[row, 0] * scale.x
          result[row, 1] = result[row, 1] * scale.y
          result[row, 2] = result[row, 2] * scale.z
        end
        result[0, 3], result[1, 3], result[2, 3] = position.x, position.y, position.z
        result
      end

      private def same_vector?(a : V, b : V) : Bool
        a.x == b.x && a.y == b.y && a.z == b.z
      end
    end
  end
end
