uniform FragInfo {
  vec4 light;       // xyz: direction toward the light
  vec4 params;      // x: style (0 flat colour, 1 lambert, 2 cool-warm), y: clip plane count
  vec4 background;
  mat4 clip;        // up to 4 section planes: (nx, ny, nz, -n·o) per column
}
frag_info;

in vec3 v_normal;
in vec4 v_color;
in vec3 v_world;

out vec4 frag_color;

void main() {
  int nclip = int(frag_info.params.y + 0.5);
  for (int i = 0; i < nclip && i < 4; i++) {
    if (dot(v_world, frag_info.clip[i].xyz) + frag_info.clip[i].w < 0.0) discard;
  }
  int style = int(frag_info.params.x + 0.5);
  if (style == 0) {
    frag_color = v_color;
    return;
  }
  vec3 n = normalize(v_normal);
  float l = dot(n, normalize(frag_info.light.xyz));
  vec3 c;
  if (style == 2) {
    vec3 cool = vec3(0.17, 0.30, 0.49);
    vec3 warm = mix(v_color.rgb, vec3(1.0, 0.91, 0.69), 0.25);
    c = mix(cool, warm, (l + 1.0) * 0.5);
  } else {
    c = v_color.rgb * (0.3 + 0.7 * max(l, 0.0));
  }
  frag_color = vec4(c, v_color.a);
}
