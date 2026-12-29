// What a Manifold mesh's arrays take, from Manifold's own types: the memory limit counts a
// solid by its vertices and triangles (kernel/engines/manifold/driver.zig's byteSize), and
// these are the bytes of one of each. Compiled with Manifold's sources and flags, so its
// internal headers are read as Manifold itself reads them, and an update that changes a
// type's size changes these with it. They follow sizes, not structure: an array Manifold
// adds to a mesh isn't seen here, so a test pins the figures (kernel_test.zig) and fails
// when an update moves them, for the list below to be read against impl.h again.

#include <cstddef>
#include <utility>

#include "../../vendor/manifold/src/impl.h"

namespace {
using Impl = manifold::Manifold::Impl;
// An unevaluated mesh, for the element types of its arrays
Impl& mesh();
}  // namespace

extern "C" {
// A vertex: its position (vertPos_) and its normal (vertNormal_).
size_t kupcad_manifold_vertex_bytes() {
  return sizeof(mesh().vertPos_[0]) + sizeof(mesh().vertNormal_[0]);
}

// A triangle: three halfedges, each a start vertex, a paired halfedge and a property
// vertex (halfedge_'s three arrays); a face normal (faceNormal_); where it came from
// (meshRelation_.triRef); and the collider's tree, which holds two nodes a triangle: a box
// and a parent each, and a pair of children for the internal one.
size_t kupcad_manifold_triangle_bytes() {
  const size_t halfedge = sizeof(mesh().halfedge_.Start(0)) +
                          sizeof(mesh().halfedge_.Pair(0)) +
                          sizeof(mesh().halfedge_.Prop(0));
  const size_t collider = 2 * (sizeof(manifold::Box) + sizeof(int)) +
                          sizeof(std::pair<int, int>);
  return 3 * halfedge + sizeof(mesh().faceNormal_[0]) +
         sizeof(mesh().meshRelation_.triRef[0]) + collider;
}

// The mesh object itself, whatever it holds.
size_t kupcad_manifold_mesh_bytes() { return sizeof(Impl); }

// A sketch's vertex: a point of its contours.
size_t kupcad_manifold_sketch_vertex_bytes() { return sizeof(manifold::vec2); }
}
