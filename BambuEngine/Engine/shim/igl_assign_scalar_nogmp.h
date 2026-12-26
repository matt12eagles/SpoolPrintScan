// Copy of libigl's igl/copyleft/cgal/assign_scalar.{h,cpp} (MPL-2.0) without the overloads that need GMP.
// Force-included for MeshBoolean.cpp; it claims the original's include guard.
#ifndef IGL_COPYLEFT_CGAL_ASSIGN_SCALAR_H
#define IGL_COPYLEFT_CGAL_ASSIGN_SCALAR_H
#include <boost/next_prior.hpp> // CGAL 5.4 expects boost::prior to be in scope
#include <igl/igl_inline.h>
#include <CGAL/Exact_predicates_exact_constructions_kernel.h>
namespace igl { namespace copyleft { namespace cgal {
IGL_INLINE void assign_scalar(
        const CGAL::Epeck::FT & cgal,
        CGAL::Epeck::FT & d);
IGL_INLINE void assign_scalar(
        const CGAL::Epeck::FT & cgal,
        double & d);
IGL_INLINE void assign_scalar(
        const CGAL::Epeck::FT & cgal,
        float& d);
IGL_INLINE void assign_scalar(
        const double & c,
        double & d);
IGL_INLINE void assign_scalar(
        const float& c,
        float & d);
IGL_INLINE void assign_scalar(
        const float& c,
        double& d);
}}}
IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const CGAL::Epeck::FT & cgal,
  CGAL::Epeck::FT & d)
{
  d = cgal;
}

IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const CGAL::Epeck::FT & _cgal,
  double & d)
{
  // FORCE evaluation of the exact type otherwise interval might be huge.
  const CGAL::Epeck::FT cgal = _cgal.exact();
  const auto interval = CGAL::to_interval(cgal);
  d = interval.first;
  do {
      const double next = nextafter(d, interval.second);
      if (CGAL::abs(cgal-d) < CGAL::abs(cgal-next)) break;
      d = next;
  } while (d < interval.second);
}

IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const CGAL::Epeck::FT & _cgal,
  float& d)
{
  // FORCE evaluation of the exact type otherwise interval might be huge.
  const CGAL::Epeck::FT cgal = _cgal.exact();
  const auto interval = CGAL::to_interval(cgal);
  d = interval.first;
  do {
      const float next = nextafter(d, float(interval.second));
      if (CGAL::abs(cgal-d) < CGAL::abs(cgal-next)) break;
      d = next;
  } while (d < float(interval.second));
}

IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const double & c,
  double & d)
{
  d = c;
}

IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const float& c,
  float& d)
{
  d = c;
}

IGL_INLINE void igl::copyleft::cgal::assign_scalar(
  const float& c,
  double& d)
{
  d = c;
}


#endif
