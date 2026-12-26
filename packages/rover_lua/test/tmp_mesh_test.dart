import 'package:rover_commands/rover_commands.dart';
import 'package:rover_document/rover_document.dart';
import 'package:rover_lua/rover_lua.dart';
import 'package:rover_modeling/rover_modeling.dart';
import 'package:rover_occt/rover_occt.dart';
import 'package:test/test.dart';

void main() {
  final skip = OcctKernel.available ? null : 'OpenCascade not built';
  test('inspect box mesh winding/normals', () async {
    final d = Drawing.create();
    final s = CommandSession(d, registry: createDefaultRegistry())..settings.osnap = false;
    final host = LuaPluginHost(registry: s.registry, sessionProvider: () => s)..attach(d);
    await host.runInSession(s, 'rover.cad.box{ size = {10,10,10}, at = {0,0,0} }', name: 't');
    final e = d.modelSpaceEntities.whereType<Solid3dEntity>().single;
    final m = e.mesh;
    final cx = 5.0, cy = 5.0, cz = 5.0; // box center
    var bad = 0;
    for (var t = 0; t < m.indices.length; t += 3) {
      final i0 = m.indices[t] * 3, i1 = m.indices[t+1] * 3, i2 = m.indices[t+2] * 3;
      final ax = m.positions[i0], ay = m.positions[i0+1], az = m.positions[i0+2];
      final bx = m.positions[i1], by = m.positions[i1+1], bz = m.positions[i1+2];
      final vx = m.positions[i2], vy = m.positions[i2+1], vz = m.positions[i2+2];
      final ux = bx-ax, uy = by-ay, uz = bz-az;
      final wx = vx-ax, wy = vy-ay, wz = vz-az;
      final nx = uy*wz-uz*wy, ny = uz*wx-ux*wz, nz = ux*wy-uy*wx;
      final mx = (ax+bx+vx)/3-cx, my = (ay+by+vy)/3-cy, mz = (az+bz+vz)/3-cz;
      final dot = nx*mx+ny*my+nz*mz;
      if (dot < 0) { bad++; print('tri $t inward n=($nx,$ny,$nz) mid=($mx,$my,$mz)'); }
    }
    print('verts=${m.positions.length/3} tris=${m.indices.length/3} inward=$bad');
    host.dispose();
  }, skip: skip);
}
