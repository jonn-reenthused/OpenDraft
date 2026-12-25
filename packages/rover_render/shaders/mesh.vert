uniform FrameInfo {
  mat4 mvp;
  vec4 params;  // x: depth bias (lines)
}
frame_info;

in vec3 position;
in vec3 normal;
in vec4 color;

out vec3 v_normal;
out vec4 v_color;
out vec3 v_world;

void main() {
  v_normal = normal;
  v_color = color;
  v_world = position;
  gl_Position = frame_info.mvp * vec4(position, 1.0);
  gl_Position.z -= frame_info.params.x * gl_Position.w;
}
