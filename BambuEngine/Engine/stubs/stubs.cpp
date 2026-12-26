// Answers for the features left out of the iOS build. Each fails cleanly; none writes to a 3MF.
#include <boost/log/trivial.hpp>
#include "libslic3r/libslic3r.h"
#include "libslic3r/Model.hpp"
#include "libslic3r/LogSink.hpp"
#include "libslic3r/TexturePainting.hpp"
#include "libslic3r/Format/AssimpImport.hpp"
#include "libslic3r/Format/svg.hpp"
#include "libslic3r/Format/STEP.hpp"
#include "libslic3r/GCode/PostProcessor.hpp"
#include "libslic3r/SLA/Hollowing.hpp"

namespace Slic3r {
// STEP, SVG-as-solid and glTF/FBX import (OpenCASCADE, assimp)
Step::Step(fs::path p, ImportStepProgressFn a, StepIsUtf8Fn b) : m_path(p.string()), m_stepFn(a), m_utf8Fn(b) {}
Step::Step(std::string p, ImportStepProgressFn a, StepIsUtf8Fn b) : m_path(p), m_stepFn(a), m_utf8Fn(b) {}
Step::~Step() {}
Step::Step_Status Step::load() { return Step_Status::LOAD_ERROR; }
Step::Step_Status Step::mesh(Model *, bool &, bool, double, double) { return Step_Status::MESH_ERROR; }
bool load_svg(const char *, Model *, std::string &m) { m = "SVG import is not in this build"; return false; }
bool load_assimp_textured_model(const std::string &, TexturedMesh &, std::string *e) { if (e) *e = "not in this build"; return false; }
void MeshRepairCacheDeleter::operator()(tex2color::MeshRepairCache *) const {}

// External post-processing scripts cannot run on iOS.
bool run_post_process_scripts(std::string &, bool, const std::string &, std::string &, const DynamicPrintConfig &) { return false; }
void gcode_add_line_number(const std::string &, const DynamicPrintConfig &) {}

// Plain log file instead of the desktop app's encrypted one.
LogSinkBackend::LogSinkBackend(const std::string &p, const LogEncOptions &o) : m_log_enc_options(o) { set_file_name_pattern(p); }
bool LogSinkBackend::update_enc_option(const std::string &p, const LogEncOptions &) { set_file_name_pattern(p); return true; }
void LogSinkBackend::consume(const boost::log::record_view &r, const std::string &m) { std::lock_guard<std::mutex> l(m_log_mutex); boost::log::sinks::text_file_backend::consume(r, m); }
bool LogSinkBackend::is_consuming_on_this_thread() { return false; }
std::string LogSinkUtil::get_log_filename_format(const std::string &d, const LogEncOptions &) { return d + "/bambucore_%N.log"; }

// Hollowing for resin printers (OpenVDB); no Bambu printer uses it.
namespace sla {
struct Interior { indexed_triangle_set mesh; };
void InteriorDeleter::operator()(Interior *p) { delete p; }
indexed_triangle_set &get_mesh(Interior &i) { return i.mesh; }
const indexed_triangle_set &get_mesh(const Interior &i) { return i.mesh; }
InteriorPtr generate_interior(const TriangleMesh &, const HollowingConfig &, const JobController &) { return {}; }
bool DrainHole::operator==(const DrainHole &o) const { return pos == o.pos && normal == o.normal && radius == o.radius && height == o.height; }
}
} // namespace Slic3r
