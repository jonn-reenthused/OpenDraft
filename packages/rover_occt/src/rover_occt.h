// Flat C API over OpenCascade for OpenDraft (rover_occt).
//
// Shapes are opaque handles freed with rv_free. Functions returning a shape
// return NULL on failure; rv_last_error() then describes the problem.
// Coordinates are world units; matrices are 3x4 row-major [R | t].
#ifndef ROVER_OCCT_H
#define ROVER_OCCT_H

#include <stdint.h>

#ifdef _WIN32
#define RV_API __declspec(dllexport)
#else
#define RV_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RvShape RvShape;

RV_API const char* rv_last_error(void);
RV_API const char* rv_version(void);
RV_API void rv_free(RvShape* s);
RV_API void rv_free_buffer(void* p);

// Serialization (OCCT BREP text).
RV_API RvShape* rv_from_brep(const char* data, int64_t len);
RV_API char* rv_to_brep(const RvShape* s, int64_t* len);

// Primitives. `ax` is origin xyz + direction xyz (6 doubles).
RV_API RvShape* rv_box(double x, double y, double z, double dx, double dy, double dz);
RV_API RvShape* rv_cylinder(const double* ax, double radius, double height);
RV_API RvShape* rv_cone(const double* ax, double r1, double r2, double height);
RV_API RvShape* rv_sphere(double cx, double cy, double cz, double radius);
RV_API RvShape* rv_torus(const double* ax, double major, double minor);
RV_API RvShape* rv_wedge(double x, double y, double z, double dx, double dy, double dz);

// Planar face from loops (first = outer). Encoding:
// [loopCount, (segCount, (type, data...)*)*] with types
// 0 line (x1 y1 z1 x2 y2 z2), 1 arc through 3 points (9), 2 circle
// (cx cy cz nx ny nz r).
RV_API RvShape* rv_face(const double* data, int64_t len);

// Operations.
RV_API RvShape* rv_extrude(const RvShape* profile, double dx, double dy, double dz, double taper);
RV_API RvShape* rv_revolve(const RvShape* profile, const double* ax, double angle);
// rv_loft takes the same wire data as rv_face: [nSections][segs + segments].
RV_API RvShape* rv_loft(const double* data, int64_t len, int ruled);
// rv_sweep's path is one wire: [nSegs][segments]. The profile's center is
// moved to the path start.
RV_API RvShape* rv_sweep(const RvShape* profile, const double* data, int64_t len);
RV_API RvShape* rv_shell(const RvShape* s, double thickness);
// Layered shell: side walls `wall` thick (negative offsets inward), top and
// bottom caps of `top`/`bottom` thickness along world Z. A 0 cap opens that
// end (removes the flat faces there, or cuts through when none exist).
RV_API RvShape* rv_shell_layers(const RvShape* s, double wall, double top, double bottom);
// p6 = plane origin + normal; keep: >0 keeps the +normal half, <0 the other.
RV_API RvShape* rv_slice(const RvShape* s, const double* p6, int keep);
RV_API RvShape* rv_section(const RvShape* s, const double* p6);
RV_API RvShape* rv_split(const RvShape* s, const RvShape* tool);
RV_API RvShape* rv_face_shape(const RvShape* s, int32_t face);
RV_API RvShape* rv_wire(const double* data, int64_t len);
RV_API RvShape* rv_split_face(const RvShape* s, int32_t face, const RvShape* wire, const double* d3);
// Hidden-line projection. p9 = view-plane origin, x dir, view dir. Returns the
// visible edge compound on world XY; *hidden_out gets the hidden one (or NULL).
RV_API RvShape* rv_hlr(const RvShape* s, const double* p9, RvShape** hidden_out);
// Builds a solid/shell from the analytic-subset IR (see rover_occt.cpp).
RV_API RvShape* rv_sat(const char* ir);
RV_API RvShape* rv_boolean(const RvShape* a, const RvShape* b, int op);  // 0 fuse, 1 cut, 2 common
RV_API RvShape* rv_move_face(const RvShape* s, const int32_t* faces, int32_t n, const double* v3);
// Tapers faces about the neutral plane through np3 normal to pull dir d3.
RV_API RvShape* rv_draft(const RvShape* s, const int32_t* faces, int32_t n, const double* d3, double angle, const double* np3);
RV_API RvShape* rv_join_faces(const RvShape* s, const int32_t* faces, int32_t n, double tol);
// Triangle soup -u003e sewn solid. pos is nv x,y,z triples; idx 3 per triangle.
RV_API RvShape* rv_mesh_solid(const double* pos, int64_t nv, const int32_t* idx, int64_t ni, double tol);
RV_API RvShape* rv_fillet(const RvShape* s, const int32_t* edges, int32_t n, double radius);
RV_API RvShape* rv_chamfer(const RvShape* s, const int32_t* edges, int32_t n, double distance);
RV_API RvShape* rv_transform(const RvShape* s, const double* m12);
RV_API RvShape* rv_compound(const RvShape* const* shapes, int32_t n);

// Topology queries.
RV_API int32_t rv_count(const RvShape* s, int32_t kind);  // 0 solid, 1 face, 2 edge, 3 vertex
RV_API int32_t rv_is_valid(const RvShape* s);
RV_API RvShape* rv_sub_solid(const RvShape* s, int32_t index);

// Mass properties: out[0] volume, [1] area, [2..4] centroid,
// [5..10] inertia Ixx Iyy Izz Ixy Ixz Iyz (about the centroid),
// [11..16] bounding box min xyz, max xyz.
RV_API int32_t rv_mass(const RvShape* s, double* out);

// Tessellation. Returns 0 on failure. Buffers are malloc'd; free each with
// rv_free_buffer. positions: xyz per vertex; indices: 3 per triangle;
// faces: face index per triangle; edgePoints: xyz; edgeCounts: points per
// edge polyline; edgeIds: edge index per polyline.
RV_API int32_t rv_mesh(const RvShape* s, double linear, double angular,
                       double** positions, int32_t* vertexCount,
                       uint32_t** indices, int32_t* triangleCount,
                       uint32_t** faces,
                       double** edgePoints, int32_t** edgeCounts, int32_t** edgeIds, int32_t* edgeCount);

// Data exchange (format: 0 STEP, 1 IGES).
RV_API int32_t rv_export(const RvShape* const* shapes, int32_t n, const char* path, int32_t format);
RV_API RvShape* rv_import(const char* path, int32_t format);

#ifdef __cplusplus
}
#endif

#endif
