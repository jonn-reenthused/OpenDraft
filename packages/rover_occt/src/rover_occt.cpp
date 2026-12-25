// OpenCascade shim for OpenDraft. See rover_occt.h for the API contract.
#include "rover_occt.h"

#include <cmath>
#include <cstdlib>
#include <functional>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

#include <BRepAdaptor_Curve.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepFeat_SplitShape.hxx>
#include <BRepProj_Projection.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_GTransform.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepGProp.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepOffsetAPI_DraftAngle.hxx>
#include <BRepOffsetAPI_MakeOffset.hxx>
#include <BRepBuilderAPI_TransitionMode.hxx>
#include <BRepOffsetAPI_MakeOffsetShape.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCone.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <BRepPrimAPI_MakeWedge.hxx>
#include <BRepTools.hxx>
#include <BRepTools_WireExplorer.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <Geom_Circle.hxx>
#include <Geom_ConicalSurface.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <Geom_Ellipse.hxx>
#include <Geom_Plane.hxx>
#include <Geom_SphericalSurface.hxx>
#include <Geom_ToroidalSurface.hxx>
#include <HLRAlgo_Projector.hxx>
#include <HLRBRep_Algo.hxx>
#include <HLRBRep_HLRToShape.hxx>
#include <ShapeAnalysis_Shell.hxx>
#include <ShapeFix_Face.hxx>
#include <ShapeFix_Solid.hxx>
#include <TopLoc_Location.hxx>
#include <GCPnts_TangentialDeflection.hxx>
#include <GC_MakeArcOfCircle.hxx>
#include <GProp_GProps.hxx>
#include <IGESControl_Reader.hxx>
#include <IGESControl_Writer.hxx>
#include <Interface_Static.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <Message_PrinterOStream.hxx>
#include <mutex>
#include <Poly_Triangulation.hxx>
#include <STEPControl_Reader.hxx>
#include <STEPControl_Writer.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>
#include <Standard_Failure.hxx>
#include <Standard_Version.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <NCollection_IndexedMap.hxx>
#include <TopTools_ListOfShape.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shape.hxx>
#include <GeomFill_Trihedron.hxx>
#include <TopoDS_Wire.hxx>
#include <gp_Ax1.hxx>
#include <gp_Ax2.hxx>
#include <gp_Ax3.hxx>
#include <gp_Circ.hxx>
#include <gp_GTrsf.hxx>
#include <gp_Pln.hxx>
#include <gp_Pnt.hxx>
#include <gp_Trsf.hxx>

using ShapeMap = NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>;

struct RvShape {
  TopoDS_Shape shape;
};

namespace {

thread_local std::string g_error;

RvShape* wrap(const TopoDS_Shape& s) {
  if (s.IsNull()) {
    g_error = "operation produced an empty shape";
    return nullptr;
  }
  return new RvShape{s};
}

// OCCT prints progress to stdout by default; the app reports errors itself.
void quiet() {
  static std::once_flag once;
  std::call_once(once, [] { Message::DefaultMessenger()->RemovePrinters(STANDARD_TYPE(Message_PrinterOStream)); });
}

template <typename F>
RvShape* guard(F f) {
  quiet();
  g_error.clear();
  try {
    return f();
  } catch (const Standard_Failure& e) {
    g_error = e.what() && *e.what() ? e.what() : "OpenCascade operation failed";
  } catch (const std::exception& e) {
    g_error = e.what();
  } catch (...) {
    g_error = "unknown OpenCascade error";
  }
  return nullptr;
}

gp_Ax2 axis(const double* a) { return gp_Ax2(gp_Pnt(a[0], a[1], a[2]), gp_Dir(a[3], a[4], a[5])); }

TopoDS_Shape unify(const TopoDS_Shape& s) {
  ShapeUpgrade_UnifySameDomain u(s, true, true, false);
  u.Build();
  return u.Shape();
}

ShapeMap edgeMap(const TopoDS_Shape& s) {
  ShapeMap m;
  TopExp::MapShapes(s, TopAbs_EDGE, m);
  return m;
}

// Reads one wire (a loop of line/arc/circle segments) from profile data.
TopoDS_Wire wireFromData(const std::function<double()>& next) {
  const int segs = static_cast<int>(next());
  BRepBuilderAPI_MakeWire mw;
  for (int k = 0; k < segs; ++k) {
    const int type = static_cast<int>(next());
    if (type == 0) {
      gp_Pnt a(next(), next(), next()), b(next(), next(), next());
      if (a.Distance(b) < 1e-12) continue;
      mw.Add(BRepBuilderAPI_MakeEdge(a, b).Edge());
    } else if (type == 1) {
      gp_Pnt a(next(), next(), next()), m(next(), next(), next()), b(next(), next(), next());
      mw.Add(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(a, m, b).Value()).Edge());
    } else if (type == 2) {
      gp_Pnt c(next(), next(), next());
      gp_Dir n(next(), next(), next());
      const double r = next();
      mw.Add(BRepBuilderAPI_MakeEdge(gp_Circ(gp_Ax2(c, n), r)).Edge());
    } else {
      throw Standard_Failure("unknown profile segment type");
    }
  }
  if (!mw.IsDone()) throw Standard_Failure("profile loop is not connected");
  return mw.Wire();
}

}  // namespace

extern "C" {

const char* rv_last_error(void) { return g_error.c_str(); }
const char* rv_version(void) { return OCC_VERSION_COMPLETE; }
void rv_free(RvShape* s) { delete s; }
void rv_free_buffer(void* p) { std::free(p); }

RvShape* rv_from_brep(const char* data, int64_t len) {
  return guard([&] {
    std::istringstream in(std::string(data, static_cast<size_t>(len)));
    TopoDS_Shape s;
    BRep_Builder b;
    BRepTools::Read(s, in, b);
    return wrap(s);
  });
}

char* rv_to_brep(const RvShape* s, int64_t* len) {
  g_error.clear();
  try {
    std::ostringstream out;
    BRepTools::Write(s->shape, out);
    const std::string str = out.str();
    char* buf = static_cast<char*>(std::malloc(str.size() + 1));
    std::memcpy(buf, str.c_str(), str.size() + 1);
    *len = static_cast<int64_t>(str.size());
    return buf;
  } catch (const Standard_Failure& e) {
    g_error = e.what();
  }
  return nullptr;
}

RvShape* rv_box(double x, double y, double z, double dx, double dy, double dz) {
  return guard([&] { return wrap(BRepPrimAPI_MakeBox(gp_Pnt(x, y, z), dx, dy, dz).Shape()); });
}

RvShape* rv_cylinder(const double* ax, double radius, double height) {
  return guard([&] { return wrap(BRepPrimAPI_MakeCylinder(axis(ax), radius, height).Shape()); });
}

RvShape* rv_cone(const double* ax, double r1, double r2, double height) {
  return guard([&] { return wrap(BRepPrimAPI_MakeCone(axis(ax), r1, r2, height).Shape()); });
}

RvShape* rv_sphere(double cx, double cy, double cz, double radius) {
  return guard([&] { return wrap(BRepPrimAPI_MakeSphere(gp_Pnt(cx, cy, cz), radius).Shape()); });
}

RvShape* rv_torus(const double* ax, double major, double minor) {
  return guard([&] { return wrap(BRepPrimAPI_MakeTorus(axis(ax), major, minor).Shape()); });
}

RvShape* rv_wedge(double x, double y, double z, double dx, double dy, double dz) {
  // AutoCAD WEDGE: slopes from full height at x to zero at x + dx.
  return guard([&] {
    gp_Ax2 a(gp_Pnt(x, y, z), gp_Dir(0, -1, 0), gp_Dir(1, 0, 0));
    return wrap(BRepPrimAPI_MakeWedge(a, dx, dz, dy, 0).Shape());
  });
}


RvShape* rv_face(const double* d, int64_t len) {
  return guard([&]() -> RvShape* {
    int64_t i = 0;
    auto next = [&]() {
      if (i >= len) throw Standard_Failure("truncated profile data");
      return d[i++];
    };
    const int loops = static_cast<int>(next());
    std::vector<TopoDS_Wire> wires;
    for (int l = 0; l < loops; ++l) {
      wires.push_back(wireFromData(next));
    }
    if (wires.empty()) throw Standard_Failure("profile has no loops");
    BRepBuilderAPI_MakeFace mf(wires[0], true);
    if (!mf.IsDone()) throw Standard_Failure("profile is not planar or not closed");
    for (size_t w = 1; w < wires.size(); ++w) {
      TopoDS_Wire hole = wires[w];
      hole.Reverse();
      mf.Add(hole);
    }
    return wrap(mf.Face());
  });
}

// Loft through cross-section wires: [nSections][per section: segs + segments].
RvShape* rv_loft(const double* d, int64_t len, int ruled) {
  return guard([&]() -> RvShape* {
    int64_t i = 0;
    auto next = [&]() {
      if (i >= len) throw Standard_Failure("truncated profile data");
      return d[i++];
    };
    const int sections = static_cast<int>(next());
    if (sections < 2) throw Standard_Failure("loft needs at least two sections");
    BRepOffsetAPI_ThruSections loft(true, ruled != 0);
    for (int l = 0; l < sections; ++l) {
      loft.AddWire(wireFromData(next));
    }
    loft.Build();
    if (!loft.IsDone()) throw Standard_Failure("loft failed");
    return wrap(loft.Shape());
  });
}

// Sweeps a face along a path wire ([nSegs][segments]). The profile's center
// is moved to the path start.
RvShape* rv_sweep(const RvShape* profile, const double* d, int64_t len) {
  return guard([&]() -> RvShape* {
    int64_t i = 0;
    auto next = [&]() {
      if (i >= len) throw Standard_Failure("truncated profile data");
      return d[i++];
    };
    TopoDS_Wire spine = wireFromData(next);
    gp_Pnt start;
    gp_Vec tangent;
    {
      BRepTools_WireExplorer ex(spine);
      if (!ex.More()) throw Standard_Failure("sweep path is empty");
      const BRepAdaptor_Curve c(ex.Current());
      c.D1(c.FirstParameter(), start, tangent);
      if (tangent.Magnitude() < 1e-12) throw Standard_Failure("sweep path has no direction");
    }
    Bnd_Box bb;
    BRepBndLib::Add(profile->shape, bb);
    if (bb.IsVoid()) throw Standard_Failure("empty sweep profile");
    const gp_Pnt c0 = bb.CornerMin().Translated(gp_Vec(bb.CornerMin(), bb.CornerMax()) * 0.5);
    // The profile must stand perpendicular to the spine's start tangent:
    // map its plane normal onto the tangent (a face drawn flat and swept
    // along an in-plane path would otherwise collapse to zero thickness).
    // Non-planar profiles just translate their center to the start.
    gp_Vec normal(tangent);
    if (profile->shape.ShapeType() == TopAbs_FACE) {
      const BRepAdaptor_Surface surf(TopoDS::Face(profile->shape), true);
      if (surf.GetType() == GeomAbs_Plane) {
        gp_Dir n = surf.Plane().Axis().Direction();
        if (profile->shape.Orientation() == TopAbs_REVERSED) n.Reverse();
        normal = gp_Vec(n);
      }
    }
    gp_Trsf t;
    t.SetDisplacement(gp_Ax3(c0, gp_Dir(normal)), gp_Ax3(start, gp_Dir(tangent)));
    const TopoDS_Shape atStart = BRepBuilderAPI_Transform(profile->shape, t).Shape();
    // Pipe per face wire, then cut the hole sweeps back out: MakePipeShell
    // handles sharp-corner transitions correctly where MakePipe loses
    // volume, and per-wire sweeping keeps profiles with holes exact.
    auto sweepWire = [&](const TopoDS_Wire& w) -> TopoDS_Shape {
      BRepOffsetAPI_MakePipeShell pipe(spine);
      pipe.SetMode(GeomFill_IsCorrectedFrenet);
      pipe.SetTransitionMode(BRepBuilderAPI_RoundCorner);
      pipe.Add(w);
      pipe.Build();
      if (!pipe.IsDone()) throw Standard_Failure("sweep failed");
      if (!pipe.MakeSolid()) throw Standard_Failure("sweep did not produce a solid");
      return pipe.Shape();
    };
    if (profile->shape.ShapeType() == TopAbs_FACE) {
      const TopoDS_Face& face = TopoDS::Face(atStart);
      TopoDS_Shape solid = sweepWire(BRepTools::OuterWire(face));
      for (TopExp_Explorer e(face, TopAbs_WIRE); e.More(); e.Next()) {
        const TopoDS_Wire& w = TopoDS::Wire(e.Current());
        if (w.IsSame(BRepTools::OuterWire(face))) continue;
        BRepAlgoAPI_Cut cut(solid, sweepWire(w));
        if (cut.IsDone() && !cut.HasErrors()) solid = cut.Shape();
      }
      return wrap(unify(solid));
    }
    return wrap(unify(sweepWire(BRepTools::OuterWire(TopoDS::Face(atStart)))));
  });
}

RvShape* rv_shell(const RvShape* s, double thickness) {
  return guard([&]() -> RvShape* {
    // Hollow = original minus an inward offset copy (MakeThickSolid's
    // no-opening path only returns the offset solid on OCCT 8).
    BRepOffsetAPI_MakeOffsetShape off;
    off.PerformByJoin(s->shape, thickness, 1e-6);
    if (!off.IsDone()) throw Standard_Failure("shell failed (thickness too large?)");
    const TopoDS_Shape& inner = off.Shape();
    if (thickness < 0) {
      BRepAlgoAPI_Cut cut(s->shape, inner);
      if (!cut.IsDone() || cut.HasErrors()) throw Standard_Failure("shell cut failed");
      return wrap(unify(cut.Shape()));
    }
    // Positive thickness: grow outward, then subtract the original.
    BRepAlgoAPI_Cut cut(inner, s->shape);
    if (!cut.IsDone() || cut.HasErrors()) throw Standard_Failure("shell cut failed");
    return wrap(unify(cut.Shape()));
  });
}

// Layered shell: hollow with side walls |wall| thick and top/bottom caps of
// `top`/`bottom` thickness along world Z. A cap of 0 opens that end.
RvShape* rv_shell_layers(const RvShape* s, double wall, double top, double bottom) {
  return guard([&]() -> RvShape* {
    Bnd_Box bb;
    BRepBndLib::Add(s->shape, bb);
    if (bb.IsVoid()) throw Standard_Failure("shell: empty shape");
    double xmin, ymin, zmin, xmax, ymax, zmax;
    bb.Get(xmin, ymin, zmin, xmax, ymax, zmax);
    const double aw = std::abs(wall);
    if (aw < 1e-12) throw Standard_Failure("shell: zero wall thickness");
    const double ztol = (zmax - zmin) * 1e-6 + 1e-9;
    const bool openTop = top <= 0, openBot = bottom <= 0;

    // Flat faces at the Z extremes: removing them opens that end with
    // full-height walls.
    TopTools_ListOfShape removed;
    bool topFace = false, botFace = false;
    for (TopExp_Explorer e(s->shape, TopAbs_FACE); e.More(); e.Next()) {
      const TopoDS_Face& f = TopoDS::Face(e.Current());
      BRepAdaptor_Surface surf(f, true);
      if (surf.GetType() != GeomAbs_Plane) continue;
      gp_Dir n = surf.Plane().Axis().Direction();
      if (f.Orientation() == TopAbs_REVERSED) n.Reverse();
      Bnd_Box fb;
      BRepBndLib::Add(f, fb);
      double fx0, fy0, fz0, fx1, fy1, fz1;
      fb.Get(fx0, fy0, fz0, fx1, fy1, fz1);
      if (n.Z() > 1 - 1e-6 && fz1 >= zmax - ztol) {
        topFace = true;
        removed.Append(f);
      } else if (n.Z() < -1 + 1e-6 && fz0 <= zmin + ztol) {
        botFace = true;
        removed.Append(f);
      }
    }

    TopoDS_Shape result;
    if (!removed.IsEmpty()) {
      BRepOffsetAPI_MakeThickSolid mk;
      mk.MakeThickSolidByJoin(s->shape, removed, wall, 1e-6);
      if (!mk.IsDone()) throw Standard_Failure("shell failed (thickness too large?)");
      result = mk.Shape();
    } else {
      BRepOffsetAPI_MakeOffsetShape off;
      off.PerformByJoin(s->shape, wall, 1e-6);
      if (!off.IsDone()) throw Standard_Failure("shell failed (thickness too large?)");
      BRepAlgoAPI_Cut cut(wall < 0 ? s->shape : off.Shape(), wall < 0 ? off.Shape() : s->shape);
      if (!cut.IsDone() || cut.HasErrors()) throw Standard_Failure("shell cut failed");
      result = cut.Shape();
    }

    const double eps = (xmax - xmin + ymax - ymin) * 0.01 + 1;
    auto slab = [&](double z0, double z1) {
      return BRepPrimAPI_MakeBox(gp_Pnt(xmin - eps, ymin - eps, z0), gp_Pnt(xmax + eps, ymax + eps, z1)).Shape();
    };
    auto cutSlab = [&](double z0, double z1) {
      BRepAlgoAPI_Cut c(result, slab(z0, z1));
      if (c.IsDone() && !c.HasErrors()) result = c.Shape();
    };
    auto capSlab = [&](double z0, double z1) {
      BRepAlgoAPI_Common c(s->shape, slab(z0, z1));
      if (!c.IsDone()) throw Standard_Failure("shell cap failed");
      BRepAlgoAPI_Fuse f(result, c.Shape());
      if (!f.IsDone() || f.HasErrors()) throw Standard_Failure("shell cap failed");
      result = f.Shape();
    };

    // Ends with no flat face to remove: cut a slab at the void ceiling
    // (~zmax - |wall|) to force the opening / reset the cap depth.
    if (openTop && !topFace) cutSlab(zmax - aw, zmax + eps);
    if (openBot && !botFace) cutSlab(zmin - eps, zmin + aw);
    if (top > 0) {
      if (!topFace && top < aw) cutSlab(zmax - aw, zmax + eps);
      capSlab(zmax - top, zmax + eps);
    }
    if (bottom > 0) {
      if (!botFace && bottom < aw) cutSlab(zmin - eps, zmin + aw);
      capSlab(zmin - eps, zmin + bottom);
    }
    return wrap(unify(result));
  });
}

// Half-space clip: keeps the part of s on the +normal side (keep > 0) or
// -normal side (keep < 0) of the plane through origin.
RvShape* rv_slice(const RvShape* s, const double* p6, int keep) {
  return guard([&]() -> RvShape* {
    const gp_Pnt o(p6[0], p6[1], p6[2]);
    const gp_Dir n(p6[3], p6[4], p6[5]);
    Bnd_Box bb;
    BRepBndLib::Add(s->shape, bb);
    if (bb.IsVoid()) throw Standard_Failure("nothing to slice");
    // The clip box must cover the whole solid: size it by the farthest
    // bbox corner from the plane origin.
    double L = 0;
    for (int i = 0; i < 8; ++i) {
      L = std::max(L, o.Distance(bb.CornerMin()
          .Translated(gp_Vec((i & 1) ? bb.CornerMax().X() - bb.CornerMin().X() : 0,
                             (i & 2) ? bb.CornerMax().Y() - bb.CornerMin().Y() : 0,
                             (i & 4) ? bb.CornerMax().Z() - bb.CornerMin().Z() : 0))));
    }
    L = L * 2 + 1;
    const gp_Ax3 ax(o, n);
    const gp_Vec xv(ax.XDirection()), yv(ax.YDirection()), nv(n);
    const gp_Pnt lo = o.Translated(-xv * L - yv * L - nv * (keep > 0 ? 0 : L));
    const TopoDS_Solid half = BRepPrimAPI_MakeBox(gp_Ax2(lo, n), 2 * L, 2 * L, L).Solid();
    BRepAlgoAPI_Common com(s->shape, half);
    if (!com.IsDone() || com.HasErrors()) throw Standard_Failure("slice failed");
    if (!TopExp_Explorer(com.Shape(), TopAbs_SOLID).More()) {
      throw Standard_Failure("slice result is empty (plane does not cut the solid on this side)");
    }
    return wrap(unify(com.Shape()));
  });
}

// Splits the solid s along the tool shape (a face or solid), returning a
// compound of the resulting solids.
RvShape* rv_split(const RvShape* s, const RvShape* tool) {
  return guard([&]() -> RvShape* {
    BRepAlgoAPI_Splitter splitter;
    TopTools_ListOfShape args, tools;
    args.Append(s->shape);
    tools.Append(tool->shape);
    splitter.SetArguments(args);
    splitter.SetTools(tools);
    splitter.Build();
    if (!splitter.IsDone() || splitter.HasErrors()) throw Standard_Failure("split failed");
    int before = 0;
    for (TopExp_Explorer e(s->shape, TopAbs_SOLID); e.More(); e.Next()) ++before;
    int after = 0;
    for (TopExp_Explorer e(splitter.Shape(), TopAbs_SOLID); e.More(); e.Next()) ++after;
    if (after <= before) throw Standard_Failure("the tool does not split the solid");
    return wrap(unify(splitter.Shape()));
  });
}

// The 1-based face index of s as a standalone shape (tool extraction).
RvShape* rv_face_shape(const RvShape* s, int32_t face) {
  return guard([&]() -> RvShape* {
    ShapeMap fmap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, fmap);
    if (face < 1 || face > fmap.Extent()) throw Standard_Failure("face index out of range");
    return wrap(TopoDS::Face(fmap(face)));
  });
}

// A single wire (not necessarily closed) from segment data: [nSegs][segs].
RvShape* rv_wire(const double* d, int64_t len) {
  return guard([&]() -> RvShape* {
    size_t i = 0;
    std::function<double()> next = [&]() {
      if (i >= static_cast<size_t>(len)) throw Standard_Failure("profile data truncated");
      return d[i++];
    };
    return wrap(wireFromData(next));
  });
}

// Splits face (1-based index) of s along wire projected onto the solid
// along dir. Only the projections that land on the target face split it.
// Not unified: the split faces are coplanar by construction.
RvShape* rv_split_face(const RvShape* s, int32_t face, const RvShape* wire, const double* d3) {
  return guard([&]() -> RvShape* {
    ShapeMap fmap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, fmap);
    if (face < 1 || face > fmap.Extent()) throw Standard_Failure("face index out of range");
    const TopoDS_Face f = TopoDS::Face(fmap(face));
    BRepProj_Projection proj(wire->shape, s->shape, gp_Dir(d3[0], d3[1], d3[2]));
    BRepFeat_SplitShape splitter(s->shape);
    int added = 0;
    for (; proj.More(); proj.Next()) {
      for (TopExp_Explorer e(proj.Current(), TopAbs_EDGE); e.More(); e.Next()) {
        BRepExtrema_DistShapeShape dist(e.Current(), f);
        if (dist.IsDone() && dist.Value() < 1e-6) {
          splitter.Add(TopoDS::Edge(e.Current()), f);
          ++added;
        }
      }
    }
    if (!added) throw Standard_Failure("the curve does not cross the face");
    splitter.Build();
    if (!splitter.IsDone()) throw Standard_Failure("face split failed");
    return wrap(splitter.Shape());
  });
}

// Section edges where the plane (origin, normal) crosses s.
RvShape* rv_section(const RvShape* s, const double* p6) {
  return guard([&]() -> RvShape* {
    const gp_Pnt o(p6[0], p6[1], p6[2]);
    const gp_Dir n(p6[3], p6[4], p6[5]);
    Bnd_Box bb;
    BRepBndLib::Add(s->shape, bb);
    if (bb.IsVoid()) throw Standard_Failure("nothing to section");
    double x0, y0, z0, x1, y1, z1;
    bb.Get(x0, y0, z0, x1, y1, z1);
    const gp_Pnt cmin(x0, y0, z0), cmax(x1, y1, z1);
    const double L = o.Distance(cmin) + o.Distance(cmax) +
                     cmin.Distance(cmax) + 1;
    const TopoDS_Face plane = BRepBuilderAPI_MakeFace(gp_Pln(o, n), -L, L, -L, L).Face();
    BRepAlgoAPI_Section sec(s->shape, plane);
    sec.Build();
    if (!sec.IsDone()) throw Standard_Failure("section failed");
    if (!TopExp_Explorer(sec.Shape(), TopAbs_EDGE).More()) {
      throw Standard_Failure("section is empty (plane does not cut the solid)");
    }
    return wrap(sec.Shape());
  });
}

// Hidden-line projection of s onto the view plane (origin, x dir, view dir in
// p9). Returns the visible edges; the hidden edges go to hidden_out. Both are
// displaced onto the world XY plane so the result is flat 2D geometry.
RvShape* rv_hlr(const RvShape* s, const double* p9, RvShape** hidden_out) {
  *hidden_out = nullptr;
  return guard([&]() -> RvShape* {
    const gp_Pnt o(p9[0], p9[1], p9[2]);
    const gp_Dir x(p9[3], p9[4], p9[5]);
    const gp_Dir z(p9[6], p9[7], p9[8]);
    const gp_Ax2 cs(o, z, x);
    Handle(HLRBRep_Algo) algo = new HLRBRep_Algo();
    algo->Add(s->shape);
    algo->Projector(HLRAlgo_Projector(cs));
    algo->Update();
    algo->Hide();
    HLRBRep_HLRToShape hlr(algo);
    TopoDS_Compound vis, hid;
    BRep_Builder b;
    b.MakeCompound(vis);
    b.MakeCompound(hid);
    for (const TopoDS_Shape& sh : {hlr.VCompound(), hlr.Rg1LineVCompound(), hlr.OutLineVCompound()}) {
      if (!sh.IsNull()) b.Add(vis, sh);
    }
    for (const TopoDS_Shape& sh : {hlr.HCompound(), hlr.Rg1LineHCompound(), hlr.OutLineHCompound()}) {
      if (!sh.IsNull()) b.Add(hid, sh);
    }
    // Displace the projection plane onto world XY.
    gp_Trsf t;
    t.SetTransformation(cs, gp_Ax2(gp_Pnt(0, 0, 0), gp_Dir(0, 0, 1), gp_Dir(1, 0, 0)));
    const TopLoc_Location loc(t);
    *hidden_out = wrap(hid.Moved(loc));
    return wrap(vis.Moved(loc));
  });
}

// Builds a solid/shell from the IR emitted by the Dart SAT reader. One item
// per line: "face <surf> <rev>", "loop <hole>", "edge <curve>", "end".
// Surfaces: plane o3 n3 u3 | cyl o3 ax3 u3 r | cone o3 ax3 u3 r semi |
// sphere c3 r | torus c3 n3 R r. Curves: line p3 p3 | ellipse c3 n3 m3 rmin |
// ellarc c3 n3 m3 rmin t0 t1 rev.
RvShape* rv_sat(const char* ir) {
  return guard([&]() -> RvShape* {
    std::istringstream in(ir);
    std::string line;
    BRepBuilderAPI_Sewing sewing(1e-6);
    BRep_Builder bb;
    TopoDS_Face curFace;
    std::unique_ptr<BRepBuilderAPI_MakeWire> mkw;
    bool curHole = false;
    auto flushLoop = [&]() {
      if (mkw && !curFace.IsNull() && mkw->IsDone()) {
        TopoDS_Wire w = mkw->Wire();
        if (!w.IsNull() && w.NbChildren() > 0) {
          if (curHole) w.Reverse();
          bb.Add(curFace, w);
        }
      }
      mkw.reset();
    };
    bool faceRev = false;
    auto flushFace = [&]() {
      if (curFace.IsNull()) return;
      if (faceRev) curFace.Reverse();
      ShapeFix_Face fix(curFace);
      fix.Perform();
      sewing.Add(fix.Face());
      curFace.Nullify();
    };
    while (std::getline(in, line)) {
      std::istringstream ls(line);
      std::string tag;
      if (!(ls >> tag)) continue;
      if (tag == "end") break;
      if (tag == "face") {
        flushLoop();
        flushFace();
        std::string sk;
        ls >> sk;
        Handle(Geom_Surface) surf;
        if (sk == "plane" || sk == "cyl" || sk == "cone") {
          double o3[3], n3[3], u3[3];
          for (auto& v : o3) ls >> v;
          for (auto& v : n3) ls >> v;
          for (auto& v : u3) ls >> v;
          const gp_Ax3 ax(gp_Pnt(o3[0], o3[1], o3[2]), gp_Dir(n3[0], n3[1], n3[2]), gp_Dir(u3[0], u3[1], u3[2]));
          if (sk == "plane") {
            surf = new Geom_Plane(ax);
          } else {
            double r;
            ls >> r;
            if (sk == "cyl") {
              surf = new Geom_CylindricalSurface(ax, std::abs(r));
            } else {
              double semi;
              ls >> semi;
              surf = new Geom_ConicalSurface(ax, std::abs(semi), std::abs(r));
            }
          }
        } else if (sk == "sphere") {
          double c3[3], r;
          for (auto& v : c3) ls >> v;
          ls >> r;
          surf = new Geom_SphericalSurface(gp_Ax3(gp_Pnt(c3[0], c3[1], c3[2]), gp_Dir(0, 0, 1)), std::abs(r));
        } else if (sk == "torus") {
          double c3[3], n3[3], R, r;
          for (auto& v : c3) ls >> v;
          for (auto& v : n3) ls >> v;
          ls >> R >> r;
          surf = new Geom_ToroidalSurface(gp_Ax3(gp_Pnt(c3[0], c3[1], c3[2]), gp_Dir(n3[0], n3[1], n3[2])), std::abs(R), std::abs(r));
        } else {
          throw Standard_Failure("rv_sat: bad surface");
        }
        int rev = 0;
        ls >> rev;
        bb.MakeFace(curFace, surf, TopLoc_Location(), 1e-6);
        faceRev = rev != 0;
        continue;
      }
      if (tag == "loop") {
        flushLoop();
        ls >> curHole;
        mkw = std::make_unique<BRepBuilderAPI_MakeWire>();
        continue;
      }
      if (tag == "edge" && mkw) {
        std::string ck;
        ls >> ck;
        if (ck == "line") {
          double p[6];
          for (auto& v : p) ls >> v;
          mkw->Add(BRepBuilderAPI_MakeEdge(gp_Pnt(p[0], p[1], p[2]), gp_Pnt(p[3], p[4], p[5])).Edge());
          if (!mkw->IsDone()) throw Standard_Failure("rv_sat: wire add failed (line)");
          continue;
        }
        double c3[3], n3[3], m3[3], rmin;
        for (auto& v : c3) ls >> v;
        for (auto& v : n3) ls >> v;
        for (auto& v : m3) ls >> v;
        ls >> rmin;
        const gp_Vec m(m3[0], m3[1], m3[2]);
        const double rMaj = m.Magnitude();
        const gp_Ax2 ax(gp_Pnt(c3[0], c3[1], c3[2]), gp_Dir(n3[0], n3[1], n3[2]), gp_Dir(m.Normalized()));
        Handle(Geom_Curve) gc;
        if (std::abs(rmin - rMaj) < 1e-7 * rMaj) {
          gc = new Geom_Circle(gp_Circ(ax, rMaj));
        } else {
          gc = new Geom_Ellipse(gp_Elips(ax, rMaj, rmin));
        }
        if (ck == "ellipse") {
          // A full closed curve: MakeEdge(curve) yields an edge with no
          // vertices, which breaks MakeWire — bind both ends to one vertex.
          const TopoDS_Vertex v = BRepBuilderAPI_MakeVertex(gc->Value(0.0));
          BRepBuilderAPI_MakeEdge me(gc, v, v);
          if (!me.IsDone()) throw Standard_Failure("rv_sat: closed edge failed");
          mkw->Add(me.Edge());
          if (!mkw->IsDone()) throw Standard_Failure("rv_sat: wire add failed (ellipse)");
          continue;
        }
        double t0, t1;
        int erev;
        ls >> t0 >> t1 >> erev;
        TopoDS_Edge e = t1 >= t0 ? BRepBuilderAPI_MakeEdge(gc, t0, t1).Edge() : BRepBuilderAPI_MakeEdge(gc, t1, t0).Edge();
        if ((t1 < t0) != (erev != 0)) e.Reverse();
        mkw->Add(e);
        if (!mkw->IsDone()) throw Standard_Failure("rv_sat: wire add failed (ellarc)");
        continue;
      }
    }
    flushLoop();
    flushFace();
    sewing.Perform();
    const TopoDS_Shape sewn = sewing.SewedShape();
    if (sewn.IsNull()) throw Standard_Failure("rv_sat: no faces");
    for (TopExp_Explorer ex(sewn, TopAbs_SHELL); ex.More(); ex.Next()) {
      BRepBuilderAPI_MakeSolid ms(TopoDS::Shell(ex.Current()));
      if (ms.IsDone()) {
        ShapeFix_Solid sfix(ms.Solid());
        sfix.Perform();
        return wrap(sfix.Solid());
      }
    }
    return wrap(sewn);
  });
}

RvShape* rv_extrude(const RvShape* p, double dx, double dy, double dz, double taper) {
  return guard([&]() -> RvShape* {
    const gp_Vec v(dx, dy, dz);
    if (std::abs(taper) < 1e-12) return wrap(BRepPrimAPI_MakePrism(p->shape, v).Shape());
    // Tapered: loft from the profile to an inward offset copy.
    TopoDS_Face face = TopoDS::Face(p->shape);
    TopoDS_Wire outer = BRepTools::OuterWire(face);
    int holes = 0;
    for (TopExp_Explorer e(face, TopAbs_WIRE); e.More(); e.Next()) ++holes;
    if (holes > 1) throw Standard_Failure("tapered extrusion of profiles with holes is not supported");
    BRepOffsetAPI_MakeOffset off(outer, GeomAbs_Intersection);
    off.Perform(-v.Magnitude() * std::tan(taper));
    if (!off.IsDone()) throw Standard_Failure("taper angle too large for this profile");
    gp_Trsf t;
    t.SetTranslation(v);
    TopoDS_Shape top = BRepBuilderAPI_Transform(off.Shape(), t).Shape();
    BRepOffsetAPI_ThruSections loft(true, true);
    loft.AddWire(outer);
    loft.AddWire(TopoDS::Wire(top));
    loft.Build();
    return wrap(loft.Shape());
  });
}

RvShape* rv_revolve(const RvShape* p, const double* ax, double angle) {
  return guard([&] {
    gp_Ax1 a(gp_Pnt(ax[0], ax[1], ax[2]), gp_Dir(ax[3], ax[4], ax[5]));
    return wrap(BRepPrimAPI_MakeRevol(p->shape, a, angle).Shape());
  });
}

RvShape* rv_boolean(const RvShape* a, const RvShape* b, int op) {
  return guard([&]() -> RvShape* {
    TopoDS_Shape r;
    bool ok;
    if (op == 0) {
      BRepAlgoAPI_Fuse f(a->shape, b->shape);
      ok = f.IsDone() && !f.HasErrors();
      r = f.Shape();
    } else if (op == 1) {
      BRepAlgoAPI_Cut f(a->shape, b->shape);
      ok = f.IsDone() && !f.HasErrors();
      r = f.Shape();
    } else {
      BRepAlgoAPI_Common f(a->shape, b->shape);
      ok = f.IsDone() && !f.HasErrors();
      r = f.Shape();
    }
    if (!ok) throw Standard_Failure("boolean operation failed");
    return wrap(unify(r));
  });
}

// Builds a solid from a triangle soup: each triangle becomes a planar
// polygonal face, all faces are sewn into shells at `tol`, closed shells are
// wrapped into solids. Throws when nothing solid comes out (open mesh).
// pos is nv x,y,z triples; idx is 3 vertex indices per triangle.
RvShape* rv_mesh_solid(const double* pos, int64_t nv, const int32_t* idx, int64_t ni, double tol) {
  return guard([&]() -> RvShape* {
    BRepBuilderAPI_Sewing sewing(tol);
    int made = 0;
    for (int64_t t = 0; t + 2 < ni; t += 3) {
      const int64_t i0 = int64_t(idx[t]) * 3, i1 = int64_t(idx[t + 1]) * 3, i2 = int64_t(idx[t + 2]) * 3;
      if (i0 < 0 || i1 < 0 || i2 < 0 || i0 + 2 >= nv * 3 || i1 + 2 >= nv * 3 || i2 + 2 >= nv * 3) {
        throw Standard_Failure("rv_mesh_solid: index out of range");
      }
      const gp_Pnt p0(pos[i0], pos[i0 + 1], pos[i0 + 2]);
      const gp_Pnt p1(pos[i1], pos[i1 + 1], pos[i1 + 2]);
      const gp_Pnt p2(pos[i2], pos[i2 + 1], pos[i2 + 2]);
      if (p0.SquareDistance(p1) < 1e-20 || p1.SquareDistance(p2) < 1e-20 || p2.SquareDistance(p0) < 1e-20) continue;
      BRepBuilderAPI_MakePolygon poly(p0, p1, p2, Standard_True);
      if (!poly.IsDone()) continue;
      BRepBuilderAPI_MakeFace mkf(poly.Wire(), Standard_True);
      if (mkf.IsDone()) {
        sewing.Add(mkf.Face());
        ++made;
      }
    }
    if (made == 0) throw Standard_Failure("rv_mesh_solid: no usable triangles");
    sewing.Perform();
    TopoDS_Shape sewn = sewing.SewedShape();
    if (sewn.IsNull()) throw Standard_Failure("rv_mesh_solid: sewing produced nothing");
    BRep_Builder bb;
    TopoDS_Compound solids;
    bb.MakeCompound(solids);
    int closed = 0;
    TopoDS_Shape first;
    for (TopExp_Explorer ex(sewn, TopAbs_SHELL); ex.More(); ex.Next()) {
      const TopoDS_Shell shell = TopoDS::Shell(ex.Current());
      ShapeAnalysis_Shell check;
      check.LoadShells(shell);
      check.CheckOrientedShells(shell, Standard_True);
      if (check.HasFreeEdges()) continue; // open shell — mesh is not closed
      BRepBuilderAPI_MakeSolid ms(shell);
      if (!ms.IsDone()) continue;
      ShapeFix_Solid sfix(ms.Solid());
      sfix.Perform();
      if (first.IsNull()) first = sfix.Solid();
      bb.Add(solids, sfix.Solid());
      ++closed;
    }
    if (closed == 0) throw Standard_Failure("rv_mesh_solid: mesh is not closed");
    // Merge the per-triangle faces back into their shared surfaces.
    ShapeUpgrade_UnifySameDomain unify(closed == 1 ? first : TopoDS_Shape(solids), true, true, false);
    unify.Build();
    return wrap(unify.Shape());
  });
}

// Joins coplanar faces of a solid into one: fuses the selected faces (they
// must lie on the same plane and share edges), then resews the remaining
// faces together with the fused face into a closed solid. faces are 1-based
// TopExp::MapShapes(FACE) indices.
RvShape* rv_join_faces(const RvShape* s, const int32_t* faces, int32_t n, double tol) {
  return guard([&]() -> RvShape* {
    if (n < 2) throw Standard_Failure("select at least two faces to join");
    TopExp_Explorer sols(s->shape, TopAbs_SOLID);
    if (!sols.More() || (sols.Next(), sols.More())) {
      throw Standard_Failure("join faces works on a single solid");
    }
    ShapeMap fmap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, fmap);
    std::vector<TopoDS_Face> sel;
    for (int32_t i = 0; i < n; ++i) {
      if (faces[i] < 1 || faces[i] > fmap.Extent()) throw Standard_Failure("face index out of range");
      sel.push_back(TopoDS::Face(fmap(faces[i])));
    }
    // All selected faces must be planar and on the same plane.
    const BRepAdaptor_Surface ref(sel[0], true);
    if (ref.GetType() != GeomAbs_Plane) throw Standard_Failure("only planar faces can be joined");
    const gp_Pln pln = ref.Plane();
    const gp_Pnt p0 = pln.Location();
    const gp_Dir n0 = pln.Axis().Direction();
    for (const auto& f : sel) {
      const BRepAdaptor_Surface surf(f, true);
      if (surf.GetType() != GeomAbs_Plane) throw Standard_Failure("only planar faces can be joined");
      const gp_Pln p = surf.Plane();
      if (!p.Axis().Direction().IsParallel(n0, 1e-6) || p.Distance(p0) > tol) {
        throw Standard_Failure("the selected faces are not coplanar");
      }
    }
    // Unify the selected faces: a shell of just them merges into a single
    // face only when they are connected by shared edges.
    BRep_Builder bb;
    TopoDS_Shell selShell;
    bb.MakeShell(selShell);
    for (const auto& f : sel) bb.Add(selShell, f);
    ShapeUpgrade_UnifySameDomain selUnify(selShell, true, true, false);
    selUnify.Build();
    TopoDS_Face merged;
    int faceCount = 0;
    for (TopExp_Explorer ex(selUnify.Shape(), TopAbs_FACE); ex.More(); ex.Next(), ++faceCount) {
      merged = TopoDS::Face(ex.Current());
    }
    if (faceCount != 1) throw Standard_Failure("the selected faces do not share edges");
    // Resew: every unselected face plus the merged one.
    BRepBuilderAPI_Sewing sewing(tol);
    for (int32_t i = 1; i <= fmap.Extent(); ++i) {
      if (std::find(faces, faces + n, i) == faces + n) sewing.Add(TopoDS::Face(fmap(i)));
    }
    sewing.Add(merged);
    sewing.Perform();
    const TopoDS_Shape sewn = sewing.SewedShape();
    if (sewn.IsNull()) throw Standard_Failure("join produced nothing");
    for (TopExp_Explorer ex(sewn, TopAbs_SHELL); ex.More(); ex.Next()) {
      BRepBuilderAPI_MakeSolid ms(TopoDS::Shell(ex.Current()));
      if (ms.IsDone()) {
        ShapeFix_Solid sfix(ms.Solid());
        sfix.Perform();
        ShapeUpgrade_UnifySameDomain unify(sfix.Solid(), true, true, false);
        unify.Build();
        return wrap(unify.Shape());
      }
    }
    throw Standard_Failure("join produced no closed shell");
  });
}

// Moves planar faces along their own normals: sweeps each face by the
// displacement projected on its outward normal and fuses (outward) or cuts
// (inward). faces are 1-based TopExp::MapShapes(FACE) indices, as in the
// per-triangle face ids of rv_mesh.
RvShape* rv_move_face(const RvShape* s, const int32_t* faces, int32_t n, const double* v3) {
  return guard([&]() -> RvShape* {
    const gp_Vec v(v3[0], v3[1], v3[2]);
    ShapeMap fmap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, fmap);
    TopoDS_Shape result = s->shape;
    int moved = 0;
    for (int32_t i = 0; i < n; ++i) {
      if (faces[i] < 1 || faces[i] > fmap.Extent()) throw Standard_Failure("face index out of range");
      const TopoDS_Face& face = TopoDS::Face(fmap(faces[i]));
      BRepAdaptor_Surface surf(face, true);
      if (surf.GetType() != GeomAbs_Plane) throw Standard_Failure("only planar faces can be moved");
      gp_Dir nrm = surf.Plane().Axis().Direction();
      if (face.Orientation() == TopAbs_REVERSED) nrm.Reverse();
      const double d = v.Dot(nrm);
      if (std::abs(d) < 1e-9) continue;
      BRepPrimAPI_MakePrism prism(face, gp_Vec(nrm) * d);
      if (!prism.IsDone()) throw Standard_Failure("face prism failed");
      if (d > 0) {
        BRepAlgoAPI_Fuse f(result, prism.Shape());
        if (!f.IsDone() || f.HasErrors()) throw Standard_Failure("face move failed");
        result = f.Shape();
      } else {
        BRepAlgoAPI_Cut c(result, prism.Shape());
        if (!c.IsDone() || c.HasErrors()) throw Standard_Failure("face move failed");
        result = c.Shape();
      }
      moved++;
    }
    if (!moved) throw Standard_Failure("the direction is parallel to the face(s)");
    return wrap(unify(result));
  });
}

// Tapers faces about a neutral plane through np3 perpendicular to the pull
// direction d3, rotating each face by angle (radians) around its intersection
// with that plane — the classic mold draft. faces are 1-based
// TopExp::MapShapes(FACE) indices, as in rv_move_face.
RvShape* rv_draft(const RvShape* s, const int32_t* faces, int32_t n,
                  const double* d3, double angle, const double* np3) {
  return guard([&]() -> RvShape* {
    const gp_Dir dir(d3[0], d3[1], d3[2]);
    const gp_Pln neutral(gp_Pnt(np3[0], np3[1], np3[2]), dir);
    ShapeMap fmap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, fmap);
    BRepOffsetAPI_DraftAngle mk(s->shape);
    for (int32_t i = 0; i < n; ++i) {
      if (faces[i] < 1 || faces[i] > fmap.Extent()) throw Standard_Failure("face index out of range");
      mk.Add(TopoDS::Face(fmap(faces[i])), dir, angle, neutral);
    }
    mk.Build();
    if (!mk.IsDone()) throw Standard_Failure("draft failed (check angle and pull direction)");
    return wrap(unify(mk.Shape()));
  });
}

RvShape* rv_fillet(const RvShape* s, const int32_t* edges, int32_t n, double radius) {
  return guard([&] {
    const auto map = edgeMap(s->shape);
    BRepFilletAPI_MakeFillet mk(s->shape);
    for (int32_t i = 0; i < n; ++i) {
      if (edges[i] < 1 || edges[i] > map.Extent()) throw Standard_Failure("edge index out of range");
      mk.Add(radius, TopoDS::Edge(map(edges[i])));
    }
    mk.Build();
    if (!mk.IsDone()) throw Standard_Failure("fillet failed (radius too large?)");
    return wrap(mk.Shape());
  });
}

RvShape* rv_chamfer(const RvShape* s, const int32_t* edges, int32_t n, double distance) {
  return guard([&] {
    const auto map = edgeMap(s->shape);
    BRepFilletAPI_MakeChamfer mk(s->shape);
    for (int32_t i = 0; i < n; ++i) {
      if (edges[i] < 1 || edges[i] > map.Extent()) throw Standard_Failure("edge index out of range");
      mk.Add(distance, TopoDS::Edge(map(edges[i])));
    }
    mk.Build();
    if (!mk.IsDone()) throw Standard_Failure("chamfer failed (distance too large?)");
    return wrap(mk.Shape());
  });
}

RvShape* rv_transform(const RvShape* s, const double* m) {
  return guard([&]() -> RvShape* {
    gp_Trsf t;
    try {
      t.SetValues(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], m[11]);
      return wrap(BRepBuilderAPI_Transform(s->shape, t, true).Shape());
    } catch (const Standard_Failure&) {
      // Non-similarity (e.g. non-uniform scale): general transform.
      gp_GTrsf g;
      g.SetValue(1, 1, m[0]); g.SetValue(1, 2, m[1]); g.SetValue(1, 3, m[2]); g.SetValue(1, 4, m[3]);
      g.SetValue(2, 1, m[4]); g.SetValue(2, 2, m[5]); g.SetValue(2, 3, m[6]); g.SetValue(2, 4, m[7]);
      g.SetValue(3, 1, m[8]); g.SetValue(3, 2, m[9]); g.SetValue(3, 3, m[10]); g.SetValue(3, 4, m[11]);
      return wrap(BRepBuilderAPI_GTransform(s->shape, g, true).Shape());
    }
  });
}

RvShape* rv_compound(const RvShape* const* shapes, int32_t n) {
  return guard([&] {
    TopoDS_Compound c;
    BRep_Builder b;
    b.MakeCompound(c);
    for (int32_t i = 0; i < n; ++i) b.Add(c, shapes[i]->shape);
    return wrap(c);
  });
}

int32_t rv_count(const RvShape* s, int32_t kind) {
  const TopAbs_ShapeEnum t[] = {TopAbs_SOLID, TopAbs_FACE, TopAbs_EDGE, TopAbs_VERTEX};
  if (kind < 0 || kind > 3) return -1;
  ShapeMap m;
  TopExp::MapShapes(s->shape, t[kind], m);
  return m.Extent();
}

int32_t rv_is_valid(const RvShape* s) {
  try {
    return BRepCheck_Analyzer(s->shape).IsValid() ? 1 : 0;
  } catch (...) {
    return 0;
  }
}

RvShape* rv_sub_solid(const RvShape* s, int32_t index) {
  return guard([&]() -> RvShape* {
    ShapeMap m;
    TopExp::MapShapes(s->shape, TopAbs_SOLID, m);
    if (index < 1 || index > m.Extent()) throw Standard_Failure("solid index out of range");
    return wrap(m(index));
  });
}

int32_t rv_mass(const RvShape* s, double* out) {
  g_error.clear();
  try {
    GProp_GProps vol, surf;
    BRepGProp::VolumeProperties(s->shape, vol);
    BRepGProp::SurfaceProperties(s->shape, surf);
    out[0] = vol.Mass();
    out[1] = surf.Mass();
    const gp_Pnt c = vol.Mass() > 0 ? vol.CentreOfMass() : surf.CentreOfMass();
    out[2] = c.X(); out[3] = c.Y(); out[4] = c.Z();
    const gp_Mat I = vol.MatrixOfInertia();
    out[5] = I(1, 1); out[6] = I(2, 2); out[7] = I(3, 3);
    out[8] = I(1, 2); out[9] = I(1, 3); out[10] = I(2, 3);
    Bnd_Box box;
    BRepBndLib::AddOptimal(s->shape, box, false, false);
    if (box.IsVoid()) {
      for (int k = 11; k < 17; ++k) out[k] = 0;
    } else {
      box.Get(out[11], out[12], out[13], out[14], out[15], out[16]);
    }
    return 1;
  } catch (const Standard_Failure& e) {
    g_error = e.what();
    return 0;
  }
}

int32_t rv_mesh(const RvShape* s, double linear, double angular,
                double** positions, int32_t* vertexCount,
                uint32_t** indices, int32_t* triangleCount,
                uint32_t** faces,
                double** edgePoints, int32_t** edgeCounts, int32_t** edgeIds, int32_t* edgeCount) {
  g_error.clear();
  try {
    BRepMesh_IncrementalMesh mesher(s->shape, linear, false, angular, true);
    std::vector<double> pos;
    std::vector<uint32_t> idx, fid;
    ShapeMap faceMap;
    TopExp::MapShapes(s->shape, TopAbs_FACE, faceMap);
    for (int f = 1; f <= faceMap.Extent(); ++f) {
      const TopoDS_Face& face = TopoDS::Face(faceMap(f));
      TopLoc_Location loc;
      Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(face, loc);
      if (tri.IsNull()) continue;
      const gp_Trsf tr = loc.Transformation();
      const uint32_t base = static_cast<uint32_t>(pos.size() / 3);
      for (int i = 1; i <= tri->NbNodes(); ++i) {
        const gp_Pnt p = tri->Node(i).Transformed(tr);
        pos.push_back(p.X()); pos.push_back(p.Y()); pos.push_back(p.Z());
      }
      const bool reversed = face.Orientation() == TopAbs_REVERSED;
      for (int i = 1; i <= tri->NbTriangles(); ++i) {
        int a, b, c;
        tri->Triangle(i).Get(a, b, c);
        if (reversed) std::swap(b, c);
        idx.push_back(base + a - 1); idx.push_back(base + b - 1); idx.push_back(base + c - 1);
        fid.push_back(static_cast<uint32_t>(f));
      }
    }
    std::vector<double> ep;
    std::vector<int32_t> ec, eid;
    const auto emap = edgeMap(s->shape);
    for (int e = 1; e <= emap.Extent(); ++e) {
      const TopoDS_Edge& edge = TopoDS::Edge(emap(e));
      if (BRep_Tool::Degenerated(edge)) continue;
      BRepAdaptor_Curve curve(edge);
      GCPnts_TangentialDeflection pts(curve, angular, linear);
      if (pts.NbPoints() < 2) continue;
      for (int i = 1; i <= pts.NbPoints(); ++i) {
        const gp_Pnt p = pts.Value(i);
        ep.push_back(p.X()); ep.push_back(p.Y()); ep.push_back(p.Z());
      }
      ec.push_back(pts.NbPoints());
      eid.push_back(e);
    }
    auto copy = [](const auto& v, auto** out) {
      using T = typename std::decay_t<decltype(v)>::value_type;
      *out = static_cast<T*>(std::malloc(std::max<size_t>(1, v.size()) * sizeof(T)));
      if (!v.empty()) std::memcpy(*out, v.data(), v.size() * sizeof(T));
    };
    copy(pos, positions);
    copy(idx, indices);
    copy(fid, faces);
    copy(ep, edgePoints);
    copy(ec, edgeCounts);
    copy(eid, edgeIds);
    *vertexCount = static_cast<int32_t>(pos.size() / 3);
    *triangleCount = static_cast<int32_t>(idx.size() / 3);
    *edgeCount = static_cast<int32_t>(ec.size());
    return 1;
  } catch (const Standard_Failure& e) {
    g_error = e.what();
    return 0;
  }
}

int32_t rv_export(const RvShape* const* shapes, int32_t n, const char* path, int32_t format) {
  quiet();
  g_error.clear();
  try {
    if (format == 0) {
      STEPControl_Writer w;
      for (int32_t i = 0; i < n; ++i) {
        if (w.Transfer(shapes[i]->shape, STEPControl_AsIs) != IFSelect_RetDone) throw Standard_Failure("STEP transfer failed");
      }
      if (w.Write(path) != IFSelect_RetDone) throw Standard_Failure("could not write STEP file");
    } else {
      IGESControl_Writer w("MM", 1);
      for (int32_t i = 0; i < n; ++i) w.AddShape(shapes[i]->shape);
      w.ComputeModel();
      if (!w.Write(path)) throw Standard_Failure("could not write IGES file");
    }
    return 1;
  } catch (const Standard_Failure& e) {
    g_error = e.what();
    return 0;
  }
}

RvShape* rv_import(const char* path, int32_t format) {
  return guard([&]() -> RvShape* {
    if (format == 0) {
      STEPControl_Reader r;
      if (r.ReadFile(path) != IFSelect_RetDone) throw Standard_Failure("could not read STEP file");
      r.TransferRoots();
      return wrap(r.OneShape());
    }
    IGESControl_Reader r;
    if (r.ReadFile(path) != IFSelect_RetDone) throw Standard_Failure("could not read IGES file");
    r.TransferRoots();
    return wrap(r.OneShape());
  });
}

}  // extern "C"
